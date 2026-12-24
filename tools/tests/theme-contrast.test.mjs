import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/common/Theme.ets', import.meta.url),
  'utf8',
);
const start = source.indexOf('const DEFAULT_ACCENT: string');
const end = source.indexOf('// ==================== Palette 接口 ====================', start);
assert.ok(start >= 0 && end > start);
const functions = runInNewContext(
  stripTypeScriptTypes(
    source.slice(start, end).replace(/\bexport\s+/g, '')
      + '\n({normalizeHex, relativeLuminance, contrastRatio, pickOnColor, ensureContrast});',
  ),
  {},
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/common/Theme.ets', import.meta.url)) },
);

test('theme contrast helpers choose readable foreground colors', () => {
  assert.equal(functions.normalizeHex('#007dff'), '#007DFF');
  assert.equal(functions.normalizeHex('not-a-color'), '#007DFF');
  assert.ok(Math.abs(functions.contrastRatio('#FFFFFF', '#000000') - 21) < 0.01);
  assert.equal(functions.pickOnColor('#007DFF'), '#FFFFFF');
  assert.equal(functions.pickOnColor('#FFD60A'), '#1C1C1C');
});

test('accent text is adjusted when the selected accent is too light', () => {
  const adjusted = functions.ensureContrast('#FFD60A', '#FFFFFF', 4.5);
  assert.notEqual(adjusted, '#FFD60A');
  assert.ok(functions.contrastRatio(adjusted, '#FFFFFF') >= 4.5);
});

test('theme surfaces use explicit alpha colors instead of malformed hex suffixes', () => {
  assert.match(source, /fabGlow: hexToRgba\(accent, 0\.35\)/);
  assert.match(source, /fabGlow: hexToRgba\(accent, 0\.25\)/);
  const search = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url), 'utf8');
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(search, /hexToRgba\(currentPalette\(\)\.primary, 0\.094\)/);
  assert.match(index, /hexToRgba\(this\.accentColor, this\.theme === 'light' \? 0\.14 : 0\.22\)/);
  assert.doesNotMatch(search, /currentPalette\(\)\.primary \+ ['"][0-9A-Fa-f]{2}/);
  assert.doesNotMatch(index, /this\.pal\(\)\.success \+ ['"][0-9A-Fa-f]{2}/);
  const downloadTest = readEtsSource(new URL('../../entry/src/main/ets/pages/DownloadTestPage.ets', import.meta.url), 'utf8');
  assert.match(downloadTest, /hexToRgba\(this\.getPalette\(\)\.success, 0\.10\)/);
  assert.match(downloadTest, /hexToRgba\(this\.getPalette\(\)\.danger, 0\.10\)/);
  assert.doesNotMatch(downloadTest, /getPalette\(\)\.(success|danger)\}['"]1A/);
});

test('settings color swatches keep white selections visible on light cards', () => {
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(index, /Text\(\'主题色\'\)[\s\S]*?backgroundColor\(this\.accentColor\)[\s\S]*?\.border\(\{ width: 1, color: this\.pal\(\)\.cardBorder/);
  assert.doesNotMatch(index, /Text\('界面背景'\)/);
  assert.doesNotMatch(index, /Text\('光晕颜色'\)/);
});

test('semantic status colors remain readable in both themes', () => {
  assert.match(source, /success: ensureContrast\('#66DD7A', '#000000', TEXT_MIN_RATIO\)/);
  assert.match(source, /danger: ensureContrast\('#FF8A80', '#000000', TEXT_MIN_RATIO\)/);
  assert.match(source, /editColor: ensureContrast\('#FFB366', '#000000', TEXT_MIN_RATIO\)/);
  assert.match(source, /success: ensureContrast\('#34C759', '#FFFFFF', TEXT_MIN_RATIO\)/);
  assert.match(source, /danger: ensureContrast\('#FF3B30', '#FFFFFF', TEXT_MIN_RATIO\)/);
  assert.match(source, /editColor: ensureContrast\('#FF9500', '#FFFFFF', TEXT_MIN_RATIO\)/);
  assert.match(source, /text3: 'rgba\(230,230,230,0\.58\)'/);
  assert.match(source, /text3: 'rgba\(0,0,0,0\.56\)'/);
});

test('high-frequency animations use shared motion tokens', () => {
  const card = readEtsSource(new URL('../../entry/src/main/ets/components/WallpaperCard.ets', import.meta.url), 'utf8');
  const grid = readEtsSource(new URL('../../entry/src/main/ets/components/WallpaperGrid.ets', import.meta.url), 'utf8');
  const skeleton = readEtsSource(new URL('../../entry/src/main/ets/components/SkeletonLoader.ets', import.meta.url), 'utf8');
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(card, /AppMotion\.press/);
  assert.match(grid, /AppMotion\.gridEnter/);
  assert.match(skeleton, /AppMotion\.skeleton/);
  assert.match(index, /AppMotion\.accordion/);
  assert.match(index, /AppMotion\.status/);
  assert.match(index, /AppMotion\.accordion/);
});

test('curated accent presets stay compact, named and visually distinguishable', () => {
  const presetBlock = source.slice(0, source.indexOf('// ==================== 主题色可读性 ===================='));
  const presets = [...presetBlock.matchAll(/cnName: '([^']+)', hex: '(#[0-9A-F]{6})'/g)];
  assert.equal(presets.length, 12);
  assert.equal(new Set(presets.map((match) => match[2])).size, 12);
  assert.ok(presets.every((match) => match[1].length >= 2));
  assert.doesNotMatch(presetBlock, /hex: '#(?:FFFFFF|F0F0F0|FAFAF5|FFF8F0|F0F5FA|F5F0F8|F0F8F5|FFF5F0)'/);

  const picker = readEtsSource(new URL('../../entry/src/main/ets/components/ColorPickerSheet.ets', import.meta.url),
    'utf8',
  );
  assert.match(picker, /Text\(preset\.cnName\)/);
  assert.match(picker, /accessibilityText\(`\$\{preset\.cnName\}，\$\{preset\.hex\}/);
  assert.match(picker, /自定义色板，当前颜色/);
  assert.match(picker, /WpSegmented\(\{\s*labels: \['预设色系', '自定义'\],\s*selected: this\.activeTab,/);
  assert.match(picker, /色相 \$\{this\.hue\} 度，滑动调整/);
  assert.match(picker, /灰阶 \$\{this\.gray\}，滑动调整/);
  assert.match(picker, /色相 \$\{this\.hue\} 度，滑动调整[\s\S]*\.height\(44\)/);
  assert.match(picker, /Slider\(\{ style: SliderStyle\.OutSet, value: this\.gray[\s\S]*\.height\(44\)/);
  const hueStart = picker.indexOf("Row() {\n        Text('色相')");
  const grayStart = picker.indexOf("Row() {\n        Text('灰阶')");
  assert.ok(hueStart >= 0 && grayStart > hueStart);
  const hueControl = picker.slice(hueStart, grayStart);
  assert.match(hueControl, /\.height\(44\)[\s\S]*\.accessibilityGroup\(true\)[\s\S]*\.accessibilityText\(`色相/);
  assert.match(hueControl, /\.accessibilityText\(`色相[\s\S]*\.gesture\(/);
  assert.match(picker, /当前颜色 \$\{this\.selectedHex\}/);

  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(index, /光晕颜色 \$\{hex\}/);
  assert.match(index, /界面背景 \$\{hex\}/);

  const pageShell = readEtsSource(new URL('../../entry/src/main/ets/components/WpPage.ets', import.meta.url),
    'utf8',
  );
  for (const key of ['accentColor', 'currentTheme', 'haloColor', 'wallpaperColor']) {
    assert.match(pageShell, new RegExp(`@StorageProp\\('${key}'\\) @Watch\\('onThemeStorageChange'\\)`));
  }
});

test('independent entry pages observe the same theme preference set', () => {
  const entryPages = [
    'DetailPage.ets',
    'LocalWallpaperPreviewPage.ets',
    'SandboxWebPage.ets',
    'SceneRendererPage.ets',
    'FavoritesPage.ets',
    'SubscriptionsPage.ets',
    'RecentWallpapersPage.ets',
    'PurchasedPage.ets',
    'WallpaperProbePage.ets',
    'DownloadTestPage.ets',
  ];
  for (const fileName of entryPages) {
    const page = readEtsSource(new URL(`../../entry/src/main/ets/pages/${fileName}`, import.meta.url), 'utf8');
    for (const key of ['accentColor', 'currentTheme', 'haloColor', 'wallpaperColor']) {
      assert.match(page, new RegExp(`@StorageProp\\('${key}'\\) @Watch\\('onThemeStorageChange'\\)`), fileName);
    }
  }
});

test('dark mode drops the tinted glow under the floating tab bar', () => {
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(index, /private haloMaskColor\(\): string \{\s*\/\/[^\n]*\n\s*if \(this\.theme !== 'light'\) \{\s*return '#00000000';/);
});
