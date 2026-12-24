"""
FastAPI 应用入口 — Wallpaper Engine Backend。

路由:
  GET    /api/v1/health
  GET    /api/v1/config
  POST   /api/v1/workshop/download
  GET    /api/v1/workshop/tasks/{task_id}
  DELETE /api/v1/workshop/tasks/{task_id}
  GET    /api/v1/storage/{workshop_id}.zip
  GET    /api/v1/status
  GET    /api/v1/storage
  DELETE /api/v1/storage
  DELETE /api/v1/storage/{workshop_id}.zip
  GET    /api/v1/workshop/search
  GET    /api/v1/workshop/items/{workshop_id}
"""
import asyncio
import logging
import secrets
import shutil
from contextlib import asynccontextmanager
import time
import uuid
from pathlib import Path

from fastapi import FastAPI, Header, HTTPException, Query, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from .models import (
    DownloadRequest,
    DownloadTaskResponse,
    HealthResponse,
    QueueStats,
    CacheStats,
    ErrorResponse,
    SearchResult,
    WallpaperItemDetail,
    ConfigResponse,
    WorkshopReportRequest,
    WorkshopReportSummary,
    WorkshopWithdrawalResponse,
    CacheCleanup,
    CachedPackageList,
    ServerStatus,
    validate_workshop_id_value,
)
from .downloads import (
    create_download_task,
    DownloadQueueFull,
    DiskCapacityError,
    get_task,
    cancel_task,
    get_queue_stats,
    get_cache_stats,
    has_cached_package,
    cleanup_orphans,
    shutdown_downloads,
    withdraw_workshop,
    delete_cached_packages,
    list_active_tasks,
    list_cached_packages,
    steam_state,
)
from . import metadata, moderation
from . import steam_session
from .settings import settings

# ── 错误码分类 ──

_HTTP_ERROR_CODES: dict[int, str] = {
    400: "BAD_REQUEST",
    401: "UNAUTHORIZED",
    403: "FORBIDDEN",
    404: "NOT_FOUND",
    405: "METHOD_NOT_ALLOWED",
    409: "CONFLICT",
    410: "WORKSHOP_WITHDRAWN",
    422: "VALIDATION_ERROR",
    429: "RATE_LIMITED",
    500: "INTERNAL_ERROR",
    501: "NOT_IMPLEMENTED",
    502: "BAD_GATEWAY",
    503: "SERVICE_UNAVAILABLE",
    504: "GATEWAY_TIMEOUT",
}


def _classify_http_error(status_code: int) -> str:
    """将 HTTP 状态码映射为结构化错误码。"""
    return _HTTP_ERROR_CODES.get(status_code, "HTTP_ERROR")


def _request_id_from(request: Request) -> str:
    """读取当前请求 ID，缺失时即时补发 12 位 hex。"""
    existing = getattr(request.state, "request_id", "")
    if existing:
        return str(existing)
    req_id = uuid.uuid4().hex[:12]
    request.state.request_id = req_id
    return req_id


def _require_download_enabled() -> None:
    """合规门禁：未启用后端下载能力时拒绝下载、任务查询/取消及存储包访问。"""
    if not settings.download_enabled:
        raise HTTPException(
            status_code=503,
            detail="下载功能当前未启用。设置 WPE_DOWNLOAD_ENABLED=true 以启用。",
        )


# ── 应用生命周期 ──

@asynccontextmanager
async def lifespan(_app: FastAPI):
    """启动时清理上次异常退出遗留的孤儿缓存，关闭时收敛子进程与 HTTP 连接池。"""
    settings.require_safe_exposure()
    Path(settings.storage_dir).mkdir(parents=True, exist_ok=True)
    await asyncio.to_thread(cleanup_orphans)
    try:
        yield
    finally:
        await shutdown_downloads()
        await metadata.close_http_client()


# ── 应用初始化 ──

app = FastAPI(
    title="Wallpaper Engine Backend",
    version=settings.backend_version,
    docs_url=None,      # 生产环境关闭 docs
    redoc_url=None,
    lifespan=lifespan,
)

# 注册 Steam session 路由
app.include_router(steam_session.router)

_start_time = time.time()


# ── 访问控制 ──

def _authorized(request: Request) -> bool:
    """设置访问令牌后，除健康检查外的请求都要携带；比较用时与内容无关。"""
    if not settings.access_token or request.url.path == "/api/v1/health":
        return True
    scheme, _, given = request.headers.get("authorization", "").partition(" ")
    return scheme.lower() == "bearer" and secrets.compare_digest(given.strip().encode(), settings.access_token.encode())


# ── 中间件: 请求 ID ──

@app.middleware("http")
async def add_request_id(request: Request, call_next):
    """为每个请求生成唯一 ID, 加入响应头。"""
    req_id = uuid.uuid4().hex[:12]
    request.state.request_id = req_id
    try:
        if _authorized(request):
            response = await call_next(request)
        else:
            response = await http_exception_handler(request, HTTPException(401, "需要访问令牌", headers={"WWW-Authenticate": "Bearer"}))
    except Exception as exc:
        logging.getLogger(__name__).error("INTERNAL_ERROR request_id=%s", req_id)
        response = await unhandled_exception_handler(request, exc)
    response.headers["X-Request-ID"] = req_id
    return response


# ── 异常处理 ──

@app.exception_handler(StarletteHTTPException)
async def http_exception_handler(request: Request, exc: StarletteHTTPException):
    """统一 HTTP 异常格式与分类错误码。"""
    req_id = _request_id_from(request)
    return JSONResponse(
        status_code=exc.status_code,
        headers={**(exc.headers or {}), "X-Request-ID": req_id},
        content=ErrorResponse(
            code=_classify_http_error(exc.status_code),
            message=str(exc.detail),
            retryable=exc.status_code == 429 or exc.status_code >= 500,
            request_id=req_id,
        ).model_dump(),
    )


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(request: Request, exc: RequestValidationError):
    """统一请求参数校验异常格式 (422)。"""
    req_id = _request_id_from(request)
    parts: list[str] = []
    for err in exc.errors():
        loc_parts = [str(part) for part in err.get("loc", ()) if part != "body"]
        msg = str(err.get("msg", "参数校验失败"))
        parts.append(f"{'.'.join(loc_parts)}: {msg}" if loc_parts else msg)
    message = "; ".join(parts) if parts else "请求参数校验失败"
    return JSONResponse(
        status_code=422,
        headers={"X-Request-ID": req_id},
        content=ErrorResponse(
            code="VALIDATION_ERROR",
            message=message,
            retryable=False,
            request_id=req_id,
        ).model_dump(),
    )


@app.exception_handler(Exception)
async def unhandled_exception_handler(request: Request, _exc: Exception):
    """兜底未捕获异常 (500)，返回统一错误体且不暴露内部堆栈或凭据。"""
    req_id = _request_id_from(request)
    return JSONResponse(
        status_code=500,
        headers={"X-Request-ID": req_id},
        content=ErrorResponse(
            code="INTERNAL_ERROR",
            message="服务器内部错误，请稍后重试",
            retryable=True,
            request_id=req_id,
        ).model_dump(),
    )


# ── 路由 ──

@app.get("/api/v1/health", response_model=HealthResponse)
async def health():
    """健康检查 — 返回服务状态、队列和缓存统计。"""
    queued, running = get_queue_stats()
    used_bytes, limit_bytes = await asyncio.to_thread(get_cache_stats)
    return HealthResponse(
        status="ok",
        uptime_seconds=time.time() - _start_time,
        queue=QueueStats(queued=queued, running=running),
        cache=CacheStats(used_bytes=used_bytes, limit_bytes=limit_bytes),
    )


@app.get("/api/v1/config", response_model=ConfigResponse)
async def config(workshop_id: str | None = None):
    """
    客户端能力清单 — 返回后端功能开关和配置信息。

    客户端启动时调用此端点, 根据返回的能力开关决定 UI 行为。
    """
    cached_package_available = False
    if workshop_id is not None:
        item_id = _validated_item(workshop_id)
        if settings.download_enabled:
            await asyncio.to_thread(moderation.require_available, item_id)
            cached_package_available = await asyncio.to_thread(has_cached_package, item_id)
    return ConfigResponse(
        cached_package_available=cached_package_available,
        download_enabled=settings.download_enabled,
        downloader_available=settings.depot_downloader_available,
        backend_version=settings.backend_version,
        steam_api_key_configured=settings.steam_api_key_configured,
        steam_session_configured=bool(settings.steam_username),
        cache_quota_bytes=settings.cache_quota_bytes,
        download_timeout_seconds=settings.download_timeout_seconds,
        workshop_reports_available=bool(settings.admin_token),
    )


@app.exception_handler(moderation.WorkshopWithdrawn)
async def withdrawn_handler(request: Request, _exc: Exception):
    return await http_exception_handler(request, HTTPException(410, "该作品已停止分发"))


@app.exception_handler(DiskCapacityError)
async def disk_handler(request: Request, _exc: Exception):
    return await http_exception_handler(request, HTTPException(507, "暂时没有可用的下载空间"))


@app.exception_handler(DownloadQueueFull)
@app.exception_handler(moderation.ReportCapacityReached)
async def capacity_handler(request: Request, _exc: Exception):
    return await http_exception_handler(
        request, HTTPException(429, "请求队列已满，请稍后重试", headers={"Retry-After": "15"})
    )


@app.post(
    "/api/v1/workshop/download",
    response_model=DownloadTaskResponse,
    status_code=202,
)
async def create_download(req: DownloadRequest):
    """
    创建或复用 Workshop 下载任务。

    - 如果 download_enabled=false → 返回 503 (合规开关)
    - 如果已有缓存 zip → 返回 ready
    - 如果已有进行中的任务 → 返回独立请求 ID，并共用下载
    - 否则 → 创建新任务并入队 (202)
    """
    _require_download_enabled()
    return await create_download_task(req.workshop_id)


@app.get(
    "/api/v1/workshop/tasks/{task_id}",
    response_model=DownloadTaskResponse,
)
async def get_task_status(task_id: str):
    """查询下载任务状态和进度（受合规开关门控）。"""
    _require_download_enabled()
    result = await get_task(task_id)
    if result is None:
        raise HTTPException(status_code=404, detail="任务不存在")
    return result


@app.delete(
    "/api/v1/workshop/tasks/{task_id}",
    response_model=DownloadTaskResponse,
)
async def cancel_download(task_id: str):
    """取消本请求。最后一个下载者取消时停止共享任务。"""
    _require_download_enabled()
    result = await cancel_task(task_id)
    if result is None:
        raise HTTPException(status_code=404, detail="任务不存在")
    return result


@app.api_route("/api/v1/storage/{workshop_id}.zip", methods=["GET", "HEAD"])
async def download_storage_zip(workshop_id: str):
    """
    受控分发已打包的 Workshop zip。

    强制校验 WPE_DOWNLOAD_ENABLED 合规开关与 workshop_id 合法性，
    拒绝任何 .zip.tmp 临时文件、符号链接或越界路径。
    """
    _require_download_enabled()
    try:
        validated_id = validate_workshop_id_value(workshop_id)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc

    await asyncio.to_thread(moderation.require_available, validated_id)
    storage_root = Path(settings.storage_dir).resolve()
    target = storage_root / f"{validated_id}.zip"
    if target.is_symlink() or not target.is_file():
        raise HTTPException(status_code=404, detail=f"缓存包不存在: {validated_id}")
    try:
        resolved_target = target.resolve()
    except OSError as exc:
        raise HTTPException(status_code=404, detail=f"缓存包不可读: {validated_id}") from exc
    if resolved_target.parent != storage_root:
        raise HTTPException(status_code=404, detail=f"缓存包路径无效: {validated_id}")

    return FileResponse(
        path=str(resolved_target),
        media_type="application/zip",
        filename=f"{validated_id}.zip",
        headers={"Cache-Control": "private, no-store"},
    )


def _require_owner() -> None:
    """管理接口能看到和删除全部缓存，只在设置了访问令牌（已由中间件校验）或仅本机监听时开放。"""
    _require_download_enabled()
    if not settings.access_token and settings.host not in ("127.0.0.1", "::1", "localhost"):
        raise HTTPException(status_code=403, detail="设置 WPE_ACCESS_TOKEN 后才能管理服务器")


@app.get("/api/v1/status", response_model=ServerStatus)
async def server_status():
    """供应用里的“我的后端”显示：Steam 会话、空间、正在进行的下载。"""
    _require_owner()
    used, quota = await asyncio.to_thread(get_cache_stats)
    disk = await asyncio.to_thread(shutil.disk_usage, settings.storage_dir)
    cached = await asyncio.to_thread(lambda: sum(1 for path in Path(settings.storage_dir).glob("*.zip") if path.stem.isdigit()))
    return ServerStatus(
        backend_version=settings.backend_version,
        uptime_seconds=time.time() - _start_time,
        downloader_available=settings.depot_downloader_available,
        steam_state=steam_state(),
        cached_count=cached,
        cache_used_bytes=used,
        cache_quota_bytes=quota,
        disk_free_bytes=disk.free,
        disk_total_bytes=disk.total,
        tasks=list_active_tasks(),
    )


@app.get("/api/v1/storage", response_model=CachedPackageList)
async def list_storage():
    _require_owner()
    return {"items": await asyncio.to_thread(list_cached_packages)}


@app.delete("/api/v1/storage", response_model=CacheCleanup)
async def clear_storage():
    _require_owner()
    removed, freed = await delete_cached_packages()
    return CacheCleanup(removed=removed, freed_bytes=freed)


@app.delete("/api/v1/storage/{workshop_id}.zip", response_model=CacheCleanup)
async def delete_storage(workshop_id: str):
    _require_owner()
    removed, freed = await delete_cached_packages(_validated_item(workshop_id))
    if removed == 0:
        raise HTTPException(status_code=404, detail="服务器上没有这件作品，或正在处理中")
    return CacheCleanup(removed=removed, freed_bytes=freed)


def _require_moderation_available() -> None:
    if not settings.admin_token:
        raise HTTPException(503, "作品投诉服务暂不可用")


def _require_moderator(token: str | None) -> None:
    _require_moderation_available()
    if token is None or not secrets.compare_digest(token.encode(), settings.admin_token.encode()):
        raise HTTPException(403, "没有作品治理权限")


def _validated_item(workshop_id: str) -> str:
    try:
        return validate_workshop_id_value(workshop_id)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@app.post("/api/v1/workshop/items/{workshop_id}/reports", status_code=202)
async def report_workshop(workshop_id: str, report: WorkshopReportRequest):
    _require_moderation_available()
    await asyncio.to_thread(moderation.add_report, _validated_item(workshop_id), report.reason)
    return {"accepted": True}


@app.get("/api/v1/admin/workshop/reports", response_model=list[WorkshopReportSummary])
async def workshop_reports(
    limit: int = Query(100, ge=1, le=500), x_admin_token: str | None = Header(None)
):
    _require_moderator(x_admin_token)
    return await asyncio.to_thread(moderation.report_summaries, limit)


@app.post("/api/v1/admin/workshop/{workshop_id}/withdraw", response_model=WorkshopWithdrawalResponse)
async def withdraw_workshop_item(workshop_id: str, x_admin_token: str | None = Header(None)):
    _require_moderator(x_admin_token)
    workshop_id = _validated_item(workshop_id)
    return WorkshopWithdrawalResponse(
        workshop_id=workshop_id, withdrawn=True, cache_purged=await withdraw_workshop(workshop_id)
    )


@app.get("/api/v1/workshop/search", response_model=SearchResult)
async def search_workshop(
    q: str = "",
    sort: str = "trend",
    cursor: str = "*",
    page_size: int = Query(default=24, ge=1, le=50),
    tags: str = "",
):
    """
    搜索 Workshop 壁纸。

    自动选择 Steam API (有 key) 或 HTML scraping (无 key)。
    """
    tag_list = [t.strip() for t in tags.split(",") if t.strip()] if tags else None
    return await metadata.search_workshop(
        query=q,
        sort=sort,
        cursor=cursor,
        page_size=page_size,
        tags=tag_list,
    )


@app.get("/api/v1/workshop/items/{workshop_id}", response_model=WallpaperItemDetail)
async def get_workshop_item(workshop_id: str, verify_app: bool = False):
    """获取单个 Workshop 壁纸详情。"""
    try:
        validate_workshop_id_value(workshop_id)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    result = await metadata.get_item_detail(workshop_id, verify_app=verify_app)
    if result is None:
        raise HTTPException(status_code=404, detail=f"壁纸不存在: {workshop_id}")
    return result
