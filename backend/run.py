"""
开发服务器启动脚本。

用法:
  python run.py            # 默认 0.0.0.0:8000
  python run.py --reload   # 热重载模式
"""
import argparse
import uvicorn

from app.settings import settings

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Wallpaper Engine Backend")
    parser.add_argument("--reload", action="store_true", help="启用热重载")
    parser.add_argument("--host", default=settings.host, help="监听地址")
    parser.add_argument("--port", type=int, default=settings.port, help="监听端口")
    args = parser.parse_args()
    settings.host = args.host
    settings.require_safe_exposure()

    uvicorn.run(
        "app.main:app",
        host=args.host,
        port=args.port,
        reload=args.reload,
        log_level="info",
        access_log=False,  # 搜索参数仅用于当前请求。
    )
