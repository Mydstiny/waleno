import assert from 'node:assert/strict';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { execFileSync } from 'node:child_process';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

// Execute production orchestration with real files/CRC-valid ZIPs. These adapters do
// not substitute for native Share Kit or cross-device acceptance.
const base = new URL('../../entry/src/main/ets/', import.meta.url);
const model = await loadEtsModule(new URL('model/WallpaperShareManifest.ets', base).pathname);
const ledger = await loadEtsModule(new URL('model/DeviceSpaceLedger.ets', base).pathname);
const guard = await loadEtsModule(new URL('model/WallpaperShareZipGuard.ets', base).pathname);
const source = fs.readFileSync(new URL('services/WallpaperSharePackage.ets', base), 'utf8');
const pathOf = path => path.startsWith('file://owned') ? decodeURIComponent(path.slice('file://owned'.length)) : path;
const uriOf = path => `file://owned${encodeURI(path)}`;
const zipCode = `import sys,zipfile,os
src,dst,mode=sys.argv[1:]
if mode=='unpack':
 with zipfile.ZipFile(src) as z: z.extractall(dst)
else:
 with zipfile.ZipFile(dst,'w',compression=int(mode)) as z:
  for root,dirs,files in os.walk(src):
   for name in sorted(files):
    p=os.path.join(root,name);z.write(p,os.path.relpath(p,src))
`;
function fixture(t) {
  const root = fs.mkdtempSync(join(tmpdir(), 'wpe-share-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const context = { filesDir: join(root, 'files'), cacheDir: join(root, 'cache') };
  fs.mkdirSync(join(context.filesDir, 'wallpapers'), { recursive: true });fs.mkdirSync(context.cacheDir);
  let rows = [], free = 20 * model.SHARE_MAX_BYTES, query = async () => rows;
  const imported = [], projectImports = [], copies = [];
  const fileIo = {
    OpenMode: { READ_ONLY: fs.constants.O_RDONLY, WRITE_ONLY: fs.constants.O_WRONLY,
      CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC },
    mkdirSync: (p, recursive) => fs.mkdirSync(pathOf(p), { recursive }),
    lstatSync: p => fs.lstatSync(pathOf(p)),
    statSync: p => typeof p === 'number' ? fs.fstatSync(p) : fs.statSync(pathOf(p)),
    listFileSync: p => fs.readdirSync(pathOf(p)),
    accessSync: p => { fs.accessSync(pathOf(p));return true; },
    rmdirSync: p => fs.rmSync(pathOf(p), { recursive: true }),
    unlinkSync: p => fs.unlinkSync(pathOf(p)),
    renameSync: (a, b) => fs.renameSync(pathOf(a), pathOf(b)),
    readTextSync: p => fs.readFileSync(pathOf(p), 'utf8'),
    openSync: (p, flags) => ({ fd: fs.openSync(pathOf(p), flags) }),
    closeSync: f => fs.closeSync(f.fd ?? f),
    writeSync: (fd, text) => fs.writeSync(fd, text),
    copyFile: async (from, to) => {
      const buf = Buffer.alloc(1024 * 1024);let n;
      while ((n = fs.readSync(from, buf)) > 0) { assert.equal(fs.writeSync(to, buf, 0, n), n); }
      copies.push(fs.fstatSync(to).size);
    },
  };
  const zlib = {
    CompressLevel: { COMPRESS_LEVEL_BEST_SPEED: 8, COMPRESS_LEVEL_NO_COMPRESSION: 0 },
    PathSeparatorStrategy: { PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH: 0 },
    compressFile: async (src, dst, options) => execFileSync('python3', ['-c', zipCode, src, dst, String(options.level)]),
    decompressFile: async (src, dst) => execFileSync('python3', ['-c', zipCode, src, dst, 'unpack']),
  };
  class FileByteSource {
    static openReadOnly(path) {
      const fd = fs.openSync(path, 'r');return { length: fs.fstatSync(fd).size,
        readAt(offset, length) { const data = Buffer.alloc(length);fs.readSync(fd, data, 0, length, offset);return data; },
        close() { fs.closeSync(fd); } };
    }
  }
  const code = stripTypeScriptTypes(source.replace(/^import[\s\S]*?from '[^']+';\s*/gm, '').replace(/\bexport\s+/g, ''));
  const sandbox = vm.createContext({ ...model, ...guard, ...ledger, writtenTreeBytes: () => 0, fileIo, zlib, FileByteSource,
    fileUri: { getUriFromPath: uriOf }, queryAllWallpapers: () => query(),
    getDeviceFreeBytes: () => free, getLocalWallpaperLimitBytes: () => 512 * 1024 ** 2,
    classifyLocalWallpaperFile: name => /\.(jpg|gif|webp|png|mp4|mov|m4v|mpkg|html)$/i.test(name) ? 1 : null,
    importPickedWallpaper: async (uri, name) => imported.push({ name, bytes: fs.readFileSync(pathOf(uri)) }),
    importPickedWorkshopPackage: async (uri, name) => { projectImports.push({ name, bytes: fs.readFileSync(pathOf(uri)) });return { ok: true }; },
  });
  const api = vm.runInContext(`${code}\n({prepareWallpaperShare,inspectReceivedWallpaperShare,importReceivedWallpaperShare,disposeReceivedWallpaperShare})`, sandbox);
  const file = (relative, bytes = 'owned') => { const p = join(context.filesDir, 'wallpapers', relative);fs.mkdirSync(dirname(p), { recursive: true });fs.writeFileSync(p, bytes);return p; };
  const add = (relative, bytes, extra = {}) => { const p = file(relative, bytes);const row = { id: rows.length + 1, fileName: relative.split('/').pop(), filePath: p, ...extra };rows.push(row);return row; };
  const jobs = () => fs.existsSync(join(context.cacheDir, 'wallpaper-share')) ? fs.readdirSync(join(context.cacheDir, 'wallpaper-share')) : [];
  return { ...api, context, root, file, add, imported, projectImports, copies, jobs,
    setImport: fn => { sandbox.importPickedWallpaper = fn; }, setFree: value => { free = value; }, setQuery: fn => { query = fn; }, rows: () => rows, zlib };
}

test('MOV/M4V share packaging preserves original names, bytes and confirmed admission',async t=>{
  const f=fixture(t),names=['Owned.MOV','Owned.m4v'],bytes=names.map((_,i)=>Buffer.from([0,0,0,20,...Buffer.from('ftyp'),i,1,2,3]));
  names.forEach((name,i)=>f.add(name,bytes[i]));
  const out=await f.prepareWallpaperShare([1,2],f.context,()=>false);
  const incoming=await f.inspectReceivedWallpaperShare(uriOf(out.path),f.context,()=>false);
  assert.deepEqual(Array.from(incoming.items,row=>row.fileName),names);assert.equal(f.imported.length,0);
  const result=await f.importReceivedWallpaperShare(incoming,f.context,()=>false);
  assert.equal(result.imported,2);f.imported.forEach((row,i)=>{assert.equal(row.name,names[i]);assert.deepEqual(row.bytes,bytes[i]);});
  f.disposeReceivedWallpaperShare(incoming,f.context);
});

test('share roundtrip preserves moving-photo JPG trailing video, GIF and MPKG byte-for-byte until confirmed', async t => {
  const f = fixture(t), originals = [Buffer.from([255,216,255,217,0,0,0,24,...Buffer.from('ftypmp42-video')]),
    Buffer.from('GIF89a-owned-frames'), Buffer.from('MPKG-owned-original-package')];
  ['motion.jpg', 'owned.gif', 'owned.mpkg'].forEach((name, i) => f.add(name, originals[i]));
  const outgoing = await f.prepareWallpaperShare([1,2,3], f.context, () => false);
  assert(outgoing.path.endsWith(model.WALLPAPER_SHARE_EXTENSION));
  assert.equal(outgoing.count, 3);assert(fs.existsSync(outgoing.path));
  const incoming = await f.inspectReceivedWallpaperShare(uriOf(outgoing.path), f.context, () => false);
  assert.equal(incoming.items.length, 3);assert.equal(f.imported.length, 0);
  const result = await f.importReceivedWallpaperShare(incoming, f.context, () => false);
  assert.equal(result.imported, 3);assert.equal(result.failed, 0);
  f.imported.forEach((row, i) => assert.deepEqual(row.bytes, originals[i]));
  f.disposeReceivedWallpaperShare(incoming, f.context);assert(!fs.existsSync(incoming.root));
  assert(fs.existsSync(outgoing.path), 'closing receive UI must not delete system transfer source');
});

test('an extracted moving-photo video shares its retained JPG container byte-for-byte', async t => {
  const f = fixture(t), original = Buffer.from('JPEG-with-original-MP4-and-v3-footer');
  const jpg = f.file('retained.jpg', original);
  f.add('derived.moving.mp4', Buffer.from('derived-video'), { fileName: 'motion.jpg',
    sourcePackagePath: jpg, typeSource: 'single-file-moving-photo', wallpaperType: 'video' });
  const outgoing = await f.prepareWallpaperShare([1], f.context, () => false);
  const incoming = await f.inspectReceivedWallpaperShare(uriOf(outgoing.path), f.context, () => false);
  assert.equal(incoming.items[0].fileName, 'motion.jpg');assert(incoming.items[0].payload.endsWith('.jpg'));
  const result = await f.importReceivedWallpaperShare(incoming, f.context, () => false);
  assert.equal(result.imported, 1);assert.deepEqual(f.imported[0].bytes, original);
});

test('project sharing packages the whole resource tree and prefers retained original MPKG', async t => {
  const f = fixture(t);const scene = f.add('local_package_123_4/index.html', '<img src="images/a.png">');
  f.file('local_package_123_4/images/a.png', 'owned-texture');f.file('local_package_123_4/project.json', '{}');
  fs.writeFileSync(join(f.context.filesDir, 'private-account.json'), 'excluded');
  const p = await f.prepareWallpaperShare([scene.id], f.context, () => false);
  const incoming = await f.inspectReceivedWallpaperShare(uriOf(p.path), f.context, () => false);
  assert.equal(incoming.items[0].kind, 'projectZip');
  await f.importReceivedWallpaperShare(incoming, f.context, () => false);
  const saved = join(f.root, 'project.zip');fs.writeFileSync(saved, f.projectImports[0].bytes);
  const members = JSON.parse(execFileSync('python3', ['-c', 'import json,zipfile,sys;print(json.dumps(zipfile.ZipFile(sys.argv[1]).namelist()))', saved], { encoding: 'utf8' }));
  assert.deepEqual(members.sort(), ['images/a.png','index.html','project.json']);
  f.disposeReceivedWallpaperShare(incoming, f.context);
  const original = f.file('retained.mpkg', 'original-mpkg');scene.sourcePackagePath = original;
  const q = await f.prepareWallpaperShare([scene.id], f.context, () => false);
  const received = await f.inspectReceivedWallpaperShare(uriOf(q.path), f.context, () => false);
  assert.equal(received.items[0].kind, 'media');assert.equal(received.items[0].fileName.endsWith('.mpkg'), true);
  await f.importReceivedWallpaperShare(received, f.context, () => false);
  assert.equal(f.imported[0].bytes.toString(), 'original-mpkg');
});

test('sharing refuses stale IDs, files outside library, symlinks and low space without retaining failed jobs', async t => {
  const f = fixture(t);f.add('one.gif', 'GIF89a');
  await assert.rejects(f.prepareWallpaperShare([99], f.context, () => false));
  const row = f.rows()[0];const original = row.filePath;row.filePath = join(f.root, 'private.gif');fs.writeFileSync(row.filePath, 'private');
  await assert.rejects(f.prepareWallpaperShare([1], f.context, () => false));
  row.filePath = original;const linked = join(f.context.filesDir, 'wallpapers', 'link.gif');fs.symlinkSync(original, linked);row.filePath = linked;
  await assert.rejects(f.prepareWallpaperShare([1], f.context, () => false));
  row.filePath = original;f.setFree(1);
  await assert.rejects(f.prepareWallpaperShare([1], f.context, () => false));assert.equal(f.jobs().length, 0);
});

test('concurrent preparation and cancellation cannot expose an unfinished archive', async t => {
  const f = fixture(t);f.add('one.gif', 'owned');let release;const rows = f.rows();
  f.setQuery(() => new Promise(resolve => { release = () => resolve(rows); }));
  const pending = f.prepareWallpaperShare([1], f.context, () => true);
  await assert.rejects(f.prepareWallpaperShare([1], f.context, () => false), /另一个分享/);
  release();await assert.rejects(pending, /取消/);assert.equal(f.jobs().length, 0);
  f.setQuery(async () => rows);let checks = 0;
  await assert.rejects(f.prepareWallpaperShare([1], f.context, () => ++checks > 2));assert.equal(f.jobs().length, 0);
});

test('cache expiry removes only stale unpinned own jobs and receive cancellation cleans its copy', async t => {
  const f = fixture(t);f.add('one.gif', 'owned');
  const cache = join(f.context.cacheDir, 'wallpaper-share');fs.mkdirSync(cache);
  const stale = join(cache, `job_${Date.now()-90000000}_1`);fs.mkdirSync(stale);fs.writeFileSync(join(stale, 'old.zip'), 'old');
  const unrelated = join(cache, 'unrelated');fs.mkdirSync(unrelated);fs.writeFileSync(join(unrelated, 'keep'), 'keep');
  const outgoing = await f.prepareWallpaperShare([1], f.context, () => false);
  assert(!fs.existsSync(stale));assert(fs.existsSync(unrelated));
  const before = f.jobs().length;
  await assert.rejects(f.inspectReceivedWallpaperShare(uriOf(outgoing.path), f.context, () => true));
  assert.equal(f.jobs().length, before);
});

test('untrusted incoming ZIP traversal is rejected before decompression or import', async t => {
  const f = fixture(t), bad = join(f.root, 'bad.zip');
  execFileSync('python3', ['-c', "import zipfile,sys;z=zipfile.ZipFile(sys.argv[1],'w');z.writestr('../escaped.gif','owned');z.close()", bad]);
  await assert.rejects(f.inspectReceivedWallpaperShare(uriOf(bad), f.context, () => false));
  assert.equal(f.imported.length, 0);assert.equal(f.jobs().length, 0);assert(!fs.existsSync(join(f.context.cacheDir, 'escaped.gif')));
});

test('ordinary Workshop ZIP remains staged until importer re-identifies it; cancelled import reports remaining count', async t => {
  const f = fixture(t);const project = join(f.root, 'project');fs.mkdirSync(project);fs.writeFileSync(join(project, 'project.json'), '{}');
  const zip = join(f.root, 'ordinary.zip');await f.zlib.compressFile(project, zip, { level: 8 });
  const incoming = await f.inspectReceivedWallpaperShare(uriOf(zip), f.context, () => false);
  assert.equal(f.projectImports.length, 0);const result = await f.importReceivedWallpaperShare(incoming, f.context, () => true);
  assert.equal(result.imported, 0);assert.equal(result.failed, 1);
  f.disposeReceivedWallpaperShare(incoming, f.context);
  await assert.rejects(f.importReceivedWallpaperShare(incoming, f.context, () => false), /失效/);
});

test('600 MiB ZIP32 share can be prepared, inspected and confirmed with a 512 MiB cache', {skip: !process.env.WPE_LARGE_TRANSFER}, async t => {
  const f = fixture(t), size = 600 * 1024 ** 2;
  const row = f.add('large.mp4', 'begin');
  fs.truncateSync(row.filePath, size - 3);fs.appendFileSync(row.filePath, 'end');
  const out = await f.prepareWallpaperShare([1], f.context, () => false);
  assert.ok(out.bytes > size);
  const received = await f.inspectReceivedWallpaperShare(uriOf(out.path), f.context, () => false);
  assert.equal(received.expandedBytes, size);
  f.setFree(size);
  await assert.rejects(f.importReceivedWallpaperShare(received, f.context, () => false), /设备剩余空间不足/);
  assert.equal(f.imported.length, 0);
  f.setFree(2 * size);
  let verified = false;
  f.setImport(async uri => {
    const path = pathOf(uri), tail = Buffer.alloc(3);
    assert.equal(fs.statSync(path).size, size);
    const fd = fs.openSync(path, 'r');
    try { fs.readSync(fd, tail, 0, 3, size - 3); } finally { fs.closeSync(fd); }
    assert.equal(tail.toString(), 'end');
    verified = true;
  });
  const result = await f.importReceivedWallpaperShare(received, f.context, () => false);
  assert.equal(result.imported, 1);
  assert.equal(verified, true);
  f.disposeReceivedWallpaperShare(received, f.context);
  assert.ok(!fs.existsSync(received.root));
});

test('partial share admission preserves successes and reports a safe storage reason', async t => {
  const f = fixture(t);
  f.add('a.mp4', 'first');f.add('b.mp4', 'second');
  const out = await f.prepareWallpaperShare([1, 2], f.context, () => false);
  const incoming = await f.inspectReceivedWallpaperShare(uriOf(out.path), f.context, () => false);
  f.setImport(async (_uri, name) => { if (name === 'b.mp4') throw new Error('设备剩余空间不足 /private/path'); });
  const result = await f.importReceivedWallpaperShare(incoming, f.context, () => false);
  assert.equal(result.imported, 1);assert.equal(result.failed, 1);
  assert.equal(result.reason, '设备剩余空间不足，请清理后重试');
  f.disposeReceivedWallpaperShare(incoming, f.context);
});
