import assert from 'node:assert/strict';
import test from 'node:test';
import { readEtsSource, methodBody } from './ets-source.mjs';

// 截帧设为壁纸：视频 / 动图 / Web / Scene 都汇入“临时 JPEG → 构图页 → 系统静态壁纸”的同一路径。
const studio = readEtsSource(new URL('../../entry/src/main/ets/pages/FrameStudioPage.ets', import.meta.url));
const capture = readEtsSource(new URL('../../entry/src/main/ets/services/FrameCaptureService.ets', import.meta.url));
const button = readEtsSource(new URL('../../entry/src/main/ets/components/CaptureFrameButton.ets', import.meta.url));
const web = readEtsSource(new URL('../../entry/src/main/ets/pages/SandboxWebPage.ets', import.meta.url));
const scene = readEtsSource(new URL('../../entry/src/main/ets/pages/SceneRendererPage.ets', import.meta.url));
const library = readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url));
const pages = readEtsSource(new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url));

test('frame studio is registered and covers video (by time) and animated images (by frame index)', () => {
  assert.match(pages, /"pages\/FrameStudioPage"/);
  const run = methodBody(studio, 'private captureAndCompose(): void');
  assert.match(run, /captureVideoFrame\(this\.filePath, this\.positionMs, outPath\)/);
  assert.match(run, /saveAnimatedFrame\(this\.filePath, this\.frameIndex, outPath\)/);
  assert.match(run, /url: 'pages\/LocalWallpaperPreviewPage'/);
  assert.match(run, /temporaryFrame: true,/);
  assert.match(studio, /setCurrentTime\(clamped \/ 1000, SeekMode\.Accurate\)/);
});

test('animated frames decode one index at a time with a cap, and temp frames are scoped and cleaned', () => {
  assert.match(capture, /const options: image\.DecodingOptions = \{ index: Math\.max\(0, Math\.floor\(index\)\) \};/);
  assert.match(capture, /export const MAX_ANIMATED_FRAMES: number = 600;/);
  assert.match(capture, /\/\\\/frame_\\d\+_\\d\+\\\.jpg\$\//);
  assert.match(methodBody(capture, 'export function removeTemporaryFrame(path: string): void'), /if \(!isTemporaryFramePath\(path\)\) \{\s*return;/);
  assert.match(capture, /STALE_FRAME_MS: number = 60 \* 60 \* 1000/);
});

test('web and scene previews capture the live surface into the same compose path', () => {
  assert.match(button, /await savePixelMapJpeg\(frame, outPath\)/);
  assert.match(button, /temporaryFrame: true,/);
  assert.match(web, /this\.webController\.webPageSnapshot\(\{/);
  assert.match(scene, /getComponentSnapshot\(\)\.get\(SCENE_CAPTURE_ID\)/);
  assert.match(scene, /\.id\(SCENE_CAPTURE_ID\)/);
});

test('interactive packages stay saved, open their author preview and show a limited-capability notice', () => {
  const click = methodBody(library, 'private openPreparedCell(item: LocalWallpaper): void');
  assert.match(click, /if \(item\.previewPath\.length > 0\) \{\s*this\.openLimitedPreview\(item\);/);
  assert.match(library, /INTERACTIVE_SCENE_NOTICE: string = '这是互动\/场景壁纸/);
  assert.match(library, /limitedNotice: item\.wallpaperType === WallpaperType\.WEB \? INTERACTIVE_WEB_NOTICE : INTERACTIVE_SCENE_NOTICE/);
});
