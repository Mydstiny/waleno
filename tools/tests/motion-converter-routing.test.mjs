import assert from 'node:assert/strict';
import test from 'node:test';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { methodBody, readEtsSource } from './ets-source.mjs';
function harness(pageName, signature) {
  const calls = [], paused = [];
  const body = methodBody(readEtsSource(new URL(`../../entry/src/main/ets/pages/${pageName}.ets`, import.meta.url)), signature);
  const page = runInNewContext(stripTypeScriptTypes(`class Page { ${body} } new Page();`), {
    MistStage: { push: value => { calls.push(value);return Promise.resolve(); } },
  });
  Object.assign(page, { isActive: true, appInBackground: false, isVideo: true, isVideoReady: true,
    isVideoPlaying: true, videoTimeSec: 1.234, filePath: '/owned/example.mp4', fileName: 'owned.mp4',
    videoController: { pause: () => paused.push(true) }, openNotice: () => {} });
  return { page, calls, paused };
}
test('video main conversion opens the unified quality editor with its current source offset', () => {
  const { page, calls, paused } = harness('LocalWallpaperPreviewPage', 'private openMovingPhotoEditor(): void {');
  page.openMovingPhotoEditor();assert.equal(calls[0].url, 'pages/MotionWallpaperPage');
  assert.equal(calls[0].params.startMs, 1234);assert.equal(calls[0].params.sourceType, 'video');
  assert.equal(paused.length, 1);assert.equal(page.isVideoPlaying, false);
});
test('animated conversion shares the editor while lifecycle and readiness guards block stale routes', () => {
  const { page, calls, paused } = harness('LocalWallpaperPreviewPage', 'private openMovingPhotoEditor(): void {');
  page.isVideo = false;page.openMovingPhotoEditor();
  assert.equal(calls[0].params.sourceType, 'animated');assert.equal(calls[0].params.startMs, 0);assert.equal(paused.length, 0);
  for (const state of [{ isActive: false }, { isActive: true, appInBackground: true },
    { isActive: true, appInBackground: false, isVideo: true, isVideoReady: false }]) {
    Object.assign(page, state);page.openMovingPhotoEditor();
  }
  assert.equal(calls.length, 1);
});
test('image/video export pages link to the same converter without a legacy split', () => {
  for (const sourceType of ['video','animated']) {
    const { page, calls } = harness('WallpaperImageExportPage', 'private openMovingPhotoConverter(): void {');
    page.sourceType = sourceType;page.openMovingPhotoConverter();
    assert.equal(calls[0].url, 'pages/MotionWallpaperPage');assert.equal(calls[0].params.sourceType, sourceType);
    assert.equal(calls[0].params.filePath, '/owned/example.mp4');
  }
});
