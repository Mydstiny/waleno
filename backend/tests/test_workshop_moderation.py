"""Behavioral coverage for the shared worker and persisted withdrawals."""
import asyncio
import zipfile

import pytest

from app import downloads, moderation
from app.models import TaskStatus
from app.settings import settings

ITEM = "431960123"
OTHER = "431960124"
ADMIN = {"X-Admin-Token": "local-test-admin"}


@pytest.fixture
def storage(monkeypatch, tmp_path):
    path = tmp_path / "storage"
    path.mkdir()
    monkeypatch.setattr(settings, "storage_dir", str(path))
    monkeypatch.setattr(settings, "cache_dir", str(tmp_path / "cache"))
    monkeypatch.setattr(settings, "moderation_db", str(tmp_path / "moderation.sqlite3"))
    monkeypatch.setattr(settings, "admin_token", ADMIN["X-Admin-Token"])
    monkeypatch.setattr(settings, "download_enabled", True)
    monkeypatch.setattr(downloads, "_tasks", {})
    monkeypatch.setattr(downloads, "_task_lock", asyncio.Lock())
    return path


def write_zip(path):
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("wallpaper.jpg", "owned fixture")


@pytest.mark.anyio
async def test_withdrawal_blocks_old_links_reuse_and_alias_ids(client, storage):
    path = storage / f"{ITEM}.zip"
    write_zip(path)
    write_zip(storage / f"{OTHER}.zip")
    created = await client.post("/api/v1/workshop/download", json={"workshop_id": ITEM})
    task_id = created.json()["task_id"]
    assert created.json()["cached"] is True
    assert (await client.head(f"/api/v1/storage/{ITEM}.zip")).headers["content-length"] == str(path.stat().st_size)
    assert (await client.get(f"/api/v1/storage/{ITEM}.zip")).headers["cache-control"] == "private, no-store"
    for _ in range(2):
        report = await client.post(f"/api/v1/workshop/items/{ITEM}/reports", json={
            "reason": "copyright", "message": "fixture-user-text"
        })
        assert report.status_code == 202
    admin_path = f"/api/v1/admin/workshop/{ITEM}/withdraw"
    assert (await client.post(admin_path)).status_code == 403
    result = await client.post(admin_path, headers=ADMIN)
    assert result.json() == {"workshop_id": ITEM, "withdrawn": True, "cache_purged": True}
    assert not path.exists()
    # Restoring old bytes alone cannot bypass a persisted withdrawal.
    write_zip(path)
    for method, url, args in [
        ("GET", f"/api/v1/storage/{ITEM}.zip", {}),
        ("HEAD", f"/api/v1/storage/{ITEM}.zip", {}),
        ("GET", f"/api/v1/storage/00{ITEM}.zip", {}),
        ("GET", f"/api/v1/workshop/tasks/{task_id}", {}),
        ("POST", "/api/v1/workshop/download", {"json": {"workshop_id": "00" + ITEM}}),
    ]:
        denied = await client.request(method, url, **args)
        assert denied.status_code == 410
        if method != "HEAD":
            assert denied.json()["code"] == "WORKSHOP_WITHDRAWN"
    assert (await client.get(f"/api/v1/storage/{OTHER}.zip")).status_code == 200
    reports = (await client.get("/api/v1/admin/workshop/reports", headers=ADMIN)).json()
    assert [(report["workshop_id"], report["reports"], report["withdrawn"]) for report in reports] == [(ITEM, 2, True)]
    assert "fixture-user-text" not in moderation._database_path().read_bytes().decode(errors="ignore")


@pytest.mark.anyio
async def test_shared_worker_outlives_one_requester_and_queue_is_bounded(client, storage, monkeypatch):
    monkeypatch.setattr(downloads, "_ensure_worker", lambda: None)
    monkeypatch.setattr(settings, "max_queued_downloads", 1)
    first = await downloads.create_download_task(ITEM)
    second = await downloads.create_download_task(ITEM)
    assert first.task_id != second.task_id
    assert downloads.get_queue_stats() == (1, 0)
    full = await client.post("/api/v1/workshop/download", json={"workshop_id": OTHER})
    assert full.status_code == 429
    assert full.headers["retry-after"] == "15"
    assert full.json()["request_id"] == full.headers["x-request-id"]
    assert (await downloads.cancel_task(first.task_id)).status == TaskStatus.CANCELLED
    assert (await downloads.get_task(second.task_id)).status == TaskStatus.QUEUED
    record = downloads._tasks[first.task_id]
    assert record.active and not record.cancel_requested
    record.status = TaskStatus.READY
    record.download_url = f"/api/v1/storage/{ITEM}.zip"
    assert (await downloads.get_task(first.task_id)).download_url is None
    assert (await downloads.get_task(second.task_id)).download_url == record.download_url


@pytest.mark.anyio
async def test_withdrawal_while_packaging_prevents_publication(storage):
    work_dir = storage.parent / "working"
    work_dir.mkdir()
    (work_dir / "wallpaper.jpg").write_bytes(b"owned fixture")
    record = downloads.TaskRecord("task_withdrawn", ITEM)
    record.status = TaskStatus.PACKAGING
    downloads._tasks[record.task_id] = record
    await downloads.withdraw_workshop(ITEM)
    with pytest.raises(downloads.DownloadCancelled):
        await downloads._package_files(work_dir, storage / f"{ITEM}.zip", storage / ".package.tmp", {ITEM}, record)
    assert not (storage / f"{ITEM}.zip").exists()
    assert not (storage / ".package.tmp").exists()


@pytest.mark.anyio
async def test_reports_are_bounded_and_validate_input(client, storage, monkeypatch):
    monkeypatch.setattr(moderation, "_MAX_REPORT_KEYS", 1)
    assert (await client.post(f"/api/v1/workshop/items/{ITEM}/reports", json={"reason": "arbitrary"})).status_code == 422
    for _ in range(2):
        assert (await client.post(f"/api/v1/workshop/items/{ITEM}/reports", json={"reason": "copyright"})).status_code == 202
    assert (await client.post(f"/api/v1/workshop/items/{OTHER}/reports", json={"reason": "copyright"})).status_code == 429


@pytest.mark.anyio
async def test_item_specific_package_is_available_without_a_downloader(client, storage, monkeypatch):
    monkeypatch.setattr(settings, "depot_downloader_path", str(storage / "absent-worker"))
    path = storage / f"{ITEM}.zip"
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("wallpaper.png", b"owned bytes")
    before = path.stat().st_mtime_ns
    url = f"/api/v1/config?workshop_id={ITEM}"
    cfg = (await client.get(url)).json()
    assert cfg["cached_package_available"] is True and cfg["downloader_available"] is False
    assert path.stat().st_mtime_ns == before
    assert not (await client.get(f"/api/v1/config?workshop_id={OTHER}")).json()["cached_package_available"]
    created = (await client.post("/api/v1/workshop/download", json={"workshop_id": ITEM})).json()
    assert created["cached"] and (await client.get(created["download_url"])).content == path.read_bytes()
    monkeypatch.setattr(settings, "download_enabled", False)
    assert not (await client.get(url)).json()["cached_package_available"]
    monkeypatch.setattr(settings, "download_enabled", True)
    await client.post(f"/api/v1/admin/workshop/{ITEM}/withdraw", headers=ADMIN)
    assert (await client.get(url)).status_code == 410
