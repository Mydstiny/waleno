"""
测试: GET /api/v1/config — 客户端能力清单端点。
"""
import pytest

from app.settings import settings


@pytest.mark.anyio
async def test_config_returns_download_disabled(client):
    """
    默认配置下, download_enabled 应为 false (合规开关默认关闭)。

    代下载可能不符合 Steam 订户协议，必须默认关闭。
    """
    resp = await client.get("/api/v1/config")
    assert resp.status_code == 200

    data = resp.json()
    assert data["download_enabled"] is False, (
        "合规开关必须默认关闭 (WPE_DOWNLOAD_ENABLED=false)"
    )
    assert data["downloader_available"] is False
    assert data["backend_version"] == "0.1.0"
    # steam_api_key_configured 在测试环境应为 false (未设置 WPE_STEAM_API_KEY)
    assert data["steam_api_key_configured"] is False
    assert data["cache_quota_bytes"] > 0
    assert data["download_timeout_seconds"] == 1200


@pytest.mark.anyio
async def test_config_returns_all_required_fields(client):
    """Config 端点应返回所有必需字段。"""
    resp = await client.get("/api/v1/config")
    assert resp.status_code == 200

    data = resp.json()
    required_fields = [
        "download_enabled",
        "downloader_available",
        "backend_version",
        "steam_api_key_configured",
        "cache_quota_bytes",
        "download_timeout_seconds",
    ]
    for field in required_fields:
        assert field in data, f"缺少必需字段: {field}"


@pytest.mark.anyio
async def test_config_separates_download_switch_from_downloader_availability(client, monkeypatch, tmp_path):
    """下载开关开启但二进制不存在时，客户端必须看到不可执行能力。"""
    monkeypatch.setattr(settings, "download_enabled", True)
    monkeypatch.setattr(settings, "depot_downloader_path", str(tmp_path / "missing-depot-downloader"))

    resp = await client.get("/api/v1/config")

    assert resp.status_code == 200
    data = resp.json()
    assert data["download_enabled"] is True
    assert data["downloader_available"] is False
