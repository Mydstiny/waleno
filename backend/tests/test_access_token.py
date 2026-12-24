"""访问令牌与 Steam 账号会话：对外部署时不能让陌生人借用账号。"""

import pytest

from app import downloads
from app.settings import Settings, settings

TOKEN = "t" * 32


@pytest.mark.anyio
async def test_token_guards_everything_but_health(monkeypatch, client):
    monkeypatch.setattr(settings, "access_token", TOKEN)
    assert (await client.get("/api/v1/health")).status_code == 200
    for headers in ({}, {"Authorization": "Bearer wrong"}, {"Authorization": TOKEN}, {"Authorization": f"Basic {TOKEN}"}):
        response = await client.get("/api/v1/config", headers=headers)
        assert response.status_code == 401
        assert response.headers["www-authenticate"] == "Bearer"
        assert (await client.get("/api/v1/storage/431960123.zip", headers=headers)).status_code == 401
    assert (await client.get("/api/v1/config", headers={"Authorization": f"Bearer {TOKEN}"})).status_code == 200


@pytest.mark.anyio
async def test_no_token_keeps_local_development_open(client):
    assert (await client.get("/api/v1/config")).status_code == 200


def test_account_downloads_refuse_an_open_listener():
    value = Settings()
    value.download_enabled, value.steam_username, value.access_token, value.host = True, "someone", "", "0.0.0.0"
    with pytest.raises(RuntimeError):
        value.require_safe_exposure()
    value.host = "127.0.0.1"
    value.require_safe_exposure()
    value.host, value.access_token = "0.0.0.0", TOKEN
    value.require_safe_exposure()
    value.access_token = "short"
    with pytest.raises(RuntimeError):
        value.require_safe_exposure()
    value.access_token, value.steam_username = TOKEN, "a -password x"
    with pytest.raises(RuntimeError):
        value.require_safe_exposure()


@pytest.mark.anyio
async def test_saved_session_is_referenced_without_secrets_or_prompt(monkeypatch, tmp_path):
    seen = {}

    async def spawn(*cmd, **kwargs):
        seen["cmd"], seen["stdin"] = cmd, kwargs["stdin"]
        raise OSError("stop here")

    monkeypatch.setattr(settings, "steam_username", "someone")
    monkeypatch.setattr(downloads.asyncio, "create_subprocess_exec", spawn)
    with pytest.raises(OSError):
        await downloads._run_depot_downloader(downloads.TaskRecord("task_x", "431960123"), tmp_path)
    assert list(seen["cmd"][-3:]) == ["-username", "someone", "-remember-password"]
    assert "-password" not in seen["cmd"]
    assert seen["stdin"] == downloads.asyncio.subprocess.DEVNULL
