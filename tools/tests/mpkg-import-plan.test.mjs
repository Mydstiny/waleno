import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

// .mpkg 导入规划：用真实 MpkgReader（类型擦除后加载）校验索引，再交给解析器的纯函数 planMpkgImport。
// 平台侧的分块提取与 RDB 写入无法在 Node 中运行，只做接线检查。
const etsRoot = new URL('../../entry/src/main/ets/', import.meta.url);
const { MpkgReader, decodeUtf8Strict } = await loadEtsModule(new URL('services/content/MpkgReader.ets', etsRoot).pathname);
const { ArrayByteSource } = await loadEtsModule(new URL('services/content/ContainerIo.ets', etsRoot).pathname);
const { planMpkgImport } = await loadEtsModule(new URL('services/WallpaperProjectResolver.ets', etsRoot).pathname);

const encoder = new TextEncoder();
const u32 = (value) => {
  const out = new Uint8Array(4);
  new DataView(out.buffer).setUint32(0, value, true);
  return out;
};

/** 按资料布局合成 .mpkg：目录写 dataOffset（相对 dataStart），payload 可按 payloadOrder 重排，证明不依赖目录顺序。 */
function makeMpkg(entries, { magic = 'PKGM0014', payloadOrder } = {}) {
  const order = payloadOrder ?? entries.map((_e, i) => i);
  const payloads = entries.map((e) => (typeof e.data === 'string' ? encoder.encode(e.data) : e.data));
  const offsets = new Array(entries.length);
  let cursor = 0;
  for (const index of order) {
    offsets[index] = cursor;
    cursor += payloads[index].length;
  }
  const parts = [u32(magic.length), encoder.encode(magic), u32(entries.length)];
  entries.forEach((e, i) => {
    const name = encoder.encode(e.name);
    parts.push(u32(name.length), name, u32(offsets[i]), u32(payloads[i].length));
  });
  for (const index of order) {
    parts.push(payloads[index]);
  }
  const total = parts.reduce((n, p) => n + p.length, 0);
  const bytes = new Uint8Array(total);
  let pos = 0;
  for (const p of parts) {
    bytes.set(p, pos);
    pos += p.length;
  }
  return bytes;
}

/** 与 LocalWallpaperStore.importMpkgCopy 相同的读取器构造方式。 */
function planFor(bytes) {
  const reader = new MpkgReader(new ArrayByteSource(bytes));
  const inspector = {
    readText: (path, maxBytes) => decodeUtf8Strict(reader.readEntry(path, maxBytes)),
    readHead: (path, maxBytes) => reader.openRange(path).readAt(0, maxBytes),
  };
  return { reader, plan: planMpkgImport(reader.listEntries().map((e) => e.name), reader.index.profile, inspector) };
}

const MP4 = Uint8Array.from([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d, 1, 2, 3, 4]);
const WE_SCENE = '{"camera":{"eye":"0 0 0"},"general":{},"objects":[{"model":"models/a.mdl"}]}';

test('an mpkg video project extracts only the declared media entry, never the whole package (T18)', () => {
  const bytes = makeMpkg([
    { name: 'preview.jpg', data: 'JPEGDATA' },
    { name: 'big_other.mp4', data: MP4 },
    { name: 'project.json', data: '{"type":"Video","file":"media/clip.mp4","title":"Clip"}' },
    { name: 'media/clip.mp4', data: MP4 },
  ], { payloadOrder: [3, 2, 1, 0] });
  const { reader, plan } = planFor(bytes);
  assert.equal(plan.action, 'extract');
  assert.equal(plan.kind, 'video');
  assert.equal(plan.status, 'ready');
  assert.equal(plan.typeSource, 'mpkg-extracted');
  assert.equal(plan.entryPath, 'media/clip.mp4');
  // 目录与 payload 顺序不同，读取仍按 dataStart + dataOffset 定位到正确字节。
  assert.deepEqual(reader.readEntry(plan.entryPath, 1024), MP4);
});

test('mpkg scenes keep the package for the scene renderer and are never claimed as full support (techno.json without type)', () => {
  const { plan } = planFor(makeMpkg([
    { name: 'project.json', data: '{"file":"techno.json","general":{"properties":{}},"preview":"preview.jpg"}' },
    { name: 'techno.json', data: WE_SCENE },
    { name: 'preview.jpg', data: 'JPEG' },
  ], { magic: 'PKGM0012' }));
  assert.equal(plan.action, 'register');
  assert.equal(plan.kind, 'scene');
  assert.equal(plan.status, 'readyWithLimitations');
  assert.equal(plan.typeSource, 'inspected');
  assert.equal(plan.entryPath, 'techno.json');
});

test('mpkg web projects need full materialization and are not handed to the sandbox as a package', () => {
  const { plan } = planFor(makeMpkg([
    { name: 'project.json', data: '{"type":"web","file":"index.html"}' },
    { name: 'index.html', data: '<html></html>' },
  ]));
  assert.equal(plan.action, 'register');
  assert.equal(plan.kind, 'web');
  assert.equal(plan.status, 'requiresConversion');
});

test('broken or unknown mpkg content is kept with a diagnostic status and never typed as media', () => {
  const fakeVideo = planFor(makeMpkg([
    { name: 'project.json', data: '{"type":"video","file":"v.mp4"}' },
    { name: 'v.mp4', data: 'not a video at all' },
  ])).plan;
  assert.equal(fakeVideo.action, 'register');
  assert.equal(fakeVideo.status, 'corrupt');
  assert.equal(fakeVideo.kind, 'unsupported');

  const noManifest = planFor(makeMpkg([{ name: 'clip.mp4', data: MP4 }, { name: 'preview.jpg', data: 'J' }])).plan;
  assert.equal(noManifest.status, 'invalidManifest');
  assert.equal(noManifest.kind, 'unsupported');

  const exe = planFor(makeMpkg([
    { name: 'project.json', data: '{"type":"application","file":"run.exe"}' },
    { name: 'run.exe', data: 'MZ' },
  ])).plan;
  assert.equal(exe.status, 'unsupportedFeature');
  assert.equal(exe.kind, 'unsupported');

  const badJson = planFor(makeMpkg([{ name: 'project.json', data: '{oops' }])).plan;
  assert.equal(badJson.status, 'invalidManifest');
});

test('unknown container versions are bounded-read only and downgrade ready to readyWithLimitations', () => {
  const { reader, plan } = planFor(makeMpkg([
    { name: 'project.json', data: '{"type":"video","file":"a.mp4"}' },
    { name: 'a.mp4', data: MP4 },
  ], { magic: 'PKGM0020' }));
  assert.equal(reader.index.profile, 'unknownVersion');
  assert.equal(plan.action, 'extract');
  assert.equal(plan.status, 'readyWithLimitations');
});

test('a corrupt mpkg index is rejected before project.json is read', () => {
  const bytes = makeMpkg([{ name: 'project.json', data: '{"type":"video","file":"a.mp4"}' }, { name: 'a.mp4', data: MP4 }]);
  assert.throws(() => planFor(bytes.subarray(0, bytes.length - 3)));
  assert.throws(() => planFor(makeMpkg([{ name: '../escape.mp4', data: MP4 }])));
});

test('local import routes .mpkg through the verified reader before registering', () => {
  const store = readFileSync(new URL('services/LocalWallpaperStore.ets', etsRoot), 'utf8');
  // 调用方只判断 null，.mpkg 返回占位类型后进入 importPickedWallpaper。
  assert.match(store, /if \(isMpkgFileName\(fileName\)\) \{\n    return WallpaperType\.UNKNOWN;/);
  assert.match(store, /return await importMpkgCopy\(destinationPath, fileName, sourceStat\.size, resourceSource\);/);
  assert.match(store, /reader = new MpkgReader\(new FdByteSource\(file\.fd, mpkgBytes\)\);/);
  assert.match(store, /return \{ reader: mpkg, plan: planMpkgImport\(names, mpkg\.index\.profile, inspector\) \};/);
  // 提取不设 512 MB 人为上限，按安全正整数与设备剩余空间校验，分块写入 .part 后再改名，失败删除自己的临时文件。
  assert.doesNotMatch(store, /MPKG_MAX_EXTRACT_BYTES/);
  assert.match(store, /!Number\.isSafeInteger\(entry\.dataSize\) \|\| entry\.dataSize <= 0/);
  assert.match(store, /if \(resourceSource !== WallpaperResourceSource\.LOCAL_IMPORT\)/);
  assert.match(store, /await ensureLocalWallpaperCapacity\(entry\.dataSize\);/);
  assert.match(store, /claimLocalWallpaperDiskSpace\(entry\.dataSize \+ peakExtraBytes, \(\): number => fileSizeOrZero\(partPath\)\);/);
  assert.match(store, /await copyRangeToFile\(mpkg\.openRange\(entry\.name\), partPath, entry\.dataSize\);/);
  // 纯媒体包提取后删除原包；场景导出视频的包保留原包（将来的场景运行时）。
  assert.match(store, /sourcePackagePath: plan\.keepPackage \? mpkgPath : '',/);
  assert.match(store, /if \(!plan\.keepPackage\) \{[\s\S]*?await removeOwnedFile\(mpkgPath\);/);
  // 清单标题作显示名，包内预览图作缩略图。
  assert.match(store, /fileName: displayNameFor\(plan\.title, baseName, extension\),/);
  assert.match(store, /previewPath = await extractMpkgPreview\(opened\.reader, plan\.previewPath, mediaPath\);/);
  // 显式删除可以清理原包；浏览时发现派生物缺失会保留原包。
  assert.match(store, /await removeOwnedFile\(sourcePackagePath\);/);
  assert.match(store, /item\.compatStatus = 'missingLocalFile'/);
});

test('official scene packages exported as video play the video and keep the package', async () => {
  const names = ['project.json', 'scene.json', 'wallpaper.mp4', 'preview.gif'];
  const manifest = JSON.stringify({ file: 'wallpaper.mp4', preview: 'preview.gif', title: 'Razer Bedroom', type: 'scene' });
  const inspector = {
    readText: (path) => {
      if (path === 'project.json') return manifest;
      if (path === 'scene.json') return JSON.stringify({ camera: {}, general: {}, objects: [] });
      throw new Error('not text');
    },
    readHead: () => new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]),
  };
  const plan = planMpkgImport(names, 'verified', inspector);
  assert.equal(plan.action, 'extract');
  assert.equal(plan.kind, 'video');
  assert.equal(plan.status, 'readyWithLimitations');
  assert.equal(plan.typeSource, 'mpkg-scene-video');
  assert.equal(plan.entryPath, 'wallpaper.mp4');
  assert.equal(plan.title, 'Razer Bedroom');
  assert.equal(plan.previewPath, 'preview.gif');
  assert.equal(plan.keepPackage, true);
});

test('plain video packages use the manifest title and preview and drop the package after extraction', async () => {
  const names = ['project.json', '米塔.mp4', 'preview.gif'];
  const manifest = JSON.stringify({ file: '米塔.mp4', preview: 'preview.gif', title: '米塔', type: 'video' });
  const inspector = {
    readText: (path) => { if (path === 'project.json') return manifest; throw new Error('not text'); },
    readHead: () => new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]),
  };
  const plan = planMpkgImport(names, 'verified', inspector);
  assert.equal(plan.action, 'extract');
  assert.equal(plan.kind, 'video');
  assert.equal(plan.title, '米塔');
  assert.equal(plan.previewPath, 'preview.gif');
  assert.equal(plan.keepPackage, false);
});
