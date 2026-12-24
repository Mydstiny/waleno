import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

/**
 * 内容层新增能力的行为测试：流式 SHA-256、受控物化（注入的暂存文件系统）、MPKG project.json 入口解析。
 * 平台适配（MpkgFileIo / ContentDigestPlatform）依赖 @kit.*，不在 Node 中加载；这里只测纯逻辑。
 */
const dir = fileURLToPath(new URL('../../entry/src/main/ets/services/content/', import.meta.url));
const io = await loadEtsModule(`${dir}ContainerIo.ets`);
const mpkg = await loadEtsModule(`${dir}MpkgReader.ets`);
const digestMod = await loadEtsModule(`${dir}ContentDigest.ets`);
const mat = await loadEtsModule(`${dir}EntryMaterializer.ets`);
const project = await loadEtsModule(`${dir}MpkgProject.ets`);

const u32 = (value) => {
  const buf = Buffer.alloc(4);
  buf.writeUInt32LE(value >>> 0);
  return buf;
};
const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
const source = (buf) => new io.ArrayByteSource(new Uint8Array(buf));

function buildMpkg({ magic = 'PKGM0014', files }) {
  const head = [u32(magic.length), Buffer.from(magic, 'ascii'), u32(files.length)];
  const table = [];
  const datas = [];
  let cursor = 0;
  for (const file of files) {
    const name = Buffer.from(file.name, 'utf8');
    const data = Buffer.from(file.data);
    table.push(u32(name.length), name, u32(cursor), u32(data.length));
    datas.push(data);
    cursor += data.length;
  }
  return Buffer.concat([...head, ...table, ...datas]);
}

// ───────────────────────────── SHA-256 ─────────────────────────────

test('pure SHA-256 matches node:crypto across block boundaries and arbitrary update splits', () => {
  for (const size of [0, 1, 3, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 1000, 65537]) {
    const data = randomBytes(size);
    const one = new digestMod.Sha256Digest();
    one.update(new Uint8Array(data));
    assert.equal(digestMod.bytesToHex(one.digest()), sha(data), `size ${size}`);
    const split = new digestMod.Sha256Digest();
    let pos = 0;
    let step = 1;
    while (pos < size) {
      const end = Math.min(size, pos + step);
      split.update(new Uint8Array(data.subarray(pos, end)));
      pos = end;
      step = (step * 7 + 3) % 97 + 1;
    }
    assert.equal(digestMod.bytesToHex(split.digest()), sha(data), `split size ${size}`);
  }
  assert.equal(digestMod.bytesToHex(new digestMod.Sha256Digest().digest()),
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
  const used = new digestMod.Sha256Digest();
  used.digest();
  assert.throws(() => used.update(new Uint8Array(1)), { code: 'digestFinished' });
  assert.throws(() => used.digest(), { code: 'digestFinished' });
});

test('streaming entry hash reads in chunks, matches the entry bytes and leaves reader cursors alone', () => {
  const big = randomBytes(300000);
  const buf = buildMpkg({ files: [{ name: 'a.bin', data: 'head' }, { name: 'videos/clip.mp4', data: big }, { name: 'z', data: 'tail' }] });
  const reader = new mpkg.MpkgReader(source(buf));
  for (const chunk of [1, 4096, 65536, 1 << 20]) {
    const hex = digestMod.hashMpkgEntry(reader, 'videos/clip.mp4', new digestMod.Sha256Digest(), chunk === 1 ? 7777 : chunk);
    assert.equal(hex, sha(big));
  }
  assert.equal(digestMod.hashMpkgEntry(reader, 'VIDEOS/CLIP.MP4', new digestMod.Sha256DigestFactory().create(), 4096), sha(big),
    'resolves manifest-style paths case-insensitively');
  const range = reader.openRange('videos/clip.mp4');
  range.read(10);
  assert.equal(digestMod.digestRange(range, new digestMod.Sha256Digest(), 8192), sha(big));
  assert.equal(range.position, 10, 'digestRange uses positioned reads');
  assert.throws(() => digestMod.hashMpkgEntry(reader, 'missing', new digestMod.Sha256Digest(), 4096), { code: 'entryNotFound' });
  assert.throws(() => digestMod.digestRange(range, new digestMod.Sha256Digest(), 0), { code: 'invalidRange' });
});

// ───────────────────────────── 受控物化 ─────────────────────────────

/** 内存暂存文件系统：可模拟短写、零写、写入异常、rename/remove 失败；记录全部操作。 */
class FakeStagingFs {
  constructor({ writePlan = null, throwAfterBytes = -1, preexisting = [], onWrite = null } = {}) {
    this.files = new Map(preexisting.map((path) => [path, Buffer.from('EXISTING')]));
    this.log = [];
    this.writePlan = writePlan;
    this.throwAfterBytes = throwAfterBytes;
    this.onWrite = onWrite;
    this.closed = 0;
    this.synced = 0;
  }

  exists(path) {
    return this.files.has(path);
  }

  createNew(path) {
    if (this.files.has(path)) {
      throw new Error('EEXIST');
    }
    this.log.push(`create ${path}`);
    this.files.set(path, Buffer.alloc(0));
    const fs = this;
    let call = 0;
    let total = 0;
    return {
      write(bytes) {
        call += 1;
        if (fs.onWrite) {
          fs.onWrite(call);
        }
        if (fs.throwAfterBytes >= 0 && total >= fs.throwAfterBytes) {
          throw new Error('EIO');
        }
        let count = bytes.length;
        if (fs.writePlan) {
          count = Math.min(bytes.length, fs.writePlan(call, bytes.length));
        }
        if (count > 0) {
          fs.files.set(path, Buffer.concat([fs.files.get(path), Buffer.from(bytes.subarray(0, count))]));
          total += count;
        }
        return count;
      },
      sync() {
        fs.synced += 1;
      },
      close() {
        fs.closed += 1;
      },
    };
  }

  rename(from, to) {
    this.log.push(`rename ${from} -> ${to}`);
    this.files.set(to, this.files.get(from));
    this.files.delete(from);
  }

  remove(path) {
    this.log.push(`remove ${path}`);
    this.files.delete(path);
  }
}

function fixturePackage() {
  const video = randomBytes(250000);
  const buf = buildMpkg({
    files: [{ name: 'project.json', data: '{"type":"video","file":"media/clip.mp4"}' },
      { name: 'media/clip.mp4', data: video }, { name: 'neighbour.bin', data: 'DO-NOT-LEAK' }],
  });
  return { video, buf, reader: new mpkg.MpkgReader(source(buf)) };
}

test('materialize copies exactly the entry range via a temp file, renames atomically and leaves the package untouched', () => {
  const { video, buf, reader } = fixturePackage();
  const before = sha(buf);
  const fs = new FakeStagingFs();
  const options = new mat.MaterializeOptions();
  options.chunkBytes = 64 * 1024;
  options.digest = new digestMod.Sha256Digest();
  const progress = [];
  options.onProgress = (written, total) => progress.push([written, total]);
  const result = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/staging/clip.mp4', fs, options);
  assert.equal(result.ok, true, result.code);
  assert.equal(result.bytesWritten, video.length);
  assert.equal(result.digestHex, sha(video));
  assert.deepEqual(fs.log, ['create /staging/clip.mp4.part', 'rename /staging/clip.mp4.part -> /staging/clip.mp4']);
  assert.equal(sha(fs.files.get('/staging/clip.mp4')), sha(video));
  assert.equal(fs.files.size, 1, 'no temp file remains');
  assert.equal(fs.synced, 1);
  assert.equal(fs.closed, 1);
  assert.equal(progress.at(-1)[0], video.length);
  assert.equal(progress.length, Math.ceil(video.length / options.chunkBytes));
  assert.equal(sha(buf), before, 'the original package bytes are unchanged');
});

test('short writes are completed; persistent zero writes fail and remove only the temp file', () => {
  const { video, reader } = fixturePackage();
  const shortFs = new FakeStagingFs({ writePlan: (call, length) => (call % 3 === 0 ? 0 : Math.max(1, Math.floor(length / 3))) });
  const ok = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/clip.mp4', shortFs, new mat.MaterializeOptions());
  assert.equal(ok.ok, true, ok.code);
  assert.equal(sha(shortFs.files.get('/s/clip.mp4')), sha(video));

  const stuckFs = new FakeStagingFs({ writePlan: (call) => (call < 3 ? 1000 : 0) });
  const stuck = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/clip.mp4', stuckFs, new mat.MaterializeOptions());
  assert.equal(stuck.ok, false);
  assert.equal(stuck.code, 'shortWrite');
  assert.equal(stuckFs.files.size, 0, 'temp removed, target never created');
  assert.equal(stuckFs.closed, 1);

  const liarFs = new FakeStagingFs({ writePlan: (call, length) => length + 1 });
  liarFs.createNewOriginal = liarFs.createNew;
  liarFs.createNew = (path) => {
    const writer = liarFs.createNewOriginal(path);
    return { ...writer, write: (bytes) => bytes.length + 1 };
  };
  const liar = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/clip.mp4', liarFs, new mat.MaterializeOptions());
  assert.equal(liar.code, 'writeFailed', 'a writer claiming more than it was given is not trusted');
  assert.equal(liarFs.files.size, 0);
});

test('I/O errors, cancellation and size limits clean up and never touch the target', () => {
  const { reader } = fixturePackage();
  const ioFs = new FakeStagingFs({ throwAfterBytes: 100000 });
  const options = new mat.MaterializeOptions();
  options.chunkBytes = 32 * 1024;
  const failed = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', ioFs, options);
  assert.equal(failed.ok, false);
  assert.equal(failed.code, 'ioError');
  assert.ok(failed.bytesWritten > 0 && failed.bytesWritten < 250000);
  assert.deepEqual([...ioFs.files.keys()], []);
  assert.deepEqual(ioFs.log, ['create /s/out.mp4.part', 'remove /s/out.mp4.part']);

  let checks = 0;
  const cancelOptions = new mat.MaterializeOptions();
  cancelOptions.chunkBytes = 10000;
  cancelOptions.isCancelled = () => ++checks > 3;
  const cancelFs = new FakeStagingFs();
  const cancelled = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', cancelFs, cancelOptions);
  assert.equal(cancelled.code, 'cancelled');
  assert.equal(cancelled.bytesWritten, 30000);
  assert.equal(cancelFs.files.size, 0);

  const limited = new mat.MaterializeOptions();
  limited.maxBytes = 1000;
  const limitFs = new FakeStagingFs();
  assert.equal(mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', limitFs, limited).code, 'entryTooLarge');
  assert.deepEqual(limitFs.log, [], 'nothing is created when the entry exceeds the quota');

  const badOptions = new mat.MaterializeOptions();
  badOptions.chunkBytes = 0;
  assert.equal(mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', new FakeStagingFs(), badOptions).code, 'invalidOptions');
});

test('existing targets and temp names are respected; late-appearing targets are not overwritten', () => {
  const { video, reader } = fixturePackage();
  const existing = new FakeStagingFs({ preexisting: ['/s/out.mp4'] });
  const refused = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', existing, new mat.MaterializeOptions());
  assert.equal(refused.code, 'targetExists');
  assert.equal(existing.files.get('/s/out.mp4').toString(), 'EXISTING');
  assert.deepEqual(existing.log, []);

  const tempTaken = new FakeStagingFs({ preexisting: ['/s/out.mp4.part', '/s/out.mp4.part1'] });
  const ok = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', tempTaken, new mat.MaterializeOptions());
  assert.equal(ok.ok, true);
  assert.equal(tempTaken.log[0], 'create /s/out.mp4.part2');
  assert.equal(tempTaken.files.get('/s/out.mp4.part').toString(), 'EXISTING', 'someone else\'s temp file is left alone');
  assert.equal(sha(tempTaken.files.get('/s/out.mp4')), sha(video));

  const race = new FakeStagingFs({ onWrite: (call) => { if (call === 2) race.files.set('/s/out.mp4', Buffer.from('OTHER')); } });
  const options = new mat.MaterializeOptions();
  options.chunkBytes = 100000;
  const raced = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/out.mp4', race, options);
  assert.equal(raced.code, 'targetExists');
  assert.equal(race.files.get('/s/out.mp4').toString(), 'OTHER');
  assert.equal(race.files.has('/s/out.mp4.part'), false);

  for (const bad of ['', '/s/dir/', '/s/../escape.mp4', '/s/nul\u0000.mp4']) {
    assert.equal(mat.materializeMpkgEntry(reader, 'media/clip.mp4', bad, new FakeStagingFs(), new mat.MaterializeOptions()).code,
      'invalidTarget', JSON.stringify(bad));
  }
  assert.equal(mat.materializeMpkgEntry(reader, 'nope.mp4', '/s/x.mp4', new FakeStagingFs(), new mat.MaterializeOptions()).code,
    'entryNotFound');
});

test('materialized bytes never include the neighbouring entry even with odd chunk sizes', () => {
  const { video, reader } = fixturePackage();
  for (const chunk of [1, 7, 4093, 250000, 250001, 1 << 22]) {
    const fs = new FakeStagingFs();
    const options = new mat.MaterializeOptions();
    options.chunkBytes = chunk === 1 ? 99991 : chunk;
    const result = mat.materializeMpkgEntry(reader, 'media/clip.mp4', '/s/o.mp4', fs, options);
    assert.equal(result.ok, true);
    const written = fs.files.get('/s/o.mp4');
    assert.equal(written.length, video.length);
    assert.ok(!written.toString('latin1').includes('DO-NOT-LEAK'));
  }
});

// ───────────────────────────── project.json 入口 ─────────────────────────────

const sceneJson = '{"camera":{},"general":{},"objects":[],"version":0}';

function projectOf(files, options = null, magic = 'PKGM0014') {
  return project.readMpkgProject(new mpkg.MpkgReader(source(buildMpkg({ magic, files }))), options);
}

test('declared scene entry need not be named scene.json; preview and title are reported', () => {
  const info = projectOf([
    { name: 'project.json', data: '{"type":"Scene","file":"fantasticcar.json","title":" Fantastic Car ","preview":"preview.jpg"}' },
    { name: 'fantasticcar.json', data: sceneJson }, { name: 'preview.jpg', data: 'JPG' },
  ]);
  assert.equal(info.status, 'ready', info.reason);
  assert.equal(info.kind, 'scene');
  assert.equal(info.typeSource, 'declared');
  assert.equal(info.declaredType, 'Scene');
  assert.equal(info.entryPath, 'fantasticcar.json');
  assert.equal(info.entryExists, true);
  assert.equal(info.title, 'Fantastic Car');
  assert.equal(info.previewPath, 'preview.jpg');
  assert.equal(info.previewExists, true);
  assert.equal(info.sceneCheck, 'ok');
  assert.equal(info.containerProfile, 'verified');
});

test('a manifest without type is inferred from its entry instead of being treated as broken (techno sample)', () => {
  const info = projectOf([
    { name: 'project.json', data: '\ufeff{"file":"techno.json","title":"Techno"}' }, { name: 'techno.json', data: sceneJson },
  ]);
  assert.equal(info.status, 'ready');
  assert.equal(info.kind, 'scene');
  assert.equal(info.typeSource, 'inferred');
  assert.equal(info.declaredType, '');
  const video = projectOf([{ name: 'project.json', data: '{"file":"v/clip.MP4"}' }, { name: 'v/clip.MP4', data: 'x' }]);
  assert.equal(video.kind, 'video');
  assert.equal(video.typeSource, 'inferred');
  assert.equal(video.status, 'ready');
  const unknown = projectOf([{ name: 'project.json', data: '{"file":"data.bin"}' }, { name: 'data.bin', data: 'x' }]);
  assert.equal(unknown.status, 'unsupportedFormat');
});

test('video/web entries must match their declared type; paths are normalised and kept inside the package', () => {
  const video = projectOf([
    { name: 'project.json', data: '{"type":"video","file":"media\\\\Clip.mp4"}' }, { name: 'media/clip.mp4', data: 'MP4' },
  ]);
  assert.equal(video.status, 'ready', video.reason);
  assert.equal(video.entryPath, 'media/clip.mp4', 'backslashes and case are resolved to the real entry');
  assert.equal(video.entrySize, 3);
  const mismatch = projectOf([{ name: 'project.json', data: '{"type":"video","file":"scene.json"}' }, { name: 'scene.json', data: sceneJson }]);
  assert.equal(mismatch.status, 'unsupportedFormat');
  assert.equal(mismatch.reason, 'entryNotVideo');
  const web = projectOf([{ name: 'project.json', data: '{"type":"web","file":"./index.html"}' }, { name: 'index.html', data: '<p>' }]);
  assert.equal(web.status, 'ready');
  assert.equal(web.entryPath, 'index.html');
  for (const file of ['../x.mp4', '/abs.mp4', 'c:/x.mp4', 'a/../../x.mp4']) {
    const unsafe = projectOf([{ name: 'project.json', data: JSON.stringify({ type: 'video', file: file }) }, { name: 'x.mp4', data: 'x' }]);
    assert.equal(unsafe.status, 'invalidManifest', file);
    assert.equal(unsafe.reason, 'unsafeEntryPath', file);
  }
});

test('missing entries, missing manifests and invalid manifests are reported, never guessed', () => {
  const missing = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'other.json', data: sceneJson }]);
  assert.equal(missing.status, 'missingAssets');
  assert.equal(missing.kind, 'scene');
  assert.equal(missing.entryExists, false);
  assert.equal(projectOf([{ name: 'scene.json', data: sceneJson }]).status, 'missingManifest');
  assert.equal(projectOf([{ name: 'project.json', data: 'not json' }]).reason, 'manifestNotJson');
  assert.equal(projectOf([{ name: 'project.json', data: '[1,2]' }]).reason, 'manifestNotJson');
  assert.equal(projectOf([{ name: 'project.json', data: Buffer.from([0x7B, 0xC3, 0x28, 0x7D]) }]).reason, 'badText');
  assert.equal(projectOf([{ name: 'project.json', data: '{"type":"scene"}' }]).reason, 'missingEntryFile');
  const tooLarge = new project.MpkgProjectOptions();
  tooLarge.manifestMaxBytes = 4;
  assert.equal(projectOf([{ name: 'project.json', data: '{"file":"a.json"}' }], tooLarge).reason, 'manifestTooLarge');
  const app = projectOf([{ name: 'project.json', data: '{"type":"application","file":"x.exe"}' }, { name: 'x.exe', data: 'MZ' }]);
  assert.equal(app.status, 'unsupportedFeature');
  assert.equal(app.reason, 'applicationType');
  assert.equal(projectOf([{ name: 'project.json', data: '{"type":"preset","file":"a.json"}' }]).reason, 'unknownType');
});

test('a scene entry must look like a scene: JSON object with an objects array (bounded read)', () => {
  const noObjects = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'scene.json', data: '{"general":{}}' }]);
  assert.equal(noObjects.status, 'invalidManifest');
  assert.equal(noObjects.reason, 'sceneMissingObjects');
  const notJson = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'scene.json', data: 'PKGV0001' }]);
  assert.equal(notJson.reason, 'sceneNotJson');
  const pkg = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.pkg"}' }, { name: 'scene.pkg', data: 'PKGV' }]);
  assert.equal(pkg.status, 'unsupportedFeature');
  const capped = new project.MpkgProjectOptions();
  capped.sceneMaxBytes = 8;
  const big = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'scene.json', data: sceneJson }], capped);
  assert.equal(big.status, 'ready');
  assert.equal(big.sceneCheck, 'tooLarge', 'over-limit scenes are not read into memory');
  const skip = new project.MpkgProjectOptions();
  skip.checkScene = false;
  assert.equal(projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'scene.json', data: 'x' }], skip).sceneCheck, 'skipped');
});

test('unknown container versions pass through as a profile, not as a status', () => {
  const info = projectOf([{ name: 'project.json', data: '{"type":"scene","file":"scene.json"}' }, { name: 'scene.json', data: sceneJson }], null, 'PKGM0020');
  assert.equal(info.containerProfile, 'unknownVersion');
  assert.equal(info.status, 'ready');
});
