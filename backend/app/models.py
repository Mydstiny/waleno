"""
Pydantic 模型 — 请求/响应和内部数据结构。

所有 public API 的 JSON schema 在此定义。
"""
from pydantic import BaseModel, Field, field_validator
from enum import Enum
from typing import Optional


def validate_workshop_id_value(value: str) -> str:
    """验证所有 Workshop 路由共用的 uint64-like ID。"""
    if not value or len(value) > 20 or not value.isascii() or not value.isdigit():
        raise ValueError("workshop_id 必须是 1-20 位纯数字字符串")
    workshop_id = int(value)
    if workshop_id <= 0 or workshop_id > 18_446_744_073_709_551_615:
        raise ValueError("workshop_id 超出 uint64 范围")
    return str(workshop_id)


# ── 下载请求 ──

class DownloadRequest(BaseModel):
    """POST /api/v1/workshop/download 请求体。"""
    workshop_id: str = Field(
        ...,
        description="Steam Workshop published file ID (uint64 字符串)",
        min_length=1,
        max_length=20,
        pattern=r"^\d{1,20}$",
    )

    @field_validator("workshop_id")
    @classmethod
    def validate_workshop_id(cls, value: str) -> str:
        """验证 workshop_id 是 1-20 位数字字符串。"""
        return validate_workshop_id_value(value)


class WorkshopReportReason(str, Enum):
    COPYRIGHT = "copyright"
    UNSAFE_CONTENT = "unsafe_content"
    OTHER_POLICY = "other_policy"


class WorkshopReportRequest(BaseModel):
    """作品投诉只收原因枚举。"""
    reason: WorkshopReportReason


class WorkshopReportSummary(BaseModel):
    workshop_id: str
    reason: WorkshopReportReason
    reports: int
    last_reported_at: int
    withdrawn: bool


class WorkshopWithdrawalResponse(BaseModel):
    workshop_id: str
    withdrawn: bool
    cache_purged: bool


# ── 任务状态 ──

class TaskStatus(str, Enum):
    """下载任务状态。"""
    QUEUED = "queued"
    DOWNLOADING = "downloading"
    PACKAGING = "packaging"
    READY = "ready"
    FAILED = "failed"
    CANCELLED = "cancelled"


# ── 任务响应 ──

class DownloadTaskResponse(BaseModel):
    """POST /api/v1/workshop/download 和 GET /api/v1/workshop/tasks/{task_id} 响应。"""
    task_id: str
    workshop_id: str
    status: TaskStatus
    progress: int = Field(default=0, ge=0, le=100)
    download_url: Optional[str] = None
    error: Optional[str] = None
    cached: bool = False


# ── 健康检查 ──

class QueueStats(BaseModel):
    """队列统计。"""
    queued: int = 0
    running: int = 0


class CacheStats(BaseModel):
    """缓存统计。"""
    used_bytes: int = 0
    limit_bytes: int = 0


class HealthResponse(BaseModel):
    """GET /api/v1/health 响应。"""
    status: str = "ok"
    uptime_seconds: float = 0
    queue: QueueStats = Field(default_factory=QueueStats)
    cache: CacheStats = Field(default_factory=CacheStats)


# ── 壁纸元数据 ──

class WallpaperItem(BaseModel):
    """Workshop 壁纸卡片 (搜索列表)。"""
    workshop_id: str
    title: str
    author: str = "Unknown"
    preview_url: str = ""
    file_size_bytes: int = 0
    tags: list[str] = Field(default_factory=list)
    score: float = 0.0
    wallpaper_type: str = "image"  # image | video | scene | web | audio


class WallpaperItemDetail(WallpaperItem):
    """Workshop 壁纸详情 (含描述和时间戳)。"""
    consumer_app_id: Optional[int] = None
    description: str = ""
    created_at: Optional[str] = None
    updated_at: Optional[str] = None


class SearchResult(BaseModel):
    """搜索响应。"""
    items: list[WallpaperItem]
    next_cursor: Optional[str] = None
    total: int = 0


# ── 错误响应 ──

class ErrorResponse(BaseModel):
    """统一错误响应。"""
    code: str
    message: str
    retryable: bool = False
    request_id: str = ""


# ── 配置端点 ──

class ConfigResponse(BaseModel):
    """GET /api/v1/config 响应 — 客户端能力清单。"""
    download_enabled: bool = False
    downloader_available: bool = False
    cached_package_available: bool = False
    workshop_reports_available: bool = False
    backend_version: str = "0.1.0"
    steam_api_key_configured: bool = False
    steam_session_configured: bool = False
    cache_quota_bytes: int = 0
    download_timeout_seconds: int = 1200


# ── 服务器管理（仅限持有访问令牌的用户） ──

class CachedPackage(BaseModel):
    """服务器上已存的一件作品。"""
    workshop_id: str
    title: str = ""
    wallpaper_type: str = ""
    size_bytes: int = 0
    used_at: int = 0


class CachedPackageList(BaseModel):
    items: list[CachedPackage] = Field(default_factory=list)


class CacheCleanup(BaseModel):
    removed: int = 0
    freed_bytes: int = 0


class ServerStatus(BaseModel):
    """GET /api/v1/status 响应。steam_state: ready | unknown | expired | missing。"""
    backend_version: str
    uptime_seconds: float
    downloader_available: bool
    steam_state: str
    cached_count: int
    cache_used_bytes: int
    cache_quota_bytes: int
    disk_free_bytes: int
    disk_total_bytes: int
    tasks: list[DownloadTaskResponse] = Field(default_factory=list)
