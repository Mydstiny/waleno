"""服务器管理接口、下载进度与 Steam 会话失效的判断。"""
import asyncio
import json
import sys
import zipfile

import pytest

from app import downloads
from app.models import TaskStatus
from app.settings import settings

TOKEN = "t" * 32


@pytest.fixture
def server(monkeypatch, tmp_path):
    for name in ("cache", "storage"):
        (tmp_path / name).mkdir()
    monkeypatch.setattr(settings, "download_enabled", True)
    monkeypatch.setattr(settings, "cache_dir", str(tmp_path / "cache"))
    monkeypatch.setattr(settings, "storage_dir", str(tmp_path / "storage"))
    monkeypatch.setattr(settings, "access_token", TOKEN)
    monkeypatch.setattr(settings, "disk_reserve_bytes", 0)
    downloads._tasks.clear()
    yield tmp_path
    downloads._tasks.clear()


def package(root, item, title="作品", kind="Scene"):
    path = root / "storage" / f"{item}.zip"
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("project.json", "\ufeff" + json.dumps({"title": title, "type": kind}))
    return path


@pytest.mark.anyio
async def test_owner_sees_and_removes_kept_packages(server, client):
    package(server, "101", "雪夜")
    kept = package(server, "102")
    (server / "storage" / ".102.x.zip.tmp").write_bytes(b"x")
    (server / "storage" / "103.zip").write_bytes(b"not a zip")
    head = {"Authorization": f"Bearer {TOKEN}"}
    assert (await client.get("/api/v1/storage")).status_code == 401
    items = {one["workshop_id"]: one for one in (await client.get("/api/v1/storage", headers=head)).json()["items"]}
    assert set(items) == {"101", "102", "103"}
    assert items["101"]["title"] == "雪夜" and items["101"]["wallpaper_type"] == "scene"
    assert items["103"]["title"] == ""
    status = (await client.get("/api/v1/status", headers=head)).json()
    assert status["cached_count"] == 3 and status["steam_state"] == "missing" and status["disk_total_bytes"] > 0
    assert (await client.delete("/api/v1/storage/101.zip", headers=head)).json()["removed"] == 1
    assert (await client.delete("/api/v1/storage/101.zip", headers=head)).status_code == 404
    assert (await client.delete("/api/v1/storage/..%2f101.zip", headers=head)).status_code in (404, 422)
    # 正在处理的作品不会被清掉。
    busy = downloads.TaskRecord("task_x", "102")
    busy.status = TaskStatus.PACKAGING
    downloads._tasks["task_x"] = busy
    assert (await client.delete("/api/v1/storage", headers=head)).json()["removed"] == 1
    assert kept.is_file()
    assert [one["workshop_id"] for one in (await client.get("/api/v1/status", headers=head)).json()["tasks"]] == ["102"]


@pytest.mark.anyio
async def test_management_stays_closed_on_an_open_server(server, client, monkeypatch):
    monkeypatch.setattr(settings, "access_token", "")
    monkeypatch.setattr(settings, "host", "0.0.0.0")
    for method, path in (("GET", "/api/v1/status"), ("GET", "/api/v1/storage"), ("DELETE", "/api/v1/storage"), ("DELETE", "/api/v1/storage/1.zip")):
        assert (await client.request(method, path)).status_code == 403


def fake_downloader(tmp_path, monkeypatch, body):
    script = tmp_path / "depot"
    script.write_text(f"#!{sys.executable}\nimport sys, pathlib, time\nout = pathlib.Path(sys.argv[sys.argv.index('-dir') + 1])\n{body}\n")
    script.chmod(0o755)
    monkeypatch.setattr(settings, "depot_downloader_path", str(script))
    monkeypatch.setattr(settings, "steam_username", "someone")


@pytest.mark.anyio
async def test_progress_follows_the_downloader(server, monkeypatch):
    fake_downloader(server, monkeypatch, """print(' 00.28% /x/project.json', flush=True)
print(' 50.00% /x/preview.gif', flush=True)
time.sleep(1)
(out / 'project.json').write_text('{}')
print('100.00% /x/scene.pkg', flush=True)""")
    record = downloads.TaskRecord("task_p", "7")
    job = asyncio.create_task(downloads._process_download(record))
    for _ in range(80):
        await asyncio.sleep(0.05)
        if record.progress >= 40:
            break
    assert record.progress == 40
    await job
    assert record.status == TaskStatus.READY
    assert downloads.steam_state() == "ready"


@pytest.mark.anyio
@pytest.mark.parametrize("body,code,state", [
    ("sys.stdout.write('Enter account password for someone: '); sys.stdout.flush(); sys.exit(1)", "STEAM_LOGIN_REQUIRED:", "expired"),
    ("print('App 431960 (Wallpaper Engine) is not available from this account.'); sys.exit(1)", "STEAM_NOT_OWNED:", None),
])
async def test_steam_problems_are_named(server, monkeypatch, body, code, state):
    fake_downloader(server, monkeypatch, body)
    record = downloads.TaskRecord("task_s", "8")
    await downloads._process_download(record)
    assert record.status == TaskStatus.FAILED
    assert record.error.startswith(code)
    assert "someone" not in record.error
    if state:
        assert downloads.steam_state() == state
