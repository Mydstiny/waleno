import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

// 动态照片壁纸：原生片段导出 + 系统动态照片资产 + 分离的保存/交接状态。
const editor = readEtsSource(new URL('../../entry/src/main/ets/pages/MovingPhotoEditorPage.ets', import.meta.url));
const service = readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoService.ets', import.meta.url));
const native = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/clip_exporter.cpp', import.meta.url), 'utf8');
const cmake = readFileSync(new URL('../../entry/src/main/cpp/CMakeLists.txt', import.meta.url), 'utf8');
const pages = readFileSync(new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url), 'utf8');
const diagnostics = readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoDiagnostics.ets', import.meta.url));
const frameSequenceService = readEtsSource(new URL('../../entry/src/main/ets/services/AnimatedMovingPhotoService.ets', import.meta.url));
const encoder = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/video_encoder_config.cpp', import.meta.url), 'utf8');
const frameNative = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/frame_sequence_exporter.cpp', import.meta.url), 'utf8');
const nativeHeader = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/clip_exporter.h', import.meta.url), 'utf8');
const nativeNapi = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/napi_moving_photo.cpp', import.meta.url), 'utf8');
const nativeTypes = readFileSync(new URL('../../entry/src/main/cpp/types/libmovingphoto/Index.d.ts', import.meta.url), 'utf8');
const movingCmake = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/CMakeLists.txt', import.meta.url), 'utf8');
const imageExportPage = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperImageExportPage.ets', import.meta.url));
const preencoded = readEtsSource(new URL('../../entry/src/main/ets/services/PreencodedMovingPhoto.ets', import.meta.url));
const hiddenVideoProbe = readEtsSource(new URL('../../entry/src/main/ets/services/HiddenVideoWallpaperProbe.ets', import.meta.url));

test('native exporter enforces the 3 s / 90 frame wallpaper limit, writes covertime, re-encodes H.264 and keeps audio optional', () => {
  assert.match(cmake, /add_subdirectory\(movingphoto\)/);
  assert.match(native, /constexpr int64_t kMaxClipUs = 3000000;/);
  assert.match(native, /constexpr int kMaxFrames = 90;/);
  assert.match(native, /"com\.openharmony\.covertime"/);
  assert.match(native, /StartMotionEncoder\(size,/);
  assert.match(encoder, /OH_VideoEncoder_CreateByMime\(OH_AVCODEC_MIMETYPE_VIDEO_AVC\)/);
  assert.match(native, /OH_AVDemuxer_SeekToTime\(s\.demuxer, std::max<int64_t>\(0, \(startUs - req\.inputTimelineOffsetUs\) \/ 1000\), SEEK_MODE_PREVIOUS_SYNC\)/);
  assert.match(native, /oattr\.pts >= startUs && oattr\.pts >= nextKeepUs/);
  assert.match(native, /keepAudio = false;   \/\/ 音轨格式不被接受时生成无声视频/);
  assert.match(pages, /"pages\/MovingPhotoEditorPage"/);
});

test('moving photo is saved as one MOVING_PHOTO asset with image and video resources, then verified', () => {
  const save = methodBody(service, 'export async function saveMovingPhoto(');
  assert.match(save, /subtype: photoAccessHelper\.PhotoSubtype\.MOVING_PHOTO/);
  assert.match(save, /ResourceType\.IMAGE_RESOURCE/);
  assert.match(save, /ResourceType\.VIDEO_RESOURCE/);
  assert.match(save, /await helper\.applyChanges\(request\);/);
  assert.match(save, /readSubtype\(asset, result\);/);
});

test('gallery handoff preserves moving-photo MIME and keeps an older-gallery JPEG fallback', () => {
  const open = methodBody(service, 'export async function openGallery(');
  assert.match(open, /PhotoViewMIMETypes\.MOVING_PHOTO_IMAGE_TYPE/);
  assert.match(service, /type: 'image\/jpeg'/);
  assert.match(open, /await ctx\.startAbility\(movingPhotoWant\)/);
  assert.match(service, /await ctx\.startAbility\(jpegWant\)/);
});

test('cover comes from the exported clip and saving only happens inside the SaveButton grant', () => {
  assert.match(editor, /return generateCover\(clipOut, Math\.min\(coverRel/);
  assert.match(editor, /SaveDescription\.SAVE_TO_GALLERY[\s\S]*?SaveButtonOnClickResult\.SUCCESS\) \{\s*this\.saveToGallery\(\);/);
});

test('result states stay separate and never claim the wallpaper was set by the app', () => {
  assert.match(editor, /'已打开系统图库，请确认锁屏壁纸'/);
  assert.match(editor, /'请按照操作说明手动设置锁屏壁纸'/);
  assert.match(editor, /'你尚未完成壁纸设置'/);
  assert.match(editor, /'动态照片已经保存到图库，请按照操作说明手动设置。'/);
  assert.doesNotMatch(editor, /壁纸设置成功/);
  // 预览只循环播放选中片段。
  assert.match(methodBody(editor, 'private onVideoUpdate(timeSec: number): void'), /this\.seekTo\(this\.rangeStart\);/);
});

test('moving photo diagnostics cannot hang forever when requestMovingPhoto never calls back', () => {
  assert.match(diagnostics, /MOVING_PHOTO_CALLBACK_TIMEOUT_MS: number = 20000/);
  assert.match(diagnostics, /requestImageData/);
  assert.match(diagnostics, /requestVideoFile/);
  assert.match(diagnostics, /direct resource fallback/);
  assert.match(diagnostics, /cancelRequest/);
  assert.match(diagnostics, /requestMovingPhoto callback timed out/);
  assert.match(diagnostics, /clearTimeout\(timer\)/);
  assert.match(diagnostics, /requestMovingPhoto timeout/);
});

test('animated image frames have a bounded WPEF contract and route through the native H.264 encoder', () => {
  assert.match(frameSequenceService, /const MAX_FRAME_COUNT: number = 90/);
  assert.match(frameSequenceService, /const MAX_DURATION_MS: number = 2900/);
  assert.match(frameSequenceService, /WPEF_VERSION/);
  assert.match(frameSequenceService, /PIXEL_FORMAT_RGBA8888/);
  assert.match(frameSequenceService, /readPixelsToBuffer/);
  assert.match(frameSequenceService, /movingnapi\.exportFrameSequence/);
  assert.match(frameSequenceService, /removeSequence\(options\.sequencePath\)/);
  assert.match(frameNative, /std::memcmp\(magic, "WPEF", 4\)/);
  assert.match(frameNative, /ReadU64\(input, frameBytes\)[\s\S]*?ReadU32\(input, reserved\)/);
  assert.match(frameNative, /constexpr uint32_t kMaxFrames = 90/);
  assert.match(frameNative, /constexpr uint64_t kMaxPayloadBytes = 256ULL \* 1024ULL \* 1024ULL/);
  assert.match(frameNative, /kMaxOutputDimension = 4096/);
  assert.match(frameNative, /strideValid/);
  assert.match(frameNative, /finiteRequest/);
  assert.match(nativeNapi, /GetInt64/);
  assert.match(nativeNapi, /GetInt\(/);
  assert.match(frameNative, /StartMotionEncoder\(size,/);
  assert.match(frameNative, /com\.openharmony\.covertime/);
  assert.match(nativeHeader, /ClipResult ExportFrameSequence\(const FrameSequenceRequest &req, FrameSequenceInput \*stream = nullptr\)/);
  assert.match(movingCmake, /frame_sequence_exporter\.cpp/);
  assert.match(nativeTypes, /exportFrameSequence/);
  assert.match(readFileSync(new URL('../../entry/src/main/cpp/movingphoto/napi_moving_photo.cpp', import.meta.url), 'utf8'),
    /if \(argc < 1\) \{[\s\S]*?badArgs[\s\S]*?\} else if \(g_busy\.exchange\(true\)\)/);
});

test('frame sequence writer preserves source dimensions and rejects inconsistent frame layouts', () => {
  assert.match(frameSequenceService, /scaledSize\(info\.width, info\.height/);
  assert.match(frameSequenceService, /frame\.format !== first\.format/);
  assert.match(frameSequenceService, /frame\.stride !== first\.stride/);
  assert.match(frameSequenceService, /frame\.bytes\.byteLength !== first\.bytes\.byteLength/);
  assert.match(frameSequenceService, /sequencePath: options\.sequencePath/);
});

test('image export pages hand live-photo conversion to the unified converter instead of a second pipeline', () => {
  assert.doesNotMatch(imageExportPage, /exportAnimatedImageMovingClip|startMovingPhotoExport|saveMovingPhotoToGallery/);
  assert.match(imageExportPage, /openMovingPhotoConverter\(\)/);
  assert.doesNotMatch(imageExportPage, /pages\/MovingPhotoEditorPage/);
  assert.match(imageExportPage, /pages\/MotionWallpaperPage/);
  assert.match(imageExportPage, /SaveDescription\.SAVE_TO_GALLERY/);
});

test('pre-encoded fallback fails closed and only copies a complete AVC MP4', () => {
  assert.match(preencoded, /inspectPreencodedMovingPhoto/);
  assert.match(preencoded, /\.mp4\$\/i/);
  assert.match(preencoded, /range\.startMs !== 0/);
  assert.match(preencoded, /info\.hasAudio \|\| info\.rotation !== 0/);
  assert.match(preencoded, /layout\.outW !== info\.width/);
  assert.match(preencoded, /box\.type === 'avc1' \|\| box\.type === 'avc3'/);
  assert.match(preencoded, /\['hvc1', 'hev1', 'vp09', 'av01', 'mp4v', 'jpeg'\]/);
  assert.match(preencoded, /state\.avcEntries !== 1/);
  assert.match(preencoded, /copyPreencodedMovingPhoto/);
  assert.match(editor, /copyPreencodedMovingPhoto\(this\.sourcePath, clipOut\)/);
  assert.match(editor, /动态照片元数据仍需系统图库验证/);
});

test('documented setVideo is probed separately and keeps the system-app boundary explicit', () => {
  assert.match(hiddenVideoProbe, /probeHiddenSetVideo/);
  assert.match(hiddenVideoProbe, /availableAtRuntime/);
  assert.match(nativeNapi, /napi_load_module\(env, "@ohos\.wallpaper"/);
  assert.match(nativeNapi, /RejectHiddenVideoCall/);
  assert.match(editor, /尝试系统视频壁纸接口/);
  assert.match(editor, /系统 setVideo 未接受/);
});
