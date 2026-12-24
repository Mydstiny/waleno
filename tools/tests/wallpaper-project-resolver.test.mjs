import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

// 解析器是纯函数模块，直接做类型擦除后加载，验证真实行为而不是源码字面量。
const source = readFileSync(
  new URL('../../entry/src/main/ets/services/WallpaperProjectResolver.ets', import.meta.url),
  'utf8',
);
const resolver = await import(
  `data:text/javascript;base64,${Buffer.from(stripTypeScriptTypes(source)).toString('base64')}`
);
const {
  chooseProjectManifest,
  inspectMediaKind,
  normalizeProjectRelativePath,
  parseProjectManifest,
  resolveLegacyEntry,
  resolvePackageEntry,
  resolveProjectEntry,
  isSceneDescriptionName,
} = resolver;

const manifestOf = (json) => {
  const parsed = parseProjectManifest(json);
  assert.equal(parsed.ok, true, parsed.errorMessage);
  return parsed.manifest;
};

test('project.json is a manifest, not a Scene, and scene.json stays recognisable', () => {
  assert.equal(inspectMediaKind('project.json'), null);
  assert.equal(inspectMediaKind('PROJECT.JSON'), null);
  assert.equal(inspectMediaKind('bg.scene.json'), 'scene');
  // 单文件导入仍按旧扩展名规则；包内的裸 scene.json 由 isSceneDescriptionName 识别，不会丢失。
  assert.equal(inspectMediaKind('scene.json'), null);
  assert.equal(isSceneDescriptionName('scene.json'), true);
  assert.equal(isSceneDescriptionName('sub/Bg.Scene.Json'), true);
  assert.equal(isSceneDescriptionName('project.json'), false);
  assert.equal(inspectMediaKind('clip.MP4'), 'video');
  assert.equal(inspectMediaKind('index.HTML'), 'web');
  assert.equal(inspectMediaKind('cover.webp'), 'image');
  assert.equal(inspectMediaKind('app.exe'), null);
});

test('manifest parsing tolerates BOM and rejects non-object or oversized input', () => {
  const withBom = parseProjectManifest('\uFEFF{"type":"Video","file":"a.mp4"}');
  assert.equal(withBom.ok, true);
  assert.equal(withBom.manifest.declaredType, 'Video');
  assert.equal(parseProjectManifest('[1,2]').ok, false);
  assert.equal(parseProjectManifest('"text"').ok, false);
  assert.equal(parseProjectManifest('{broken').ok, false);
  assert.equal(parseProjectManifest('x'.repeat(512 * 1024 + 1)).ok, false);
});

test('declared entry paths stay inside the package root', () => {
  assert.equal(normalizeProjectRelativePath('video.mp4'), 'video.mp4');
  assert.equal(normalizeProjectRelativePath('./a/./b.mp4'), 'a/b.mp4');
  assert.equal(normalizeProjectRelativePath('scenes\\x.json'), 'scenes/x.json');
  for (const bad of ['', '/etc/passwd', 'C:/x.mp4', 'a/../b.mp4', '../../x', '\\\\server\\share\\a.mp4', 'a\u0000.mp4', 'a//b.mp4']) {
    assert.equal(normalizeProjectRelativePath(bad), '', `should reject ${JSON.stringify(bad)}`);
  }
});

test('declared video resolves the declared file, not the largest or first media file', () => {
  const manifest = manifestOf('{"type":"video","file":"main.mp4"}');
  const paths = ['preview.jpg', 'a_big_other.mp4', 'main.mp4'];
  const result = resolveProjectEntry(manifest, paths);
  assert.equal(result.kind, 'video');
  assert.equal(result.typeSource, 'declared');
  assert.equal(result.status, 'ready');
  assert.equal(result.entryPath, 'main.mp4');
});

test('declared entry matches case-insensitively but reports the real package path', () => {
  const result = resolveProjectEntry(manifestOf('{"type":"video","file":"Movie.MP4"}'), ['movie.mp4']);
  assert.equal(result.status, 'ready');
  assert.equal(result.entryPath, 'movie.mp4');
});

test('a declared video whose file is missing or of the wrong format is not ready', () => {
  const missing = resolveProjectEntry(manifestOf('{"type":"video","file":"gone.mp4"}'), ['other.mp4']);
  assert.equal(missing.status, 'missingAssets');
  assert.equal(missing.entryPath, '');

  const wrong = resolveProjectEntry(manifestOf('{"type":"video","file":"clip.jpg"}'), ['clip.jpg']);
  assert.equal(wrong.status, 'unsupportedFormat');
  assert.equal(wrong.entryPath, '');
});

test('a declared web package needs its HTML entry', () => {
  const ready = resolveProjectEntry(manifestOf('{"type":"web","file":"index.html"}'), ['index.html', 'app.js']);
  assert.equal(ready.kind, 'web');
  assert.equal(ready.status, 'ready');
  assert.equal(resolveProjectEntry(manifestOf('{"type":"web","file":"main.mp4"}'), ['main.mp4']).status, 'unsupportedFormat');
});

test('scene.pkg goes to the scene renderer with limitations, never to the video player', () => {
  const result = resolveProjectEntry(manifestOf('{"type":"scene","file":"scene.pkg"}'), ['scene.pkg']);
  assert.equal(result.kind, 'scene');
  assert.equal(result.status, 'readyWithLimitations');
  assert.equal(result.entryPath, 'scene.pkg');
  // 桌面版清单声明 scene.json，内容却在同目录的 scene.pkg 里。
  const desktop = resolveProjectEntry(manifestOf('{"type":"scene","file":"scene.json"}'), ['project.json', 'scene.pkg', 'preview.gif']);
  assert.equal(desktop.entryPath, 'scene.pkg');
  assert.equal(desktop.kind, 'scene');
  assert.equal(resolveProjectEntry(manifestOf('{"type":"scene","file":"scene.json"}'), ['preview.gif']).status, 'missingAssets');
  assert.equal(resolveLegacyEntry(['scene.pkg', 'preview.jpg']).entryPath, 'scene.pkg');
});

test('a declared scene json is only basic-preview ready, never full support', () => {
  const result = resolveProjectEntry(manifestOf('{"type":"scene","file":"scene.json"}'), ['scene.json']);
  assert.equal(result.kind, 'scene');
  assert.equal(result.status, 'readyWithLimitations');
  assert.equal(result.entryPath, 'scene.json');
});

test('application, unknown and path-escaping declarations are rejected', () => {
  assert.equal(resolveProjectEntry(manifestOf('{"type":"application","file":"run.exe"}'), ['run.exe']).status, 'unsupportedFeature');
  assert.equal(resolveProjectEntry(manifestOf('{"type":"Hologram","file":"x.mp4"}'), ['x.mp4']).status, 'unsupportedFeature');
  const escaping = resolveProjectEntry(manifestOf('{"type":"video","file":"../../secret.mp4"}'), ['secret.mp4']);
  assert.equal(escaping.status, 'invalidManifest');
});

test('undeclared type falls back to the declared file extension only', () => {
  const result = resolveProjectEntry(manifestOf('{"file":"clip.mp4"}'), ['clip.mp4']);
  assert.equal(result.kind, 'video');
  assert.equal(result.typeSource, 'inspected');
  assert.equal(result.status, 'ready');
});

test('legacy packages without a manifest use a fixed priority', () => {
  const withIndex = resolveLegacyEntry(['b.mp4', 'index.html']);
  assert.equal(withIndex.kind, 'web');
  assert.equal(withIndex.typeSource, 'legacy-fallback');
  assert.equal(withIndex.entryPath, 'index.html');

  // 两个同层视频不再按文件名排序选第一个（T06），而是报告歧义。
  const videosOnly = resolveLegacyEntry(['c.mp4', 'b.mp4']);
  assert.equal(videosOnly.status, 'ambiguousProject');
  assert.equal(videosOnly.entryPath, '');
  assert.equal(resolveLegacyEntry(['deep/c.mp4', 'b.mp4']).entryPath, 'b.mp4');

  const sceneJson = resolveLegacyEntry(['index.html', 'x.scene.json']);
  assert.equal(sceneJson.kind, 'scene');
  assert.equal(sceneJson.status, 'readyWithLimitations');

  assert.equal(resolveLegacyEntry(['readme.txt']).status, 'unsupportedFormat');
});

test('chooseProjectManifest picks the unique shallowest manifest and reports ties', () => {
  const nested = chooseProjectManifest(['pkg/deep/project.json', 'project.json', 'pkg/a.mp4']);
  assert.equal(nested.path, 'project.json');
  assert.equal(nested.ambiguous, false);

  const tie = chooseProjectManifest(['a/project.json', 'b/project.json']);
  assert.equal(tie.ambiguous, true);
  assert.deepEqual(tie.candidates, ['a/project.json', 'b/project.json']);
  assert.equal(chooseProjectManifest(['x.mp4']).path, '');
});

test('resolvePackageEntry rebases the entry onto the package root', () => {
  let readFrom = '';
  const result = resolvePackageEntry(
    ['pkg/project.json', 'pkg/v.mp4', 'other/v.mp4'],
    (manifestPath) => {
      readFrom = manifestPath;
      return '{"type":"video","file":"v.mp4"}';
    },
  );
  assert.equal(readFrom, 'pkg/project.json');
  assert.equal(result.status, 'ready');
  assert.equal(result.entryPath, 'pkg/v.mp4');
});

test('an ambiguous package never reads a manifest and asks for a choice', () => {
  let reads = 0;
  const result = resolvePackageEntry(['a/project.json', 'b/project.json'], () => {
    reads += 1;
    return '{}';
  });
  assert.equal(reads, 0);
  assert.equal(result.status, 'ambiguousProject');
  assert.equal(result.entryPath, '');
});

test('a broken manifest is invalid rather than silently guessed', () => {
  const result = resolvePackageEntry(['project.json', 'clip.mp4'], () => '{not json');
  assert.equal(result.status, 'invalidManifest');
  assert.equal(result.entryPath, '');
});

// 存储与下载链路无法在 Node 中运行，这里只校验接线：迁移在启动时执行，新列随记录写入。
test('store and download service are wired to the resolver and the legacy migration', () => {
  const store = readFileSync(
    new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
    'utf8',
  );
  const service = readFileSync(
    new URL('../../entry/src/main/ets/services/WorkshopDownloadService.ets', import.meta.url),
    'utf8',
  );
  // 初始化只执行一次：并发调用共享同一个 Promise，迁移完成后才发布 store。
  assert.match(store, /rdbStorePromise = openStore\(\);/);
  assert.match(store, /await migrateLegacyProjectRecords\(store\);\n[\s\S]*?rdbStore = store;/);
  assert.match(store, /ADD COLUMN compat_status TEXT NOT NULL DEFAULT 'uninspected'/);
  assert.match(store, /ADD COLUMN source_package_path TEXT NOT NULL DEFAULT ''/);
  assert.match(store, /'compat_status': item\.compatStatus \?\? 'ready',/);
  // 迁移逐条规划，孤立清单不会拿整个壁纸目录当项目根。
  assert.match(store, /planLegacyRecordMigration\(row\.filePath, row\.fileName, root\)/);
  assert.doesNotMatch(store, /lower\(file_name\) <> 'project\.json'/);
  assert.match(store, /compatStatus: readOptionalString\(resultSet, 'compat_status', 'uninspected'\)/);
  assert.match(service, /resolvePackageEntry\(listing\.paths,/);
  assert.match(service, /createDirectoryInspector\(directory\)/);
  assert.match(service, /compatStatus: mainFile\.compatStatus,/);
  assert.match(service, /isPlayableCompatStatus\(resolution\.status\)/);
  assert.doesNotMatch(service, /mainFileRank|findExtractedMainFile|classifyLocalWallpaperFile/);
  // 解包先进入暂存目录，验证后才替换正式目录；失败只清理暂存目录。
  assert.match(service, /\.staging_workshop_\$\{workshopId\}_/);
  assert.match(service, /await replaceDirectory\(extractionDirectory, committedDirectory, wallpaperDirectory, workshopId\);/);
  assert.doesNotMatch(service, /await fileIo\.rmdir\(committedDirectory\)/);
  assert.match(service, /upsertPackageEntryRecord\(\{/);
});

// ---- 审阅补充：按实际内容判定入口（计划第05节、T03/T04/T06/T07/T08） ----

/** 内存读取器：按包内相对路径返回文本/字节，并记录读取过的路径。 */
const memoryInspector = (files) => {
  const reads = [];
  const bytesOf = (path) => {
    reads.push(path);
    if (!(path in files)) throw new Error(`missing ${path}`);
    const value = files[path];
    return typeof value === 'string' ? new TextEncoder().encode(value) : value;
  };
  return {
    reads,
    readText: (path, maxBytes) => {
      const bytes = bytesOf(path);
      if (bytes.length > maxBytes) throw new Error('too large');
      return new TextDecoder().decode(bytes);
    },
    readHead: (path, maxBytes) => bytesOf(path).subarray(0, maxBytes),
  };
};
const MP4_HEAD = Uint8Array.from([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]);
const WE_SCENE = '{"camera":{"eye":"0 0 0"},"general":{"clearcolor":"0 0 0"},"objects":[{"model":"m.mdl"}]}';
const TECHNO_MANIFEST = '{"file":"techno.json","general":{"properties":{"schemecolor":{"type":"color","value":"0 0 1"}}},"preview":"preview.jpg","title":"Techno"}';

test('a manifest without type resolves file="techno.json" by its real scene structure', () => {
  const files = { 'project.json': TECHNO_MANIFEST, 'techno.json': WE_SCENE, 'preview.jpg': 'x' };
  const inspector = memoryInspector(files);
  const result = resolvePackageEntry(Object.keys(files), (p) => files[p], inspector);
  assert.equal(result.kind, 'scene');
  assert.equal(result.typeSource, 'inspected');
  assert.equal(result.status, 'readyWithLimitations');
  assert.equal(result.entryPath, 'techno.json');
  assert.ok(inspector.reads.includes('techno.json'));
  // general.properties 是作者属性，不是场景 objects：清单本身不是场景描述。
  assert.equal(resolver.inspectSceneDescription(TECHNO_MANIFEST).kind, 'none');
});

test('a typeless manifest pointing at a non-scene JSON or at itself is not a scene', () => {
  const files = { 'project.json': '{"file":"config.json"}', 'config.json': '{"speed":1}' };
  const result = resolvePackageEntry(Object.keys(files), (p) => files[p], memoryInspector(files));
  assert.equal(result.status, 'unsupportedFormat');
  assert.equal(result.entryPath, '');

  const self = { 'project.json': '{"type":"scene","file":"project.json"}' };
  const selfResult = resolvePackageEntry(Object.keys(self), (p) => self[p], memoryInspector(self));
  assert.equal(selfResult.status, 'invalidManifest');
  assert.equal(selfResult.entryPath, '');
});

test('declared scene.json must contain objects; empty JSON is not wrapped as a successful scene (T07)', () => {
  const files = { 'project.json': '{"type":"scene","file":"scene.json"}', 'scene.json': '{}' };
  const result = resolvePackageEntry(Object.keys(files), (p) => files[p], memoryInspector(files));
  assert.equal(result.kind, 'scene');
  assert.equal(result.status, 'invalidManifest');
  assert.equal(result.entryPath, '');
  const legacy = resolver.inspectSceneDescription('{"objects":[],"width":1920}');
  assert.equal(legacy.kind, 'legacy-scene');
});

test('a declared video is checked by its file header, not just its extension (T26)', () => {
  const good = { 'project.json': '{"type":"video","file":"movie.mp4"}', 'movie.mp4': MP4_HEAD, 'preview.jpg': 'x' };
  const ok = resolvePackageEntry(Object.keys(good), (p) => good[p], memoryInspector(good));
  assert.equal(ok.status, 'ready');
  assert.equal(ok.entryPath, 'movie.mp4');

  const fake = { 'project.json': '{"type":"video","file":"movie.mp4"}', 'movie.mp4': '<html>not a video</html>' };
  assert.equal(resolvePackageEntry(Object.keys(fake), (p) => fake[p], memoryInspector(fake)).status, 'corrupt');
  const empty = { 'project.json': '{"type":"video","file":"movie.mp4"}', 'movie.mp4': new Uint8Array(0) };
  assert.equal(resolvePackageEntry(Object.keys(empty), (p) => empty[p], memoryInspector(empty)).status, 'corrupt');

  assert.equal(resolver.sniffVideoContainer(MP4_HEAD), 'mp4');
  assert.equal(resolver.sniffVideoContainer(Uint8Array.from([0x1a, 0x45, 0xdf, 0xa3, 1])), 'matroska');
  assert.equal(resolver.sniffVideoContainer(new TextEncoder().encode('GIF89a......')), '');
});

test('MOV and M4V package entries still require a recognized container header', () => {
  const head=Uint8Array.from([0,0,0,20,...Buffer.from('ftypqt  '),0,0,0,0,...Buffer.from('qt  ')]);
  for(const name of ['movie.MOV','movie.m4v']) {
    assert.equal(inspectMediaKind(name),'video');
    const files={'project.json':JSON.stringify({type:'video',file:name}),[name]:head,'other.mp4':MP4_HEAD};
    const result=resolvePackageEntry(Object.keys(files),p=>files[p],memoryInspector(files));
    assert.equal(result.status,'ready');assert.equal(result.entryPath,name);
    files[name]='<html>renamed content</html>';
    assert.equal(resolvePackageEntry(Object.keys(files),p=>files[p],memoryInspector(files)).status,'corrupt');
  }
});

test('MOV/M4V legacy fallback preserves ambiguity and prefers the unique shallow candidate',()=>{
  assert.equal(resolveLegacyEntry(['movie.MOV']).entryPath,'movie.MOV');
  assert.equal(resolveLegacyEntry(['deep/other.m4v','movie.MOV']).entryPath,'movie.MOV');
  assert.equal(resolveLegacyEntry(['movie.MOV','other.m4v']).status,'ambiguousProject');
  assert.equal(resolveLegacyEntry(['movie.mov.exe']).status,'unsupportedFormat');
});

test('web entries keep their package-relative path so sibling JS/CSS stay reachable (T02)', () => {
  const paths = ['pkg/project.json', 'pkg/web/start.html', 'pkg/web/js/app.js', 'pkg/web/css/a.css'];
  const result = resolvePackageEntry(paths, () => '{"type":"web","file":"web\\\\start.html"}', memoryInspector({}));
  assert.equal(result.status, 'ready');
  assert.equal(result.entryPath, 'pkg/web/start.html');
});

test('scene.json and *.scene.json play different roles from project.json and scene.pkg (T03/T04/T05)', () => {
  const pkg = { 'project.json': '{"type":"scene","file":"scene.pkg"}', 'scene.pkg': 'PKGV', 'scene.json': WE_SCENE };
  const pkgResult = resolvePackageEntry(Object.keys(pkg), (p) => pkg[p], memoryInspector(pkg));
  assert.equal(pkgResult.status, 'readyWithLimitations');
  assert.equal(pkgResult.kind, 'scene');
  assert.equal(pkgResult.entryPath, 'scene.pkg');

  // 无清单：裸 scene.json 不因后缀不符合旧规则而丢失。
  const bare = { 'scene.json': WE_SCENE, 'preview.jpg': 'x', 'clip.mp4': MP4_HEAD };
  const bareResult = resolvePackageEntry(Object.keys(bare), (p) => bare[p], memoryInspector(bare));
  assert.equal(bareResult.kind, 'scene');
  assert.equal(bareResult.typeSource, 'legacy-fallback');
  assert.equal(bareResult.entryPath, 'scene.json');

  const legacy = { 'demo.scene.json': '{"objects":[{"type":"image"}]}' };
  const legacyResult = resolvePackageEntry(Object.keys(legacy), (p) => legacy[p], memoryInspector(legacy));
  assert.equal(legacyResult.status, 'readyWithLimitations');
  assert.match(legacyResult.reason, /Legacy/);
});

test('multiple candidates are reported instead of guessed by sort order (T06)', () => {
  assert.equal(resolveLegacyEntry(['a.scene.json', 'b.scene.json']).status, 'ambiguousProject');
  assert.equal(resolveLegacyEntry(['x/index.html', 'y/index.html']).status, 'ambiguousProject');
  const onlyPreview = resolveLegacyEntry(['preview.jpg', 'art.png']);
  assert.equal(onlyPreview.entryPath, 'art.png');
  assert.equal(resolveLegacyEntry(['one.png', 'two.png']).status, 'ambiguousProject');
  // 声明入口只有大小写不同的两个文件时不按目录顺序挑一个。
  const twins = resolveProjectEntry(manifestOf('{"type":"video","file":"Clip.mp4"}'), ['clip.mp4', 'CLIP.mp4']);
  assert.equal(twins.status, 'ambiguousProject');
});

test('manifestless packages identify conventional preview images without losing valid image entry points', () => {
  const preview = resolveLegacyEntry(['sub/Preview.PNG', 'license.txt']);
  assert.equal(preview.kind, 'image');
  assert.equal(preview.entryPath, 'sub/Preview.PNG');
  assert.equal(preview.typeSource, 'legacy-preview');
  assert.equal(preview.status, 'readyWithLimitations');
  assert.match(preview.reason, /高清|原文件/);
  const still = resolveLegacyEntry(['still.png']);
  assert.equal(still.status, 'ready');
  const declared = resolveProjectEntry(manifestOf('{"file":"preview.png"}'), ['preview.png']);
  assert.equal(declared.status, 'ready');
  assert.equal(declared.entryPath, 'preview.png');
});

test('Chinese names, NFD/NFC forms, subdirectories and Windows separators resolve correctly (T08)', () => {
  const nfd = '视频/预告\u0301.mp4'.normalize('NFD');
  const result = resolveProjectEntry(
    manifestOf(JSON.stringify({ type: 'video', file: '视频\\预告\u0301.MP4'.normalize('NFC') })),
    [nfd, 'preview.jpg'],
  );
  assert.equal(result.status, 'ready');
  assert.equal(result.entryPath, nfd);
  assert.equal(normalizeProjectRelativePath('壁纸\\子目录\\场景.json'), '壁纸/子目录/场景.json');
});

test('path normalization rejects drives, UNC, schemes, control characters and traversal (T13)', () => {
  for (const bad of ['D:\\x.mp4', 'd:x.mp4', '\\\\?\\C:\\x.mp4', '//server/share/x.mp4', 'file:///x', 'http://a/b',
    'a/\u0001b.mp4', 'a/b\u007f.mp4', 'a\\..\\..\\b.mp4', './../x', 'a/.']) {
    const normalized = normalizeProjectRelativePath(bad);
    assert.ok(normalized === '' || (!normalized.includes('..') && !normalized.includes(':')), bad);
  }
  for (const bad of ['D:\\x.mp4', '\\\\?\\C:\\x.mp4', '//server/share/x.mp4', 'file:///x', 'a/\u0001b.mp4', 'a\\..\\..\\b.mp4', './../x']) {
    assert.equal(normalizeProjectRelativePath(bad), '', bad);
  }
});

test('legacy record migration only re-identifies manifests inside managed package folders (T09/T10)', () => {
  const root = '/data/files/wallpapers/';
  const plan = resolver.planLegacyRecordMigration;
  assert.deepEqual(plan(`${root}workshop_123/project.json`, 'project.json', root),
    { action: 'reidentify', projectRoot: `${root}workshop_123` });
  assert.deepEqual(plan(`${root}local_package_1_2/sub/Project.JSON`, 'Project.JSON', root),
    { action: 'reidentify', projectRoot: `${root}local_package_1_2/sub` });
  // 单独导入的 project.json 副本（文件名被改成 时间戳.json）不能拿整个壁纸目录当项目根。
  assert.equal(plan(`${root}1700000000_3.json`, 'project.json', root).action, 'orphanManifest');
  assert.equal(plan(`${root}project.json`, 'project.json', root).action, 'orphanManifest');
  assert.equal(plan(`${root}other_dir/project.json`, 'project.json', root).action, 'orphanManifest');
  assert.equal(plan('/elsewhere/workshop_1/project.json', 'project.json', root).action, 'orphanManifest');
  assert.equal(plan(`${root}workshop_9/movie.mp4`, 'movie.mp4', root).action, 'ready');
  assert.equal(plan(`${root}17_1.scene.json`, 'demo.scene.json', root).action, 'ready');
});

test('only ready and readyWithLimitations entries may be opened by the existing previews', () => {
  assert.equal(resolver.isPlayableCompatStatus('ready'), true);
  assert.equal(resolver.isPlayableCompatStatus('readyWithLimitations'), true);
  for (const status of ['requiresRuntime', 'requiresConversion', 'missingAssets', 'corrupt', 'uninspected', '']) {
    assert.equal(resolver.isPlayableCompatStatus(status), false, status);
  }
});

test('self-hosted image projects resolve their declared picture and preserve source boundaries', () => {
  const manifest = manifestOf('{"type":"Image","file":"Waleno-T114-Original.jpg"}');
  const entry = resolveProjectEntry(manifest, ['project.json','Waleno-T114-Original.jpg','preview.jpg']);
  assert.equal(entry.kind, 'image');
  assert.equal(entry.status, 'ready');
  assert.equal(entry.typeSource, 'declared');
  assert.equal(entry.entryPath, 'Waleno-T114-Original.jpg');
  assert.equal(resolveProjectEntry(manifest, ['preview.jpg']).status, 'missingAssets');
  assert.equal(resolveProjectEntry(manifestOf('{"type":"image","file":"index.html"}'), ['index.html']).status, 'unsupportedFormat');
  assert.equal(resolveProjectEntry(manifestOf('{"type":"image","file":"../../outside.jpg"}'), ['outside.jpg']).status, 'invalidManifest');
});
