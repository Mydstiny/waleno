import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const dir = fileURLToPath(new URL('../../entry/src/main/ets/services/content/', import.meta.url));
const io = await loadEtsModule(`${dir}ContainerIo.ets`);
const mpkg = await loadEtsModule(`${dir}MpkgReader.ets`);
const lz4 = await loadEtsModule(`${dir}Lz4Block.ets`);
const tex = await loadEtsModule(`${dir}TexReader.ets`);
const paths = await loadEtsModule(`${dir}ContentPath.ets`);

const u32 = (value) => {
  const buf = Buffer.alloc(4);
  buf.writeUInt32LE(value >>> 0);
  return buf;
};
const source = (buf) => new io.ArrayByteSource(new Uint8Array(buf));
const bytesOf = (view) => Buffer.from(view).toString('latin1');
const isContainerError = (error) => error instanceof io.ContainerError;

/** 确定性伪随机数，模糊测试可复现。 */
function prng(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state;
  };
}

/**
 * 合成 .mpkg：files 按目录顺序写入；offset 缺省时按数组顺序紧邻排列，显式给出时可构造非零、重排、重叠或空洞。
 * regionLength 可覆盖数据区长度（截断或追加尾部数据）；rawName 可写入任意名称字节。
 */
function buildMpkg({ magic = 'PKGM0014', files, regionLength }) {
  const head = [u32(magic.length), Buffer.from(magic, 'ascii'), u32(files.length)];
  let cursor = 0;
  const placed = files.map((file) => {
    const data = Buffer.from(file.data);
    const offset = file.offset ?? cursor;
    cursor = Math.max(cursor, offset + data.length);
    const name = file.rawName ?? Buffer.from(file.name, 'utf8');
    return { name, data, offset, size: file.size ?? data.length };
  });
  const table = [];
  for (const entry of placed) {
    table.push(u32(entry.name.length), entry.name, u32(entry.offset), u32(entry.size));
  }
  const region = Buffer.alloc(regionLength ?? cursor);
  for (const entry of placed) {
    if (entry.offset < region.length) {
      entry.data.copy(region, entry.offset, 0, Math.min(entry.data.length, region.length - entry.offset));
    }
  }
  return Buffer.concat([...head, ...table, region]);
}

// ───────────────────────────── MPKG ─────────────────────────────

test('verified MPKG indexes contiguous data and reads each entry by its offset', () => {
  const buf = buildMpkg({
    files: [{ name: 'scene.json', data: '{"a":1}' }, { name: 'materials/grad.tex', data: 'TEXDATA' }],
  });
  const reader = new mpkg.MpkgReader(source(buf));
  assert.equal(reader.index.profile, 'verified');
  assert.equal(reader.index.contiguous, true);
  assert.equal(reader.index.sumMatchesFile, true);
  assert.deepEqual(reader.index.warnings, []);
  assert.equal(reader.index.dataStart, buf.length - 14);
  assert.equal(bytesOf(reader.readEntry('scene.json', 1024)), '{"a":1}');
  assert.equal(bytesOf(reader.readEntry('materials/grad.tex', 1024)), 'TEXDATA');
});

test('directory order is independent of payload order and non-zero offsets are honoured', () => {
  const buf = buildMpkg({
    files: [
      { name: 'c.bin', data: 'CCCCCC', offset: 6 },
      { name: 'b.bin', data: 'BB', offset: 4 },
      { name: 'a.bin', data: 'AAAA', offset: 0 },
    ],
  });
  const reader = new mpkg.MpkgReader(source(buf));
  assert.equal(reader.index.profile, 'verified', 'reordered but contiguous directory is still strict-valid');
  assert.deepEqual(reader.listEntries().map((e) => e.name), ['c.bin', 'b.bin', 'a.bin']);
  assert.equal(reader.findEntry('c.bin').absoluteOffset, reader.index.dataStart + 6);
  assert.equal(reader.findEntry('c.bin').dataOffset, 6);
  assert.equal(bytesOf(reader.readEntry('a.bin', 16)), 'AAAA');
  assert.equal(bytesOf(reader.readEntry('b.bin', 16)), 'BB');
  assert.equal(bytesOf(reader.readEntry('c.bin', 16)), 'CCCCCC');
});

test('strict profile checks "no gap/overlap" and "sum fills file" separately', () => {
  // 连续但末尾有多余字节：contiguous=true、sumMatchesFile=false → 已验证版本拒绝。
  const trailing = buildMpkg({ files: [{ name: 'a.bin', data: 'AAAA' }], regionLength: 6 });
  assert.throws(() => new mpkg.MpkgReader(source(trailing)), { code: 'layoutNotContiguous' });
  const trailingUnknown = new mpkg.MpkgReader(source(buildMpkg({ magic: 'PKGM0020', files: [{ name: 'a.bin', data: 'AAAA' }], regionLength: 6 })));
  assert.equal(trailingUnknown.index.contiguous, true);
  assert.equal(trailingUnknown.index.sumMatchesFile, false);
  assert.deepEqual(trailingUnknown.index.warnings, ['unknownVersion', 'dataRegionMismatch']);

  // 零长度条目夹在另一条目内部：Σsize 恰好等于文件长度，但布局不是首尾相接 → 已验证版本拒绝。
  const zeroInside = buildMpkg({
    files: [{ name: 'a.bin', data: 'AAAAAAAA', offset: 0 }, { name: 'z.bin', data: '', offset: 3 }],
  });
  assert.throws(() => new mpkg.MpkgReader(source(zeroInside)), { code: 'layoutNotContiguous' });
  const zeroUnknown = new mpkg.MpkgReader(source(buildMpkg({
    magic: 'PKGM0099', files: [{ name: 'a.bin', data: 'AAAAAAAA', offset: 0 }, { name: 'z.bin', data: '', offset: 3 }],
  })));
  assert.equal(zeroUnknown.index.contiguous, false);
  assert.equal(zeroUnknown.index.sumMatchesFile, true, 'sum alone matches; it must not imply a valid layout');
  assert.deepEqual(zeroUnknown.index.warnings, ['unknownVersion', 'notContiguous']);
});

test('a gap plus a sum that happens to equal the file length cannot pass the strict profile', () => {
  // a[0,4) + 空洞[4,8) + b[8,12)；把数据区截到 8 字节使 dataStart+Σsize == 文件长度 → b 越界。
  const holeSumEqual = buildMpkg({
    files: [{ name: 'a.bin', data: 'AAAA', offset: 0 }, { name: 'b.bin', data: 'BBBB', offset: 8 }],
    regionLength: 8,
  });
  assert.throws(() => new mpkg.MpkgReader(source(holeSumEqual)), { code: 'outOfBounds' });
  // 空洞由重叠“补偿”：a[0,6)、c[4,8) 重叠，b[10,12)，Σ=12 == 数据区 12 → 重叠先被拒绝。
  const overlapCompensates = buildMpkg({
    files: [
      { name: 'a.bin', data: 'AAAAAA', offset: 0 },
      { name: 'c.bin', data: 'CCCC', offset: 4 },
      { name: 'b.bin', data: 'BB', offset: 10 },
    ],
    regionLength: 12,
  });
  assert.throws(() => new mpkg.MpkgReader(source(overlapCompensates)), { code: 'overlap' });
  for (const magic of ['PKGM0014', 'PKGM0020']) {
    const overlapping = buildMpkg({
      magic, files: [{ name: 'a.bin', data: 'AAAAAA', offset: 0 }, { name: 'c.bin', data: 'CCCC', offset: 4 }],
    });
    assert.throws(() => new mpkg.MpkgReader(source(overlapping)), { code: 'overlap' }, `${magic}: overlap is never tolerated`);
  }
});

test('a gap is rejected for verified versions but enumerated with warnings for unknown versions (incl. PKGM0020)', () => {
  const gapped = [{ name: 'a.bin', data: 'AAAA', offset: 0 }, { name: 'b.bin', data: 'BBBB', offset: 8 }];
  for (const magic of mpkg.MPKG_VERIFIED_VERSIONS) {
    assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({ magic, files: gapped }))), { code: 'layoutNotContiguous' }, magic);
  }
  for (const magic of ['PKGM0020', 'PKGM0099']) {
    const tolerant = new mpkg.MpkgReader(source(buildMpkg({ magic, files: gapped })));
    assert.equal(tolerant.index.profile, 'unknownVersion', magic);
    assert.deepEqual(tolerant.index.warnings, ['unknownVersion', 'notContiguous', 'dataRegionMismatch']);
    assert.equal(tolerant.index.contiguous, false);
    assert.equal(bytesOf(tolerant.readEntry('b.bin', 16)), 'BBBB');
  }
  // 布局连续的未知版本也只标 unknownVersion，不升级为 verified。
  const clean = new mpkg.MpkgReader(source(buildMpkg({ magic: 'PKGM0020', files: [{ name: 'a', data: 'x' }] })));
  assert.equal(clean.index.profile, 'unknownVersion');
  assert.deepEqual(clean.index.warnings, ['unknownVersion']);
});

test('overlapping payloads, aliasing entries, duplicate names and path conflicts fail before any entry is exposed', () => {
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'a.bin', data: 'AAAAAAAA', offset: 0 }, { name: 'b.bin', data: 'BBBB', offset: 4 }],
  }))), { code: 'overlap' });
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'a.bin', data: 'AAAA', offset: 0 }, { name: 'b.bin', data: 'AAAA', offset: 0 }],
  }))), { code: 'overlap' }, 'two names aliasing the same bytes');
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'Track.mp4', data: 'a' }, { name: 'track.MP4', data: 'b' }],
  }))), { code: 'duplicateName' });
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'caf\u00e9.png', data: 'a' }, { name: 'cafe\u0301.png', data: 'b' }],
  }))), { code: 'duplicateName' }, 'NFC and NFD spellings collide');
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'a', data: 'a' }, { name: 'A/b.bin', data: 'b' }],
  }))), { code: 'pathConflict' }, 'a file cannot also be a parent directory');
});

test('unsafe names are refused: traversal, absolute, backslash, colon, NUL/control, empty or dot segments', () => {
  const bad = ['../x.mp4', '/abs.mp4', 'dir/./x.mp4', 'dir/../x', 'win\\path.mp4', 'c:/x', 'http://x/y',
    'a//b', 'trail/', 'nul\u0000x', 'line\nfeed', 'del\u007f', '.', '..'];
  for (const name of bad) {
    assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({ files: [{ name, data: 'x' }] }))),
      { code: 'unsafeName' }, JSON.stringify(name));
    assert.notEqual(paths.entryNameProblem(name), '', JSON.stringify(name));
  }
  for (const name of ['scene.json', 'materials/a b/纹理.tex', 'x..y', '.hidden', 'a/.b/c']) {
    assert.equal(paths.entryNameProblem(name), '', name);
  }
});

test('Unicode names survive, every class of invalid UTF-8 is rejected', () => {
  const reader = new mpkg.MpkgReader(source(buildMpkg({ files: [{ name: '场景/纹理.tex', data: 'T' }, { name: '😀.png', data: 'E' }] })));
  assert.equal(reader.findEntry('场景/纹理.tex') !== null, true);
  assert.equal(reader.findEntry('😀.png') !== null, true);
  const invalid = [[0xC3], [0xC0, 0x80], [0xE0, 0x80, 0x80], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80], [0xFF], [0x80]];
  for (const raw of invalid) {
    const buf = buildMpkg({ files: [{ rawName: Buffer.from(raw), data: 'x' }] });
    assert.throws(() => new mpkg.MpkgReader(source(buf)), { code: 'badName' }, Buffer.from(raw).toString('hex'));
  }
});

test('count, magic and name-length bombs are refused without large allocations', () => {
  const bomb = Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(0x7fffffff)]);
  assert.throws(() => new mpkg.MpkgReader(source(bomb)), { code: 'badCount' });
  const plausibleCountTooLarge = Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(1000), Buffer.alloc(100)]);
  assert.throws(() => new mpkg.MpkgReader(source(plausibleCountTooLarge)), { code: 'badCount' });
  assert.throws(() => new mpkg.MpkgReader(source(Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(0)]))), { code: 'badCount' });
  for (const size of [0, 65, 0xFFFFFFFF]) {
    assert.throws(() => new mpkg.MpkgReader(source(Buffer.concat([u32(size), Buffer.from('PKGM0014'), u32(1), Buffer.alloc(32)]))),
      { code: 'badMagic' }, `magicSize ${size}`);
  }
  assert.throws(() => new mpkg.MpkgReader(source(buildMpkg({ magic: 'ZZZZ0014', files: [{ name: 'a', data: 'a' }] }))), { code: 'badMagic' });
  assert.throws(() => new mpkg.MpkgReader(source(Buffer.concat([u32(8), Buffer.from('PKGM\u00010014'.slice(0, 8)), u32(1), Buffer.alloc(32)]))),
    { code: 'badMagic' }, 'non-printable magic');
  for (const nameLength of [0, 4097, 0xFFFFFFFF]) {
    const buf = Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(1), u32(nameLength), Buffer.alloc(40)]);
    assert.throws(() => new mpkg.MpkgReader(source(buf)), { code: 'badName' }, `nameLength ${nameLength}`);
  }
});

test('every truncation point of a valid package fails with a ContainerError', () => {
  const good = buildMpkg({ files: [{ name: 'a.bin', data: 'AAAAAAAA' }, { name: 'dir/b.bin', data: 'BBBB' }] });
  for (let cut = 0; cut < good.length; cut++) {
    assert.throws(() => new mpkg.MpkgReader(source(good.subarray(0, cut))), isContainerError, `cut at ${cut}`);
  }
  assert.throws(() => new mpkg.MpkgReader(source(good.subarray(0, good.length - 3))), { code: 'outOfBounds' });
});

test('random corruption never escapes as a non-container error or reads outside the file', () => {
  const good = buildMpkg({
    files: [{ name: 'project.json', data: '{"file":"scene.json"}' }, { name: 'scene.json', data: '{"objects":[]}' },
      { name: 'materials/x.tex', data: Buffer.alloc(64, 7) }],
  });
  const next = prng(20261010);
  let accepted = 0;
  for (let round = 0; round < 3000; round++) {
    const buf = Buffer.from(good);
    const flips = 1 + (next() % 4);
    for (let k = 0; k < flips; k++) {
      buf[next() % buf.length] = next() & 0xFF;
    }
    try {
      const reader = new mpkg.MpkgReader(source(buf));
      accepted += 1;
      for (const entry of reader.listEntries()) {
        assert.ok(entry.absoluteOffset >= reader.index.dataStart);
        assert.ok(entry.absoluteOffset + entry.dataSize <= buf.length);
        reader.readEntry(entry.name, 1 << 20);
      }
    } catch (error) {
      assert.ok(isContainerError(error), `round ${round}: ${error}`);
    }
  }
  assert.ok(accepted > 0, 'some mutations only touch payload bytes and stay valid');
});

test('offsets and sizes that overflow the file are rejected as out of bounds', () => {
  const offsetOverflow = Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(1), u32(1), Buffer.from('a'),
    u32(0xFFFFFFF0), u32(4)]);
  assert.throws(() => new mpkg.MpkgReader(source(offsetOverflow)), { code: 'outOfBounds' });
  const sizeOverflow = Buffer.concat([u32(8), Buffer.from('PKGM0014'), u32(1), u32(1), Buffer.from('a'),
    u32(0), u32(0xFFFFFFFF), Buffer.from('abcd')]);
  assert.throws(() => new mpkg.MpkgReader(source(sizeOverflow)), { code: 'outOfBounds' });
});

test('zero-length entries are judged deterministically regardless of directory order', () => {
  const files = [{ name: 'a.bin', data: 'AAAA', offset: 0 }, { name: 'empty.txt', data: '', offset: 0 }, { name: 'b.bin', data: 'BB', offset: 4 }];
  for (const order of [files, [...files].reverse(), [files[1], files[2], files[0]]]) {
    const reader = new mpkg.MpkgReader(source(buildMpkg({ files: order })));
    assert.equal(reader.index.profile, 'verified');
    assert.equal(reader.readEntry('empty.txt', 0).length, 0);
  }
});

test('lookups: exact, folded resolveEntry, readEntry limits and text decoding', () => {
  const reader = new mpkg.MpkgReader(source(buildMpkg({
    files: [{ name: 'Project.JSON', data: '\ufeff{"title":"标题"}' }, { name: 'bad.txt', rawName: undefined, data: Buffer.from([0xC3, 0x28]) }],
  })));
  assert.equal(reader.findEntry('project.json'), null, 'findEntry stays exact');
  assert.equal(reader.resolveEntry('project.json').name, 'Project.JSON');
  assert.equal(reader.readEntryText('Project.JSON', 1024), '{"title":"标题"}', 'BOM stripped, UTF-8 decoded');
  assert.throws(() => reader.readEntryText('bad.txt', 1024), { code: 'badText' });
  assert.throws(() => reader.readEntry('Project.JSON', Number.NaN), { code: 'invalidRange' });
  assert.throws(() => reader.readEntry('Project.JSON', -1), { code: 'invalidRange' });
  assert.throws(() => reader.readEntry('Project.JSON', 3), { code: 'entryTooLarge' });
  assert.throws(() => reader.readEntry('missing', 3), { code: 'entryNotFound' });
  const forged = { name: 'Project.JSON', dataOffset: 0, dataSize: 9999, absoluteOffset: 0 };
  assert.throws(() => reader.openEntryRange(forged, null), { code: 'entryNotFound' }, 'forged ranges are refused');
  // 改动 listEntries() 返回的对象不影响内部范围。
  const listed = reader.listEntries().find((e) => e.name === 'bad.txt');
  listed.absoluteOffset = 0;
  listed.dataSize = 8;
  assert.equal(reader.openRange('bad.txt').length, 2);
  assert.equal(reader.readEntry('bad.txt', 64).length, 2);
});

test('looksLikeMpkg only sniffs the header', () => {
  assert.equal(mpkg.looksLikeMpkg(source(buildMpkg({ files: [{ name: 'a', data: 'a' }] }))), true);
  assert.equal(mpkg.looksLikeMpkg(source(Buffer.from('PK\u0003\u0004 this is a zip file'))), false);
  assert.equal(mpkg.looksLikeMpkg(source(Buffer.alloc(4))), false);
  assert.equal(mpkg.looksLikeMpkg(source(Buffer.concat([u32(0xFFFFFFFF), Buffer.from('PKGM0014'), u32(1)]))), false);
});

// ───────────────────────────── VirtualFileRange ─────────────────────────────

test('VirtualFileRange readers keep independent positions and cannot read outside their entry', () => {
  const buf = buildMpkg({
    files: [{ name: 'video.mp4', data: 'VIDEOBYTES' }, { name: 'image.png', data: 'PNGDATA' }, { name: 'z.bin', data: 'ZZ' }],
  });
  const reader = new mpkg.MpkgReader(source(buf));
  const video = reader.openRange('video.mp4');
  const image = reader.openRange('image.png');
  const video2 = reader.openRange('video.mp4');
  assert.equal(bytesOf(video.read(5)), 'VIDEO');
  assert.equal(bytesOf(image.read(3)), 'PNG');
  assert.equal(bytesOf(video2.read(2)), 'VI', 'two readers of the same entry do not share a cursor');
  assert.equal(bytesOf(video.read(100)), 'BYTES', 'reads crossing the end are clipped at the entry boundary');
  assert.equal(video.remaining, 0);
  assert.equal(video.read(10).length, 0, 'reads at EOF return nothing');
  assert.equal(image.readAt(image.length, 4).length, 0, 'readAt(length) is EOF');
  assert.equal(image.readAt(image.length + 100, 4).length, 0, 'readAt past EOF never reaches the next entry');
  assert.equal(bytesOf(image.readAt(5, 100)), 'TA');
  assert.equal(bytesOf(image.readAt(0, 100)), 'PNGDATA', 'readAt does not move the cursor');
  assert.equal(image.position, 3);
  assert.throws(() => image.readAt(-1, 1), { code: 'invalidRange' });
  assert.throws(() => image.readAt(0, -1), { code: 'invalidRange' });
  assert.throws(() => image.readAt(0.5, 1), { code: 'invalidRange' });
  video.seek(0);
  assert.equal(bytesOf(video.read(5)), 'VIDEO');
  video.seek(video.length);
  assert.equal(video.read(1).length, 0);
  assert.throws(() => video.seek(video.length + 1), { code: 'seekOutOfRange' });
  assert.throws(() => video.seek(-1), { code: 'seekOutOfRange' });
  assert.throws(() => image.readExactAt(5, 3), { code: 'outOfBounds' });
  assert.throws(() => reader.openRange('missing.bin'), { code: 'entryNotFound' });
  assert.throws(() => reader.readEntry('video.mp4', 4), { code: 'entryTooLarge' });
});

test('bytes handed out by a range never expose the rest of the package buffer', () => {
  const buf = buildMpkg({ files: [{ name: 'a.bin', data: 'SECRET-A' }, { name: 'b.bin', data: 'PUBLIC' }] });
  const reader = new mpkg.MpkgReader(source(buf));
  const range = reader.openRange('b.bin');
  for (const view of [range.readAt(0, 6), range.read(3), reader.readEntry('b.bin', 64)]) {
    assert.equal(view.buffer.byteLength, view.length, 'the backing buffer is exactly the returned bytes');
    assert.ok(!Buffer.from(view.buffer).toString('latin1').includes('SECRET'));
  }
});

test('closing a range is idempotent, invokes the release hook once and blocks further reads', () => {
  const buf = buildMpkg({ files: [{ name: 'a.bin', data: 'AAAA' }] });
  const reader = new mpkg.MpkgReader(source(buf));
  let released = 0;
  const range = reader.openEntryRange(reader.findEntry('a.bin'), () => { released += 1; });
  assert.equal(bytesOf(range.read(2)), 'AA');
  range.close();
  range.close();
  assert.equal(released, 1);
  assert.equal(range.isClosed, true);
  assert.throws(() => range.read(1), { code: 'rangeClosed' });
  assert.throws(() => range.seek(0), { code: 'rangeClosed' });
});

test('RangeByteSource gives exact reads, refuses reads past the range and completes short reads', () => {
  const backing = new Uint8Array(Buffer.from('0123456789'));
  let calls = 0;
  const stingy = {
    length: backing.length,
    readAt(position, length) {
      calls += 1;
      return backing.slice(position, position + Math.min(length, 2));
    },
  };
  const range = new io.VirtualFileRange(stingy, 2, 6);
  const adapted = io.rangeAsByteSource(range);
  assert.equal(adapted.length, 6);
  assert.equal(bytesOf(adapted.readAt(1, 5)), '34567');
  assert.ok(calls >= 3, 'short reads are completed by repeated reads');
  assert.throws(() => adapted.readAt(4, 3), { code: 'outOfBounds' });
  assert.throws(() => new io.VirtualFileRange(stingy, 8, 3), { code: 'outOfBounds' });
});

// ───────────────────────────── LZ4 ─────────────────────────────

test('LZ4 block decoder handles literals, extended lengths and overlapping matches', () => {
  const literalOnly = Buffer.concat([Buffer.from([0xF0, 0x01]), Buffer.alloc(16, 0x41)]);
  assert.equal(bytesOf(lz4.lz4BlockDecode(new Uint8Array(literalOnly), 16)), 'A'.repeat(16));
  // 字面量长度正好 15：需要一个值为 0 的扩展字节。
  const literal15 = Buffer.concat([Buffer.from([0xF0, 0x00]), Buffer.alloc(15, 0x42)]);
  assert.equal(bytesOf(lz4.lz4BlockDecode(new Uint8Array(literal15), 15)), 'B'.repeat(15));
  // 字面量 15+255+5 = 275：多级扩展。
  const literal275 = Buffer.concat([Buffer.from([0xF0, 0xFF, 0x05]), Buffer.alloc(275, 0x43)]);
  assert.equal(lz4.lz4BlockDecode(new Uint8Array(literal275), 275).length, 275);
  // 'a' 字面量 + 偏移 1 的重叠匹配（长度 7）→ 8 个 'a'
  const overlap = Buffer.from([0x13, 0x61, 0x01, 0x00]);
  assert.equal(bytesOf(lz4.lz4BlockDecode(new Uint8Array(overlap), 8)), 'aaaaaaaa');
  // 'abc' + 偏移 3 的重叠匹配长度 4+15+10=29 → 'abc' 循环 32 字节，再跟 1 个字面量
  const extendedMatch = Buffer.from([0x3F, 0x61, 0x62, 0x63, 0x03, 0x00, 0x0A, 0x10, 0x7A]);
  assert.equal(bytesOf(lz4.lz4BlockDecode(new Uint8Array(extendedMatch), 33)), 'abc'.repeat(11).slice(0, 32) + 'z');
  // 非重叠匹配：'abcd' + 偏移 4 长度 4 → 'abcdabcd'
  const copyMatch = Buffer.from([0x40, 0x61, 0x62, 0x63, 0x64, 0x04, 0x00]);
  assert.equal(bytesOf(lz4.lz4BlockDecode(new Uint8Array(copyMatch), 8)), 'abcdabcd');
  assert.equal(lz4.lz4BlockDecode(new Uint8Array(0), 0).length, 0);
});

test('LZ4 block decoder rejects malicious streams without unbounded allocation', () => {
  const literalOnly = Buffer.concat([Buffer.from([0xF0, 0x01]), Buffer.alloc(16, 0x41)]);
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x13, 0x61, 0x00, 0x00]), 8), { code: 'badOffset' }, 'offset 0');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x13, 0x61, 0x02, 0x00]), 8), { code: 'badOffset' }, 'offset beyond produced');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x04, 0x01, 0x00]), 8), { code: 'badOffset' }, 'match before any output');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0xF0, 0xFF]), 300), { code: 'truncated' }, 'literal extension cut');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x50, 0x61]), 5), { code: 'truncated' }, 'literal run overruns input');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x1F, 0x61, 0x01, 0x00, 0xFF]), 300), { code: 'truncated' }, 'match extension cut');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x10, 0x61, 0x01]), 8), { code: 'truncated' }, 'offset cut');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array(literalOnly), 15), { code: 'overflow' });
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array([0x1F, 0x61, 0x01, 0x00, 0xFF, 0x10]), 100), { code: 'overflow' }, 'match beyond expected');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array(literalOnly), 17), { code: 'sizeMismatch' });
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array(4), 4 * 255 + 1000), { code: 'overflow' }, 'declared size beyond LZ4 expansion bound');
  assert.throws(() => lz4.lz4BlockDecode(new Uint8Array(4), lz4.LZ4_MAX_OUTPUT_BYTES + 1), { code: 'tooLarge' });
  for (const bad of [-1, 1.5, Number.NaN, Number.MAX_SAFE_INTEGER + 2]) {
    assert.throws(() => lz4.lz4BlockDecode(new Uint8Array(4), bad), { code: 'badSize' }, String(bad));
  }
});

test('LZ4 fuzz: random blocks only ever fail with container errors and never exceed the expected size', () => {
  const next = prng(4242);
  for (let round = 0; round < 4000; round++) {
    const length = 1 + (next() % 48);
    const block = new Uint8Array(length);
    for (let i = 0; i < length; i++) {
      block[i] = next() & 0xFF;
    }
    const expected = next() % 512;
    try {
      const out = lz4.lz4BlockDecode(block, expected);
      assert.equal(out.length, expected);
    } catch (error) {
      assert.ok(isContainerError(error), `round ${round}: ${error}`);
    }
  }
});

// ───────────────────────────── TEX ─────────────────────────────

/**
 * 合成 .tex：默认 TEXV0005 + TEXI0001 + TEXB0003；可覆盖各段以构造异常样本。
 * TEXB[5] 默认按样本规律：裸像素 0、LZ4 为 1。
 */
function buildTex(options) {
  const {
    signature = 'TEXV0005', texi = 'TEXI0001', texb = 'TEXB0003', formatId = 0, flags = 11,
    logical, physical, id = 0, storage = [2, 2], imageCount = 1, containerHint = 0xFFFFFFFF, levelCount = 1,
    compressionFlag, uncompressed, payload, trailer = Buffer.alloc(0),
  } = options;
  const [storageW, storageH] = storage;
  const bpp = formatId === 5 ? 1 : 4;
  const rawSize = uncompressed ?? storageW * storageH * bpp;
  const flag = compressionFlag ?? (payload.length === rawSize ? 0 : 1);
  const logicalSize = logical ?? storage;
  const physicalSize = physical ?? logicalSize;
  const bitmap = [imageCount, containerHint, levelCount, storageW, storageH, flag, rawSize, payload.length];
  return Buffer.concat([
    Buffer.from(`${signature}\0`, 'latin1'),
    Buffer.from(`${texi}\0`, 'latin1'),
    ...[formatId, flags, logicalSize[0], logicalSize[1], physicalSize[0], physicalSize[1], id].map(u32),
    Buffer.from(`${texb}\0`, 'latin1'),
    ...bitmap.map(u32),
    Buffer.from(payload),
    Buffer.from(trailer),
  ]);
}

/** 单个字面量序列的 LZ4 block（输出与输入相同）。 */
function lz4Literal(data) {
  const n = data.length;
  if (n < 15) {
    return Buffer.concat([Buffer.from([n << 4]), data]);
  }
  const ext = [];
  let rest = n - 15;
  while (rest >= 255) {
    ext.push(255);
    rest -= 255;
  }
  ext.push(rest);
  return Buffer.concat([Buffer.from([0xF0, ...ext]), data]);
}

/** 一个字面量 + 重叠匹配的 LZ4 block：输出为 length 个 value。 */
function lz4Run(value, length) {
  const matchLength = length - 1 - 4;
  const ext = [];
  let token = 0x10;
  if (matchLength >= 15) {
    token |= 0x0F;
    let rest = matchLength - 15;
    while (rest >= 255) {
      ext.push(255);
      rest -= 255;
    }
    ext.push(rest);
  } else {
    token |= matchLength;
  }
  return Buffer.from([token, value, 0x01, 0x00, ...ext]);
}

test('RGBA8 stored texture (TEXB[5]=0, compressed == uncompressed) returns its payload bytes', () => {
  const pixels = Buffer.from(Array.from({ length: 16 }, (_v, i) => i + 1));
  const buf = buildTex({ storage: [2, 2], payload: pixels });
  const desc = tex.parseTexDescriptor(source(buf));
  assert.equal(desc.formatName, 'RGBA8');
  assert.equal(desc.bytesPerPixel, 4);
  assert.equal(desc.stored, true);
  assert.equal(desc.compressionFlag, 0);
  assert.deepEqual(desc.warnings, []);
  assert.equal(bytesOf(tex.decodeTexPixels(source(buf), desc)), bytesOf(pixels));
});

test('R8 LZ4 texture decodes through the block decoder with one byte per pixel', () => {
  const buf = buildTex({ formatId: 5, flags: 0, storage: [4, 4], payload: lz4Run(0x7f, 16) });
  const desc = tex.parseTexDescriptor(source(buf));
  assert.equal(desc.formatName, 'R8');
  assert.equal(desc.bytesPerPixel, 1);
  assert.equal(desc.stored, false);
  assert.equal(desc.compressionFlag, 1);
  assert.equal(bytesOf(tex.decodeTexPixels(source(buf), desc)), '\x7f'.repeat(16));
  // 同样长度按 RGBA8 声明（格式 0）时，uncompressed 必须是 4×4×4，不能按长度猜成 R8。
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ formatId: 0, storage: [4, 4], uncompressed: 16, payload: lz4Run(1, 16) }))),
    { code: 'sizeMismatch' });
});

test('earth 1037→1040 and overlay 1920×1281→1284 regressions: storage size drives allocation, logical size is kept', () => {
  const earth = buildTex({ formatId: 5, flags: 2, logical: [1037, 1037], storage: [1040, 1040], payload: lz4Run(9, 1040 * 1040) });
  const earthDesc = tex.parseTexDescriptor(source(earth));
  assert.equal(earthDesc.logicalWidth, 1037);
  assert.equal(earthDesc.physicalHeight, 1037);
  assert.equal(earthDesc.storageWidth, 1040);
  assert.equal(earthDesc.uncompressedSize, 1040 * 1040);
  assert.equal(tex.decodeTexPixels(source(earth), earthDesc).length, 1040 * 1040);
  // 按逻辑尺寸声明 uncompressed（1037²）必须被拒绝，而不是越界写或静默截断。
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ formatId: 5, logical: [1037, 1037], storage: [1040, 1040],
    uncompressed: 1037 * 1037, payload: lz4Run(9, 1037 * 1037) }))), { code: 'sizeMismatch' });

  const overlayPixels = Buffer.alloc(1920 * 1284, 3);
  const overlay = buildTex({ formatId: 5, flags: 10, logical: [1920, 1281], storage: [1920, 1284], payload: overlayPixels });
  const overlayDesc = tex.parseTexDescriptor(source(overlay));
  assert.equal(overlayDesc.logicalHeight, 1281);
  assert.equal(overlayDesc.storageHeight, 1284);
  assert.equal(overlayDesc.stored, true);
  assert.equal(tex.decodeTexPixels(source(overlay), overlayDesc).length, 1920 * 1284);

  // deep_space 类：存储尺寸小于逻辑尺寸（960×540 vs 1920×1080），同样按存储尺寸解码。
  const reduced = buildTex({ formatId: 5, logical: [1920, 1080], storage: [96, 54], payload: lz4Run(1, 96 * 54) });
  assert.equal(tex.decodeTexPixels(source(reduced), tex.parseTexDescriptor(source(reduced))).length, 96 * 54);
});

test('TEXB[5] must agree with the stored/LZ4 branch; other TEXB constants are refused as variants', () => {
  const pixels = Buffer.alloc(16, 1);
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, compressionFlag: 1 }))),
    { code: 'unsupportedVariant:lz4Flag:1' }, 'flag says LZ4 but sizes are equal');
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: lz4Literal(pixels), compressionFlag: 0 }))),
    { code: 'unsupportedVariant:lz4Flag:0' }, 'flag says stored but sizes differ');
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, compressionFlag: 2 }))),
    { code: 'unsupportedVariant:lz4Flag:2' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, imageCount: 2 }))),
    { code: 'unsupportedVariant:imageCount:2' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, containerHint: 0 }))),
    { code: 'unsupportedVariant:containerHint:0' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, levelCount: 7 }))),
    { code: 'unsupportedVariant:levelCount:7' }, 'multi-level (mip-like) textures are not treated as single images');
});

test('unsupported section versions and formats are reported as variants; malformed headers as badMagic', () => {
  const payload = Buffer.alloc(16, 1);
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ texb: 'TEXB0004', payload }))), { code: 'unsupportedVariant:TEXB0004' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ texb: 'TEXB0002', payload }))), { code: 'unsupportedVariant:TEXB0002' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ texi: 'TEXI0002', payload }))), { code: 'unsupportedVariant:TEXI0002' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ signature: 'TEXV0006', payload }))), { code: 'unsupportedVariant:TEXV0006' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ formatId: 9, payload }))), { code: 'unsupportedFormat:9' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ formatId: 8, payload }))), { code: 'unsupportedFormat:8' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ texb: 'TEXBxx03', payload }))), { code: 'badMagic' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ texi: 'XXXX0001', payload }))), { code: 'badMagic' });
});

test('sections are read at fixed offsets: a fake TEXI/TEXB inside the payload is never picked up', () => {
  // 在 TEXI 前插入 4 字节：按固定偏移读取得到错误段头 → badMagic；原型的 raw.find 会找到后移的段并误判为有效。
  const good = buildTex({ storage: [2, 2], payload: Buffer.alloc(16, 5) });
  const shifted = Buffer.concat([good.subarray(0, 9), Buffer.from('JUNK'), good.subarray(9)]);
  assert.throws(() => tex.parseTexDescriptor(source(shifted)), { code: 'badMagic' });
  // 载荷里含有伪段头字节，也只是像素数据。
  const fake = Buffer.from('TEXI0001\0TEXB000', 'latin1');
  assert.equal(fake.length, 16);
  const withFake = buildTex({ storage: [2, 2], payload: fake });
  assert.equal(bytesOf(tex.decodeTexPixels(source(withFake), tex.parseTexDescriptor(source(withFake)))), bytesOf(fake));
});

test('flags are kept verbatim; unobserved flags and TEXS trailers are surfaced as warnings, junk trailers refused', () => {
  const pixels = Buffer.alloc(16, 2);
  const odd = tex.parseTexDescriptor(source(buildTex({ flags: 99, payload: pixels })));
  assert.equal(odd.flags, 99);
  assert.deepEqual(odd.warnings, ['unobservedFlags:99']);
  for (const flags of tex.TEX_OBSERVED_FLAGS) {
    assert.deepEqual(tex.parseTexDescriptor(source(buildTex({ flags, payload: pixels }))).warnings, []);
  }
  const frames = Buffer.concat([Buffer.from('TEXS0003\0', 'latin1'), u32(2), u32(24), u32(24), Buffer.alloc(64)]);
  const sprite = buildTex({ flags: 15, payload: pixels, trailer: frames });
  const spriteDesc = tex.parseTexDescriptor(source(sprite));
  assert.equal(spriteDesc.trailerMagic, 'TEXS0003');
  assert.equal(spriteDesc.trailerLength, frames.length);
  assert.deepEqual(spriteDesc.warnings, ['unparsedTrailer:TEXS0003']);
  assert.equal(bytesOf(tex.decodeTexPixels(source(sprite), spriteDesc)), bytesOf(pixels));
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, trailer: Buffer.from('garbage!!') }))),
    { code: 'unsupportedVariant:trailingBytes' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ payload: pixels, trailer: Buffer.from('TEXS') }))),
    { code: 'unsupportedVariant:trailingBytes' });
});

test('dimension and payload inconsistencies fail before any pixel is produced', () => {
  const payload = Buffer.alloc(16, 1);
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ uncompressed: 15, payload, compressionFlag: 1 }))), { code: 'sizeMismatch' });
  const short = buildTex({ storage: [2, 2], payload });
  assert.throws(() => tex.parseTexDescriptor(source(short.subarray(0, short.length - 4))), { code: 'truncated' });
  for (let cut = 0; cut < 87; cut++) {
    assert.throws(() => tex.parseTexDescriptor(source(short.subarray(0, cut))), isContainerError, `cut ${cut}`);
  }
  assert.throws(() => tex.parseTexDescriptor(source(Buffer.from('not a texture at all, really'))), { code: 'badMagic' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ storage: [0, 2], uncompressed: 0, payload }))), { code: 'badDimensions' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ storage: [16385, 1], payload }))), { code: 'badDimensions' });
  assert.throws(() => tex.parseTexDescriptor(source(buildTex({ storage: [16384, 16384], payload }))), { code: 'tooLarge' });
  const corrupt = buildTex({ formatId: 5, storage: [4, 4], payload: Buffer.from([0x13, 0x61, 0x09, 0x00]) });
  const corruptDesc = tex.parseTexDescriptor(source(corrupt));
  assert.throws(() => tex.decodeTexPixels(source(corrupt), corruptDesc), { code: 'badOffset' });
});

test('a texture stored inside an MPKG is parsed through its range without seeing neighbours', () => {
  const pixels = Buffer.alloc(16, 0x33);
  const texture = buildTex({ storage: [2, 2], payload: pixels });
  const buf = buildMpkg({ files: [{ name: 'materials/a.tex', data: texture }, { name: 'after.bin', data: 'NEIGHBOUR' }] });
  const reader = new mpkg.MpkgReader(source(buf));
  const range = reader.openRange('materials/a.tex');
  const adapted = io.rangeAsByteSource(range);
  const desc = tex.parseTexDescriptor(adapted);
  assert.equal(desc.trailerLength, 0, 'the neighbour entry is not seen as trailing data');
  assert.equal(bytesOf(tex.decodeTexPixels(adapted, desc)), bytesOf(pixels));
});
