import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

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

test('Web and Scene previews stay local, sandboxed and outside system wallpaper apply', () => {
  // onlineImageAccess(false) 会连本地图片一起拦掉；远程请求统一由拦截器挡下，跨文件加载只放行作品自己的目录。
  assert.match(sandboxPage, /if \(this\.isRemoteRequest\(lowerUrl\)\) \{[\s\S]{0,120}return this\.blockedResponse\(\);/);
  assert.match(sandboxPage, /setPathAllowingUniversalAccess\(\[`\$\{root\}\$\{name\}`\]\)/);
  assert.match(sandboxPage, /\.databaseAccess\(false\)/);
  assert.match(sandboxPage, /\.fileAccess\(true\)/);
  assert.match(sandboxPage, /\.multiWindowAccess\(false\)/);
  assert.match(sandboxPage, /\.allowWindowOpenMethod\(false\)/);
  assert.match(sandboxPage, /private isRemoteRequest\(lowerUrl: string\): boolean/);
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
  assert.match(sandboxPage, /来源：\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}/);
  assert.match(scenePage, /@State resourceSource: WallpaperResourceSource = WallpaperResourceSource\.LOCAL_IMPORT;/);
  assert.match(scenePage, /this\.resourceSource = parseWallpaperResourceSource/);
  assert.match(scenePage, /Text\(`来源：\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}`\)/);
  assert.match(scenePage, /来源\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}/);
});
