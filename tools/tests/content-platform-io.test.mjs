import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import * as nodeFs from 'node:fs';
import { mkdtempSync, readFileSync, writeFileSync, existsSync, readdirSync, symlinkSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

/**
 * MpkgFileIo.ets / ContentDigestPlatform.ets 的适配层冒烟测试。
 * @kit.CoreFileKit 与 @kit.CryptoArchitectureKit 由 Node 实现的替身提供，替身严格按 OpenHarmony 文档语义：
 * ReadOptions/WriteOptions.offset 是文件位置；数据总是从 ArrayBuffer 起点读写。
 * 这验证适配层对 API 语义的使用与分块/固定/清理逻辑，不能替代真机验证。
 */
const dir = fileURLToPath(new URL('../../entry/src/main/ets/services/content/', import.meta.url));
const deps = {
  ContainerIo: await loadEtsModule(`${dir}ContainerIo.ets`),
  ContentDigest: await loadEtsModule(`${dir}ContentDigest.ets`),
  EntryMaterializer: await loadEtsModule(`${dir}EntryMaterializer.ets`),
  MpkgReader: await loadEtsModule(`${dir}MpkgReader.ets`),
  MpkgProject: await loadEtsModule(`${dir}MpkgProject.ets`),
};

const calls = { read: [], write: [] };
const OpenMode = { READ_ONLY: 0o0, WRITE_ONLY: 0o1, READ_WRITE: 0o2, CREATE: 0o100, TRUNC: 0o1000, APPEND: 0o2000, NOFOLLOW: 0o400000 };
const fileIo = {
  OpenMode,
  statSync: (path) => {
    const stat = nodeFs.statSync(path);
    return { size: stat.size, isFile: () => stat.isFile() };
  },
  openSync: (path, mode = 0) => {
    let flags = mode & 3;
    if (mode & OpenMode.CREATE) flags |= nodeFs.constants.O_CREAT;
    if (mode & OpenMode.TRUNC) flags |= nodeFs.constants.O_TRUNC;
    if (mode & OpenMode.APPEND) flags |= nodeFs.constants.O_APPEND;
    if (mode & OpenMode.NOFOLLOW) flags |= nodeFs.constants.O_NOFOLLOW;
    return { fd: nodeFs.openSync(path, flags, 0o600), path };
  },
  readSync: (fd, buffer, options = {}) => {
    const length = options.length ?? buffer.byteLength;
    calls.read.push({ offset: options.offset, length });
    // 文档语义：offset 为文件位置；未给出时从文件指针读（适配层不应走到这里）。
    return nodeFs.readSync(fd, new Uint8Array(buffer), 0, length, options.offset ?? null);
  },
  writeSync: (fd, buffer, options = {}) => {
    const length = options.length ?? buffer.byteLength;
    calls.write.push({ offset: options.offset, length });
    // 模拟短写：大块只写一半，迫使调用方循环。
    const accepted = length > 50000 ? Math.floor(length / 2) : length;
    return nodeFs.writeSync(fd, new Uint8Array(buffer), 0, accepted, options.offset ?? null);
  },
  fsyncSync: (fd) => nodeFs.fsyncSync(fd),
  closeSync: (file) => nodeFs.closeSync(typeof file === 'number' ? file : file.fd),
  accessSync: (path) => existsSync(path),
  lstatSync: (path) => {
    const stat = nodeFs.lstatSync(path);
    return { size: stat.size, isFile: () => stat.isFile() };
  },
  renameSync: (from, to) => nodeFs.renameSync(from, to),
  unlinkSync: (path) => nodeFs.unlinkSync(path),
};
const cryptoFramework = {
  createMd: (algorithm) => {
    assert.equal(algorithm, 'SHA256');
    const hash = createHash('sha256');
    return { updateSync: (blob) => hash.update(blob.data), digestSync: () => ({ data: new Uint8Array(hash.digest()) }) };
  },
};
globalThis.__wpeKits = { fileIo, cryptoFramework };

const work = mkdtempSync(join(tmpdir(), 'wpe-platform-'));

/** 把平台 .ets 转成可在 Node 加载的模块：@kit.* 换成替身，相对导入换成已加载的纯模块。 */
async function loadPlatformModule(name) {
  let code = stripTypeScriptTypes(readFileSync(`${dir}${name}.ets`, 'utf8'));
  code = code.replace(/import\s*\{([^}]*)\}\s*from\s*'@kit\.[A-Za-z]+';/g, (_m, names) => `const {${names}} = globalThis.__wpeKits;`);
  code = code.replace(/import\s*\{([^}]*)\}\s*from\s*'\.\/([A-Za-z]+)';/g, (_m, names, dep) => {
    assert.ok(deps[dep], `missing dependency ${dep}`);
    return `const {${names}} = globalThis.__wpeDeps.${dep};`;
  });
  const target = join(work, `${name}.mjs`);
  writeFileSync(target, code);
  return import(pathToFileURL(target).href);
}
globalThis.__wpeDeps = deps;
deps.ContentDigestPlatform = await loadPlatformModule('ContentDigestPlatform');
const platform = await loadPlatformModule('MpkgFileIo');

const u32 = (value) => {
  const buf = Buffer.alloc(4);
  buf.writeUInt32LE(value >>> 0);
  return buf;
};
const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');

function writePackage(name, files, magic = 'PKGM0014') {
  const head = [u32(magic.length), Buffer.from(magic, 'ascii'), u32(files.length)];
  const table = [];
  const datas = [];
  let cursor = 0;
  for (const file of files) {
    const fileName = Buffer.from(file.name, 'utf8');
    const data = Buffer.from(file.data);
    table.push(u32(fileName.length), fileName, u32(cursor), u32(data.length));
    datas.push(data);
    cursor += data.length;
  }
  const path = join(work, name);
  writeFileSync(path, Buffer.concat([...head, ...table, ...datas]));
  return path;
}

const video = randomBytes(300001);
const packagePath = writePackage('pkg.mpkg', [
  { name: 'project.json', data: '{"type":"video","file":"media/clip.mp4","title":"Clip"}' },
  { name: 'media/clip.mp4', data: video },
  { name: 'neighbour.bin', data: 'NEIGHBOUR' },
]);

test('FileByteSource reads with explicit file positions and never relies on the file pointer', () => {
  calls.read.length = 0;
  const handle = platform.openMpkgFile(packagePath);
  try {
    assert.equal(handle.reader.index.profile, 'verified');
    const a = handle.openRange('media/clip.mp4');
    const b = handle.openRange('media/clip.mp4');
    assert.equal(sha(Buffer.from(a.readExactAt(0, video.length))), sha(video));
    assert.equal(Buffer.from(b.read(5)).toString('hex'), video.subarray(0, 5).toString('hex'));
    a.close();
    b.close();
  } finally {
    handle.close();
  }
  assert.ok(calls.read.length > 0);
  assert.ok(calls.read.every((call) => Number.isSafeInteger(call.offset)), 'every read passes an explicit offset');
  assert.ok(calls.read.length < 20, `directory parsing is served from the read window (${calls.read.length} reads)`);
});

test('a package stays pinned while ranges are open and closes once the last range is released', () => {
  const handle = platform.openMpkgFile(packagePath);
  const range = handle.openRange('MEDIA/CLIP.MP4');
  assert.equal(platform.isMpkgPackagePinned(packagePath), true);
  handle.close();
  assert.equal(platform.isMpkgPackagePinned(packagePath), true, 'close is deferred while a range is active');
  assert.equal(range.read(3).length, 3, 'the active range still reads after close was requested');
  assert.throws(() => handle.openRange('media/clip.mp4'), { code: 'packageClosed' });
  range.close();
  assert.equal(platform.isMpkgPackagePinned(packagePath), false);
  assert.throws(() => range.read(1), { code: 'rangeClosed' });
});

test('materializeMpkgEntryToFile writes through a temp file with explicit offsets and short-write handling', () => {
  calls.write.length = 0;
  const target = join(work, 'out', 'clip.mp4');
  nodeFs.mkdirSync(join(work, 'out'), { recursive: true });
  const before = sha(readFileSync(packagePath));
  const options = new deps.EntryMaterializer.MaterializeOptions();
  options.chunkBytes = 120000;
  options.digest = new deps.ContentDigestPlatform.CryptoFrameworkSha256();
  const result = platform.materializeMpkgEntryToFile(packagePath, 'media/clip.mp4', target, options);
  assert.equal(result.ok, true, result.code);
  assert.equal(result.digestHex, sha(video));
  assert.equal(sha(readFileSync(target)), sha(video), 'file content equals the entry, not the whole package');
  assert.deepEqual(readdirSync(join(work, 'out')), ['clip.mp4'], 'no temp file left behind');
  assert.equal(sha(readFileSync(packagePath)), before, 'package unchanged');
  let expectedOffset = 0;
  for (const call of calls.write) {
    assert.equal(call.offset, expectedOffset, 'writes advance by what was actually written');
    expectedOffset += call.length > 50000 ? Math.floor(call.length / 2) : call.length;
  }
  assert.ok(calls.write.length > Math.ceil(video.length / options.chunkBytes), 'short writes were retried');
  platform.isMpkgPackagePinned(packagePath) && assert.fail('materialization releases the package');

  const again = platform.materializeMpkgEntryToFile(packagePath, 'media/clip.mp4', target, null);
  assert.equal(again.code, 'targetExists');
  assert.equal(platform.materializeMpkgEntryToFile(packagePath, 'media/clip.mp4', packagePath, null).code, 'invalidTarget');
  assert.equal(platform.materializeMpkgEntryToFile(join(work, 'missing.mpkg'), 'x', join(work, 'x.bin'), null).code, 'openFailed');
  const notPkg = join(work, 'zip.mpkg');
  writeFileSync(notPkg, 'PK\u0003\u0004not an mpkg at all');
  assert.equal(platform.materializeMpkgEntryToFile(notPkg, 'x', join(work, 'y.bin'), null).code, 'badMagic');
  assert.equal(existsSync(join(work, 'y.bin')), false);
});

test('staging refuses to follow a symlinked temp path', () => {
  const target = join(work, 'link-target.mp4');
  symlinkSync(join(work, 'elsewhere.bin'), `${target}.part`);
  const result = platform.materializeMpkgEntryToFile(packagePath, 'media/clip.mp4', target, null);
  assert.equal(result.ok, true, 'an existing temp name (even a dangling link) is skipped, not opened');
  assert.equal(existsSync(join(work, 'elsewhere.bin')), false, 'nothing written through the link');
  const fs = new platform.FileIoStagingFileSystem();
  const raw = join(work, 'raw-link');
  symlinkSync(join(work, 'raw-elsewhere'), raw);
  assert.throws(() => fs.createNew(raw), { code: 'targetExists' }, 'a dangling link occupies the name (lstat, not access)');
  assert.equal(existsSync(join(work, 'raw-elsewhere')), false);
});

test('project, hash and sniff helpers work on real files', () => {
  const info = platform.readMpkgProjectFile(packagePath, null);
  assert.equal(info.status, 'ready');
  assert.equal(info.kind, 'video');
  assert.equal(info.entryPath, 'media/clip.mp4');
  assert.equal(info.title, 'Clip');
  assert.equal(platform.hashMpkgEntryFile(packagePath, 'media/clip.mp4', null), sha(video));
  assert.equal(platform.hashMpkgEntryFile(packagePath, 'media/clip.mp4', new deps.ContentDigest.Sha256DigestFactory()), sha(video));
  assert.equal(platform.isMpkgFile(packagePath), true);
  assert.equal(platform.isMpkgFile(join(work, 'zip.mpkg')), false);
  assert.equal(platform.isMpkgFile(join(work, 'nope')), false);
  const broken = platform.readMpkgProjectFile(join(work, 'zip.mpkg'), null);
  assert.equal(broken.status, 'invalidContainer');
  assert.equal(broken.reason, 'badMagic');
  assert.equal(platform.isMpkgPackagePinned(packagePath), false);
});
