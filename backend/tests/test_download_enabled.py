"""测试下载开关开启后的任务编排与原子 zip 结果。"""

import zipfile

import pytest

from app import downloads
from app.models import TaskStatus
from app.settings import settings


@pytest.mark.anyio
async def test_enabled_download_task_packages_worker_output(monkeypatch, tmp_path, client):
    """开启能力后，任务应能从 queued 进入 ready 并产出有效 Workshop zip。"""
    cache_dir = tmp_path / "cache"
    storage_dir = tmp_path / "storage"
    cache_dir.mkdir()
    storage_dir.mkdir()
    monkeypatch.setattr(settings, "download_enabled", True)
    monkeypatch.setattr(settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(settings, "storage_dir", str(storage_dir))
    monkeypatch.setattr(settings, "cache_quota_bytes", 1024 * 1024)
    monkeypatch.setattr(downloads, "_ensure_worker", lambda: None)
    downloads._tasks.clear()

    async def fake_depot_downloader(record, work_dir):
        (work_dir / "project.json").write_text('{"general": {"version": 1}}', encoding="utf-8")
        (work_dir / "preview.jpg").write_bytes(b"preview")

    monkeypatch.setattr(downloads, "_run_depot_downloader", fake_depot_downloader)

    response = await client.post(
        "/api/v1/workshop/download",
        json={"workshop_id": "431960123"},
    )
    assert response.status_code == 202
    task_id = response.json()["task_id"]
    record = downloads._tasks[task_id]

    await downloads._process_download(record)

    assert record.status == TaskStatus.READY
    assert record.progress == 100
    assert record.download_url == "/api/v1/storage/431960123.zip"
    zip_path = storage_dir / "431960123.zip"
    assert zip_path.is_file()
    with zipfile.ZipFile(zip_path) as archive:
        assert sorted(archive.namelist()) == ["preview.jpg", "project.json"]

    downloads._tasks.clear()


@pytest.mark.anyio
async def test_empty_depot_output_cannot_be_marked_ready(monkeypatch, tmp_path):
    """DepotDownloader 空结果必须失败，不能产出可复用的空 zip。"""
    cache_dir = tmp_path / "cache"
    storage_dir = tmp_path / "storage"
    cache_dir.mkdir()
    storage_dir.mkdir()
    monkeypatch.setattr(settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(settings, "storage_dir", str(storage_dir))
    monkeypatch.setattr(settings, "cache_quota_bytes", 1024 * 1024)

    async def fake_empty_depot_downloader(record, work_dir):
        return None

    monkeypatch.setattr(downloads, "_run_depot_downloader", fake_empty_depot_downloader)
    record = downloads.TaskRecord("task_empty", "431960123")

    await downloads._process_download(record)

    assert record.status == TaskStatus.FAILED
    assert record.error.startswith("DEPOT_EMPTY:")
    assert not record.error.startswith("DOWNLOAD_FAILED:")
    assert not (storage_dir / "431960123.zip").exists()


@pytest.mark.anyio
async def test_depot_signal_failure_is_classified_as_crash(monkeypatch, tmp_path):
    """下载器被信号终止时，后端不得把它误判为条目没有资源。"""
    class CrashedProcess:
        returncode = -11

        async def communicate(self):
            return b"", b""

    async def fake_create_process(*_args, **_kwargs):
        return CrashedProcess()

    monkeypatch.setattr(downloads.asyncio, "create_subprocess_exec", fake_create_process)
    record = downloads.TaskRecord("task_crash", "431960123")

    with pytest.raises(RuntimeError, match="DEPOT_CRASH"):
        await downloads._run_depot_downloader(record, tmp_path)
