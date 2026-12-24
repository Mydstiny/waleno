import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';
import { readEtsSource } from './ets-source.mjs';

const model = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/ImageExport.ets', import.meta.url)));
const webp = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/AnimatedWebp.ets', import.meta.url)));
const apng = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/AnimatedPng.ets', import.meta.url)));
const sourceFormat = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/ImageSourceFormat.ets', import.meta.url)));
const webpSource = readEtsSource(new URL('../../entry/src/main/ets/model/AnimatedWebp.ets', import.meta.url));
const loopEngine = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/LoopEngine.ets', import.meta.url)));
const service = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperImageExportService.ets', import.meta.url));
const taskManager = readEtsSource(new URL('../../entry/src/main/ets/services/ImageExportTaskManager.ets', import.meta.url));
const experimentService = readEtsSource(new URL('../../entry/src/main/ets/services/ExperimentalImageExportService.ets', import.meta.url));
const experimentPage = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperImageExperimentPage.ets', import.meta.url));
const capabilityProbe = readEtsSource(new URL('../../entry/src/main/ets/services/ImageCapabilityProbe.ets', import.meta.url));
const pagesManifest = readEtsSource(new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url));
const page = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperImageExportPage.ets', import.meta.url));

test('image export configuration is bounded to 10 seconds, 24 fps and 150 GIF frames', () => {
  const normalized = model.clampImageExportConfig({
    format: 'gif', sourceType: 'video', startMs: -10, targetDurationMs: 50000,
    fps: 60, maxEdge: 4000, loopCount: 999999,
  });
  assert.deepEqual(normalized, {
    format: 'gif', sourceType: 'video', startMs: 0, targetDurationMs: 10000,
    fps: 24, maxEdge: 720, frameIndex: undefined, loopCount: 65535, loopMode: 'auto',
    taskId: undefined, progress: undefined, isCancelled: undefined,
  });
  const times = model.sampleFrameTimes(100, 10000, 24);
  assert.equal(times.length, 150);
  assert.equal(times[0], 100);
  assert.ok(times.every((value, index) => index === 0 || value > times[index - 1]));
  const loopTimes = model.sampleLoopFrameTimes(0, 5000, 1000, 10, 'pingPong');
  assert.equal(loopTimes.length, 50);
  assert.ok(loopTimes.some((value, index) => index > 0 && value < loopTimes[index - 1]));
});

test('stable image export uses ImagePacker sequence encoding and keeps experimental formats separate', () => {
  assert.match(service, /packToFileFromPixelmapSequence/);
  assert.match(service, /packToData\(frames\[i\], \{ format: 'image\/webp'/);
  assert.match(service, /animatedWebpBytes/);
  assert.match(webpSource, /ANMF/);
  assert.match(service, /IMAGE_EXPORT_MAX_ANIMATED_FRAMES/);
  assert.match(service, /JSON\.stringify\(report/);
  assert.match(service, /recordImageExportGalleryImport/);
  assert.match(service, /galleryImportValid: galleryImportValid/);
  assert.match(service, /verifyAnimatedOutput/);
  assert.match(service, /animationVerifyFailed/);
  assert.match(service, /fetchExactFrame\(sourcePath, safeStart, config\.maxEdge, info\)/);
  assert.match(service, /frameTimeMs: result\.frameTimeMs/);
  assert.match(service, /analyzeVideoSeam/);
  assert.match(service, /loopStrategy/);
  assert.match(service, /aodSelectable: false/);
  assert.match(service, /sourceType === 'animated'/);
  assert.match(service, /sniffImageSource/);
  assert.match(service, /SOURCE_HEAD_BYTES/);
  assert.match(service, /apng\|avif\|avis\|heic\|heif/);
  assert.match(service, /ctx\.cacheDir/);
  assert.match(service, /EXPORT_ROOT: string = 'image-export'/);
  assert.match(page, /GIF 动图/);
  assert.match(page, /WebP 动图/);
  assert.match(page, /AnimatedDrawableDescriptor/);
  assert.match(page, /循环策略/);
  assert.match(page, /sampleLoopFrameTimes|loopMode/);
  assert.match(taskManager, /enqueueImageExportTask/);
  assert.match(taskManager, /cancelImageExportTask/);
  assert.match(taskManager, /resumePendingImageExportTasks/);
  assert.match(taskManager, /TASKS_FILE: string = 'tasks\.json'/);
  assert.match(taskManager, /IMAGE_EXPORT_CACHE_LIMIT_BYTES/);
  assert.match(taskManager, /IMAGE_EXPORT_CACHE_TTL_MS/);
  assert.match(experimentService, /exportExperimentalApng/);
  assert.match(experimentService, /exportExperimentalHeifSequence/);
  assert.match(experimentService, /scaledDimensions/);
  assert.match(experimentService, /verifyAnimatedPng/);
  assert.match(experimentService, /animationDecodeValid: true/);
  assert.match(experimentService, /experimental/);
  assert.match(experimentPage, /experimentalMovingPhotoPackaging/);
  assert.match(experimentPage, /probeImageCapabilities/);
  assert.match(capabilityProbe, /capability-profile\.json/);
  assert.match(capabilityProbe, /state: supported \? 'verified' : 'unsupported'/);
  assert.match(capabilityProbe, /movingPhotoLockscreen/);
  assert.match(pagesManifest, /WallpaperImageExperimentPage/);
  assert.match(page, /系统入口仍需设备验证/);
});

test('source detection uses image magic bytes and recognises APNG, animated WebP and AVIF', () => {
  const ascii = (value) => Uint8Array.from([...value].map((char) => char.charCodeAt(0)));
  const concat = (...parts) => {
    const size = parts.reduce((total, part) => total + part.length, 0);
    const output = new Uint8Array(size);
    let offset = 0;
    for (const part of parts) {
      output.set(part, offset);
      offset += part.length;
    }
    return output;
  };
  const be32 = (value) => Uint8Array.from([(value >>> 24) & 255, (value >>> 16) & 255,
    (value >>> 8) & 255, value & 255]);
  const le32 = (value) => Uint8Array.from([value & 255, (value >>> 8) & 255,
    (value >>> 16) & 255, (value >>> 24) & 255]);
  const pngSignature = Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const pngChunk = (type, length) => concat(be32(length), ascii(type), new Uint8Array(length), new Uint8Array(4));
  const apng = concat(pngSignature, pngChunk('IHDR', 13), pngChunk('acTL', 8));
  assert.deepEqual(sourceFormat.sniffImageSource(ascii('GIF89a')), {
    container: 'gif', isImage: true, animatedLikely: true,
  });
  assert.deepEqual(sourceFormat.sniffImageSource(pngSignature), {
    container: 'png', isImage: true, animatedLikely: false,
  });
  assert.deepEqual(sourceFormat.sniffImageSource(apng), {
    container: 'apng', isImage: true, animatedLikely: true,
  });
  const animatedWebp = concat(ascii('RIFF'), le32(20), ascii('WEBP'), ascii('ANIM'), le32(6), new Uint8Array(6));
  assert.deepEqual(sourceFormat.sniffImageSource(animatedWebp), {
    container: 'webp', isImage: true, animatedLikely: true,
  });
  const avif = concat(Uint8Array.from([0, 0, 0, 16]), ascii('ftyp'), ascii('avif'), new Uint8Array(4));
  assert.deepEqual(sourceFormat.sniffImageSource(avif), {
    container: 'avif', isImage: true, animatedLikely: false,
  });
  assert.equal(sourceFormat.sniffImageSource(ascii('not-media')).isImage, false);
});

test('animated WebP mux keeps RIFF size and animation chunks structurally valid', () => {
  const bytes = (text) => Uint8Array.from([...text].map((char) => char.charCodeAt(0)));
  const frame = new Uint8Array([
    ...bytes('RIFF'), 15, 0, 0, 0, ...bytes('WEBP'),
    ...bytes('VP8L'), 2, 0, 0, 0, 0x2f, 0x00, 0,
  ]);
  const image = webp.extractWebpImageChunks(frame.buffer);
  assert.ok(image);
  const output = webp.animatedWebpBytes([image, image], 16, 8, 10, 0);
  assert.ok(output);
  const result = new Uint8Array(output);
  assert.equal(String.fromCharCode(...result.slice(0, 4)), 'RIFF');
  assert.equal(String.fromCharCode(...result.slice(8, 12)), 'WEBP');
  assert.equal(new DataView(result.buffer).getUint32(4, true), result.length - 8);
  const text = String.fromCharCode(...result);
  assert.equal((text.match(/ANMF/g) ?? []).length, 2);
  assert.match(text, /VP8X/);
  assert.match(text, /ANIM/);
});

test('APNG experiment emits acTL/fcTL/fdAT without changing the stable encoder path', () => {
  const onePixel = Uint8Array.from(Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    'base64'));
  const output = apng.buildAnimatedPng([onePixel.buffer, onePixel.buffer], 10, 0);
  assert.ok(output);
  const text = Buffer.from(output).toString('latin1');
  assert.equal(text.slice(0, 8), '\x89PNG\r\n\x1a\n');
  assert.match(text, /acTL/);
  assert.match(text, /fcTL/);
  assert.match(text, /fdAT/);
  assert.match(text, /IEND/);
});

test('loop engine scores seams with explainable weights and falls back from risky crossfade', () => {
  const start = { luminance: 0.5, color: 0.5, structure: 0.5, motionX: 0, motionY: 0,
    speed: 0.1, subject: 0.4, exposure: 0.5, hardCut: false, blur: 0, textChange: 0 };
  const end = { ...start, motionX: 0.9, speed: 0.9, subject: 0.9 };
  const score = loopEngine.scoreLoopSeam(start, end);
  const plan = loopEngine.chooseLoopPlan(score, 1000, 5000);
  assert.ok(score.score >= 0 && score.score <= 1);
  assert.equal(plan.strategy, 'pingPong');
  assert.match(plan.explanation, /往返/);
});

test('image export page saves generated files through the existing gallery service', () => {
  assert.match(page, /SaveButton/);
  assert.match(page, /saveMediaFile\(ctx, result\.outputPath/);
  assert.match(page, /源文件不会被覆盖/);
});
