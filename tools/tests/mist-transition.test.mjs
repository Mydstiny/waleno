import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';

const root = new URL('../../entry/src/main/', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
/** 会显示壁纸画面的路由页；新增同类页面时必须一起接入。 */
const PAGES = ['Index', 'DetailPage', 'SandboxWebPage', 'SceneRendererPage', 'SceneStudioPage', 'LocalWallpaperPreviewPage',
  'SubscriptionsPage', 'FavoritesPage', 'RecentWallpapersPage', 'FrameStudioPage', 'MovingPhotoEditorPage',
  'WallpaperImageExportPage', 'MotionWallpaperPage', 'WallpaperReceivePage'];

test('every route change goes through the mist stage, including the system back gesture', () => {
  const files = [...readdirSync(new URL('ets/pages/', root)).map((name) => `ets/pages/${name}`),
    ...readdirSync(new URL('ets/components/', root), { recursive: true }).filter((name) => name.endsWith('.ets')).map((name) => `ets/components/${name}`)];
  for (const file of files) { assert.doesNotMatch(read(file), /\brouter\.(?:pushUrl|replaceUrl|back)\(/, file); }
  for (const name of PAGES) {
    const page = read(`ets/pages/${name}.ets`);
    assert.match(page, /PageTransitionEnter\(\{ type: RouteType\.None, duration: MistStage\.pageMs\(\) \}\)\.opacity\(0\)/, name);
    if (name !== 'Index') { assert.match(page, /onBackPress\(\): boolean \{[\s\S]{0,140}?(?:MistStage\.backPressed\(\)|this\.leavePage\(\))/, name); }
  }
});

test('the mist never takes touches, never outlives a missing page and steps aside for reduced motion', () => {
  const stage = read('ets/common/MistTransition.ets');
  const layer = stage.slice(stage.indexOf('function mistCanvas('));
  assert.match(layer, /MistCanvas\([^\n]*\.hitTestBehavior\(HitTestMode\.None\) \}\s*\.width\('100%'\)\.height\('100%'\)\.hitTestBehavior\(HitTestMode\.None\)/);
  assert.match(stage, /static usable\(\): boolean \{\s*return [^;]*!LiquidMotion\.reduced\(\);/);
  // 换页失败也要散雾，否则会一直盖住界面。
  assert.match(stage, /catch \(error\) \{\s*MistStage\.gathering = false;\s*MistStage\.leave\(pace, turn\);\s*throw/);
  const native = read('cpp/mist/mist.cpp');
  assert.match(native, /if \(reveal_ \|\| covered > kLongestWaitMs\)/);
  assert.doesNotMatch(native, /eglTerminate/);
});

test('a page opened from a list shows the artwork it was handed instead of a blank loading page', () => {
  const detail = read('ets/pages/DetailPage.ets');
  assert.match(detail, /this\.detail\.previewUrl\.length > 0\) \{\s*this\.state = DetailState\.LOADED;[\s\S]{0,80}MistStage\.hold\(\);/);
  assert.match(detail, /if \(this\.state === DetailState\.LOADED\) \{ return; \}/);
  for (const name of ['DetailPage', 'SandboxWebPage', 'SceneStudioPage']) {
    const page = read(`ets/pages/${name}.ets`);
    assert.match(page, /MistStage\.hold\(\)/, name);
    assert.match(page, /onError\([\s\S]{0,40}MistStage\.ready\(\)/, name);
  }
});

test('tab taps wait for the mist while finger swipes keep the native slide', () => {
  const index = read('ets/pages/Index.ets');
  const body = index.slice(index.indexOf('private admitTabChange('), index.indexOf('private scheduleStartTab('));
  assert.match(body, /if \(this\.tabMistBusy\) \{ return this\.tabMistReady; \}/);
  assert.match(body, /this\.swipeOrigin \|\| from === to \|\| this\.pendingStartTab >= 0 \|\| !MistStage\.usable\(\)\) \{ return true; \}/);
  assert.match(body, /this\.tabMistReady = true;\s*this\.tabsCtrl\.changeIndex\(to\);/);
  assert.equal([...index.matchAll(/this\.contentPressed = true;/g)].length, 3);
});

test('slow motion only ever applies to debug builds', () => {
  assert.match(read('ets/entryability/EntryAbility.ets'), /if \(DEBUG && scale !== undefined\) \{[^\n]*setTwinMotionScale/);
});
