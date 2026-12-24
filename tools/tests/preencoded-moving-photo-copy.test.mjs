import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createHash } from 'node:crypto';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';

const source = fs.readFileSync(new URL('../../entry/src/main/ets/services/PreencodedMovingPhoto.ets', import.meta.url), 'utf8');
const executable = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace(/^export /gm, ''))
  + '\n({ copyPreencodedMovingPhoto });';
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-preencoded-copy-'));
const hash = (bytes) => createHash('sha256').update(bytes).digest('hex');

function runtime({ shortRead = 1024 * 1024, shortWrite = 1024 * 1024, readFailure = '',
  writeFailure = '', mutateSource = false, corruptOutput = false } = {}) {
  const dir = fs.mkdtempSync(path.join(work, 'case-'));
  const sourcePath = path.join(dir, 'source.mp4'); const outputPath = path.join(dir, 'clip.mp4');
  const original = Buffer.alloc(3 * 1024 * 1024 + 307);
  for (let i = 0; i < original.length; i++) original[i] = (i * 131 ^ (i >>> 17) ^ (i >>> 8)) & 255;
  fs.writeFileSync(sourcePath, original);
  const reads = [], writes = [], opened = new Map(), closed = [];
  const OpenMode = { READ_ONLY: 0, READ_WRITE: 2, CREATE: 0o100, NOFOLLOW: 0o400000 };
  const stat = (value) => ({ size: value.size, mtime: value.mtimeMs / 1000, isFile: () => value.isFile() });
  const fileIo = {
    OpenMode,
    lstatSync: (name) => stat(fs.lstatSync(name)),
    statSync: (name) => stat(typeof name === 'number' ? fs.fstatSync(name) : fs.statSync(name)),
    openSync(name, mode) {
      let flags = mode & 3;
      if (mode & OpenMode.CREATE) flags |= fs.constants.O_CREAT;
      if (mode & OpenMode.NOFOLLOW) flags |= fs.constants.O_NOFOLLOW;
      const fd = fs.openSync(name, flags, 0o600); opened.set(fd, name);
      return { fd, path: name };
    },
    readSync(fd, buffer, options) {
      assert.ok(Number.isSafeInteger(options.offset), 'read offset is an explicit file position');
      assert.ok(options.length > 0 && options.length <= 1024 * 1024);
      reads.push({ file: opened.get(fd), ...options });
      if (reads.length === 2 && readFailure === 'throw') throw new Error('read error');
      if (reads.length === 2 && readFailure === 'zero') return 0;
      if (reads.length === 2 && readFailure === 'overflow') return options.length + 1;
      // HarmonyOS File API: offset selects file position; buffer data begins at byte 0.
      return fs.readSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, shortRead), options.offset);
    },
    writeSync(fd, buffer, options) {
      assert.ok(Number.isSafeInteger(options.offset), 'write offset is an explicit file position');
      writes.push({ file: opened.get(fd), ...options });
      if (writes.length === 2 && writeFailure === 'throw') throw new Error('ENOSPC');
      if (writes.length === 2 && writeFailure === 'zero') return 0;
      if (writes.length === 2 && writeFailure === 'overflow') return options.length + 1;
      const count = fs.writeSync(fd, new Uint8Array(buffer), 0, Math.min(options.length, shortWrite), options.offset);
      if (writes.length === 1 && mutateSource) fs.truncateSync(sourcePath, original.length - 1);
      return count;
    },
    fsyncSync(fd) {
      fs.fsyncSync(fd);
      if (corruptOutput) fs.writeSync(fd, Buffer.from([original[1024 * 1024 + 17] ^ 255]), 0, 1, 1024 * 1024 + 17);
    },
    closeSync(file) { fs.closeSync(file.fd); opened.delete(file.fd); closed.push(file.path); },
    unlinkSync: (name) => fs.unlinkSync(name),
  };
  const api = runInNewContext(executable, { ArrayBuffer, Uint8Array, Number, Error, fileIo, MAX_CLIP_MS: 2900 });
  return { api, sourcePath, outputPath, original, reads, writes, opened, closed };
}

test('preencoded copy reads every source chunk from its actual file position and preserves complete bytes', () => {
  const rt = runtime();
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), true);
  const copied = fs.readFileSync(rt.outputPath);
  assert.equal(copied.length, rt.original.length);
  assert.equal(hash(copied), hash(rt.original));
  assert.deepEqual(copied, rt.original);
  const sourceReads = rt.reads.filter((call) => call.file === rt.sourcePath);
  assert.deepEqual(sourceReads.slice(0, 4).map((call) => call.offset), [0, 1048576, 2097152, 3145728]);
  assert.ok(rt.reads.some((call) => call.file === rt.outputPath), 'success requires full output reread');
  assert.deepEqual(fs.readFileSync(rt.sourcePath), rt.original);
  assert.equal(rt.opened.size, 0); assert.equal(rt.closed.length, 2);
});

test('preencoded copy completes short reads and short writes without duplicated or skipped bytes', () => {
  const rt = runtime({ shortRead: 200003, shortWrite: 137013 });
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), true);
  assert.deepEqual(fs.readFileSync(rt.outputPath), rt.original);
  assert.equal(hash(fs.readFileSync(rt.outputPath)), hash(rt.original));
  assert.ok(rt.reads.length > 20); assert.ok(rt.writes.length > 20);
  assert.equal(rt.reads[1].offset, 200003); assert.equal(rt.writes[1].offset, 137013);
  assert.equal(rt.opened.size, 0);
});

test('preencoded read/write failure, zero progress or impossible counts remove partial output and close files', () => {
  for (const kind of ['throw', 'zero', 'overflow']) {
    for (const failure of ['readFailure', 'writeFailure']) {
      const rt = runtime({ [failure]: kind });
      assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false, `${failure}:${kind}`);
      assert.equal(fs.existsSync(rt.outputPath), false);
      assert.deepEqual(fs.readFileSync(rt.sourcePath), rt.original);
      assert.equal(rt.opened.size, 0); assert.equal(rt.closed.length, 2);
    }
  }
});

test('preencoded copy rejects source truncation during copy and full-byte output corruption on reread', () => {
  const changed = runtime({ mutateSource: true });
  assert.equal(changed.api.copyPreencodedMovingPhoto(changed.sourcePath, changed.outputPath), false);
  assert.equal(fs.existsSync(changed.outputPath), false); assert.equal(changed.opened.size, 0);
  const damaged = runtime({ corruptOutput: true });
  assert.equal(damaged.api.copyPreencodedMovingPhoto(damaged.sourcePath, damaged.outputPath), false);
  assert.equal(fs.existsSync(damaged.outputPath), false); assert.equal(damaged.opened.size, 0);
  assert.deepEqual(fs.readFileSync(damaged.sourcePath), damaged.original);
});

test('preencoded copy never overwrites or deletes existing targets, hard links, symlinks or the source itself', () => {
  const rt = runtime();
  fs.writeFileSync(rt.outputPath, 'KEEP');
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  assert.equal(fs.readFileSync(rt.outputPath, 'utf8'), 'KEEP');
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.sourcePath), false);
  fs.unlinkSync(rt.outputPath); fs.linkSync(rt.sourcePath, rt.outputPath);
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  fs.unlinkSync(rt.outputPath); fs.symlinkSync(rt.sourcePath, rt.outputPath);
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  fs.unlinkSync(rt.outputPath); fs.symlinkSync(path.join(path.dirname(rt.sourcePath), 'missing'), rt.outputPath);
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  assert.equal(fs.lstatSync(rt.outputPath).isSymbolicLink(), true);
  assert.deepEqual(fs.readFileSync(rt.sourcePath), rt.original); assert.equal(rt.opened.size, 0);
});

test('preencoded copy rejects empty, oversized, nonregular and symlink sources before creating output', () => {
  const rt = runtime();
  fs.truncateSync(rt.sourcePath, 0);
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  assert.equal(fs.existsSync(rt.outputPath), false);
  fs.truncateSync(rt.sourcePath, 256 * 1024 * 1024 + 1);
  assert.equal(rt.api.copyPreencodedMovingPhoto(rt.sourcePath, rt.outputPath), false);
  assert.equal(fs.existsSync(rt.outputPath), false);
  const directory = path.join(path.dirname(rt.sourcePath), 'directory'); fs.mkdirSync(directory);
  assert.equal(rt.api.copyPreencodedMovingPhoto(directory, rt.outputPath), false);
  const link = path.join(path.dirname(rt.sourcePath), 'source-link.mp4'); fs.symlinkSync(rt.sourcePath, link);
  assert.equal(rt.api.copyPreencodedMovingPhoto(link, rt.outputPath), false);
  assert.equal(fs.existsSync(rt.outputPath), false); assert.equal(rt.opened.size, 0);
});

test.after(() => fs.rmSync(work, { recursive: true, force: true }));
