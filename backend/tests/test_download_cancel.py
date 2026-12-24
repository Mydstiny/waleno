"""测试 Workshop 下载任务的取消状态和子进程终止请求。"""

import asyncio

import pytest

from app import downloads
from app.models import TaskStatus


class FakeProcess:
    """只模拟 cancel_task 需要的最小子进程接口。"""

    returncode = None

    def __init__(self):
        self.terminated = False

    def terminate(self):
        self.terminated = True


@pytest.mark.anyio
async def test_cancel_queued_task_marks_it_cancelled(monkeypatch):
    record = downloads.TaskRecord("task_1", "1")
    downloads._tasks.clear()
    downloads._tasks[record.task_id] = record

    result = await downloads.cancel_task(record.task_id)

    assert result is not None
    assert result.status == TaskStatus.CANCELLED
    assert record.cancel_requested is True
    assert record.active is False
    assert record.error == "DOWNLOAD_CANCELLED: 用户取消下载"
    downloads._tasks.clear()


@pytest.mark.anyio
async def test_cancel_queued_task_releases_workshop_id_for_resubmission(monkeypatch, tmp_path):
    """取消尚未开始的 QUEUED 任务后必须立刻释放 active，禁止同 Workshop 永久死锁。"""
    cache_dir = tmp_path / "cache"
    storage_dir = tmp_path / "storage"
    cache_dir.mkdir()
    storage_dir.mkdir()
    monkeypatch.setattr(downloads.settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(downloads.settings, "storage_dir", str(storage_dir))
    monkeypatch.setattr(downloads, "_ensure_worker", lambda: None)
    downloads._tasks.clear()

    first = await downloads.create_download_task("431960999")
    cancelled = await downloads.cancel_task(first.task_id)
    assert cancelled is not None
    assert cancelled.status == TaskStatus.CANCELLED
    assert downloads._tasks[first.task_id].active is False

    second = await downloads.create_download_task("431960999")
    assert second.task_id != first.task_id
    assert second.status == TaskStatus.QUEUED
    downloads._tasks.clear()


def test_queue_stats_separates_queued_from_running():
    """queued 仅统计 QUEUED，running 统计 DOWNLOADING 与 PACKAGING。"""
    downloads._tasks.clear()
    t_queued = downloads.TaskRecord("t1", "1")
    t_downloading = downloads.TaskRecord("t2", "2")
    t_downloading.status = TaskStatus.DOWNLOADING
    t_packaging = downloads.TaskRecord("t3", "3")
    t_packaging.status = TaskStatus.PACKAGING
    t_ready = downloads.TaskRecord("t4", "4")
    t_ready.status = TaskStatus.READY
    for rec in (t_queued, t_downloading, t_packaging, t_ready):
        downloads._tasks[rec.task_id] = rec

    queued, running = downloads.get_queue_stats()
    assert queued == 1
    assert running == 2
    downloads._tasks.clear()


@pytest.mark.anyio
async def test_cancel_running_task_terminates_depot_process():
    record = downloads.TaskRecord("task_2", "2")
    record.status = TaskStatus.DOWNLOADING
    process = FakeProcess()
    record._process = process
    downloads._tasks.clear()
    downloads._tasks[record.task_id] = record

    result = await downloads.cancel_task(record.task_id)

    assert result is not None
    assert result.status == TaskStatus.CANCELLED
    assert process.terminated is True
    assert record.cancel_requested is True
    downloads._tasks.clear()


@pytest.mark.anyio
async def test_cancelled_depot_timeout_converges_to_cancelled(monkeypatch, tmp_path):
    """取消后子进程不及时退出，也不能把用户取消误报为超时失败。"""
    class StuckProcess:
        returncode = None

        def __init__(self):
            self.killed = False
            self.waited = False

        async def communicate(self):
            raise asyncio.TimeoutError()

        def kill(self):
            self.killed = True

        async def wait(self):
            self.waited = True

    process = StuckProcess()

    async def fake_create_process(*_args, **_kwargs):
        return process

    monkeypatch.setattr(downloads.asyncio, "create_subprocess_exec", fake_create_process)
    record = downloads.TaskRecord("task_timeout_cancel", "431960123")
    record.cancel_requested = True

    with pytest.raises(downloads.DownloadCancelled):
        await downloads._run_depot_downloader(record, tmp_path)

    assert process.killed is True
    assert process.waited is True
    assert record._process is None


@pytest.mark.anyio
async def test_cancelled_task_is_reused_until_cleanup_finishes(monkeypatch, tmp_path):
    """取消响应先返回时，同 Workshop 不能在旧任务清理完成前重入。"""
    cache_dir = tmp_path / "cache"
    storage_dir = tmp_path / "storage"
    cache_dir.mkdir()
    storage_dir.mkdir()
    monkeypatch.setattr(downloads.settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(downloads.settings, "storage_dir", str(storage_dir))
    monkeypatch.setattr(downloads, "_ensure_worker", lambda: None)
    downloads._tasks.clear()

    record = downloads.TaskRecord("task_cancel_pending_cleanup", "431960123")
    record.status = TaskStatus.CANCELLED
    record.cancel_requested = True
    downloads._tasks[record.task_id] = record

    with pytest.raises(downloads.DownloadQueueFull):
        await downloads.create_download_task("431960123")

    record.active = False
    replacement = await downloads.create_download_task("431960123")
    assert replacement.task_id != record.task_id
    assert replacement.status == TaskStatus.QUEUED
    downloads._tasks.clear()
