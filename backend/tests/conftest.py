"""
pytest 共享 fixture — 提供异步 HTTP 测试客户端。
"""
import pytest
from httpx import ASGITransport, AsyncClient
from app.main import app


@pytest.fixture
def anyio_backend():
    """指定 anyio 后端为 asyncio。"""
    return "asyncio"


@pytest.fixture
async def client():
    """
    异步 HTTP 测试客户端, 直接通过 ASGI transport 调用应用。

    不依赖网络, 所有请求命中 FastAPI app 内部。
    """
    transport = ASGITransport(app=app, raise_app_exceptions=False)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        yield ac
