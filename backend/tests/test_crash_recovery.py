"""在真实子进程里于各阶段直接断电（os._exit），再用新进程核对恢复结果。"""
import json
import subprocess
import sys
from pathlib import Path

import pytest

BACKEND = Path(__file__).resolve().parents[1]

_COMMON = '''
import asyncio, json, os, sys, zipfile
from pathlib import Path
from app import downloads as d, receipts
root = Path(sys.argv[1])
d.settings.storage_dir = str(root / 'storage')
d.settings.cache_dir = str(root / 'cache')
d.settings.download_enabled = True
d.settings.disk_reserve_bytes = 0
d._ensure_worker = lambda: None
'''

_CRASH = _COMMON + '''
stage = sys.argv[2]
async def produce(record, work):
    (work / 'project.json').write_text('{"title":"new"}')
    if stage == 'downloading':
        os._exit(9)
d._run_depot_downloader = produce
replace = os.replace
def replacing(source, target):
    if stage == 'packed':
        os._exit(9)
    replace(source, target)
    if stage == 'replaced':
        os._exit(9)
d.os.replace = replacing
published = receipts.published
def publish(requests, path):
    published(requests, path)
    if stage == 'published':
        os._exit(9)
receipts.published = publish
async def main():
    task = await d.create_download_task('42')
    (root / 'task').write_text(task.task_id)
    await d._process_download(d._tasks[task.task_id])
asyncio.run(main())
'''

_RECOVER = _COMMON + '''
async def main():
    d.cleanup_orphans()
    old = await d.get_task((root / 'task').read_text())
    archive = root / 'storage' / '42.zip'
    title = None
    if archive.exists():
        with zipfile.ZipFile(archive) as package:
            title = json.loads(package.read('project.json'))['title']
    again = await d.create_download_task('42')
    print(json.dumps({
        'status': old.status.value, 'error': old.error, 'url': old.download_url, 'title': title,
        'leftovers': sorted(p.name for base in ('storage', 'cache') if (root / base).is_dir()
                            for p in (root / base).iterdir() if not p.name.startswith('.task-receipts') and p.name != '42.zip'),
        'again': again.status.value, 'cached': again.cached, 'queued': d.get_queue_stats()[0],
    }))
asyncio.run(main())
'''


def _run(code: str, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, '-B', '-c', code, *args], cwd=BACKEND, capture_output=True, text=True, timeout=30)


@pytest.mark.parametrize('stage,status,title', [
    ('downloading', 'failed', None),
    ('packed', 'failed', None),
    # 改名已完成但回执没写入：成品可用，旧请求明确中断，不冒领。
    ('replaced', 'failed', 'new'),
    ('published', 'ready', 'new'),
])
def test_power_loss_never_leaves_a_running_task_or_a_partial_package(tmp_path, stage, status, title):
    crashed = _run(_CRASH, str(tmp_path), stage)
    assert crashed.returncode == 9, crashed.stderr
    recovered = _run(_RECOVER, str(tmp_path))
    assert recovered.returncode == 0, recovered.stderr
    result = json.loads(recovered.stdout)
    assert result['status'] == status
    assert result['title'] == title
    assert result['leftovers'] == []
    if status == 'ready':
        assert result['url'] == '/api/v1/storage/42.zip'
    else:
        assert result['url'] is None and result['error'].startswith('TASK_INTERRUPTED')
    # 重新提交：有成品直接复用，否则只排一次队。
    assert (result['again'], result['cached'], result['queued']) == (('ready', True, 0) if title else ('queued', False, 1))


def test_power_loss_while_replacing_keeps_the_previous_package(tmp_path):
    storage = tmp_path / 'storage'
    storage.mkdir()
    prepare = _COMMON + '''
with zipfile.ZipFile(root / 'storage' / '42.zip', 'w') as package:
    package.writestr('project.json', '{"title":"previous"}')
'''
    assert _run(prepare, str(tmp_path)).returncode == 0
    # 旧成品存在时创建任务会直接命中缓存，这里关闭命中以走到替换。
    code = _CRASH.replace("async def main():", "d._check_cached = lambda item: None\nasync def main():")
    assert _run(code, str(tmp_path), 'packed').returncode == 9
    result = json.loads(_run(_RECOVER, str(tmp_path)).stdout)
    assert result['title'] == 'previous'
    assert result['status'] == 'failed'
    assert result['leftovers'] == []


@pytest.mark.anyio
@pytest.mark.parametrize('fault', ['short', 'cancel', 'replace'])
async def test_failed_repackaging_keeps_the_served_package(tmp_path, monkeypatch, fault):
    """U24-4：旧包存在时短写、取消、替换失败，旧成品摘要不变且不留残包。"""
    from app import downloads as d
    store, work = tmp_path / 'storage', tmp_path / 'work'
    store.mkdir()
    work.mkdir()
    (work / 'project.json').write_bytes(b'x' * 3_000_000)
    old = store / '42.zip'
    old.write_bytes(b'previous package')
    record = d.TaskRecord('task_42_1_a', '42')
    monkeypatch.setattr(d.settings, 'storage_dir', str(store))
    monkeypatch.setattr(d.settings, 'cache_dir', str(tmp_path / 'cache'))
    monkeypatch.setattr(d.settings, 'disk_reserve_bytes', 0)
    if fault == 'replace':
        def refuse(*_args):
            raise OSError('replace failed')
        monkeypatch.setattr(d.os, 'replace', refuse)
    else:
        write = d.zipfile._ZipWriteFile.write

        def interrupted(self, data):
            if fault == 'short':
                raise OSError(28, 'No space left on device')
            record.cancel_requested = True
            return write(self, data)
        monkeypatch.setattr(d.zipfile._ZipWriteFile, 'write', interrupted)
    with pytest.raises((OSError, d.DownloadCancelled)):
        await d._package_files(work, old, store / '.42.task_42_1_a.zip.tmp', {'42'}, record)
    assert old.read_bytes() == b'previous package'
    assert [p.name for p in store.iterdir()] == ['42.zip']
    assert record.status != d.TaskStatus.READY
    assert not d._outstanding
