import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const localPage = readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url),
  'utf8',
);
const detailPage = readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
  'utf8',
);
const store = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
  'utf8',
);
const scenePage = readEtsSource(new URL('../../entry/src/main/ets/pages/SceneRendererPage.ets', import.meta.url),
  'utf8',
);
const sandboxPage = readEtsSource(new URL('../../entry/src/main/ets/pages/SandboxWebPage.ets', import.meta.url),
  'utf8',
);

test('Scene project.json can enter the local library and truthful renderer state', () => {
  assert.match(localPage, /fileSuffixFilters: \[[\s\S]*'\.json'/);
  assert.match(localPage, /classifyLocalWallpaperFile\(fileName\)/);
  assert.match(localPage, /wpType === null/);
  assert.match(localPage, /pages\/SceneStudioPage/);
  assert.match(detailPage, /fileSuffixFilters: \[[\s\S]*'\.json'/);
  assert.match(detailPage, /classifyLocalWallpaperFile\(fileName\)/);
  assert.match(detailPage, /wallpaperType === null/);
  // project.json 是清单，单独导入会被拒绝并提示选择 .scene.json 或 Workshop zip。
  assert.match(localPage, /\.scene\.json、\.mpkg 或 Workshop zip/);
  assert.match(detailPage, /\.scene\.json、\.mpkg 或 Workshop zip/);
  assert.match(store, /export function classifyLocalWallpaperFile\(fileName: string\): WallpaperType \| null/);
  // 分类逻辑已收敛到 WallpaperProjectResolver.inspectMediaKind，清单文件在那里返回 null。
  assert.match(store, /const kind: ProjectEntryKind \| null = inspectMediaKind\(fileName\);/);
  assert.match(store, /return null;/);
  assert.match(scenePage, /Scene 基础预览/);
  assert.match(scenePage, /fact\.assetPath = this\.sceneObjectImage\(object\);/);
  assert.match(scenePage, /fact\.assetResolved = this\.sceneAssetUri\(fact\.assetPath\)\.length > 0;/);
  assert.match(scenePage, /scenePackageRoot\(\)/);
  assert.match(scenePage, /Workshop 的 project\.json 可能位于子目录/);
  // 粒子近似按真实耗时推进；作者图层不再叠加 sin 周期摆动（计划 §09/T36/T39）。
  assert.match(scenePage, /sceneClockSeconds/);
  assert.doesNotMatch(scenePage, /sceneAnimationTick/);
  assert.doesNotMatch(scenePage, /Math\.sin\(\(this\./);
  assert.doesNotMatch(scenePage, /RenderState\.UNSUPPORTED/);
  assert.match(scenePage, /RenderState\.LIMITED_PREVIEW/);
  assert.match(scenePage, /RenderState\.MISSING_ASSETS/);
  assert.match(scenePage, /buildSceneCompatibilityReport\(facts, scene\.parallaxIntensity\)/);
  assert.match(scenePage, /if \(this\.appInBackground \|\| this\.sceneReport\.particles <= 0\) \{/);
  assert.match(scenePage, /ParticleObject/);
  assert.match(scenePage, /particleLayerView\(object\)/);
  assert.match(scenePage, /Row\(\)[\s\S]*borderRadius\(AppTheme\.radius\.full\)/);
  assert.match(scenePage, /particleIndices\(object as ParticleObject\)/);
  assert.match(scenePage, /固定上限的彩色圆点近似粒子系统/);
  assert.match(scenePage, /\.brightness\(this\.sceneImageBrightness\(object\)\)/);
  assert.match(scenePage, /\.contrast\(this\.sceneImageContrast\(object\)\)/);
  assert.match(scenePage, /\.saturate\(this\.sceneImageSaturation\(object\)\)/);
  assert.match(scenePage, /sceneImageOpacity\(object\)/);
  assert.match(scenePage, /sceneImageWidth\(object\)/);
  assert.match(scenePage, /sceneImageFit\(object\)/);
  assert.match(scenePage, /return image\.fullscreen \? ImageFit\.Cover : ImageFit\.Contain/);
  const parser = readEtsSource(new URL('../../entry/src/main/ets/scene/SceneParser.ets', import.meta.url), 'utf8');
  assert.match(parser, /if \(Array\.isArray\(raw\)\)/);
  assert.match(parser, /record\['x'\] \?\? record\['r'\]/);
  assert.match(parser, /record\['w'\] \?\? record\['a'\]/);
  assert.match(parser, /function finiteNumber\(value: Object \| undefined, fallback: number\)/);
  assert.match(scenePage, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(scenePage, /private onAppBackgroundChange\(\): void/);
  assert.match(scenePage, /this\.appInBackground\) \{[\s\S]*this\.clearSceneAnimationTimer\(\);/);
  assert.match(scenePage, /private scheduleSceneAnimationTimer\(\): void \{[\s\S]*if \(this\.appInBackground[\s\S]*return;/);
  assert.match(scenePage, /shader、材质\/模型、脚本、视差和音频响应不执行/);
  assert.match(scenePage, /import \{ media \} from '@kit\.MediaKit';/);
  assert.match(scenePage, /media\.createAVPlayer\(\)/);
  assert.match(scenePage, /player\.prepare\(\)/);
  assert.match(scenePage, /\.play\(\)/);
  assert.match(scenePage, /\.pause\(\)/);
  assert.match(scenePage, /safeReleaseAudioPlayer/);
  assert.match(scenePage, /仅播放，不含音频响应/);
  assert.match(scenePage, /@State sceneAudioEnabled: boolean = false;/);
  assert.match(scenePage, /private findFirstSceneSound\(/);
  assert.match(scenePage, /object\.visible && this\.sceneObjectType\(object\) === 'sound'/);
  assert.match(scenePage, /private countVisibleSceneObjectsByType\(/);
  assert.match(scenePage, /音频资源未找到，仍可继续查看图片和粒子层/);
  assert.match(parser, /volume: Math\.max\(0, Math\.min\(1, finiteNumber\(raw\['volume'\], 1\.0\)\)\)/);
  assert.match(scenePage, /sceneNormalizedValue\(object\.transform\.position\.x, this\.sceneWidth\(\)\)/);
  assert.match(scenePage, /Math\.abs\(value\) <= 1/);
});

test('Web wallpapers go online but only read their own files, and neither preview touches the system wallpaper', () => {
  // 可以正常联网；本机、局域网和其他作品的文件仍由拦截器挡下。
  assert.match(sandboxPage, /if \(isOpenWebUrl\(lowerUrl\)\) \{ return null; \}/);
  assert.doesNotMatch(sandboxPage, /沙箱模式|远程资源不可用|开始本次预览/);
  assert.match(sandboxPage, /setPathAllowingUniversalAccess\(\[`\$\{root\}\$\{name\}`\]\)/);
  assert.match(sandboxPage, /\.fileAccess\(true\)/);
  assert.match(sandboxPage, /\.multiWindowAccess\(false\)/);
  assert.match(sandboxPage, /\.allowWindowOpenMethod\(false\)/);
  assert.match(sandboxPage, /blockedResponse\.setResponseCode\(403\)/);
  assert.match(sandboxPage, /仅支持应用内已导入的 HTML 壁纸/);
  assert.match(sandboxPage, /wallpaperRoot: string = `\$\{filesDir\}\/\$\{LOCAL_WALLPAPER_DIRECTORY\}\/`/);
  assert.match(scenePage, /private isAllowedSceneAssetPath\(path: string\): boolean/);
  assert.match(scenePage, /normalizedPath\.indexOf\('\:\/\/'\) >= 0/);
  assert.match(scenePage, /完整场景需要材质、shader 与脚本运行时/);
  assert.doesNotMatch(sandboxPage, /setWallpaper\(/);
  assert.doesNotMatch(scenePage, /setWallpaper\(/);
});

test('Web and Scene previews preserve resource provenance in their local surfaces', () => {
  assert.match(sandboxPage, /@State resourceSource: WallpaperResourceSource = WallpaperResourceSource\.LOCAL_IMPORT;/);
  assert.match(sandboxPage, /this\.resourceSource = parseWallpaperResourceSource/);
  assert.match(sandboxPage, /resourceSource: this\.resourceSource/);
  assert.match(scenePage, /@State resourceSource: WallpaperResourceSource = WallpaperResourceSource\.LOCAL_IMPORT;/);
  assert.match(scenePage, /this\.resourceSource = parseWallpaperResourceSource/);
  assert.match(scenePage, /Text\(`来源：\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}`\)/);
  assert.match(scenePage, /来源\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}/);
});

test('web wallpapers reach the public web but never this device or the local network', async () => {
  const { isOpenWebUrl } = await loadEtsModule(new URL('../../entry/src/main/ets/model/WebWallpaperRuntime.ets', import.meta.url).pathname);
  for (const url of ['https://cdn.example.com/a.js', 'http://example.org:8080/x', 'wss://live.example.com', 'https://8.8.8.8/x']) { assert.equal(isOpenWebUrl(url), true, url); }
  for (const url of ['http://localhost:3000', 'http://127.0.0.1/', 'http://10.0.0.2', 'http://172.20.1.1', 'http://192.168.1.1/admin', 'http://169.254.169.254/',
    'http://100.100.100.100', 'http://[::1]/', 'http://2130706433/', 'http://0x7f.0.0.1/', 'http://router/', 'http://nas.local/', 'https://user@192.168.1.1/',
    'file:///data/x', 'javascript:1']) { assert.equal(isOpenWebUrl(url), false, url); }
});
