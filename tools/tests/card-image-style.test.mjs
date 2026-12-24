import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const read = (path) => readEtsSource(new URL(`../../entry/src/main/ets/${path}`, import.meta.url), 'utf8');
const card = read('components/WallpaperCard.ets');
const apiClient = read('services/ApiClient.ets');
const index = read('pages/Index.ets');

test('wallpaper card supports cover and blurred full-image styles', () => {
  assert.match(card, /export const CARD_IMAGE_STYLE_COVER: string = 'cover'/);
  assert.match(card, /export const CARD_IMAGE_STYLE_BLUR: string = 'blur'/);
  assert.match(card, /@StorageProp\('cardImageStyle'\) cardImageStyle: string = CARD_IMAGE_STYLE_BLUR/);
  // 模糊背景层不拦截触摸，前景在模糊模式下完整显示画面。
  assert.match(card, /\.blur\(28\)[\s\S]*?\.hitTestBehavior\(HitTestMode\.None\)/);
  assert.match(card, /objectFit\(this\.cardImageStyle === CARD_IMAGE_STYLE_BLUR \? ImageFit\.Contain : ImageFit\.Cover\)/);
});

test('discover cards request unpadded thumbnails instead of letterboxed squares', () => {
  assert.match(apiClient, /const UNPADDED_THUMBNAIL_QUERY: string = 'imw=640&imh=640&ima=fit&impolicy=Letterbox&letterbox=false'/);
  assert.match(apiClient, /const previewUrl: string = toUnpaddedWorkshopThumbnail\(findWorkshopPreviewUrl\(snippet\)\)/);
});

test('appearance settings persist the card image style', () => {
  assert.match(index, /@StorageLink\('cardImageStyle'\) cardImageStyle: string = CARD_IMAGE_STYLE_BLUR/);
  assert.match(index, /prefs\.getSync\('cardImageStyle', CARD_IMAGE_STYLE_BLUR\)/);
  assert.match(index, /this\.persistPref\('cardImageStyle', style\)/);
  assert.match(index, /labels: \['完整', '铺满'\],[\s\S]*?selected: this\.cardImageStyle === CARD_IMAGE_STYLE_COVER \? 1 : 0,[\s\S]*?index === 1 \? CARD_IMAGE_STYLE_COVER : CARD_IMAGE_STYLE_BLUR/);
});

test('workshop titles decode numeric entities including double-escaped ones', () => {
  assert.match(apiClient, /function decodeNumericEntities\(text: string\): string/);
  // 先还原 &amp; 再解码数字实体，才能处理 Steam alt 属性里的 &amp;#x27;。
  assert.match(apiClient, /text = text\.replace\(\/&amp;\/g, '&'\);\s*text = decodeNumericEntities\(text\);/);
});

test('detail preview uses an unpadded original-aspect image', () => {
  assert.match(apiClient, /const UNPADDED_DETAIL_QUERY: string = 'imw=1280&imh=1280&ima=fit&impolicy=Letterbox&letterbox=false'/);
  assert.match(apiClient, /const previewUrl: string = toUnpaddedWorkshopDetailImage\(findWorkshopPreviewUrl\(html\)\)/);
});

test('phone detail layout keeps text off the preview and pins actions to the bottom', () => {
  const detail = read('pages/DetailPage.ets');
  // 顶部 1:1 大图：模糊背景层 + 完整显示的前景图。
  assert.match(detail, /@Builder\s+heroPreview\(\): void \{[\s\S]*?\.blur\(40\)[\s\S]*?this\.previewBackdrop\(\)/);
  assert.match(detail, /\.objectFit\(ImageFit\.Contain\)\s*\.interpolation\(ImageInterpolation\.High\)/);
  // 信息区使用主题色（非沉浸叠字），底部固定操作栏承载主要操作。
  assert.match(detail, /this\.heroPreview\(\)\s*this\.metadataSection\(false\)/);
  assert.match(detail, /this\.bottomActionBar\(\)/);
  assert.match(detail, /label: 'Steam 页面', spoken: '打开 Steam 官方页面'/);
  // 手机底栏与宽屏右栏共用同一组操作。
  assert.equal([...detail.matchAll(/this\.actionDeck\(\)/g)].length, 2);
  // 滚过大图后恢复主题状态栏，避免浅色内容上出现白色状态栏图标。
  assert.match(detail, /private onDetailScroll\(\): void \{[\s\S]*restoreThemedChrome\(context\)/);
});
