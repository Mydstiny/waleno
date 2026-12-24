import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';

const root = new URL('../../entry/src/main/ets/', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
/** 会显示壁纸画面的路由页；新增同类页面时必须一起接入。 */
const PAGES = ['Index', 'DetailPage', 'SandboxWebPage', 'SceneRendererPage', 'SceneStudioPage', 'LocalWallpaperPreviewPage',
  'SubscriptionsPage', 'FavoritesPage', 'RecentWallpapersPage', 'FrameStudioPage', 'MovingPhotoEditorPage',
  'WallpaperImageExportPage', 'MotionWallpaperPage', 'WallpaperReceivePage'];

test('every routed wallpaper page dissolves into mist and condenses from it', () => {
  for (const name of PAGES) {
    const page = read(`pages/${name}.ets`);
    assert.equal([...page.matchAll(/PageTransition(?:Enter|Exit)\(\{ type: RouteType\.(?:Push|Pop)/g)].length, 4, name);
    assert.match(page, /\.overlay\(mistVeilLayer\(\{ amount: this\.mist\.amount \}\)\)\s*\.attributeModifier\(this\.mist\)/, name);
    // 旧页留在下方保持不透明，否则两层半透明叠加会露出窗口底色。
    assert.match(page, /PageTransitionExit\(\{ type: RouteType\.Push,[^\n]*\n\s*\.opacity\(1\)/, name);
    assert.match(page, /PageTransitionEnter\(\{ type: RouteType\.Pop,[^\n]*\n\s*\.opacity\(1\)/, name);
  }
});

test('the mist layer never takes touches and follows the reduced-motion setting', () => {
  const veil = read('components/MistVeil.ets');
  const layer = veil.slice(veil.indexOf('export function mistVeilLayer'));
  assert.match(layer, /Column\(\) \{ MistVeil\([^\n]*\.hitTestBehavior\(HitTestMode\.None\) \}\s*\.width\('100%'\)\.height\('100%'\)\.hitTestBehavior\(HitTestMode\.None\)/);
  const mist = read('common/MistTransition.ets');
  assert.match(mist, /if \(LiquidMotion\.reduced\(\)\) \{ mist\.amount = 0; return; \}/);
  assert.match(mist, /if \(LiquidMotion\.reduced\(\)\) \{ return; \}/);
});

test('tab taps wait for the mist while finger swipes keep the native slide', () => {
  const index = read('pages/Index.ets');
  const body = index.slice(index.indexOf('private admitTabChange('), index.indexOf('private scheduleStartTab('));
  assert.match(body, /if \(this\.tabMistBusy\) \{ return this\.tabMistReady; \}/);
  assert.match(body, /this\.swipeOrigin \|\| from === to \|\| LiquidMotion\.reduced\(\)\) \{ return true; \}/);
  assert.match(body, /this\.tabMistReady = true;\s*this\.tabsCtrl\.changeIndex\(to\);/);
  assert.equal([...index.matchAll(/this\.contentPressed = true;/g)].length, 3);
  assert.ok(readdirSync(new URL('pages/', root)).includes('Index.ets'));
});
