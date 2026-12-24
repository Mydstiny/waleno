import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import vm from 'node:vm';
import { stripTypeScriptTypes } from 'node:module';
import { loadEtsModule } from './ets-module.mjs';
import { readEtsSource } from './ets-source.mjs';

const base = new URL('../../entry/src/main/ets/', import.meta.url);
const model = await loadEtsModule(new URL('model/SingleFileMovingPhotoModel.ets', base).pathname);
const importer = readEtsSource(new URL('services/SingleFileMovingPhotoImport.ets', base));
const store = readEtsSource(new URL('services/LocalWallpaperStore.ets', base));
const code = source => stripTypeScriptTypes(source.replace(/^import[\s\S]*?from '[^']+';\s*/gm, '').replace(/\bexport\s+/g, ''));
const box = (type, body) => { const h = Buffer.alloc(8);h.writeUInt32BE(body.length + 8);h.write(type, 4);return Buffer.concat([h, body]); };
const jpeg = Buffer.from([255,216,255,192,0,11,8,0,16,0,32,1,1,17,0,255,218,0,8,1,1,0,0,63,0,17,255,217]);
const video = Buffer.concat([box('ftyp', Buffer.from('isom\0\0\0\0isom')), box('moov', Buffer.from([0])), box('mdat', Buffer.alloc(190001, 37))]);
const compound = Buffer.concat([jpeg, video, model.openHarmonyMovingPhotoTrailer(video.length)]);

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-reimport-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const context = { filesDir: path.join(root, 'files') }, folder = path.join(context.filesDir, 'wallpapers');
  fs.mkdirSync(folder, { recursive: true });
  const state = { readMax: 0, writeMax: 0, writes: 0, zeroRead: false, zeroWrite: false, mutate: null, insertFails: false, rows: [], reserves: [] };
  const st = s => ({ size: s.size, mtime: s.mtimeMs, isFile: () => s.isFile(), isDirectory: () => s.isDirectory(), isSymbolicLink: () => s.isSymbolicLink() });
  const fileIo = {
    OpenMode: { READ_ONLY: fs.constants.O_RDONLY, WRITE_ONLY: fs.constants.O_WRONLY, CREATE: fs.constants.O_CREAT,
      NOFOLLOW: fs.constants.O_NOFOLLOW, TRUNC: fs.constants.O_TRUNC },
    lstatSync: p => st(fs.lstatSync(p)), statSync: p => st(typeof p === 'number' ? fs.fstatSync(p) : fs.statSync(p)),
    openSync: (p, flags) => ({ fd: fs.openSync(p, flags) }), closeSync: f => fs.closeSync(f.fd),
    readSync(fd, buffer, options) {
      state.readMax = Math.max(state.readMax, options.length);
      if (state.zeroRead) return 0;
      return fs.readSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, 733), options.offset);
    },
    async write(fd, buffer, options) {
      state.writeMax = Math.max(state.writeMax, options.length);state.writes++;
      if (state.zeroWrite) return 0;
      if (state.mutate) { const f = state.mutate;state.mutate = null;f(); }
      return fs.writeSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, 3113), options.offset);
    },
    fsyncSync: fd => fs.fsyncSync(fd), unlinkSync: p => fs.unlinkSync(p),
    unlink: async p => fs.unlinkSync(p),
    mkdirSync: p => { try { fs.mkdirSync(p); } catch (e) { if (e.code === 'EEXIST') throw { code: 13900015 };throw e; } },
    copyFile: async (from, to) => fs.writeFileSync(to, fs.readFileSync(from)),
  };
  const sandbox = vm.createContext({ ...model, fileIo });
  const api = vm.runInContext(`${code(importer)}\n({extractImportedSingleFileVideo})`, sandbox);
  const write = (name, bytes = compound) => { const p = path.join(folder, name);fs.writeFileSync(p, bytes);return p; };
  const reserve = async bytes => state.reserves.push(bytes);
  const topFunction = signature => {
    const start = store.indexOf(signature), end = store.indexOf('\n}\n', start);
    assert(start >= 0 && end > start);return store.slice(start, end + 2);
  };
  const storeCode = [topFunction('export async function importPickedWallpaper('), topFunction('function getSafeExtension(')].join('\n');
  const importPickedWallpaper = vm.runInNewContext(`${code(storeCode)}\nimportPickedWallpaper`, {
    fileIo, ...api, SingleFileMovingPhotoError: model.SingleFileMovingPhotoError,
    getAppContext: () => context, claimLocalWallpaperDiskSpace: () => ({ release() {} }),
    ensureDirectory: root => fs.mkdirSync(root, { recursive: true }),
    isMpkgFileName: () => false, importSequence: 0, WallpaperType: { VIDEO: 'video' },
    WallpaperResourceSource: { LOCAL_IMPORT: 'local-import' }, PREVIEW_NONE: 'none',
    ensureLocalWallpaperCapacity: async bytes => state.reserves.push(bytes),
    posterForVideo: async () => '', fileSizeOrZero: () => 0,
    insertWallpaper: async item => { if (state.insertFails) throw new Error('insertion failed');state.rows.push(structuredClone(item));return state.rows.length; },
  });
  return { ...api, root, context, folder, write, reserve, state, importPickedWallpaper };
}

test('real production extraction preserves original JPG and exact MP4 despite short reads and writes', async t => {
  const f = fixture(t), original = f.write('owned.jpg');
  const result = await f.extractImportedSingleFileVideo(original, f.context, f.reserve);
  assert(result);assert.equal(result.bytes, video.length);assert.equal(result.originalPath, original);
  assert.equal(result.width, 32);assert.equal(result.height, 16);
  assert.deepEqual(fs.readFileSync(result.path), video);assert.deepEqual(fs.readFileSync(original), compound);
  assert.deepEqual(f.state.reserves, [video.length]);assert(f.state.readMax <= 65536);assert(f.state.writeMax <= 65536);
});

test('ordinary JPG, GIF and MP4 stay unchanged with no extra file or quota reservation', async t => {
  const f = fixture(t);
  for (const [name, bytes] of [['still.jpg', jpeg], ['image.gif', Buffer.from('GIF89a')], ['clip.mp4', video]]) {
    const p = f.write(name, bytes);
    assert.equal(await f.extractImportedSingleFileVideo(p, f.context, f.reserve), null);
    assert.deepEqual(fs.readFileSync(p), bytes);
  }
  assert.equal(fs.readdirSync(f.folder).length, 3);assert.equal(f.state.reserves.length, 0);assert.equal(f.state.writes, 0);
});

test('quota refusal and a source changed while reserving never leave derived files', async t => {
  const f = fixture(t), p = f.write('owned.jpg');
  await assert.rejects(f.extractImportedSingleFileVideo(p, f.context, async () => { throw new Error('quota'); }), /quota/);
  assert.deepEqual(fs.readdirSync(f.folder), ['owned.jpg']);
  await assert.rejects(f.extractImportedSingleFileVideo(p, f.context, async () => fs.appendFileSync(p, 'changed')), { code: 'sourceChanged' });
  assert.deepEqual(fs.readdirSync(f.folder), ['owned.jpg']);
});

test('short-write failure and mutation during copying close and remove only the derived file', async t => {
  const f = fixture(t), p = f.write('owned.jpg');
  f.state.zeroWrite = true;
  await assert.rejects(f.extractImportedSingleFileVideo(p, f.context, f.reserve), { code: 'shortWrite' });
  assert.deepEqual(fs.readdirSync(f.folder), ['owned.jpg']);assert.deepEqual(fs.readFileSync(p), compound);
  f.state.zeroWrite = false;f.state.mutate = () => fs.appendFileSync(p, 'changed');
  await assert.rejects(f.extractImportedSingleFileVideo(p, f.context, f.reserve), { code: 'sourceChanged' });
  assert.deepEqual(fs.readdirSync(f.folder), ['owned.jpg']);
});

test('external paths and symbolic links cannot be used as reimport sources', async t => {
  const f = fixture(t), outside = path.join(f.root, 'outside.jpg');fs.writeFileSync(outside, compound);
  const link = path.join(f.folder, 'link.jpg');fs.symlinkSync(outside, link);
  for (const p of [outside, link, `${f.folder}/../outside.jpg`, `${f.folder}//no.jpg`]) {
    await assert.rejects(f.extractImportedSingleFileVideo(p, f.context, f.reserve), { code: 'sourcePath' });
  }
  assert.deepEqual(fs.readFileSync(outside), compound);
});

test('actual picker orchestration indexes video plus original JPG as one accurately charged record', async t => {
  const f = fixture(t), outside = path.join(f.root, 'picked.jpg');fs.writeFileSync(outside, compound);
  const id = await f.importPickedWallpaper(outside, 'owned.jpg', 'image', 'local-import');
  assert.equal(id, 1);assert.equal(f.state.rows.length, 1);
  const item = f.state.rows[0];assert.equal(item.wallpaperType, 'video');assert.equal(item.typeSource, 'single-file-moving-photo');
  assert.equal(item.previewPath, item.sourcePackagePath);assert.equal(item.fileName, 'owned.jpg');
  assert.equal(item.fileSizeBytes, compound.length + video.length);
  assert.deepEqual(fs.readFileSync(item.filePath), video);assert.deepEqual(fs.readFileSync(item.sourcePackagePath), compound);
  assert.deepEqual(f.state.reserves, [], "manual imports use disk space outside the cache quota");
});

test('failed record insertion cleans both private copies while retaining the picked original', async t => {
  const f = fixture(t), outside = path.join(f.root, 'picked.jpg');fs.writeFileSync(outside, compound);f.state.insertFails = true;
  await assert.rejects(f.importPickedWallpaper(outside, 'owned.jpg', 'image', 'local-import'), /insertion failed/);
  assert.deepEqual(fs.readdirSync(f.folder), []);assert.deepEqual(fs.readFileSync(outside), compound);
});
