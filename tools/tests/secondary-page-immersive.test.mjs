import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const scaffold = readEtsSource(new URL('../../entry/src/main/ets/components/WpImmersiveScaffold.ets', import.meta.url),
  'utf8',
);
const topBar = readEtsSource(new URL('../../entry/src/main/ets/components/WpTopBar.ets', import.meta.url),
  'utf8',
);
const pages = [
  'SubscriptionsPage.ets',
  'FavoritesPage.ets',
  'RecentWallpapersPage.ets',
  'PurchasedPage.ets',
].map((name) => readEtsSource(
  new URL(`../../entry/src/main/ets/pages/${name}`, import.meta.url),
  'utf8',
));

test('secondary-page scaffold keeps the ambient layer non-interactive and theme-aware', () => {
  assert.match(scaffold, /@StorageProp\('accentColor'\)/);
  assert.match(scaffold, /hexToRgba\(wpAccent\(\), 0\.14\)/);
  assert.match(scaffold, /\.hitTestBehavior\(HitTestMode\.None\)/);
  assert.match(scaffold, /@BuilderParam contentBuilder/);
});

test('Steam secondary pages share the immersive scaffold', () => {
  for (const page of pages) {
    assert.match(page, /import \{ WpImmersiveScaffold \} from '..\/components\/WpImmersiveScaffold';/);
    assert.match(page, /WpImmersiveScaffold\(\) \{/);
  }
});

test('secondary top bar uses a restrained translucent material without a gray tint', () => {
  // BACKGROUND_THIN 在浅色模式下带灰色调，标题栏改用页面底色 + 无色调背景模糊。
  assert.doesNotMatch(topBar, /backgroundBlurStyle\(BlurStyle\.BACKGROUND_THIN\)/);
  assert.match(topBar, /backgroundColor\(hexToRgba\(wpColor\(\)\.bg, 0\.86\)\)/);
  assert.match(topBar, /\.backdropBlur\(24\)/);
  assert.match(topBar, /height\(44\)/);
});
