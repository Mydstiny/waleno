"""
Backend settings — 从环境变量读取, 提供默认值。

环境变量:
  - WPE_BACKEND_HOST: 监听地址 (default: 0.0.0.0)
  - WPE_BACKEND_PORT: 监听端口 (default: 8000)
  - WPE_CACHE_DIR: 下载缓存目录 (default: ./cache)
  - WPE_STORAGE_DIR: 打包 zip 输出目录 (default: ./storage)
  - WPE_CACHE_QUOTA_BYTES: 缓存配额 (default: 40 GB)
  - WPE_DISK_RESERVE_BYTES: 每个工作卷的保留空间 (default: 10 GiB)
  - WPE_DOWNLOAD_TIMEOUT_SECONDS: 单任务超时 (default: 1200)
  - WPE_MAX_CONCURRENT_DOWNLOADS: 最大并发下载 (default: 1)
  - WPE_STEAM_API_KEY: Steam Web API Key (可选)
  - WPE_DEPOTDOWNLOADER_PATH: DepotDownloader 路径 (default: ./DepotDownloader)
  - WPE_ACCESS_TOKEN: 访问令牌；设置后除健康检查外都要带 Authorization: Bearer
  - WPE_STEAM_USERNAME: 使用该账号已保存的登录会话下载；密码从不经过后端
"""
import os
import re
from pathlib import Path


class Settings:
    """应用配置, 全部从环境变量读取。"""

    # 服务器
    host: str = os.getenv("WPE_BACKEND_HOST", "0.0.0.0")
    port: int = int(os.getenv("WPE_BACKEND_PORT", "8000"))

    # 路径
    cache_dir: str = os.getenv("WPE_CACHE_DIR", "./cache")
    storage_dir: str = os.getenv("WPE_STORAGE_DIR", "./storage")
    depot_downloader_path: str = os.getenv(
        "WPE_DEPOTDOWNLOADER_PATH", "./DepotDownloader"
    )

    # 下载限制
    disk_reserve_bytes: int = max(0, int(os.getenv("WPE_DISK_RESERVE_BYTES", str(10 * 1024**3))))
    cache_quota_bytes: int = max(
        0,
        int(os.getenv("WPE_CACHE_QUOTA_BYTES", str(40 * 1024 * 1024 * 1024))),  # 40 GB
    )
    download_timeout_seconds: int = max(
        1,
        int(os.getenv("WPE_DOWNLOAD_TIMEOUT_SECONDS", "1200")),
    )
    max_concurrent_downloads: int = max(
        1,
        int(os.getenv("WPE_MAX_CONCURRENT_DOWNLOADS", "1")),
    )

    max_queued_downloads: int = max(1, int(os.getenv("WPE_MAX_QUEUED_DOWNLOADS", "32")))
    moderation_db: str = os.getenv("WPE_MODERATION_DB", "")
    admin_token: str = os.getenv("WPE_ADMIN_TOKEN", "")

    # 访问控制
    access_token: str = os.getenv("WPE_ACCESS_TOKEN", "")

    # Steam
    steam_username: str = os.getenv("WPE_STEAM_USERNAME", "").strip()
    steam_api_key: str = os.getenv("WPE_STEAM_API_KEY", "")

    # Wallpaper Engine
    depot_app_id: int = 431960
    workshop_app_id: int = 431960

    # 合规开关 — 后端下载默认关闭，由部署者自行确认后开启
    download_enabled: bool = (
        os.getenv("WPE_DOWNLOAD_ENABLED", "false").lower() in ("true", "1", "yes")
    )

    # 后端版本
    backend_version: str = "0.1.0"

    def require_safe_exposure(self) -> None:
        """个人账号下载只能在有访问令牌或仅本机监听时启用，否则任何人都能借用这个账号。"""
        if self.steam_username and not re.fullmatch(r"[A-Za-z0-9_]{1,64}", self.steam_username):
            raise RuntimeError("WPE_STEAM_USERNAME 格式无效")
        local = self.host in ("127.0.0.1", "::1", "localhost")
        if self.download_enabled and self.steam_username and not self.access_token and not local:
            raise RuntimeError("使用 Steam 账号下载并对外监听时必须设置 WPE_ACCESS_TOKEN")
        if self.access_token and len(self.access_token) < 24:
            raise RuntimeError("WPE_ACCESS_TOKEN 至少 24 个字符")

    @property
    def steam_api_key_configured(self) -> bool:
        """检查是否配置了 Steam API Key。"""
        return bool(self.steam_api_key and self.steam_api_key.strip())

    @property
    def depot_downloader_available(self) -> bool:
        """仅报告后端配置的下载器是否存在且可执行，不启动外部进程。"""
        configured = Path(self.depot_downloader_path).expanduser()
        if not configured.is_absolute():
            configured = Path.cwd() / configured
        candidates = [configured]
        if os.name == "nt" and configured.suffix.lower() != ".exe":
            candidates.append(configured.with_suffix(".exe"))
        return any(candidate.is_file() and os.access(candidate, os.X_OK) for candidate in candidates)


# 全局单例
settings = Settings()
