from types import SimpleNamespace

import pytest

from app import downloads as d


def test_same_volume_reservation_and_release(tmp_path, monkeypatch):
    monkeypatch.setattr(d.settings, 'disk_reserve_bytes', 100)
    monkeypatch.setattr(d.shutil, 'disk_usage', lambda p: SimpleNamespace(free=300))
    with d._reserve_archive(tmp_path, 150) as consume:
        with pytest.raises(d.DiskCapacityError):
            with d._reserve_archive(tmp_path / 'other', 51):
                pytest.fail()
        consume(50)
        with d._reserve_archive(tmp_path, 100):
            pass
    assert not d._outstanding


@pytest.mark.anyio
async def test_low_space_during_archive_keeps_previous(tmp_path, monkeypatch):
    work = tmp_path / 'work'
    work.mkdir()
    (work / 'project.json').write_bytes(b'x' * 1200000)
    old = tmp_path / '1.zip'
    old.write_bytes(b'previous')
    part = tmp_path / '1.zip.tmp'
    free = iter([10**12, 0])
    monkeypatch.setattr(d.shutil, 'disk_usage', lambda p: SimpleNamespace(free=next(free)))
    with pytest.raises(d.DiskCapacityError):
        await d._package_files(work, old, part)
    assert old.read_bytes() == b'previous'
    assert not part.exists()
    assert not d._outstanding


@pytest.mark.anyio
async def test_restart_receipts_are_separate_bounded_and_expire(tmp_path, monkeypatch):
    from app import receipts
    monkeypatch.setattr(d.settings, 'storage_dir', str(tmp_path / 'storage'))
    monkeypatch.setattr(d.settings, 'cache_dir', str(tmp_path / 'cache'))
    monkeypatch.setattr(d.settings, 'download_enabled', True)
    monkeypatch.setattr(d, '_ensure_worker', lambda: None)
    monkeypatch.setattr(d, '_tasks', {})
    a = await d.create_download_task('123')
    b = await d.create_download_task('123')
    await d.cancel_task(a.task_id)
    d._tasks.clear()
    assert (await d.get_task(a.task_id)).status == d.TaskStatus.CANCELLED
    assert (await d.get_task(b.task_id)).error.startswith('TASK_INTERRUPTED')
    assert await d.get_task('unissued') is None
    monkeypatch.setattr(receipts, 'LIMIT', 1)
    receipts.remember('third', '987')
    assert receipts.lookup(a.task_id) is None
    assert receipts.lookup('third') == ('987', False)
    monkeypatch.setattr(receipts, 'TTL', -1)
    assert receipts.lookup('third') is None


@pytest.mark.anyio
async def test_space_unknown_fails_before_worker(tmp_path,monkeypatch):
    monkeypatch.setattr(d.settings, 'storage_dir', str(tmp_path))
    monkeypatch.setattr(d, '_tasks', {})
    def unreadable(path):
        raise OSError()
    monkeypatch.setattr(d.shutil,'disk_usage',unreadable)
    with pytest.raises(d.DiskCapacityError,match='DISK_UNKNOWN'):
        await d.create_download_task('21')
    assert not d._tasks


@pytest.mark.anyio
async def test_restart_reopens_only_exact_published_generation(tmp_path, monkeypatch):
    from zipfile import ZipFile
    store=tmp_path/'storage'
    store.mkdir()
    monkeypatch.setattr(d.settings,'storage_dir',str(store))
    monkeypatch.setattr(d.settings,'cache_dir',str(tmp_path/'work'))
    monkeypatch.setattr(d.settings,'download_enabled',True)
    monkeypatch.setattr(d,'_tasks',{})
    monkeypatch.setattr(d,'_ensure_worker',lambda:None)
    first=await d.create_download_task('42')
    second=await d.create_download_task('42')
    await d.cancel_task(second.task_id)
    async def produce(record, work):
        (work/'project.json').write_text('{}')
    monkeypatch.setattr(d,'_run_depot_downloader',produce)
    await d._process_download(d._tasks[first.task_id])
    d._tasks.clear()
    assert (await d.get_task(first.task_id)).status == d.TaskStatus.READY
    assert (await d.get_task(second.task_id)).status == d.TaskStatus.CANCELLED
    cached=await d.create_download_task('42')
    d._tasks.clear()
    assert (await d.get_task(cached.task_id)).cached
    assert (await d.get_task(first.task_id)).status == d.TaskStatus.READY
    replacement=tmp_path/'other.zip'
    with ZipFile(replacement,'w') as z:
        z.writestr('project.json','{}')
    replacement.replace(store/'42.zip')
    assert (await d.get_task(first.task_id)).download_url is None
    assert (await d.get_task(cached.task_id)).download_url is None


@pytest.mark.anyio
async def test_default_queue_capacity_and_last_request_cancellation(tmp_path, monkeypatch):
    monkeypatch.setattr(d.settings, 'storage_dir', str(tmp_path))
    monkeypatch.setattr(d.settings, 'cache_dir', str(tmp_path / 'work'))
    monkeypatch.setattr(d.settings, 'max_queued_downloads', 32)
    monkeypatch.setattr(d.settings, 'download_enabled', True)
    monkeypatch.setattr(d, '_tasks', {})
    monkeypatch.setattr(d, '_ensure_worker',lambda:None)
    queued=[await d.create_download_task(str(i+1)) for i in range(32)]
    with pytest.raises(d.DownloadQueueFull):
        await d.create_download_task('33')
    duplicate=await d.create_download_task('1')
    await d.cancel_task(queued[0].task_id)
    assert d.get_queue_stats()==(32,0)
    await d.cancel_task(duplicate.task_id)
    assert d.get_queue_stats()==(31,0)
    assert (await d.create_download_task('33')).status == d.TaskStatus.QUEUED
    assert (await d.cancel_task(duplicate.task_id)).status == d.TaskStatus.CANCELLED
