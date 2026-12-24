"""
下载任务编排 — 队列、Worker、DepotDownloader 命令封装。

设计:
  - 内存队列 + 异步锁 + 终态记录淘汰 (SQLite 持久化留给 T-010)
  - 按 settings.max_concurrent_downloads 通过 Semaphore 限制并发 Worker
  - DepotDownloader 通过 subprocess 调用，stdout 重定向 DEVNULL、stderr 有界采集
  - 取消/超时/关闭时严格收敛子进程 (SIGTERM -> 宽限期 -> SIGKILL + wait)
  - 下载完成后原子 zip 打包到 storage_dir

任务 ID 格式: task_{workshop_id}_{timestamp}_{rand}
"""
import asyncio
import json
import os
import re
import secrets
import shutil
import subprocess
import time
import threading
from contextlib import contextmanager
import zipfile
from pathlib import Path
from typing import Dict, Optional

from .models import TaskStatus, DownloadTaskResponse, validate_workshop_id_value
from . import moderation, receipts
from .settings import settings

# ── 运行限制常量 ──

_MAX_STDERR_BYTES = 64 * 1024       # stderr 采集上限 (64 KiB)
_TERMINATE_GRACE_SECONDS = 5.0      # SIGTERM -> SIGKILL 宽限秒数
_MAX_TERMINAL_TASKS = 500           # 内存中保留的最大终态任务数
_TERMINAL_TASK_TTL_SECONDS = 3600.0 # 终态任务保留时长 (1 小时)
_MAX_SUBSCRIBERS_PER_JOB = 32
_ERROR_CODE_PREFIX_RE = re.compile(r"^[A-Z][A-Z0-9_]+:\s*")


# ── 任务存储 (内存) ──

class TaskRecord:
    """下载任务内部记录。"""
    task_id: str
    workshop_id: str
    status: TaskStatus
    progress: int
    download_url: Optional[str]
    error: Optional[str]
    cached: bool
    created_at: float
    # 内部
    _work_dir: Optional[str]  # DepotDownloader 工作目录
    _zip_path: Optional[str]  # 打包后的 zip 路径
    _process: Optional[asyncio.subprocess.Process]  # 当前 DepotDownloader 进程
    cancel_requested: bool
    active: bool  # 直到 finally 清理完成前，禁止同 Workshop 重入

    def __init__(self, task_id: str, workshop_id: str):
        self.task_id = task_id
        self.workshop_id = workshop_id
        self.status = TaskStatus.QUEUED
        self.progress = 0
        self.download_url = None
        self.error = None
        self.cached = False
        self.created_at = time.time()
        self._work_dir = None
        self._zip_path = None
        self._process = None
        self.cancel_requested = False
        self.active = True
        self.requests: set[str] = {task_id}
        self.cancelled_requests: set[str] = set()

    def to_response(self, request_id: str | None = None) -> DownloadTaskResponse:
        request_id = self.task_id if request_id is None else request_id
        cancelled = request_id in self.cancelled_requests
        return DownloadTaskResponse(
            task_id=request_id,
            workshop_id=self.workshop_id,
            status=TaskStatus.CANCELLED if cancelled else self.status,
            progress=0 if cancelled else self.progress,
            download_url=None if cancelled else self.download_url,
            error="DOWNLOAD_CANCELLED: 用户取消下载" if cancelled else self.error,
            cached=self.cached and not cancelled,
        )


# 全局任务表与 Worker 句柄
_tasks: Dict[str, TaskRecord] = {}
_task_lock: asyncio.Lock = asyncio.Lock()
_worker_task: Optional[asyncio.Task[None]] = None
_active_worker_tasks: set[asyncio.Task[None]] = set()
_escalation_tasks: set[asyncio.Task[None]] = set()


# ── 工具函数 ──

def _make_task_id(workshop_id: str) -> str:
    """生成带随机后缀的任务 ID，避免同毫秒碰撞。"""
    ts = int(time.time() * 1000)
    suffix = secrets.token_hex(16)
    return f"task_{workshop_id}_{ts}_{suffix}"


def _make_work_dir(task_id: str) -> Path:
    """获取任务的工作目录。"""
    return Path(settings.cache_dir) / task_id


def _make_storage_path(workshop_id: str) -> Path:
    """获取打包后的 zip 输出路径。"""
    return Path(settings.storage_dir) / f"{workshop_id}.zip"


def _make_temp_storage_path(workshop_id: str, task_id: str) -> Path:
    """获取原子打包使用的临时路径。"""
    return Path(settings.storage_dir) / f".{workshop_id}.{task_id}.zip.tmp"


def _format_download_error(exc: Exception) -> str:
    """若异常已含规范错误码前缀则直接保留，避免重复叠加 DOWNLOAD_FAILED。"""
    message = str(exc).strip()
    if _ERROR_CODE_PREFIX_RE.match(message):
        return message
    return "DOWNLOAD_FAILED: 下载失败"


def _file_size(path: Path) -> int:
    """读取普通文件大小；文件消失或不可读时返回 0。"""
    try:
        return path.stat().st_size if path.is_file() else 0
    except OSError:
        return 0


def _resolve_path_safe(path: Path) -> Path:
    """尽量解析绝对路径，遇到系统错误时回退原路径。"""
    try:
        return path.resolve()
    except OSError:
        return path


def _cache_usage_bytes(
    exclude: Optional[Path] = None,
    exclude_dir: Optional[Path] = None,
) -> int:
    """统计缓存目录和存储目录中的普通文件大小，按解析后的真实文件路径去重。"""
    used = 0
    seen_roots: set[Path] = set()
    seen_files: set[Path] = set()
    excluded_file = _resolve_path_safe(exclude) if exclude is not None else None
    excluded_root = _resolve_path_safe(exclude_dir) if exclude_dir is not None else None

    for root in (Path(settings.cache_dir), Path(settings.storage_dir)):
        if not root.exists():
            continue
        resolved_root = _resolve_path_safe(root)
        if resolved_root in seen_roots:
            continue
        seen_roots.add(resolved_root)
        for file_path in root.rglob("*"):
            if file_path.is_symlink() or not file_path.is_file():
                continue
            resolved_path = _resolve_path_safe(file_path)
            if resolved_path in seen_files:
                continue
            seen_files.add(resolved_path)
            if excluded_file is not None and resolved_path == excluded_file:
                continue
            if excluded_root is not None and (
                resolved_path == excluded_root or excluded_root in resolved_path.parents
            ):
                continue
            used += _file_size(file_path)
    return used


def _active_workshop_ids() -> set[str]:
    """返回仍可能读写缓存的 Workshop ID，供回收器保护。"""
    return {
        record.workshop_id
        for record in _tasks.values()
        if record.active
    }


def _prune_terminal_tasks(now: Optional[float] = None) -> None:
    """清理过期或超出上限的终态任务，防止内存表无界增长。"""
    current = time.time() if now is None else now
    terminal: list[tuple[float, str]] = []
    for task_id, record in list(_tasks.items()):
        if record.active:
            continue
        if record.status not in (
            TaskStatus.READY,
            TaskStatus.FAILED,
            TaskStatus.CANCELLED,
        ):
            continue
        if current - record.created_at > _TERMINAL_TASK_TTL_SECONDS:
            _tasks.pop(task_id, None)
        else:
            terminal.append((record.created_at, task_id))

    if len(terminal) > _MAX_TERMINAL_TASKS:
        terminal.sort(key=lambda item: item[0])
        overflow = len(terminal) - _MAX_TERMINAL_TASKS
        for _, task_id in terminal[:overflow]:
            _tasks.pop(task_id, None)


def cleanup_orphans() -> None:
    """启动时清理上次异常退出遗留的孤儿 task_* 工作目录与 *.zip.tmp 临时包。"""
    active_task_ids = {
        record.task_id
        for record in _tasks.values()
        if record.active
    }

    cache_root = Path(settings.cache_dir)
    if cache_root.is_dir():
        try:
            cache_entries = list(cache_root.iterdir())
        except OSError:
            cache_entries = []
        for entry in cache_entries:
            if not entry.name.startswith("task_") or entry.name in active_task_ids:
                continue
            try:
                if entry.is_symlink() or entry.is_file():
                    entry.unlink(missing_ok=True)
                elif entry.is_dir():
                    shutil.rmtree(entry, ignore_errors=True)
            except OSError:
                pass

    storage_root = Path(settings.storage_dir)
    if storage_root.is_dir():
        try:
            storage_entries = list(storage_root.iterdir())
        except OSError:
            storage_entries = []
        for entry in storage_entries:
            if not entry.name.endswith(".zip.tmp"):
                continue
            if any(f".{tid}.zip.tmp" in entry.name for tid in active_task_ids):
                continue
            try:
                if entry.is_symlink() or entry.is_file():
                    entry.unlink(missing_ok=True)
            except OSError:
                pass


def _evict_lru_storage(
    required_bytes: int,
    protected_workshop_ids: Optional[set[str]] = None,
) -> int:
    """按 zip 修改时间回收已落盘的原始包，不触碰活跃任务。"""
    if required_bytes <= 0:
        return 0

    protected = _active_workshop_ids()
    if protected_workshop_ids is not None:
        protected.update(protected_workshop_ids)

    candidates: list[tuple[float, Path, int]] = []
    storage_root = Path(settings.storage_dir)
    if not storage_root.is_dir():
        return 0
    try:
        entries = list(storage_root.iterdir())
    except OSError:
        return 0

    for path in entries:
        if path.suffix.lower() != ".zip" or not path.stem.isdigit():
            continue
        if path.is_symlink() or not path.is_file() or path.stem in protected:
            continue
        try:
            stat = path.stat()
        except OSError:
            continue
        candidates.append((stat.st_mtime, path, max(0, stat.st_size)))

    candidates.sort(key=lambda item: item[0])
    removed_bytes = 0
    for _, path, size in candidates:
        if removed_bytes >= required_bytes:
            break
        try:
            path.unlink()
        except OSError:
            continue
        removed_bytes += size
    return removed_bytes


def _touch_cached_zip(zip_path: Path) -> None:
    """把成功复用的缓存 zip 的修改时间作为轻量 LRU 访问标记。"""
    try:
        receipts.touch(zip_path)
    except OSError:
        # 访问标记失败不应阻断已经存在的有效缓存。
        pass


def has_cached_package(workshop_id: str) -> bool:
    """查询可用归档，不因展示详情而延长 LRU 保留时间。"""
    path = _make_storage_path(workshop_id)
    return not path.is_symlink() and path.is_file() and _file_size(path) > 0 and zipfile.is_zipfile(path)


def _check_cached(workshop_id: str) -> Optional[str]:
    if has_cached_package(workshop_id):
        _touch_cached_zip(_make_storage_path(workshop_id))
        return f"/api/v1/storage/{workshop_id}.zip"
    return None


def _packagable_files(work_dir: Path) -> list[Path]:
    """返回可进入最终 zip 的普通文件。

    DepotDownloader 在某些不可用条目上可能以退出码 0 结束，但没有写入
    Workshop 文件（例如只能找到条目、找不到 manifest 的情况）。空目录如果
    直接打包会产生一个看似成功的空 zip，客户端随后会把它误判为 ready。
    同时拒绝符号链接，避免把工作目录外的内容带进缓存包。
    """
    root = work_dir.resolve()
    files: list[Path] = []
    for current_root, dirs, names in os.walk(work_dir, followlinks=False):
        current_path = Path(current_root)
        for directory in dirs:
            directory_path = current_path / directory
            if directory_path.is_symlink():
                raise RuntimeError("PACKAGE_SYMLINK: Workshop 包包含不安全的目录链接")
        dirs[:] = [d for d in dirs if not d.startswith(".DepotDownloader")]
        for name in names:
            file_path = current_path / name
            if file_path.is_symlink():
                raise RuntimeError("PACKAGE_SYMLINK: Workshop 包包含不安全的文件链接")
            if not file_path.is_file():
                continue
            try:
                file_path.resolve().relative_to(root)
            except ValueError as exc:
                raise RuntimeError("PACKAGE_PATH_ESCAPE: Workshop 包路径越界") from exc
            files.append(file_path)
    return files


# ── 子进程生命周期工具 ──

async def _kill_and_wait_process(process: asyncio.subprocess.Process) -> None:
    """强制 SIGKILL 并等待子进程收敛，避免僵尸或孤儿进程。"""
    if getattr(process, "returncode", None) is not None:
        return
    kill_fn = getattr(process, "kill", None)
    if callable(kill_fn):
        try:
            kill_fn()
        except ProcessLookupError:
            pass
    wait_fn = getattr(process, "wait", None)
    if callable(wait_fn):
        try:
            await wait_fn()
        except ProcessLookupError:
            pass


async def _terminate_process(
    process: asyncio.subprocess.Process,
    grace_seconds: float = _TERMINATE_GRACE_SECONDS,
) -> None:
    """先发 SIGTERM，宽限期内未退出则升级 SIGKILL，并等待退出收敛。"""
    if getattr(process, "returncode", None) is not None:
        return
    terminate_fn = getattr(process, "terminate", None)
    wait_fn = getattr(process, "wait", None)
    if callable(terminate_fn):
        try:
            terminate_fn()
        except ProcessLookupError:
            return
        if callable(wait_fn):
            try:
                await asyncio.wait_for(wait_fn(), timeout=grace_seconds)
                return
            except (asyncio.TimeoutError, ProcessLookupError):
                pass
            except asyncio.CancelledError:
                await _kill_and_wait_process(process)
                raise
    await _kill_and_wait_process(process)


def _schedule_kill_escalation(
    process: asyncio.subprocess.Process,
    grace_seconds: float = _TERMINATE_GRACE_SECONDS,
) -> None:
    """为已发送 SIGTERM 的进程挂接宽限期升级任务，忽略 SIGTERM 时强制 SIGKILL。"""
    wait_fn = getattr(process, "wait", None)
    kill_fn = getattr(process, "kill", None)
    if not (callable(wait_fn) and callable(kill_fn)):
        return

    async def _escalate() -> None:
        try:
            await asyncio.wait_for(wait_fn(), timeout=grace_seconds)
        except asyncio.TimeoutError:
            if getattr(process, "returncode", None) is None:
                try:
                    kill_fn()
                except ProcessLookupError:
                    pass
        except (ProcessLookupError, asyncio.CancelledError):
            pass

    task = asyncio.create_task(_escalate())
    _escalation_tasks.add(task)
    task.add_done_callback(_escalation_tasks.discard)


async def _read_bounded_stderr(process: asyncio.subprocess.Process) -> bytes:
    """有界读取子进程 stderr（最多保留前 64 KiB 并排空剩余管道）再等待退出。"""
    stderr_stream = getattr(process, "stderr", None)
    if stderr_stream is None:
        # 兼容仅实现 communicate() 的测试替身
        _, stderr_bytes = await process.communicate()
        if not stderr_bytes:
            return b""
        return stderr_bytes[:_MAX_STDERR_BYTES]

    chunks: list[bytes] = []
    captured = 0
    while True:
        chunk = await stderr_stream.read(4096)
        if not chunk:
            break
        if captured < _MAX_STDERR_BYTES:
            remaining = _MAX_STDERR_BYTES - captured
            chunks.append(chunk[:remaining])
            captured += min(len(chunk), remaining)
    await process.wait()
    return b"".join(chunks)


# ── 公共 API ──

class DiskCapacityError(RuntimeError):
    """Space or volume information unavailable."""


_disk_lock = threading.Lock()
_outstanding: dict[int, int] = {}


def _volume(path: Path) -> Path:
    while not path.exists() and path != path.parent:
        path = path.parent
    return path


def _check_disk(path: Path, required: int = 0) -> int:
    try:
        root = _volume(path)
        device = root.stat().st_dev
        free = shutil.disk_usage(root).free
    except OSError as exc:
        raise DiskCapacityError("DISK_UNKNOWN: 无法确认磁盘空间") from exc
    if free < settings.disk_reserve_bytes + required + _outstanding.get(device, 0):
        raise DiskCapacityError("DISK_RESERVE: 磁盘可用空间不足")
    return device


def _check_volumes() -> None:
    with _disk_lock:
        for path in (Path(settings.cache_dir), Path(settings.storage_dir)):
            _check_disk(path, 1024 * 1024)


@contextmanager
def _reserve_archive(path: Path, size: int):
    with _disk_lock:
        device = _check_disk(path, size)
        _outstanding[device] = _outstanding.get(device, 0) + size
    remaining = size

    def consume(written: int) -> None:
        nonlocal remaining
        with _disk_lock:
            _outstanding[device] -= min(written, remaining)
            remaining = max(0, remaining - written)
            _check_disk(path)

    try:
        yield consume
    finally:
        with _disk_lock:
            _outstanding[device] -= remaining
            if not _outstanding[device]:
                del _outstanding[device]


_PERCENT_RE = re.compile(rb"^\s*(\d{1,3}(?:\.\d+)?)%\s")
_LOGIN_MARKS = (b"unable to login", b"enter account password", b"invalidpassword", b"login denied", b"accessdenied", b"invalid password")
_OWNER_MARK = b"is not available from this account"
# 最近一次下载反映出的 Steam 会话状态：unknown / ready / expired。
_steam_state = "unknown"


def steam_state() -> str:
    """没有配置账号时为 missing；其余取最近一次下载的结果。"""
    return _steam_state if settings.steam_username else "missing"


async def _follow_output(stream: asyncio.StreamReader, record: "TaskRecord", marks: set[str]) -> None:
    """读取下载器输出：百分比换算为任务进度，并记下登录或授权失败。内容不写日志，账号名不外传。"""
    global _steam_state
    rest = b""
    while chunk := await stream.read(4096):
        *lines, rest = (rest + chunk).split(b"\n")
        rest = rest[-4096:]
        # 要求输入密码时不会换行，最后一段也要检查。
        for line in (*lines, rest):
            found = _PERCENT_RE.match(line)
            if found:
                _steam_state = "ready"
                share = min(100.0, float(found.group(1)))
                record.progress = max(record.progress, min(70, 10 + int(share * 0.6)))
                continue
            text = line.lower()
            if any(mark in text for mark in _LOGIN_MARKS):
                marks.add("login")
            elif _OWNER_MARK in text:
                marks.add("owner")


async def _watch_download(process: asyncio.subprocess.Process, record: "TaskRecord | None" = None,
                          marks: set[str] | None = None) -> None:
    async def read_all() -> None:
        output = getattr(process, "stdout", None)
        if output is None or record is None or marks is None:
            await _read_bounded_stderr(process)
        else:
            await asyncio.gather(_read_bounded_stderr(process), _follow_output(output, record, marks))

    drain = asyncio.create_task(read_all())
    try:
        while not drain.done():
            done, _ = await asyncio.wait({drain}, timeout=0.5)
            if not done:
                await asyncio.to_thread(_check_volumes)
        await drain
    finally:
        if not drain.done():
            drain.cancel()
            await asyncio.gather(drain, return_exceptions=True)


class DownloadQueueFull(Exception):
    """No more bounded jobs or subscribers can be admitted now."""


async def create_download_task(workshop_id: str) -> DownloadTaskResponse:
    """Each requester gets its own ID while active requests share one worker."""
    workshop_id = validate_workshop_id_value(workshop_id)
    async with _task_lock:
        await asyncio.to_thread(moderation.require_available, workshop_id)
        _prune_terminal_tasks()

        # 检查缓存
        cached_url = await asyncio.to_thread(_check_cached, workshop_id)
        if cached_url:
            task_id = _make_task_id(workshop_id)
            record = TaskRecord(task_id, workshop_id)
            record.status = TaskStatus.READY
            record.progress = 100
            record.download_url = cached_url
            record.cached = True
            record.active = False
            await asyncio.to_thread(receipts.remember, task_id, workshop_id)
            await asyncio.to_thread(receipts.published, {task_id}, _make_storage_path(workshop_id))
            _tasks[task_id] = record
            _prune_terminal_tasks()
            return record.to_response()

        for existing in _tasks.values():
            if existing.workshop_id != workshop_id or not existing.active:
                continue
            if existing.cancel_requested or len(existing.requests) >= _MAX_SUBSCRIBERS_PER_JOB:
                raise DownloadQueueFull()
            request_id = _make_task_id(workshop_id)
            await asyncio.to_thread(receipts.remember, request_id, workshop_id)
            existing.requests.add(request_id)
            return existing.to_response(request_id)

        if sum(record.status == TaskStatus.QUEUED for record in _tasks.values()) >= settings.max_queued_downloads:
            raise DownloadQueueFull()

        await asyncio.to_thread(_check_volumes)
        # 创建新任务
        task_id = _make_task_id(workshop_id)
        await asyncio.to_thread(receipts.remember, task_id, workshop_id)
        record = TaskRecord(task_id, workshop_id)
        _tasks[task_id] = record

        # 确保 Worker 在运行
        _ensure_worker()

        return record.to_response()


def _requested_task(task_id: str) -> TaskRecord | None:
    task = _tasks.get(task_id)
    if task is not None:
        return task
    return next((record for record in _tasks.values() if task_id in record.requests), None)


def _recover_receipt(task_id: str) -> DownloadTaskResponse | None:
    receipt = receipts.lookup(task_id)
    if receipt is None:
        return None
    item, cancelled = receipt
    moderation.require_available(item)
    record = TaskRecord(task_id, item)
    record.active = False
    if cancelled:
        record.status = TaskStatus.CANCELLED
        record.cancelled_requests.add(task_id)
    elif receipts.matches(task_id, _make_storage_path(item)) and has_cached_package(item):
        record.status = TaskStatus.READY
        record.progress = 100
        record.cached = True
        record.download_url = f"/api/v1/storage/{item}.zip"
    else:
        # Do not attach an old request to another worker's later ZIP.
        record.status = TaskStatus.FAILED
        record.error = "TASK_INTERRUPTED: 任务已中断，请重新提交"
    return record.to_response()


async def get_task(task_id: str) -> Optional[DownloadTaskResponse]:
    """获取任务状态。"""
    async with _task_lock:
        record = _requested_task(task_id)
        if record is None:
            return await asyncio.to_thread(_recover_receipt, task_id)
        await asyncio.to_thread(moderation.require_available, record.workshop_id)
        return record.to_response(task_id)


async def cancel_task(task_id: str) -> Optional[DownloadTaskResponse]:
    """Cancel this requester and stop the worker only after the last requester leaves."""
    process = None
    async with _task_lock:
        record = _requested_task(task_id)
        if record is None:
            return await asyncio.to_thread(_recover_receipt, task_id)
        await asyncio.to_thread(moderation.require_available, record.workshop_id)
        if record.status in (TaskStatus.READY, TaskStatus.FAILED, TaskStatus.CANCELLED):
            return record.to_response(task_id)

        await asyncio.to_thread(receipts.remember, task_id, record.workshop_id, True)
        record.cancelled_requests.add(task_id)
        if record.cancelled_requests == record.requests:
            process = _cancel_record(record)
        response = record.to_response(task_id)

    if process is not None:
        _schedule_kill_escalation(process)
    return response


def _cancel_record(record: TaskRecord) -> asyncio.subprocess.Process | None:
    if record.status == TaskStatus.QUEUED:
        record.active = False
    record.cancel_requested = True
    record.status = TaskStatus.CANCELLED
    record.error = "DOWNLOAD_CANCELLED: 用户取消下载"
    process = record._process
    terminate = getattr(process, "terminate", None)
    if callable(terminate) and getattr(process, "returncode", None) is None:
        try:
            terminate()
        except ProcessLookupError:
            return None
        return process
    return None


async def withdraw_workshop(workshop_id: str) -> bool:
    """Persist the denial before canceling workers and unlinking the served file."""
    processes = []
    async with _task_lock:
        await asyncio.to_thread(moderation.withdraw, workshop_id)
        for record in _tasks.values():
            if record.workshop_id == workshop_id and record.active:
                process = _cancel_record(record)
                if process is not None:
                    processes.append(process)
        try:
            _make_storage_path(workshop_id).unlink(missing_ok=True)
            purged = True
        except OSError:
            purged = False
    for process in processes:
        _schedule_kill_escalation(process)
    return purged


def _package_label(path: Path) -> tuple[str, str]:
    """从包内 project.json 取标题与类型；读不出时留空，由客户端显示编号。"""
    try:
        with zipfile.ZipFile(path) as archive:
            info = archive.getinfo("project.json")
            if info.file_size > 1024 * 1024:
                return "", ""
            project = json.loads(archive.read(info).decode("utf-8-sig"))
        title, kind = project.get("title"), project.get("type")
        return (title.strip()[:200] if isinstance(title, str) else ""), (kind.lower()[:20] if isinstance(kind, str) else "")
    except (OSError, KeyError, ValueError, AttributeError, zipfile.BadZipFile):
        return "", ""


def list_cached_packages(limit: int = 500) -> list[dict]:
    """服务器上已存的作品，最近使用的在前。"""
    found = []
    try:
        entries = list(Path(settings.storage_dir).iterdir())
    except OSError:
        return []
    for path in entries:
        if path.suffix.lower() != ".zip" or not path.stem.isdigit() or path.is_symlink() or not path.is_file():
            continue
        try:
            info = path.stat()
        except OSError:
            continue
        found.append((info.st_mtime, info.st_size, path))
    found.sort(key=lambda item: item[0], reverse=True)
    items = []
    for used_at, size, path in found[:limit]:
        title, kind = _package_label(path)
        items.append({"workshop_id": path.stem, "title": title, "wallpaper_type": kind, "size_bytes": size, "used_at": int(used_at)})
    return items


async def delete_cached_packages(workshop_id: str | None = None) -> tuple[int, int]:
    """删除一件或全部已存作品，返回 (件数, 字节数)；正在处理的作品保留。"""
    async with _task_lock:
        busy = _active_workshop_ids()
        targets = [workshop_id] if workshop_id is not None else [item["workshop_id"] for item in await asyncio.to_thread(list_cached_packages, 100000)]
        count = freed = 0
        for item in targets:
            path = _make_storage_path(item)
            if item in busy or path.is_symlink() or not path.is_file():
                continue
            size = _file_size(path)
            try:
                path.unlink()
            except OSError:
                continue
            count += 1
            freed += size
        return count, freed


def list_active_tasks() -> list[DownloadTaskResponse]:
    return [record.to_response() for record in _tasks.values() if record.active and not record.cancel_requested]


def get_queue_stats() -> tuple[int, int]:
    """返回 (queued, running) 计数：queued 仅计排队中，running 计下载与打包中。"""
    queued = sum(
        1
        for t in _tasks.values()
        if t.status == TaskStatus.QUEUED
    )
    running = sum(
        1
        for t in _tasks.values()
        if t.status in (TaskStatus.DOWNLOADING, TaskStatus.PACKAGING)
    )
    return queued, running


def get_cache_stats() -> tuple[int, int]:
    """返回 (used_bytes, limit_bytes)。"""
    return _cache_usage_bytes(), settings.cache_quota_bytes


async def shutdown_downloads() -> None:
    """服务关闭时取消所有排队/运行中任务并终止活跃子进程，等待后台任务收敛。"""
    global _worker_task
    processes: list[asyncio.subprocess.Process] = []
    async with _task_lock:
        for record in _tasks.values():
            if record.status in (
                TaskStatus.QUEUED,
                TaskStatus.DOWNLOADING,
                TaskStatus.PACKAGING,
            ):
                was_queued = record.status == TaskStatus.QUEUED
                record.cancel_requested = True
                record.status = TaskStatus.CANCELLED
                record.error = "DOWNLOAD_CANCELLED: 服务正在关闭"
                if was_queued:
                    record.active = False
            if record._process is not None and getattr(record._process, "returncode", None) is None:
                processes.append(record._process)

        pending_tasks: list[asyncio.Task[None]] = []
        if _worker_task is not None and not _worker_task.done():
            pending_tasks.append(_worker_task)
        _worker_task = None
        pending_tasks.extend(t for t in list(_active_worker_tasks) if not t.done())
        pending_tasks.extend(t for t in list(_escalation_tasks) if not t.done())

    if processes:
        await asyncio.gather(
            *(_terminate_process(proc) for proc in processes),
            return_exceptions=True,
        )

    for task in pending_tasks:
        task.cancel()
    if pending_tasks:
        await asyncio.gather(*pending_tasks, return_exceptions=True)


# ── Worker ──

class DownloadCancelled(Exception):
    """DepotDownloader 被用户取消后的内部控制流。"""


def _ensure_worker() -> None:
    """确保后台 Worker 调度器在运行 (非阻塞)。"""
    global _worker_task
    if _worker_task is None or _worker_task.done():
        _worker_task = asyncio.create_task(_worker_loop())


async def _worker_loop() -> None:
    """Worker 调度循环 — 使用 Semaphore 严格执行 max_concurrent_downloads 并发上限。"""
    global _worker_task
    limit = max(1, int(settings.max_concurrent_downloads))
    semaphore = asyncio.Semaphore(limit)

    async def _run_record(record: TaskRecord) -> None:
        try:
            try:
                await _process_download(record)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                async with _task_lock:
                    if not record.cancel_requested:
                        record.status = TaskStatus.FAILED
                        record.error = _format_download_error(exc)
                record.active = False
        finally:
            semaphore.release()

    try:
        while True:
            await semaphore.acquire()
            next_task: Optional[TaskRecord] = None
            should_exit = False
            async with _task_lock:
                for record in _tasks.values():
                    if record.status == TaskStatus.QUEUED and not record.cancel_requested:
                        record.status = TaskStatus.DOWNLOADING
                        next_task = record
                        break
                if next_task is None and not _active_worker_tasks:
                    if _worker_task is asyncio.current_task():
                        _worker_task = None
                    should_exit = True

            if next_task is None:
                semaphore.release()
                if should_exit:
                    break
                # 仍有并发任务在运行，等待任一任务完成后再巡检是否有新任务入队
                active_snapshot = set(_active_worker_tasks)
                if active_snapshot:
                    await asyncio.wait(
                        active_snapshot,
                        return_when=asyncio.FIRST_COMPLETED,
                    )
                continue

            worker_job = asyncio.create_task(_run_record(next_task))
            _active_worker_tasks.add(worker_job)
            worker_job.add_done_callback(_active_worker_tasks.discard)
    except asyncio.CancelledError:
        for job in list(_active_worker_tasks):
            job.cancel()
        raise
    finally:
        if _worker_task is asyncio.current_task():
            _worker_task = None


async def _process_download(record: TaskRecord) -> None:
    """
    处理单个下载任务:
      1. 创建 work_dir
      2. 调用 DepotDownloader
      3. 打包为 zip
      4. 在锁内再次校验取消状态后提交为 ready
    """
    work_dir = _make_work_dir(record.task_id)
    zip_path = _make_storage_path(record.workshop_id)
    temp_zip_path = _make_temp_storage_path(record.workshop_id, record.task_id)

    try:
        # Step 1: 确认未被取消并创建工作目录
        async with _task_lock:
            if record.cancel_requested:
                raise DownloadCancelled()
            if record.status == TaskStatus.QUEUED:
                record.status = TaskStatus.DOWNLOADING
            record.progress = 10
            record._work_dir = str(work_dir)

        os.makedirs(work_dir, exist_ok=True)
        os.makedirs(Path(settings.storage_dir), exist_ok=True)

        await asyncio.to_thread(_check_volumes)
        # Step 2: 调用 DepotDownloader
        await _run_depot_downloader(record, work_dir)
        if record.cancel_requested:
            raise DownloadCancelled()

        usage = await asyncio.to_thread(_cache_usage_bytes)
        if usage > settings.cache_quota_bytes:
            await asyncio.to_thread(
                _evict_lru_storage,
                usage - settings.cache_quota_bytes,
                {record.workshop_id},
            )
        if await asyncio.to_thread(_cache_usage_bytes) > settings.cache_quota_bytes:
            raise RuntimeError("CACHE_QUOTA_EXCEEDED: 下载内容超过缓存配额")

        # Step 3: 打包为 zip
        async with _task_lock:
            if record.cancel_requested:
                raise DownloadCancelled()
            record.status = TaskStatus.PACKAGING
            record.progress = 80

        await _package_files(work_dir, zip_path, temp_zip_path, {record.workshop_id}, record)

    except DownloadCancelled:
        async with _task_lock:
            record.status = TaskStatus.CANCELLED
            record.error = "DOWNLOAD_CANCELLED: 用户取消下载"
    except subprocess.TimeoutExpired:
        async with _task_lock:
            record.status = TaskStatus.FAILED
            record.error = "DOWNLOAD_TIMEOUT: 下载超时"
    except FileNotFoundError:
        async with _task_lock:
            record.status = TaskStatus.FAILED
            record.error = (
                "DEPOT_NOT_FOUND: DepotDownloader 未找到"
            )
    except asyncio.CancelledError:
        # 协程被直接取消（例如服务关闭）：同步落盘状态，避免在 await 锁时二次中断
        record.cancel_requested = True
        record.status = TaskStatus.CANCELLED
        record.error = "DOWNLOAD_CANCELLED: 任务已取消"
        raise
    except Exception as exc:
        async with _task_lock:
            if record.cancel_requested:
                record.status = TaskStatus.CANCELLED
                record.error = "DOWNLOAD_CANCELLED: 用户取消下载"
            else:
                record.status = TaskStatus.FAILED
                record.error = _format_download_error(exc)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)
        try:
            temp_zip_path.unlink(missing_ok=True)
        except OSError:
            pass
        record.active = False
        _prune_terminal_tasks()


async def _run_depot_downloader(record: TaskRecord, work_dir: Path) -> None:
    """
    异步调用 DepotDownloader。

    命令:
      DepotDownloader -app 431960 -pubfile <workshop_id> -dir <work_dir>
    """
    cmd = [
        settings.depot_downloader_path,
        "-app", str(settings.depot_app_id),
        "-pubfile", record.workshop_id,
        "-dir", str(work_dir),
    ]
    if settings.steam_username:
        # 只引用运维事先登录保存的会话；密码和令牌不进入命令行、环境或日志。
        cmd += ["-username", settings.steam_username, "-remember-password"]

    # 在 Windows 上可能需要 .exe 后缀
    if os.name == "nt" and not settings.depot_downloader_path.endswith(".exe"):
        cmd[0] = settings.depot_downloader_path + ".exe"

    process = await asyncio.create_subprocess_exec(
        *cmd,
        # 会话失效时下载器会要求输入密码；没有输入可读，立即失败而不是一直等待。
        stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    marks: set[str] = set()
    async with _task_lock:
        record._process = process
        cancelled_after_spawn = record.cancel_requested

    try:
        # 创建子进程期间若收到取消请求，立即终止并回收进程
        if cancelled_after_spawn:
            await _terminate_process(process)
            raise DownloadCancelled()

        await asyncio.wait_for(
            _watch_download(process, record, marks),
            timeout=settings.download_timeout_seconds,
        )
    except DiskCapacityError:
        await _kill_and_wait_process(process)
        raise
    except asyncio.TimeoutError:
        await _kill_and_wait_process(process)
        if record.cancel_requested:
            raise DownloadCancelled()
        raise subprocess.TimeoutExpired(cmd, settings.download_timeout_seconds)
    except DownloadCancelled:
        raise
    except BaseException:
        # 覆盖 asyncio.CancelledError 等非 Exception 异常：立即 kill+wait 防止进程泄漏
        await _kill_and_wait_process(process)
        raise
    finally:
        record._process = None

    if record.cancel_requested:
        raise DownloadCancelled()

    if "login" in marks and settings.steam_username:
        global _steam_state
        _steam_state = "expired"
        raise RuntimeError("STEAM_LOGIN_REQUIRED: Steam 登录已失效，请在服务器上重新扫码登录")
    if "owner" in marks:
        raise RuntimeError("STEAM_NOT_OWNED: 这个 Steam 账号没有 Wallpaper Engine")

    if process.returncode != 0:
        if process.returncode < 0:
            raise RuntimeError(
                f"DEPOT_CRASH: DepotDownloader 被信号 {-process.returncode} 终止"
            )
        if process.returncode >= 128:
            raise RuntimeError(
                f"DEPOT_CRASH: DepotDownloader 异常退出码 {process.returncode}"
            )
        raise RuntimeError(
            f"DEPOT_FAILED: DepotDownloader 退出码 {process.returncode}"
        )

    # DepotDownloader 对部分不可用条目可能以退出码 0 结束，但没有产生
    # manifest/资源文件；必须在打包前拒绝空结果，不能把空 zip 标为 ready。
    if not await asyncio.to_thread(_packagable_files, work_dir):
        raise RuntimeError(
            "DEPOT_EMPTY: DepotDownloader 未返回可打包的 Workshop 资源"
        )

    async with _task_lock:
        if record.cancel_requested:
            raise DownloadCancelled()
        record.progress = 70


async def _package_files(
    work_dir: Path,
    zip_path: Path,
    temp_zip_path: Path,
    protected_workshop_ids: Optional[set[str]] = None,
    record: TaskRecord | None = None,
) -> None:
    """
    将 work_dir 中的下载文件打包为 zip。

    跳过 DepotDownloader 的 .DepotDownloader 元数据目录。
    配额估算时排除会在 finally 清理掉的 work_dir 与当前临时 zip，避免双重计费。
    """
    def _sync_zip() -> None:
        files = _packagable_files(work_dir)
        if not files:
            raise RuntimeError(
                "DEPOT_EMPTY: DepotDownloader 未返回可打包的 Workshop 资源"
            )
        # Allow space for compressed data, UTF-8 names and central directory.
        budget = sum(p.stat().st_size + 4096 + len(os.fsencode(p)) * 2 for p in files)
        budget += budget // 100 + 65536
        with _reserve_archive(temp_zip_path.parent, budget) as consume:
            with zipfile.ZipFile(str(temp_zip_path), "w", zipfile.ZIP_DEFLATED) as zf:
                position = 0
                for path in files:
                    info = zipfile.ZipInfo.from_file(path, os.path.relpath(path, work_dir))
                    info.compress_type = zipfile.ZIP_DEFLATED
                    with path.open("rb") as source, zf.open(info, "w") as target:
                        while block := source.read(1024 * 1024):
                            if record is not None and record.cancel_requested:
                                raise DownloadCancelled()
                            target.write(block)
                            offset = zf.fp.tell()
                            consume(offset - position)
                            position = offset
            consume(temp_zip_path.stat().st_size - position)

    try:
        worker = asyncio.create_task(asyncio.to_thread(_sync_zip))
        try:
            await asyncio.shield(worker)
        except asyncio.CancelledError:
            if record is not None:
                record.cancel_requested = True
            await asyncio.gather(worker, return_exceptions=True)
            raise
        temp_size = _file_size(temp_zip_path)
        existing_size = _file_size(zip_path)
        usage_after_cleanup = await asyncio.to_thread(
            _cache_usage_bytes,
            temp_zip_path,
            work_dir,
        )
        projected_usage = usage_after_cleanup - existing_size + temp_size
        if projected_usage > settings.cache_quota_bytes:
            await asyncio.to_thread(
                _evict_lru_storage,
                projected_usage - settings.cache_quota_bytes,
                protected_workshop_ids,
            )
            existing_size = _file_size(zip_path)
            projected_usage = (
                await asyncio.to_thread(_cache_usage_bytes, temp_zip_path, work_dir)
                - existing_size
                + temp_size
            )
        if projected_usage > settings.cache_quota_bytes:
            raise RuntimeError("CACHE_QUOTA_EXCEEDED: 打包结果超过缓存配额")
        if record is None:
            _check_disk(zip_path.parent)
            os.replace(temp_zip_path, zip_path)
        else:
            async with _task_lock:
                if record.cancel_requested:
                    raise DownloadCancelled()
                await asyncio.to_thread(moderation.require_available, record.workshop_id)
                _check_disk(zip_path.parent)
                os.replace(temp_zip_path, zip_path)
                record.status = TaskStatus.READY
                record.progress = 100
                record.download_url = f"/api/v1/storage/{record.workshop_id}.zip"
                record._zip_path = str(zip_path)
                await asyncio.to_thread(receipts.published, record.requests - record.cancelled_requests, zip_path)
    finally:
        try:
            temp_zip_path.unlink(missing_ok=True)
        except OSError:
            pass
