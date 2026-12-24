"""测试 Workshop 下载缓存的完整性、原子落盘和配额保护。"""

import os
import time
import zipfile

import pytest

from app import downloads
from app.settings import settings


def _use_temp_cache(monkeypatch, tmp_path):
    """把缓存路径和配额隔离到当前测试目录。"""
    cache_dir = tmp_path / "cache"
    storage_dir = tmp_path / "storage"
    cache_dir.mkdir()
    storage_dir.mkdir()
    monkeypatch.setattr(settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(settings, "storage_dir", str(storage_dir))
    return cache_dir, storage_dir


def _write_zip(path, payload=b"cached wallpaper"):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("project.json", payload)


def test_invalid_zip_is_not_treated_as_cached(monkeypatch, tmp_path):
    """半成品或损坏 zip 不得直接返回 ready。"""
    _, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    broken_zip = storage_dir / "123.zip"
    broken_zip.write_bytes(b"partial download")

    assert downloads._check_cached("123") is None


def test_cached_zip_refreshes_lru_access_marker(monkeypatch, tmp_path):
    """复用有效缓存时更新时间，后续回收应优先保留最近使用的包。"""
    _, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    cached_zip = storage_dir / "123.zip"
    _write_zip(cached_zip)
    old_time = time.time() - 3600
    os.utime(cached_zip, (old_time, old_time))

    assert downloads._check_cached("123") == "/api/v1/storage/123.zip"
    assert cached_zip.stat().st_mtime > old_time


@pytest.mark.anyio
async def test_package_files_is_atomic_and_cleans_temp(monkeypatch, tmp_path):
    """成功打包后只留下可读 zip，不残留临时文件。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    monkeypatch.setattr(settings, "cache_quota_bytes", 1024 * 1024)
    work_dir = cache_dir / "task_123"
    work_dir.mkdir()
    (work_dir / "wallpaper.txt").write_text("wallpaper", encoding="utf-8")
    zip_path = storage_dir / "123.zip"
    temp_zip_path = storage_dir / ".123.task_123.zip.tmp"

    await downloads._package_files(work_dir, zip_path, temp_zip_path)

    assert zip_path.is_file()
    assert not temp_zip_path.exists()
    assert zipfile.is_zipfile(zip_path)


@pytest.mark.anyio
async def test_package_files_rejects_quota_and_removes_partial_zip(
    monkeypatch, tmp_path
):
    """配额不足时不生成可复用的半成品 zip。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    monkeypatch.setattr(settings, "cache_quota_bytes", 128)
    work_dir = cache_dir / "task_456"
    work_dir.mkdir()
    (work_dir / "wallpaper.bin").write_bytes(bytes(range(256)) * 8)
    zip_path = storage_dir / "456.zip"
    temp_zip_path = storage_dir / ".456.task_456.zip.tmp"

    with pytest.raises(RuntimeError, match="CACHE_QUOTA_EXCEEDED"):
        await downloads._package_files(work_dir, zip_path, temp_zip_path)

    assert not zip_path.exists()
    assert not temp_zip_path.exists()


@pytest.mark.anyio
async def test_package_files_evicts_old_zip_before_rejecting_quota(
    monkeypatch, tmp_path
):
    """有足够的旧缓存可回收时，新包应按 LRU 落盘而不是直接失败。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    old_zip = storage_dir / "100.zip"
    _write_zip(old_zip, os.urandom(4096))
    work_dir = cache_dir / "task_200"
    work_dir.mkdir()
    (work_dir / "preview.bin").write_bytes(os.urandom(512))
    zip_path = storage_dir / "200.zip"
    temp_zip_path = storage_dir / ".200.task_200.zip.tmp"
    monkeypatch.setattr(settings, "cache_quota_bytes", 1600)

    await downloads._package_files(work_dir, zip_path, temp_zip_path)

    assert zip_path.is_file()
    assert zipfile.is_zipfile(zip_path)
    assert not old_zip.exists()


@pytest.mark.anyio
async def test_package_files_does_not_evict_active_workshop_zip(monkeypatch, tmp_path):
    """活跃任务对应的 zip 必须保留，回收器只能处理其他已完成缓存。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    active_zip = storage_dir / "100.zip"
    other_zip = storage_dir / "101.zip"
    _write_zip(active_zip, os.urandom(4096))
    _write_zip(other_zip, os.urandom(4096))
    now = time.time()
    os.utime(active_zip, (now - 3600, now - 3600))
    os.utime(other_zip, (now - 1800, now - 1800))
    work_dir = cache_dir / "task_200"
    work_dir.mkdir()
    (work_dir / "preview.bin").write_bytes(os.urandom(512))
    zip_path = storage_dir / "200.zip"
    temp_zip_path = storage_dir / ".200.task_200.zip.tmp"
    monkeypatch.setattr(settings, "cache_quota_bytes", 6000)
    downloads._tasks.clear()
    active_record = downloads.TaskRecord("task_active", "100")
    downloads._tasks[active_record.task_id] = active_record

    try:
        await downloads._package_files(work_dir, zip_path, temp_zip_path)
    finally:
        downloads._tasks.clear()

    assert active_zip.exists()
    assert not other_zip.exists()
    assert zip_path.is_file()


@pytest.mark.anyio
async def test_package_files_excludes_work_dir_from_projected_quota(monkeypatch, tmp_path):
    """打包配额估算应排除会在 finally 删除的 work_dir，避免双重计费误报超额。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    work_dir = cache_dir / "task_double_count"
    work_dir.mkdir()
    payload = os.urandom(1024)
    (work_dir / "blob.bin").write_bytes(payload)
    zip_path = storage_dir / "300.zip"
    temp_zip_path = storage_dir / ".300.task_double_count.zip.tmp"
    # 配额大于最终 zip (~1150B)，但小于 work_dir + zip (~2174B)
    monkeypatch.setattr(settings, "cache_quota_bytes", 1500)

    await downloads._package_files(work_dir, zip_path, temp_zip_path)

    assert zip_path.is_file()
    assert not temp_zip_path.exists()


def test_cache_usage_deduplicates_nested_directories(monkeypatch, tmp_path):
    """cache_dir 与 storage_dir 重叠时，同一真实文件不得被重复统计。"""
    storage_dir = tmp_path / "storage"
    cache_dir = storage_dir / "cache"
    cache_dir.mkdir(parents=True)
    monkeypatch.setattr(settings, "cache_dir", str(cache_dir))
    monkeypatch.setattr(settings, "storage_dir", str(storage_dir))

    sample = cache_dir / "nested.bin"
    sample.write_bytes(b"a" * 256)

    assert downloads._cache_usage_bytes() == 256


def test_cleanup_orphans_removes_stale_work_dirs_and_temp_zips(monkeypatch, tmp_path):
    """启动孤儿清理应移除残留 task_* 目录和 *.zip.tmp，保留正常 zip。"""
    cache_dir, storage_dir = _use_temp_cache(monkeypatch, tmp_path)
    downloads._tasks.clear()

    orphan_dir = cache_dir / "task_999_old"
    orphan_dir.mkdir()
    (orphan_dir / "part.bin").write_bytes(b"123")
    orphan_tmp = storage_dir / ".999.task_999_old.zip.tmp"
    orphan_tmp.write_bytes(b"tmp")
    valid_zip = storage_dir / "999.zip"
    _write_zip(valid_zip)

    downloads.cleanup_orphans()

    assert not orphan_dir.exists()
    assert not orphan_tmp.exists()
    assert valid_zip.is_file()
