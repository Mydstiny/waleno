import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperCropService.ets', import.meta.url),
  'utf8',
);
const functions = runInNewContext(
  stripTypeScriptTypes(
    source.replace(/\bexport\s+/g, '') + '\n({calculateWallpaperCrop});',
  ),
  {},
);

test('cover crop keeps target aspect ratio and centers the source by default', () => {
  const plan = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920);
  assert.equal(JSON.stringify(plan.rect), JSON.stringify({ x: 1438, y: 0, width: 1125, height: 2000 }));
  assert.equal(plan.targetWidth, 1080);
  assert.equal(plan.targetHeight, 1920);
});

test('cover crop clamps focus points and keeps the crop within the source', () => {
  const plan = functions.calculateWallpaperCrop(1000, 2000, 1920, 1080, 2, -1);
  assert.equal(JSON.stringify(plan.rect), JSON.stringify({ x: 0, y: 0, width: 1000, height: 563 }));
  assert.ok(plan.rect.x >= 0 && plan.rect.y >= 0);
  assert.ok(plan.rect.x + plan.rect.width <= plan.sourceWidth);
  assert.ok(plan.rect.y + plan.rect.height <= plan.sourceHeight);
});

test('invalid crop dimensions return no plan', () => {
  assert.equal(functions.calculateWallpaperCrop(0, 100, 1080, 1920), null);
  assert.equal(functions.calculateWallpaperCrop(100, 100, 0, 1920), null);
});

test('system apply uses crop-first decoding and keeps a static fallback', () => {
  const apply = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url),
    'utf8',
  );
  assert.match(apply, /createCoverPixelMap\(filePath, options\)/);
  assert.match(apply, /desiredRegion:/);
  assert.match(apply, /CropAndScaleStrategy\.CROP_FIRST/);
  assert.match(apply, /if \(croppedPixelMap !== null\)/);
  assert.match(apply, /const lowerPath: string = filePath\.toLowerCase\(\)/);
});

test('T28: preview zoom shrinks the crop window by the same factor the preview enlarges it', () => {
  // 预览：舞台 1080x1920，原图 4000x2000，cover=0.96，放大 2 倍后可见原图区域为 cover 裁切区域的一半。
  const base = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 0.5, 0.5, 1);
  const zoomed = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 0.5, 0.5, 2);
  assert.equal(zoomed.rect.width, Math.round(base.rect.width / 2));
  assert.equal(zoomed.rect.height, Math.round(base.rect.height / 2));
  // 居中焦点放大后仍以原图中心为中心。
  assert.ok(Math.abs((zoomed.rect.x + zoomed.rect.width / 2) - 2000) <= 1);
  assert.ok(Math.abs((zoomed.rect.y + zoomed.rect.height / 2) - 1000) <= 1);
  // 焦点 1 表示最右/最下，放大后裁切框贴住原图右下边界。
  const corner = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 1, 1, 2);
  assert.equal(corner.rect.x + corner.rect.width, 4000);
  assert.equal(corner.rect.y + corner.rect.height, 2000);
});

test('zoom below 1, non-finite or beyond the gesture cap is clamped', () => {
  const base = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920);
  assert.equal(JSON.stringify(functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 0.5, 0.5, 0.3).rect), JSON.stringify(base.rect));
  assert.equal(JSON.stringify(functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 0.5, 0.5, Number.NaN).rect), JSON.stringify(base.rect));
  const capped = functions.calculateWallpaperCrop(4000, 2000, 1080, 1920, 0.5, 0.5, 100);
  assert.equal(capped.rect.width, Math.round(base.rect.width / 4));
});
