import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { readEtsSource } from './ets-source.mjs';

const policy = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionExportPolicy.ets', import.meta.url).pathname);
const layout = await loadEtsModule(new URL('../../entry/src/main/ets/services/MovingPhotoLayout.ets', import.meta.url).pathname);
const read = (path) => readEtsSource(new URL(`../../entry/src/main/ets/${path}`, import.meta.url));

test('quality values parse safely and default to near-lossless', () => {
  assert.deepEqual([...policy.MOTION_OUTPUT_QUALITIES], ['lossless', 'standard']);
  assert.equal(policy.parseMotionOutputQuality('lossless'), 'lossless');
  assert.equal(policy.parseMotionOutputQuality('standard'), 'standard');
  assert.equal(policy.parseMotionOutputQuality(''), 'lossless');
  assert.equal(policy.parseMotionOutputQuality('max'), 'lossless');
  assert.equal(policy.motionUsesScreenPixels(false, 'standard'), false);
  assert.equal(policy.motionUsesScreenPixels(false, 'lossless'), true);
  assert.equal(policy.motionUsesScreenPixels(true, 'standard'), true);
  assert.match(policy.motionOutputQualityHint('lossless', 1320, 2848), /近无损.*1320×2848$/);
  assert.match(policy.motionOutputQualityHint('standard', 0, 0), /^一般压缩[^·]+$/);
});

test('near-lossless on a phone keeps the native screen pixels instead of the 1080-wide canvas', () => {
  // Mate 80 Pro Max：1320×2848。一般压缩为锁屏画布 1080 宽；近无损按屏幕原生像素。
  const standard = layout.computeFramingLayout(1920, 1080, 1320, 2848, 1, 0.5, 0.5);
  assert.deepEqual([standard.outW, standard.outH], [1080, 2330]);
  const lossless = policy.motionOutputLayout(standard, 1320, 2848);
  assert.deepEqual([lossless.outW, lossless.outH], [1320, 2848]);
  assert.deepEqual([lossless.dstW, lossless.dstH], [1320, 2848]);
  // 源裁切区域不变：只提高输出分辨率，不改变取景。
  assert.equal(lossless.srcW, standard.srcW);
  assert.equal(lossless.srcX, standard.srcX);
  assert.equal(policy.motionEnlargesSource(lossless), true);
  const fullFrame = layout.computeFramingLayout(3840, 2160, 1920, 1080, 0, 0.5, 0.5);
  assert.equal(policy.motionEnlargesSource(fullFrame), false);
  // 留黑边的完整画面按比例放大，目标区域仍在画布内。
  const fit = policy.motionOutputLayout(layout.computeFramingLayout(1920, 1080, 1320, 2848, 0, 0.5, 0.5), 1320, 2848);
  assert.equal(fit.dstW, 1320);
  assert.ok(fit.dstY + fit.dstH <= fit.outH);
  // 超大屏仍受 4096 上限约束。
  const huge = policy.motionOutputLayout(standard, 3000, 6000);
  assert.ok(huge.outW <= 4096 && huge.outH <= 4096);
});

test('both editors persist the choice, show it, and pass it to every native export', () => {
  const prefs = read('services/MotionCanvasPreference.ets');
  assert.match(prefs, /const KEY_QUALITY: string = 'outputQuality';/);
  assert.match(prefs, /prefs\.getSync\(KEY_QUALITY, 'lossless'\)/);
  assert.doesNotMatch(prefs, /return 'standard';/);
  assert.match(prefs, /export function loadMotionOutputQuality/);
  assert.match(prefs, /export function saveMotionOutputQuality/);

  const motion = read('pages/MotionWallpaperPage.ets');
  assert.match(motion, /this\.outputQuality = loadMotionOutputQuality\(this\.ctx\(\)\);/);
  assert.match(motion, /@State outputQuality: MotionOutputQuality = 'lossless';/);
  assert.match(motion, /labels: \['近无损', '一般压缩'\]/);
  assert.match(motion, /motionUsesScreenPixels\(this\.isTablet, this\.outputQuality\)/);
  assert.match(motion, /saveMotionOutputQuality\(this\.ctx\(\), quality\);\n\s*this\.invalidateOutput\(\);/);
  assert.match(motion, /inputOffset, highQuality\);/);
  assert.equal((motion.match(/inputOffset, highQuality\);/g) ?? []).length, 2);
  assert.match(motion, /motionInterpolation: interpolationRequested, highQuality,/);

  const editor = read('pages/MovingPhotoEditorPage.ets');
  assert.match(editor, /this\.outputQuality = loadMotionOutputQuality\(this\.ctx\(\)\);/);
  assert.match(editor, /@State outputQuality: MotionOutputQuality = 'lossless';/);
  assert.match(editor, /labels: \['近无损', '一般压缩'\]/);
  assert.match(editor, /@State blendStrength: number = 0;/);
  assert.match(editor, /this\.outputQuality === 'lossless' \? motionOutputLayout\(layout, this\.screenW, this\.screenH\) : layout/);
  assert.equal((editor.match(/0, false, 0, this\.outputQuality === 'lossless'\)/g) ?? []).length, 2);
  // 去重键包含画质：切换画质后不会误判为重复导出。
  assert.equal((editor.match(/exportKey\(this\.sourcePath, this\.range\(\), this\.qualityKey\(\),/g) ?? []).length, 2);

  const service = read('services/MovingPhotoService.ets');
  assert.match(service, /highQuality: boolean = false, reuseEncodedCycle: boolean = false\): Promise<ClipResult>/);
  assert.match(service, /highQuality: highQuality === true,/);
  const timeline = read('services/MotionTimelineExportService.ets');
  assert.match(timeline, /options\.highQuality === true\)/);
  assert.match(timeline, /streamFrames: true, highQuality: options\.highQuality,/);
  assert.match(timeline, /options\.highQuality === true, true\)/);
  const animated = read('services/AnimatedMovingPhotoService.ets');
  assert.equal((animated.match(/highQuality: (this\.)?options\.highQuality === true/g) ?? []).length, 3);
});

test('the native bridge reads the flag for clip, frame-sequence and streaming exports', () => {
  const napi = readEtsSource(new URL('../../entry/src/main/cpp/movingphoto/napi_moving_photo.cpp', import.meta.url));
  assert.equal((napi.match(/highQuality = GetBool\(env, o, "highQuality"\)/g) ?? []).length, 3);
  const clip = readEtsSource(new URL('../../entry/src/main/cpp/movingphoto/clip_exporter.cpp', import.meta.url));
  assert.match(clip, /StartMotionEncoder\(size,[\s\S]*?req\.highQuality, encodedMs, streaming/);
  const frames = readEtsSource(new URL('../../entry/src/main/cpp/movingphoto/frame_sequence_exporter.cpp', import.meta.url));
  assert.match(frames, /StartMotionEncoder\(size, \{outFps, 1\.0, 4000000\.0, req\.highQuality,/);
});
