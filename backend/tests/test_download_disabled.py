"""
测试: POST /api/v1/workshop/download — 合规开关关闭时返回 503。
"""
import pytest


@pytest.mark.anyio
async def test_download_disabled_returns_503(client):
    """
    默认配置下 (WPE_DOWNLOAD_ENABLED=false),
    POST /api/v1/workshop/download 应返回 503 Service Unavailable。

    代下载可能不符合 Steam 订户协议，端点必须默认关闭，由部署者自行确认后开启。
    """
    resp = await client.post(
        "/api/v1/workshop/download",
        json={"workshop_id": "2931050621"},
    )
    assert resp.status_code == 503

    data = resp.json()
    # 错误响应格式应与 ErrorResponse 模型一致
    assert "code" in data
    assert "message" in data
    assert "retryable" in data
    assert "request_id" in data
    # 5xx 默认标记为 retryable (HTTP 语义), 但消息明确是政策原因不可用
    assert data["retryable"] is True
    # 消息应说明原因
    assert "下载" in data["message"] or "download" in data["message"].lower()


@pytest.mark.anyio
async def test_download_disabled_response_has_request_id(client):
    """503 响应也应包含 X-Request-ID header。"""
    resp = await client.post(
        "/api/v1/workshop/download",
        json={"workshop_id": "2931050621"},
    )
    assert resp.status_code == 503
    assert "x-request-id" in resp.headers


@pytest.mark.anyio
async def test_download_disabled_valid_id_blocked(client):
    """
    合规开关关闭时, 有效 workshop_id 的下载请求被拦截 (503)。

    验证合规门在业务逻辑层正确工作。
    """
    resp = await client.post(
        "/api/v1/workshop/download",
        json={"workshop_id": "2931050621"},
    )
    assert resp.status_code == 503
    assert resp.json()["code"] == "SERVICE_UNAVAILABLE"


@pytest.mark.anyio
async def test_task_endpoints_and_storage_blocked_when_download_disabled(client):
    """合规开关关闭时，任务查询、取消与存储包下载均必须返回 503。"""
    for method, path in (
        ("GET", "/api/v1/workshop/tasks/task_123"),
        ("DELETE", "/api/v1/workshop/tasks/task_123"),
        ("GET", "/api/v1/storage/2931050621.zip"),
    ):
        resp = await client.request(method, path)
        assert resp.status_code == 503
        assert resp.json()["code"] == "SERVICE_UNAVAILABLE"
        assert "x-request-id" in resp.headers


@pytest.mark.anyio
async def test_storage_route_validates_id_and_rejects_tmp_when_enabled(
    client, monkeypatch, tmp_path
):
    """启用下载时，存储路由只允许合法 workshop_id 的 .zip，拒绝无效 ID 和 .zip.tmp。"""
    import zipfile
    from app.settings import settings

    storage_dir = tmp_path / "storage"
    storage_dir.mkdir()
    monkeypatch.setattr(settings, "download_enabled", True)
    monkeypatch.setattr(settings, "storage_dir", str(storage_dir))

    valid_zip = storage_dir / "2931050621.zip"
    with zipfile.ZipFile(valid_zip, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("project.json", "{}")
    (storage_dir / ".2931050621.task_1.zip.tmp").write_bytes(b"partial")

    invalid_resp = await client.get("/api/v1/storage/not-a-number.zip")
    assert invalid_resp.status_code == 422
    assert invalid_resp.json()["code"] == "VALIDATION_ERROR"

    tmp_resp = await client.get("/api/v1/storage/.2931050621.task_1.zip.tmp")
    assert tmp_resp.status_code == 404
    assert tmp_resp.json()["code"] == "NOT_FOUND"

    ok_resp = await client.get("/api/v1/storage/2931050621.zip")
    assert ok_resp.status_code == 200
    assert ok_resp.headers["content-type"] == "application/zip"


@pytest.mark.anyio
async def test_validation_and_unhandled_errors_return_structured_error_response(
    client, monkeypatch
):
    """422 参数校验失败与 500 兜底异常均返回统一 ErrorResponse 与 X-Request-ID。"""
    from app import metadata

    bad_page = await client.get("/api/v1/workshop/search?page_size=0&private=sentinel-query-input")
    assert bad_page.status_code == 422
    bad_body = bad_page.json()
    assert bad_body["code"] == "VALIDATION_ERROR"
    assert bad_body["retryable"] is False
    assert bad_body["request_id"] == bad_page.headers["x-request-id"]
    assert "sentinel-query-input" not in bad_page.text

    async def boom(*_args, **_kwargs):
        raise RuntimeError("secret-internal-trace")

    monkeypatch.setattr(metadata, "search_workshop", boom)
    err_resp = await client.get("/api/v1/workshop/search?q=test")
    assert err_resp.status_code == 500
    err_body = err_resp.json()
    assert err_body["code"] == "INTERNAL_ERROR"
    assert err_body["retryable"] is True
    assert "secret-internal-trace" not in err_body["message"]
    assert err_body["request_id"] == err_resp.headers["x-request-id"]
