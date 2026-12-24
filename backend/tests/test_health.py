"""
测试: GET /api/v1/health — 健康检查端点。
"""
import pytest


@pytest.mark.anyio
async def test_health_returns_ok(client):
    """健康检查应返回 status=ok 和有效字段。"""
    resp = await client.get("/api/v1/health")
    assert resp.status_code == 200

    data = resp.json()
    assert data["status"] == "ok"
    assert "uptime_seconds" in data
    assert isinstance(data["uptime_seconds"], (int, float))
    assert data["uptime_seconds"] >= 0

    # 队列统计
    assert "queue" in data
    assert data["queue"]["queued"] == 0
    assert data["queue"]["running"] == 0

    # 缓存统计
    assert "cache" in data
    assert isinstance(data["cache"]["used_bytes"], int)
    assert isinstance(data["cache"]["limit_bytes"], int)
    assert data["cache"]["limit_bytes"] > 0


@pytest.mark.anyio
async def test_health_response_has_request_id(client):
    """健康检查响应应包含 X-Request-ID header。"""
    resp = await client.get("/api/v1/health")
    assert "x-request-id" in resp.headers
    assert len(resp.headers["x-request-id"]) == 12  # uuid4 hex[:12]
