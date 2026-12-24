import assert from 'node:assert/strict';
import { deflateRawSync } from 'node:zlib';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const model = await loadEtsModule(new URL('../../entry/src/main/ets/model/WallpaperShareManifest.ets', import.meta.url).pathname);
const guard = await loadEtsModule(new URL('../../entry/src/main/ets/model/WallpaperShareZipGuard.ets', import.meta.url).pathname);
const io = await loadEtsModule(new URL('../../entry/src/main/ets/services/content/ContainerIo.ets', import.meta.url).pathname);

function zip(entries) {
  const local = [], central = []; let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name), data = Buffer.from(entry.data ?? 'owned');
    const payload = entry.method === 8 ? deflateRawSync(data) : data;
    const header = Buffer.alloc(30); header.writeUInt32LE(0x04034b50);
    header.writeUInt16LE(entry.flags ?? 0x800, 6); header.writeUInt16LE(entry.method ?? 0, 8);
    header.writeUInt32LE(payload.length, 18); header.writeUInt32LE(data.length, 22); header.writeUInt16LE(name.length, 26);
    const dir = Buffer.alloc(46); dir.writeUInt32LE(0x02014b50); dir.writeUInt16LE(0x314, 4);
    dir.writeUInt16LE(entry.flags ?? 0x800, 8); dir.writeUInt16LE(entry.method ?? 0, 10);
    dir.writeUInt32LE(payload.length, 20); dir.writeUInt32LE(entry.expanded ?? data.length, 24);
    dir.writeUInt16LE(name.length, 28); dir.writeUInt32LE(entry.attributes ?? 0, 38); dir.writeUInt32LE(entry.offset ?? offset, 42);
    local.push(header, name, payload); central.push(dir, name); offset += header.length + name.length + payload.length;
  }
  const c = Buffer.concat(central), end = Buffer.alloc(22); end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(entries.length, 8); end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(c.length, 12); end.writeUInt32LE(offset, 16);
  return Buffer.concat([...local, c, end]);
}
const inspect = bytes => guard.inspectWallpaperShareZip(new io.ArrayByteSource(bytes));
const item = (extra = {}) => ({ kind: 'media', payload: 'payload/0/wallpaper.gif', fileName: 'Owned.gif', bytes: 5, ...extra });
const manifest = (items = [item()]) => JSON.stringify({ format: model.WALLPAPER_SHARE_FORMAT, version: 1, items });
const files = [{ name: model.WALLPAPER_SHARE_MANIFEST, bytes: 100, directory: false },
  { name: 'payload/0/wallpaper.gif', bytes: 5, directory: false }];

test('ZIP guard accepts stored/deflated UTF8 files and zero-size directories with bounded reads', () => {
  const bytes = zip([{ name: '目录/', data: '' }, { name: '目录/壁纸.gif', method: 8 }, { name: 'video.mp4' }]);
  const rows = inspect(bytes); assert.equal(rows.length, 3); assert.equal(rows[0].directory, true);
  assert.equal(rows[1].name, '目录/壁纸.gif'); assert.equal(rows[1].bytes, 5);
  assert.equal(rows.reduce((sum, row) => sum + row.bytes, 0), 10);
});

test('ZIP guard rejects traversal, absolute paths, ambiguous separators and duplicate names', () => {
  for (const name of ['../escape', '/escape', 'a/../b', 'a//b', 'a\\b', 'C:/x', 'a/./b', 'nul\0x']) {
    assert.throws(() => inspect(zip([{ name }])));
  }
  assert.throws(() => inspect(zip([{ name: 'Image.gif' }, { name: 'image.gif' }])));
  assert.throws(() => inspect(zip([{ name: 'file' }, { name: 'file/child' }])));
});

test('ZIP guard refuses symbolic links, device files and directory/file mode mismatches', () => {
  for (const mode of [0xa000, 0x2000, 0x1000, 0x6000, 0xc000]) {
    assert.throws(() => inspect(zip([{ name: 'asset', attributes: (mode * 65536) >>> 0 }])));
  }
  assert.throws(() => inspect(zip([{ name: 'asset', attributes: 0x41ed0000 }])));
});

test('ZIP guard rejects encryption, unsupported methods, split disks, truncation and ZIP64 sentinels', () => {
  assert.throws(() => inspect(zip([{ name: 'a', flags: 1 }])));
  assert.throws(() => inspect(zip([{ name: 'a', method: 99 }])));
  let data = zip([{ name: 'a' }]); data.writeUInt16LE(1, data.length - 18); assert.throws(() => inspect(data));
  data = zip([{ name: 'a', expanded: 0xffffffff }]); assert.throws(() => inspect(data));
  assert.throws(() => inspect(zip([{ name: 'a' }]).subarray(0, -1)));
  assert.throws(() => inspect(Buffer.concat([zip([{ name: 'a' }]), Buffer.from('junk')])));
});

test('ZIP guard compares local names/methods and rejects overlapping/out-of-range members', () => {
  let data = zip([{ name: 'abc' }]); data[30] = 120; assert.throws(() => inspect(data));
  data = zip([{ name: 'a' }]); data.writeUInt16LE(8, 8); assert.throws(() => inspect(data));
  assert.throws(() => inspect(zip([{ name: 'a' }, { name: 'b', offset: 0 }])));
  assert.throws(() => inspect(zip([{ name: 'a', offset: 0xfffffff0 }])));
});

test('ZIP expansion bounds are checked before decompression and malformed UTF8 is rejected', () => {
  assert.throws(() => inspect(zip([{ name: 'a', method: 8, expanded: model.SHARE_MAX_BYTES + 1 }])));
  assert.throws(() => inspect(zip([{ name: 'a', method: 8, expanded: 2000000 }])));
  const data = zip([{ name: 'a' }]); data[30] = 255; data[data.indexOf(Buffer.from('PK\x01\x02')) + 46] = 255;
  assert.throws(() => inspect(data));
});

test('share manifest retains original media names and checks every declared payload size', () => {
  const parsed = model.parseWallpaperShareManifest(manifest(), files);
  assert.equal(parsed.items[0].fileName, 'Owned.gif'); assert.equal(parsed.items[0].kind, 'media');
  assert.throws(() => model.parseWallpaperShareManifest(manifest([item({ bytes: 6 })]), files));
  assert.throws(() => model.parseWallpaperShareManifest(manifest(), files.slice(0, 1)));
});

test('share manifest rejects extras, aliases, mismatched extensions and disguised project archives', () => {
  assert.throws(() => model.parseWallpaperShareManifest(manifest(), [...files, { name: 'secret', bytes: 1, directory: false } ]));
  for (const changes of [{ payload: '../escape' }, { kind: 'projectZip' }, { fileName: 'owned.mp4' },
    { fileName: '../Owned.gif' }, { bytes: -1 }, { bytes: Infinity }]) {
    assert.throws(() => model.parseWallpaperShareManifest(manifest([item(changes)]), files));
  }
  assert.throws(() => model.parseWallpaperShareManifest(manifest([item(), item()]), files));
});

test('manifest rejects malformed shapes, unsupported versions, empty and oversized selections', () => {
  for (const text of ['null', '5', '[]', '{}', '{', JSON.stringify({ format: model.WALLPAPER_SHARE_FORMAT, version: 2, items: [] }),
    manifest([]), manifest(Array.from({ length: 21 }, (_, i) => item({ payload: `payload/${i}/wallpaper.gif` }))),
    JSON.stringify({ format: model.WALLPAPER_SHARE_FORMAT, version: 1, items: [null] })]) {
    assert.throws(() => model.parseWallpaperShareManifest(text, files));
  }
});

test('project ZIP payload is explicit and filenames are bounded without altering media bytes', () => {
  const entry = item({ kind: 'projectZip', payload: 'payload/0/wallpaper.zip', fileName: 'Scene.zip' });
  const p = model.parseWallpaperShareManifest(manifest([entry]), [{ name: entry.payload, bytes: 5, directory: false }]);
  assert.equal(p.items[0].kind, 'projectZip');
  assert.equal(model.shareFileName('a/b:scene', '.mpkg'), 'a b scene.mpkg');
  assert(model.shareFileName('a'.repeat(500), '.mpkg').length <= 128);
});
