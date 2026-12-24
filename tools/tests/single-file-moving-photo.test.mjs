import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';
import { buildOpenHarmonyMotionPhoto } from '../moving-photo-container.mjs';

const model = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/SingleFileMovingPhotoModel.ets', import.meta.url)));
const segment = (marker, body) => {
  const header = Buffer.alloc(4);
  header.writeUInt16BE(0xff00 | marker); header.writeUInt16BE(body.length + 2, 2);
  return Buffer.concat([header, body]);
};
const jpeg = (entropyBytes = 200003) => Buffer.concat([
  Buffer.from([0xff, 0xd8]), segment(0xe2, Buffer.from([1, 0xff, 0xd9, 2])),
  segment(0xc0, Buffer.from([8, 0, 16, 0, 32, 1, 1, 0x11, 0])),
  segment(0xda, Buffer.from([1, 1, 0, 0, 63, 0])), Buffer.alloc(entropyBytes, 17),
  Buffer.from([0xff, 0, 0xd9, 3, 0xff, 0xd0, 4, 0xff, 0xd9]),
]);
const box = (type, body) => {
  const header = Buffer.alloc(8); header.writeUInt32BE(body.length + 8); header.write(type, 4);
  return Buffer.concat([header, body]);
};
const mp4 = (mediaBytes = 200005) => Buffer.concat([
  box('ftyp', Buffer.from('isom\0\0\0\0isom')), box('moov', Buffer.from([0])),
  box('mdat', Buffer.alloc(mediaBytes, 37)),
]);
const reader = (bytes, calls = []) => ({
  length: bytes.length,
  readAt(position, length) {
    calls.push({ position, length });
    assert.ok(length <= model.SINGLE_FILE_CHUNK_BYTES);
    assert.ok(position >= 0 && position + length <= bytes.length);
    return new Uint8Array(bytes.subarray(position, position + length));
  },
});

test('reimport identifies the exported v3 JPG by structure and reads embedded MP4 as an exact range', () => {
  const image = jpeg(), video = mp4();
  const bytes = Buffer.concat([image, video, model.openHarmonyMovingPhotoTrailer(video.length)]);
  const calls = [];
  assert.deepEqual(model.inspectSingleFileMovingPhoto(reader(bytes, calls)), {
    imageBytes: image.length, videoBytes: video.length, totalBytes: bytes.length, width: 32, height: 16,
  });
  assert.ok(calls.length < 20, 'bounded marker reads skip MP4 payload');
  for (const ordinary of [image, video, Buffer.concat([image, Buffer.from('ftyp LIVE_400 v3_f0')]),
    Buffer.from('GIF89a'), Buffer.alloc(0)]) {
    assert.equal(model.inspectSingleFileMovingPhoto(reader(ordinary)), null);
  }
});

test('a recognized trailer cannot hide malformed JPEG/MP4 ranges or noncanonical length fields', () => {
  const image = jpeg(1), video = mp4(4);
  const valid = Buffer.concat([image, video, model.openHarmonyMovingPhotoTrailer(video.length)]);
  const bad = [
    Buffer.concat([image, video.subarray(0, -1), model.openHarmonyMovingPhotoTrailer(video.length)]),
    Buffer.concat([image, Buffer.alloc(video.length), model.openHarmonyMovingPhotoTrailer(video.length)]),
    Buffer.concat([image, video, model.openHarmonyMovingPhotoTrailer(video.length + 1)]),
  ];
  for (const field of ['LIVE_0', 'LIVE_00000123', 'LIVE_9007199254740992', 'LIVE_NaN', 'LIVE_123\0']) {
    const bytes = Buffer.from(valid);bytes.write(field.padEnd(20), bytes.length - 20);bad.push(bytes);
  }
  for (const bytes of bad) assert.throws(() => model.inspectSingleFileMovingPhoto(reader(bytes)));
  const short = { length: valid.length, readAt: () => new Uint8Array(1) };
  assert.throws(() => model.inspectSingleFileMovingPhoto(short), { code: 'shortRead' });
});

test('pure bounded JPEG/MP4 validation and cover0 trailer match the accepted host OpenHarmony profile', () => {
  const image = jpeg(); const video = mp4(); const calls = [];
  const result = model.validateSingleFileMovingPhotoInputs(reader(image, calls), reader(video, calls));
  assert.deepEqual(result, { imageBytes: image.length, videoBytes: video.length,
    totalBytes: image.length + video.length + 60, width: 32, height: 16 });
  const trailer = Buffer.from(model.openHarmonyMovingPhotoTrailer(video.length));
  assert.equal(trailer.toString('ascii'), 'v3_f0'.padEnd(20) + '0:0'.padEnd(20) + `LIVE_${video.length + 20}`.padEnd(20));
  assert.equal(trailer.includes(0), false);
  assert.deepEqual(Buffer.concat([image, video, trailer]), buildOpenHarmonyMotionPhoto(image, video).bytes);
  assert.ok(calls.length < 20, 'JPEG entropy is scanned through bounded windows; MP4 payload is not loaded');
});

test('JPEG marker walking rejects truncations and existing compound tails while retaining metadata bytes', () => {
  const image = jpeg(2); const video = mp4(3);
  for (let end = 0; end < image.length; end++) {
    assert.throws(() => model.validateSingleFileMovingPhotoInputs(reader(image.subarray(0, end)), reader(video)));
  }
  for (const tail of [Buffer.from([0]), video, model.openHarmonyMovingPhotoTrailer(video.length)]) {
    assert.throws(() => model.validateSingleFileMovingPhotoInputs(reader(Buffer.concat([image, tail])), reader(video)), { code: 'jpegTrailing' });
  }
  assert.throws(() => model.inspectSingleFileJpeg(reader(Buffer.from('not JPEG'))), { code: 'jpeg' });
});

test('MP4 rejects truncated/overflowing boxes, missing required boxes and empty mdat', () => {
  const extended = Buffer.alloc(16); extended.writeUInt32BE(1); extended.write('mdat', 4);
  extended.writeBigUInt64BE(2n ** 63n, 8);
  const bad = [mp4(3).subarray(0, -1), Buffer.from('x'.repeat(32)),
    Buffer.concat([box('ftyp', Buffer.alloc(8)), box('moov', Buffer.alloc(0)), box('mdat', Buffer.alloc(0))]),
    Buffer.concat([box('ftyp', Buffer.alloc(8)), extended]),
    Buffer.concat([box('ftyp', Buffer.alloc(8)), box('mdat', Buffer.from([1]))]),
  ];
  for (const bytes of bad) assert.throws(() => model.inspectSingleFileMp4(reader(bytes)), { code: 'mp4' });
  // Extended sizes and final size=0 boxes are both legal within the bounded input.
  extended.writeBigUInt64BE(17n, 8);
  model.inspectSingleFileMp4(reader(Buffer.concat([box('ftyp', Buffer.alloc(8)), box('moov', Buffer.alloc(0)), extended, Buffer.from([1])])));
  const final = box('mdat', Buffer.from([1])); final.writeUInt32BE(0);
  model.inspectSingleFileMp4(reader(Buffer.concat([box('ftyp', Buffer.alloc(8)), box('moov', Buffer.alloc(0)), final])));
});

test('size bounds are checked before reads and exact-read violations fail closed', () => {
  const noRead = (length) => ({ length, readAt() { assert.fail('oversize source must not be read'); } });
  assert.throws(() => model.inspectSingleFileJpeg(noRead(model.SINGLE_FILE_IMAGE_LIMIT + 1)), { code: 'size' });
  assert.throws(() => model.inspectSingleFileMp4(noRead(model.SINGLE_FILE_VIDEO_LIMIT + 1)), { code: 'size' });
  for (const value of [0, -1, 0.5, NaN, Infinity, model.SINGLE_FILE_VIDEO_LIMIT + 1]) {
    assert.throws(() => model.openHarmonyMovingPhotoTrailer(value), { code: 'size' });
  }
  assert.throws(() => model.inspectSingleFileJpeg({ length: 100, readAt() { return new Uint8Array(1); } }), { code: 'shortRead' });
});

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-single-file-'));
const calls = { read: [], write: [], closed: 0 };
const control = { writeError: false, zeroWrite: false, zeroRead: false, mutate: null,
  collision: false, corruptOutput: false, free: 1024 ** 3 };
const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 0o100, NOFOLLOW: 0o400000 };
const stat = (value) => ({
  size: value.size, ino: value.ino, mtime: value.mtimeMs / 1000,
  isFile: () => value.isFile(), isDirectory: () => value.isDirectory(), isSymbolicLink: () => value.isSymbolicLink(),
});
const fileIo = {
  OpenMode,
  lstatSync: (name) => stat(fs.lstatSync(name)),
  statSync: (name) => stat(typeof name === 'number' ? fs.fstatSync(name) : fs.statSync(name)),
  openSync(name, mode) {
    let flags = mode & 3;
    if (mode & OpenMode.CREATE) flags |= fs.constants.O_CREAT;
    if (mode & OpenMode.NOFOLLOW) flags |= fs.constants.O_NOFOLLOW;
    return { fd: fs.openSync(name, flags, 0o600), path: name };
  },
  readSync(fd, buffer, options) {
    calls.read.push({ ...options, sync: true });
    return fs.readSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, 20003), options.offset);
  },
  async read(fd, buffer, options) {
    calls.read.push({ ...options, sync: false });
    if (control.zeroRead) return 0;
    return fs.readSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, 20003), options.offset);
  },
  async write(fd, buffer, options) {
    calls.write.push({ ...options });
    if (control.writeError) throw new Error('simulated ENOSPC');
    if (control.zeroWrite) return 0;
    const accepted = Math.min(options.length, 12347);
    const result = fs.writeSync(fd, new Uint8Array(buffer), 0, accepted, options.offset);
    if (control.mutate) { const mutate = control.mutate; control.mutate = null; mutate(); }
    return result;
  },
  mkdirSync(name) {
    fs.mkdirSync(name);
    if (control.collision && /single_\d+_\d+$/.test(name)) fs.writeFileSync(path.join(name, 'single-file.jpg'), 'EXISTING');
  },
  listFileSync: (name) => fs.readdirSync(name),
  unlinkSync: (name) => fs.unlinkSync(name),
  rmdirSync: (name) => fs.rmdirSync(name),
  fsyncSync(fd) {
    fs.fsyncSync(fd);
    if (control.corruptOutput) fs.writeSync(fd, Buffer.from([0]), 0, 1, fs.fstatSync(fd).size - 1);
  },
  closeSync(file) { fs.closeSync(file.fd); calls.closed++; },
};
globalThis.__wpeSingleFileKits = { fileIo };
globalThis.__wpeSingleFileModel = model;
globalThis.__wpeSingleFileFree = () => control.free;
let code = stripTypeScriptTypes(fs.readFileSync(fileURLToPath(new URL('../../entry/src/main/ets/services/SingleFileMovingPhoto.ets', import.meta.url)), 'utf8'));
code = code.replace(/import\s*\{([^}]*)\}\s*from\s*'@kit\.[A-Za-z]+';/g, (_match, names) => `const {${names}} = globalThis.__wpeSingleFileKits;`);
code = code.replace(/import\s*\{[^}]*\}\s*from\s*'\.\/AppContext';/, 'const getAppContext = () => { throw new Error("test requires explicit context"); };');
code = code.replace(/import\s*\{[^}]*\}\s*from\s*'\.\/LocalWallpaperStore';/, 'const getDeviceFreeBytes = () => globalThis.__wpeSingleFileFree();');
code = code.replace(/import\s*\{[^}]*\}\s*from\s*'\.\.\/model\/DeviceSpaceLedger';/, 'const hasDeviceSpace = (free, bytes, headroom) => free >= bytes + headroom;');
code = code.replace(/import\s*\{([^}]*)\}\s*from\s*'\.\.\/model\/SingleFileMovingPhotoModel';/, (_match, names) => `const {${names}} = globalThis.__wpeSingleFileModel;`);
const modulePath = path.join(work, 'SingleFileMovingPhoto.mjs'); fs.writeFileSync(modulePath, code);
const service = await import(pathToFileURL(modulePath).href);
const fresh = () => {
  calls.read.length = 0; calls.write.length = 0; calls.closed = 0;
  Object.assign(control, { writeError: false, zeroWrite: false, zeroRead: false, mutate: null,
    collision: false, corruptOutput: false, free: 1024 ** 3 });
  const dir = fs.mkdtempSync(path.join(work, 'case-'));
  const ctx = { cacheDir: path.join(dir, 'cache'), filesDir: path.join(dir, 'files') };
  fs.mkdirSync(ctx.cacheDir); fs.mkdirSync(ctx.filesDir);
  const imagePath = path.join(ctx.cacheDir, 'cover.jpg'); const videoPath = path.join(ctx.cacheDir, 'clip.mp4');
  const image = jpeg(); const video = mp4(); fs.writeFileSync(imagePath, image); fs.writeFileSync(videoPath, video);
  return { ctx, imagePath, videoPath, image, video };
};
const outputs = (ctx) => {
  const root = path.join(ctx.cacheDir, 'single-file-moving-photo');
  return fs.existsSync(root) ? fs.readdirSync(root) : [];
};

test('service preserves source bytes with short reads/writes, explicit file positions and <=64 KiB chunks', async () => {
  const sample = fresh();
  const result = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(result.ok, true, result.message);
  assert.deepEqual(fs.readFileSync(result.path), buildOpenHarmonyMotionPhoto(sample.image, sample.video).bytes);
  assert.equal(result.bytes, sample.image.length + sample.video.length + 60);
  assert.equal(result.coverFrameIndex, 0); assert.equal(result.containerValidated, true); assert.equal(result.codecValidated, false);
  assert.ok(calls.read.every((call) => Number.isSafeInteger(call.offset) && call.length <= 65536));
  assert.ok(calls.write.every((call) => Number.isSafeInteger(call.offset) && call.length <= 65536));
  assert.ok(calls.read.some((call) => !call.sync)); assert.ok(calls.write.length > 10, 'short writes are completed');
  assert.deepEqual(fs.readFileSync(sample.imagePath), sample.image); assert.deepEqual(fs.readFileSync(sample.videoPath), sample.video);
  service.removeSingleFileMovingPhoto(result.path, sample.ctx);
  assert.equal(fs.existsSync(result.path), false); assert.deepEqual(outputs(sample.ctx), []);
});

test('service cancellation before and during copy cleans only its output and closes descriptors', async () => {
  const sample = fresh();
  const cancelled = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, { isCancelled: () => true }, sample.ctx);
  assert.equal(cancelled.code, 'cancelled'); assert.equal(cancelled.path, ''); assert.deepEqual(outputs(sample.ctx), []);
  const partial = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath,
    { isCancelled: () => calls.write.length >= 2 }, sample.ctx);
  assert.equal(partial.code, 'cancelled'); assert.deepEqual(outputs(sample.ctx), []); assert.equal(calls.closed, 3);
  assert.deepEqual(fs.readFileSync(sample.imagePath), sample.image); assert.deepEqual(fs.readFileSync(sample.videoPath), sample.video);
});

test('service zero read/write and write failure clean partial output and release the busy gate', async () => {
  for (const flag of ['zeroRead', 'zeroWrite', 'writeError']) {
    const sample = fresh(); control[flag] = true;
    const result = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
    assert.equal(result.ok, false); assert.equal(result.path, ''); assert.deepEqual(outputs(sample.ctx), []);
    assert.equal(calls.closed, 3); control[flag] = false;
    const recovered = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
    assert.equal(recovered.ok, true); service.removeSingleFileMovingPhoto(recovered.path, sample.ctx);
  }
});

test('service rejects changed input, out-of-sandbox input and symlink descendants', async () => {
  const sample = fresh();
  control.mutate = () => fs.truncateSync(sample.videoPath, sample.video.length - 1);
  const changed = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(changed.code, 'sourceChanged'); assert.deepEqual(outputs(sample.ctx), []);
  const other = path.join(work, 'outside.jpg'); fs.writeFileSync(other, sample.image);
  assert.equal((await service.exportSingleFileMovingPhoto(other, sample.videoPath, {}, sample.ctx)).code, 'sourcePath');
  const link = path.join(sample.ctx.cacheDir, 'link.jpg'); fs.symlinkSync(other, link);
  assert.equal((await service.exportSingleFileMovingPhoto(link, sample.videoPath, {}, sample.ctx)).code, 'sourcePath');
  const directoryLink = path.join(sample.ctx.cacheDir, 'linked'); fs.symlinkSync(work, directoryLink);
  assert.equal((await service.exportSingleFileMovingPhoto(path.join(directoryLink, 'outside.jpg'), sample.videoPath, {}, sample.ctx)).code, 'sourcePath');
  assert.equal(fs.existsSync(other), true);
});

test('service does not overwrite or delete a target that appears before output creation', async () => {
  const sample = fresh(); control.collision = true;
  const result = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(result.code, 'targetExists'); assert.equal(result.path, '');
  const task = outputs(sample.ctx)[0];
  assert.equal(fs.readFileSync(path.join(sample.ctx.cacheDir, 'single-file-moving-photo', task, 'single-file.jpg'), 'utf8'), 'EXISTING');
  assert.deepEqual(fs.readFileSync(sample.imagePath), sample.image);
});

test('service rejects oversize or invalid container inputs before output and catches altered output on reread', async () => {
  const sample = fresh();
  fs.truncateSync(sample.imagePath, model.SINGLE_FILE_IMAGE_LIMIT + 1);
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'size');
  assert.deepEqual(outputs(sample.ctx), []);
  fs.writeFileSync(sample.imagePath, sample.image); fs.truncateSync(sample.videoPath, model.SINGLE_FILE_VIDEO_LIMIT + 1);
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'size');
  fs.writeFileSync(sample.videoPath, Buffer.from('invalid video'));
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'mp4');
  fs.writeFileSync(sample.videoPath, sample.video); fs.writeFileSync(sample.imagePath, Buffer.concat([sample.image, Buffer.from([0])]));
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'jpegTrailing');
  fs.writeFileSync(sample.imagePath, sample.image); control.corruptOutput = true;
  const altered = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(altered.code, 'outputVerify'); assert.deepEqual(outputs(sample.ctx), []);
  assert.deepEqual(fs.readFileSync(sample.imagePath), sample.image); assert.deepEqual(fs.readFileSync(sample.videoPath), sample.video);
});

test('service enforces free-space and cache budgets before creating a new result', async () => {
  const sample = fresh(); control.free = 1;
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'space');
  assert.deepEqual(outputs(sample.ctx), []); control.free = 1024 ** 3;
  const root = path.join(sample.ctx.cacheDir, 'single-file-moving-photo');
  const existing = path.join(root, 'single_1_1'); fs.mkdirSync(existing);
  const huge = path.join(existing, 'single-file.jpg'); fs.writeFileSync(huge, 'x'); fs.truncateSync(huge, 256 * 1024 * 1024);
  assert.equal((await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx)).code, 'cacheFull');
  fs.utimesSync(existing, new Date(0), new Date(0));
  const recovered = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(recovered.ok, true); assert.equal(fs.existsSync(huge), false);
  service.removeSingleFileMovingPhoto(recovered.path, sample.ctx);
});

test('cleanup refuses sources, traversal, another output root and directories containing unknown files', async () => {
  const sample = fresh();
  for (const candidate of [sample.imagePath, sample.videoPath, `${sample.ctx.cacheDir}/single-file-moving-photo/../cover.jpg`]) {
    service.removeSingleFileMovingPhoto(candidate, sample.ctx);
  }
  assert.deepEqual(fs.readFileSync(sample.imagePath), sample.image);
  const result = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  const sentinel = path.join(path.dirname(result.path), 'unrelated.txt'); fs.writeFileSync(sentinel, 'KEEP');
  service.removeSingleFileMovingPhoto(result.path, sample.ctx);
  assert.equal(fs.existsSync(result.path), true); assert.equal(fs.readFileSync(sentinel, 'utf8'), 'KEEP');
});

test('only one build runs at a time and callbacks cannot retain a failed output', async () => {
  const sample = fresh();
  const first = service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  const second = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath, {}, sample.ctx);
  assert.equal(second.code, 'busy');
  const result = await first; assert.equal(result.ok, true); service.removeSingleFileMovingPhoto(result.path, sample.ctx);
  const callbackFailure = await service.exportSingleFileMovingPhoto(sample.imagePath, sample.videoPath,
    { progress() { throw new Error('callback error'); } }, sample.ctx);
  assert.equal(callbackFailure.ok, false); assert.deepEqual(outputs(sample.ctx), []);
});

test.after(() => { fs.rmSync(work, { recursive: true, force: true }); });
