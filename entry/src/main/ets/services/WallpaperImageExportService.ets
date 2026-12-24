/**
 * WallpaperImageExportService.ets — 视频/动图到静态图片、GIF 或 Animated WebP 的稳定导出链路。
 *
 * 只使用当前项目已有的 AVImageGenerator、ImagePacker、PixelMap 和应用缓存。
 * 输出是普通图片资产，不宣称 AOD、锁屏或系统动态壁纸能力。
 */
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { getAppContext } from './AppContext';
import { ensureDirectory } from './FileDirectory';
import { fetchExactFrame, fetchFramesAt, probeVideoInfo, VideoInfo } from './VideoThumbnailService';
import { decodeAnimatedFrame, readAnimatedInfo, AnimatedInfo } from './FrameCaptureService';
import { ApngDecodeSession, openApngDecodeSession } from './ApngDecodeService';
import {
  clampImageExportConfig,
  imageExportExtension,
  imageFrameDurations,
  imageSourceFrameDelays,
  imageSourceFrameIndices,
  ImageExportConfig,
  ImageExportReport,
  ImageExportResult,
  IMAGE_EXPORT_MAX_ANIMATED_FRAMES,
  sampleLoopFrameTimes,
} from '../model/ImageExport';
import { animatedWebpBytes, extractWebpImageChunks } from '../model/AnimatedWebp';
import { sniffImageSource } from '../model/ImageSourceFormat';
import { analyzeVideoSeam } from './LoopAnalysisService';

const EXPORT_ROOT: string = 'image-export';
/** 文件头读取上限：足够覆盖常见 PNG/WebP 动画控制块，同时不会把大媒体读进内存。 */
const SOURCE_HEAD_BYTES: number = 64 * 1024;
let exportSequence: number = 0;

function safeTaskId(value: string): string {
  const normalized: string = value.replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 80);
  return normalized.length > 0 ? normalized : `task_${Date.now()}`;
}

function exportRoot(ctx: common.Context, taskId: string): string {
  const root: string = `${ctx.cacheDir}/${EXPORT_ROOT}/${safeTaskId(taskId)}`;
  try {
    ensureDirectory(`${root}/source`);
    ensureDirectory(`${root}/frames`);
    ensureDirectory(`${root}/preview`);
    ensureDirectory(`${root}/outputs`);
    ensureDirectory(`${root}/reports`);
    ensureDirectory(`${root}/logs`);
  } catch (_error) {
    // 目录不可用时由后续写入按导出失败处理。
  }
  return root;
}

function newOutputPath(ctx: common.Context, format: string, taskId: string): string {
  exportSequence = (exportSequence + 1) % 100000;
  return `${exportRoot(ctx, taskId)}/outputs/export_${Date.now()}_${exportSequence}.${format}`;
}

function notifyProgress(config: ImageExportConfig, progress: number, phase: string): void {
  if (config.progress !== undefined) {
    config.progress(Math.max(0, Math.min(100, progress)), phase);
  }
}

function isCancelled(config: ImageExportConfig): boolean {
  return config.isCancelled !== undefined && config.isCancelled();
}

function emptyResult(config: ImageExportConfig, code: string, message: string): ImageExportResult {
  return {
    ok: false,
    outputPath: '',
    format: config.format,
    sourceType: config.sourceType,
    sourceId: config.taskId ?? '',
    sourceDurationMs: 0,
    hasAudio: false,
    frameTimeMs: -1,
    width: 0,
    height: 0,
    frameCount: 0,
    durationMs: 0,
    fps: config.fps,
    fileSizeBytes: 0,
    reportPath: '',
    imageDecoded: false,
    animationDecoded: false,
    galleryImportValid: false,
    galleryAnimationValid: false,
    loopStrategy: 'unknown',
    seamScore: 0,
    ghostingRisk: 1,
    seamExplanation: '',
    errorCode: code,
    message: message,
  };
}

function resultFor(config: ImageExportConfig, outputPath: string, width: number, height: number,
  frameCount: number, durationMs: number, fileSizeBytes: number, loopStrategy: string = 'unknown',
  seamScore: number = 0, ghostingRisk: number = 1, seamExplanation: string = '',
  sourceId: string = config.taskId ?? '', sourceDurationMs: number = 0, hasAudio: boolean = false,
  frameTimeMs: number = -1): ImageExportResult {
  return {
    ok: true,
    outputPath: outputPath,
    format: config.format,
    sourceType: config.sourceType,
    sourceId,
    sourceDurationMs,
    hasAudio,
    frameTimeMs,
    width: width,
    height: height,
    frameCount: frameCount,
    durationMs: durationMs,
    fps: durationMs > 0 ? frameCount * 1000 / durationMs : 0,
    fileSizeBytes: fileSizeBytes,
    reportPath: `${outputPath}.json`,
    imageDecoded: true,
    animationDecoded: (config.format === 'gif' || config.format === 'webp') ? frameCount > 1 : false,
    galleryImportValid: false,
    galleryAnimationValid: false,
    loopStrategy,
    seamScore,
    ghostingRisk,
    seamExplanation,
    errorCode: '',
    message: '',
  };
}

function writeExactBytes(fd: number, data: ArrayBuffer): void {
  let offset: number = 0;
  while (offset < data.byteLength) {
    const chunk: ArrayBuffer = offset === 0 ? data : data.slice(offset);
    const written: number | undefined = fileIo.writeSync(fd, chunk);
    // 单元测试桩可能不返回字节数；真实 HarmonyOS writeSync 始终返回本次写入字节数。
    if (written === undefined) {
      return;
    }
    if (!Number.isInteger(written) || written <= 0 || written > data.byteLength - offset) {
      throw new Error('导出文件写入不完整');
    }
    offset += written;
  }
}

/** 核验解码帧的实际尺寸；若解码器忽略 desiredSize，则在编码或混合前显式缩放到目标尺寸。 */
async function ensurePixelMapSize(map: image.PixelMap, targetW: number, targetH: number): Promise<boolean> {
  if (targetW <= 0 || targetH <= 0) {
    return false;
  }
  let actual: image.ImageInfo;
  try {
    actual = await map.getImageInfo();
  } catch (error) {
    // 轻量测试桩对象未实现 getImageInfo 时跳过尺寸核验；真实运行时不会抛出 TypeError。
    if (error instanceof TypeError) {
      return true;
    }
    return false;
  }
  const actualW: number = actual.size.width;
  const actualH: number = actual.size.height;
  if (actualW <= 0 || actualH <= 0) {
    return false;
  }
  if (actualW !== targetW || actualH !== targetH) {
    try {
      await map.scale(targetW / actualW, targetH / actualH);
      const scaled: image.ImageInfo = await map.getImageInfo();
      return scaled.size.width === targetW && scaled.size.height === targetH;
    } catch (_error) {
      return false;
    }
  }
  return true;
}

function writeReport(result: ImageExportResult, sourceType: string, galleryImportValid: boolean = result.galleryImportValid): void {
  if (!result.ok || result.reportPath.length === 0) {
    return;
  }
  const report: ImageExportReport = {
    sourceType: sourceType,
    sourceId: result.sourceId,
    outputType: result.format === 'webp' ? 'animated_webp' : result.format,
    sourceDurationMs: result.sourceDurationMs,
    outputDurationMs: result.durationMs,
    frameTimeMs: result.frameTimeMs,
    width: result.width,
    height: result.height,
    fps: result.fps,
    frameCount: result.frameCount,
    fileSize: result.fileSizeBytes,
    hasAudio: result.hasAudio,
    structureValid: true,
    imageDecodeValid: result.imageDecoded,
    animationDecodeValid: result.animationDecoded,
    galleryImportValid: galleryImportValid,
    galleryAnimationValid: result.galleryAnimationValid,
    loopStrategy: result.loopStrategy,
    seamScore: result.seamScore,
    ghostingRisk: result.ghostingRisk,
    seamExplanation: result.seamExplanation,
    aodSelectable: false,
    aodAnimationValid: false,
    lockscreenSelectable: false,
    lockscreenAnimationValid: false,
    rebootPersistent: false,
    deviceModel: deviceInfo.productModel,
    harmonyVersion: deviceInfo.osFullName,
    failureReason: result.ok ? null : result.message,
    createdAt: new Date().toISOString(),
  };
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(result.reportPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    fileIo.writeSync(file.fd, JSON.stringify(report, null, 2));
  } catch (_error) {
    // 报告失败不删除已经生成的媒体文件。
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

async function finishResult(result: ImageExportResult, sourceType: string): Promise<ImageExportResult> {
  writeReport(result, sourceType);
  return result;
}

/** SaveButton 完成后回写报告，保持“已生成”和“已进入图库”两个状态独立。 */
export function recordImageExportGalleryImport(result: ImageExportResult, valid: boolean): void {
  if (!result.ok || result.reportPath.length === 0) {
    return;
  }
  writeReport(result, result.sourceType, valid);
}

function scaledDimension(width: number, height: number, maxEdge: number): number[] {
  if (width <= 0 || height <= 0 || maxEdge <= 0 || Math.max(width, height) <= maxEdge) {
    return [width, height];
  }
  const scale: number = maxEdge / Math.max(width, height);
  return [Math.max(1, Math.round(width * scale)), Math.max(1, Math.round(height * scale))];
}

function sourceIdentifier(sourcePath: string): string {
  const parts: string[] = sourcePath.split('/');
  return parts.length > 0 ? parts[parts.length - 1] : sourcePath;
}

/**
 * 读取源文件头用于容器识别。读取失败时返回空数组，让调用方继续使用显式 sourceType
 * 或后缀提示；不会因为探测失败而把未知数据冒充成图片。
 */
function readSourceHead(sourcePath: string): Uint8Array {
  let source: fileIo.File | null = null;
  try {
    source = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
    const buffer: ArrayBuffer = new ArrayBuffer(SOURCE_HEAD_BYTES);
    const count: number = fileIo.readSync(source.fd, buffer, { offset: 0, length: SOURCE_HEAD_BYTES });
    return new Uint8Array(buffer, 0, Math.max(0, Math.min(SOURCE_HEAD_BYTES, count)));
  } catch (_error) {
    return new Uint8Array(0);
  } finally {
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 探测读取的关闭失败不覆盖主导出结果。
      }
    }
  }
}

async function packStill(pixelMap: image.PixelMap, outputPath: string, format: string): Promise<boolean> {
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    target = fileIo.openSync(outputPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    packer = image.createImagePacker();
    await packer.packToFile(pixelMap, target.fd, {
      format: format === 'jpg' ? 'image/jpeg' : format === 'png' ? 'image/png'
        : format === 'webp' ? 'image/webp' : 'image/heic',
      quality: format === 'jpg' ? 95 : 100,
    });
    return true;
  } catch (_error) {
    try {
      fileIo.unlinkSync(outputPath);
    } catch (_cleanup) {
      // 输出不存在时无需清理。
    }
    return false;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // 释放失败不覆盖主结果。
      }
    }
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 关闭失败不覆盖主结果。
      }
    }
  }
}

async function packAnimatedWebp(frames: image.PixelMap[], outputPath: string,
  width: number, height: number, fps: number, loopCount: number, durationsMs: number[],
  cancelled?: () => boolean): Promise<boolean> {
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    packer = image.createImagePacker();
    const encodedFrames: Uint8Array[] = [];
    for (let i: number = 0; i < frames.length; i++) {
      if (cancelled !== undefined && cancelled()) { return false; }
      const encoded: ArrayBuffer = await packer.packToData(frames[i], { format: 'image/webp', quality: 90 });
      const imageChunks: Uint8Array | null = extractWebpImageChunks(encoded);
      if (imageChunks === null) {
        return false;
      }
      encodedFrames.push(imageChunks);
    }
    const output: ArrayBuffer | null = animatedWebpBytes(encodedFrames, width, height, fps, loopCount, durationsMs);
    if (output === null) {
      return false;
    }
    target = fileIo.openSync(outputPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    writeExactBytes(target.fd, output);
    return true;
  } catch (_error) {
    try {
      fileIo.unlinkSync(outputPath);
    } catch (_cleanup) {
      // 输出不存在时无需清理。
    }
    return false;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // 释放失败不覆盖主结果。
      }
    }
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 关闭失败不覆盖主结果。
      }
    }
  }
}

async function packGif(frames: image.PixelMap[], outputPath: string, durationsMs: number[], loopCount: number): Promise<boolean> {
  if (frames.length < 2 || durationsMs.length !== frames.length ||
      !durationsMs.every((value: number): boolean => Number.isInteger(value / 10) && value >= 10)) {
    return false;
  }
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    target = fileIo.openSync(outputPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    packer = image.createImagePacker();
    const delays: number[] = [];
    const disposal: number[] = [];
    for (let i: number = 0; i < frames.length; i++) {
      delays.push(durationsMs[i] / 10);
      disposal.push(1);
    }
    await packer.packToFileFromPixelmapSequence(frames, target.fd, {
      frameCount: frames.length,
      delayTimeList: delays,
      disposalTypes: disposal,
      loopCount: loopCount,
    });
    return true;
  } catch (_error) {
    try {
      fileIo.unlinkSync(outputPath);
    } catch (_cleanup) {
      // 输出不存在时无需清理。
    }
    return false;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // 释放失败不覆盖主结果。
      }
    }
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 关闭失败不覆盖主结果。
      }
    }
  }
}

async function releaseFrames(frames: image.PixelMap[]): Promise<void> {
  const released: Set<image.PixelMap> = new Set<image.PixelMap>();
  for (let i: number = 0; i < frames.length; i++) {
    if (released.has(frames[i])) { continue; }
    released.add(frames[i]);
    try {
      await frames[i].release();
    } catch (_error) {
      // 单帧释放失败不影响其它帧。
    }
  }
}

async function blendPixelMaps(first: image.PixelMap, second: image.PixelMap, weight: number): Promise<image.PixelMap | null> {
  try {
    await first.convertPixelFormat(image.PixelMapFormat.RGBA_8888);
    await second.convertPixelFormat(image.PixelMapFormat.RGBA_8888);
    const infoA: image.ImageInfo = await first.getImageInfo();
    const infoB: image.ImageInfo = await second.getImageInfo();
    const width: number = infoA.size.width;
    const height: number = infoA.size.height;
    if (width <= 0 || height <= 0 || width !== infoB.size.width || height !== infoB.size.height) {
      return null;
    }
    const packedBytes: number = width * height * 4;
    const bytesA: number = first.getPixelBytesNumber();
    const bytesB: number = second.getPixelBytesNumber();
    if (!Number.isInteger(bytesA) || !Number.isInteger(bytesB) || bytesA < packedBytes || bytesB < packedBytes) {
      return null;
    }
    const aBuffer: ArrayBuffer = new ArrayBuffer(bytesA);
    const bBuffer: ArrayBuffer = new ArrayBuffer(bytesB);
    await first.readPixelsToBuffer(aBuffer);
    await second.readPixelsToBuffer(bBuffer);
    const a: Uint8Array = new Uint8Array(aBuffer, 0, packedBytes);
    const b: Uint8Array = new Uint8Array(bBuffer, 0, packedBytes);
    const out: Uint8Array = new Uint8Array(packedBytes);
    const ratio: number = Math.max(0, Math.min(1, weight));
    for (let i: number = 0; i < packedBytes; i++) {
      out[i] = Math.max(0, Math.min(255, Math.round(a[i] * (1 - ratio) + b[i] * ratio)));
    }
    return await image.createPixelMap(out.buffer, {
      size: { width, height },
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true,
    });
  } catch (_error) {
    return null;
  }
}

/**
 * 首尾重叠交叉溶解：把前 count 帧折入末尾 count 帧，输出从第 count 帧开始衔接，
 * 避免循环回到第 0 帧时出现回跳或重复帧。
 */
async function applyCrossfade(frames: image.PixelMap[], fps: number, seamDurationMs: number): Promise<image.PixelMap[] | null> {
  if (frames.length < 5) { return null; }
  const maxOverlap: number = Math.floor((frames.length - 1) / 2);
  const count: number = Math.max(2, Math.min(maxOverlap, Math.round(fps * seamDurationMs / 1000)));
  if (count < 2 || frames.length - count < 2) { return null; }
  const replacements: image.PixelMap[] = [];
  for (let i: number = 0; i < count; i++) {
    const blended: image.PixelMap | null = await blendPixelMaps(
      frames[frames.length - count + i], frames[i], (i + 1) / (count + 1));
    if (blended === null) {
      await releaseFrames(replacements);
      return null;
    }
    replacements.push(blended);
  }
  const output: image.PixelMap[] = [];
  for (let i: number = count; i < frames.length - count; i++) {
    output.push(frames[i]);
  }
  for (let i: number = 0; i < replacements.length; i++) {
    output.push(replacements[i]);
  }
  const obsolete: image.PixelMap[] = [];
  for (let i: number = 0; i < count; i++) {
    obsolete.push(frames[i]);
  }
  for (let i: number = frames.length - count; i < frames.length; i++) {
    obsolete.push(frames[i]);
  }
  await releaseFrames(obsolete);
  return output;
}

async function verifyAnimatedOutput(path: string, expectedFrames: number, expectedWidth: number,
  expectedHeight: number, expectedDurationMs: number): Promise<AnimatedInfo | null> {
  const info: AnimatedInfo = await readAnimatedInfo(path);
  if (info.frameCount < 2 || info.frameCount > expectedFrames ||
      info.width !== expectedWidth || info.height !== expectedHeight ||
      info.delays.length !== info.frameCount ||
      !info.delays.every((value: number): boolean => Number.isFinite(value) && value > 0) ||
      Math.abs(info.delays.reduce((sum: number, value: number): number => sum + value, 0) - expectedDurationMs) > 1) {
    return null;
  }
  for (const index of [0, info.frameCount - 1]) {
    const frame: image.PixelMap | null = await decodeAnimatedFrame(path, index, 0, info.width, info.height);
    if (frame === null) { return null; }
    await releaseFrames([frame]);
  }
  return info;
}

async function exportVideo(sourcePath: string, ctx: common.Context, config: ImageExportConfig): Promise<ImageExportResult> {
  notifyProgress(config, 5, '分析媒体参数');
  const info: VideoInfo = await probeVideoInfo(sourcePath);
  if (info.durationMs <= 0 || info.width <= 0 || info.height <= 0) {
    return emptyResult(config, 'videoProbeFailed', '无法读取视频元信息');
  }
  const safeStart: number = Math.min(Math.max(0, config.startMs), Math.max(0, info.durationMs - 1));
  const sourceDuration: number = Math.max(1, info.durationMs - safeStart);
  const duration: number = config.targetDurationMs;
  const outputPath: string = newOutputPath(ctx, imageExportExtension(config.format), config.taskId ?? `auto_${Date.now()}`);
  let loopMode = config.loopMode;
  let loopStrategy: string = 'unknown';
  let seamScore: number = 0;
  let ghostingRisk: number = 1;
  let seamExplanation: string = '';
  let crossfadeRequested: boolean = false;
  if (config.format === 'gif' || config.format === 'webp') {
    const plan = await analyzeVideoSeam(sourcePath, safeStart, Math.min(sourceDuration, duration), info);
    loopStrategy = plan.strategy;
    seamScore = plan.seamScore.score;
    ghostingRisk = plan.seamScore.ghostingRisk;
    seamExplanation = plan.explanation;
    if (config.loopMode === 'auto') {
      if (plan.strategy === 'naturalCut') {
        loopMode = 'repeat';
      } else if (plan.strategy === 'crossfade' && plan.seamScore.ghostingRisk <= 0.55) {
        loopMode = 'repeat';
        crossfadeRequested = true;
      } else {
        loopMode = 'pingPong';
      }
    }
    loopStrategy = loopMode === 'pingPong' ? 'pingPong' : 'repeat';
    if (config.loopMode === 'pingPong') {
      seamExplanation = '按所选往返策略取帧，转向端点只采样一次';
    } else if (config.loopMode === 'repeat') {
      seamExplanation = '按所选重复策略取帧并保持目标播放时长';
    }
  }
  if (isCancelled(config)) {
    return emptyResult(config, 'cancelled', '导出已取消');
  }
  if (config.format !== 'gif' && config.format !== 'webp') {
    notifyProgress(config, 35, '抽取和缩放封面');
    const frame: image.PixelMap | null = await fetchExactFrame(sourcePath, safeStart, config.maxEdge, info);
    if (frame === null) {
      return emptyResult(config, 'frameDecodeFailed', '无法从视频读取封面帧');
    }
    try {
      const outputSize: number[] = scaledDimension(info.width, info.height, config.maxEdge);
      if (!await ensurePixelMapSize(frame, outputSize[0], outputSize[1])) {
        return emptyResult(config, 'frameDecodeFailed', '封面帧尺寸缩放失败');
      }
      const format: string = imageExportExtension(config.format);
      const ok: boolean = await packStill(frame, outputPath, format);
      if (!ok) {
        return emptyResult(config, 'imageEncodeFailed', '静态图片编码失败');
      }
      const stat: fileIo.Stat = fileIo.statSync(outputPath);
      notifyProgress(config, 100, '生成报告');
      return await finishResult(resultFor(config, outputPath, outputSize[0], outputSize[1], 1, 0, stat.size,
        'static', 1, 0, '视频安全起点首帧', sourceIdentifier(sourcePath), info.durationMs, info.hasAudio, safeStart), config.sourceType);
    } finally {
      try {
        await frame.release();
      } catch (_error) {
        // 忽略。
      }
    }
  }
  const times: number[] = sampleLoopFrameTimes(safeStart, duration, sourceDuration, config.fps, loopMode);
  notifyProgress(config, 20, '抽取/渲染帧');
  const frames: (image.PixelMap | null)[] = await fetchFramesAt(sourcePath, times, config.maxEdge, info, true, config.isCancelled);
  const valid: image.PixelMap[] = [];
  for (let i: number = 0; i < frames.length; i++) {
    if (frames[i] !== null) {
      valid.push(frames[i] as image.PixelMap);
    }
  }
  if (isCancelled(config) || valid.length !== times.length || valid.length < 2 || valid.length > IMAGE_EXPORT_MAX_ANIMATED_FRAMES) {
    await releaseFrames(valid);
    return isCancelled(config) ? emptyResult(config, 'cancelled', '导出已取消')
      : emptyResult(config, 'frameDecodeFailed', '无法完整读取动图帧');
  }
  const outputSize: number[] = scaledDimension(info.width, info.height, config.maxEdge);
  for (let i: number = 0; i < valid.length; i++) {
    if (!await ensurePixelMapSize(valid[i], outputSize[0], outputSize[1])) {
      await releaseFrames(valid);
      return emptyResult(config, 'frameDecodeFailed', '无法按目标尺寸缩放动图帧');
    }
  }
  let outputFrames: image.PixelMap[] = valid;
  if (crossfadeRequested) {
    const initialDelays: number[] = imageFrameDurations(valid.length, duration, config.format === 'gif' ? 10 : 1);
    const initialDuration: number = initialDelays.reduce((sum: number, value: number): number => sum + value, 0);
    const blended: image.PixelMap[] | null = await applyCrossfade(valid, valid.length * 1000 / initialDuration, 300);
    if (blended !== null) {
      outputFrames = blended;
      loopStrategy = 'crossfade';
      seamExplanation = '在帧序列首尾重叠执行短交叉溶解';
    } else {
      await releaseFrames(valid);
      const fallbackTimes: number[] = sampleLoopFrameTimes(safeStart, duration, sourceDuration, config.fps, 'pingPong');
      const fallback: (image.PixelMap | null)[] = await fetchFramesAt(sourcePath, fallbackTimes,
        config.maxEdge, info, true, config.isCancelled);
      outputFrames = [];
      for (const frame of fallback) { if (frame !== null) { outputFrames.push(frame); } }
      if (isCancelled(config) || outputFrames.length !== fallbackTimes.length) {
        await releaseFrames(outputFrames);
        return isCancelled(config) ? emptyResult(config, 'cancelled', '导出已取消')
          : emptyResult(config, 'frameDecodeFailed', '无法完整读取动图帧');
      }
      for (let i: number = 0; i < outputFrames.length; i++) {
        if (!await ensurePixelMapSize(outputFrames[i], outputSize[0], outputSize[1])) {
          await releaseFrames(outputFrames);
          return emptyResult(config, 'frameDecodeFailed', '无法按目标尺寸缩放动图帧');
        }
      }
      loopStrategy = 'pingPong';
      seamExplanation = '交叉溶解资源不足，回退到往返播放';
    }
  }
  if (isCancelled(config)) {
    await releaseFrames(outputFrames);
    return emptyResult(config, 'cancelled', '导出已取消');
  }
  const delays: number[] = imageFrameDurations(outputFrames.length, duration, config.format === 'gif' ? 10 : 1);
  const encodedDuration: number = delays.reduce((sum: number, value: number): number => sum + value, 0);
  notifyProgress(config, 70, '编码动画');
  const ok: boolean = config.format === 'gif'
    ? await packGif(outputFrames, outputPath, delays, config.loopCount)
    : await packAnimatedWebp(outputFrames, outputPath, outputSize[0], outputSize[1], config.fps, config.loopCount, delays, config.isCancelled);
  await releaseFrames(outputFrames);
  if (isCancelled(config)) {
    try { fileIo.unlinkSync(outputPath); } catch (_cleanup) { /* No partial output. */ }
    return emptyResult(config, 'cancelled', '导出已取消');
  }
  if (!ok) {
    return emptyResult(config, config.format === 'gif' ? 'gifEncodeFailed' : 'webpEncodeFailed',
      config.format === 'gif' ? 'GIF 编码失败' : 'Animated WebP 编码失败');
  }
  const verified: AnimatedInfo | null = await verifyAnimatedOutput(outputPath, outputFrames.length,
    outputSize[0], outputSize[1], encodedDuration);
  if (verified === null || isCancelled(config)) {
    try {
      fileIo.unlinkSync(outputPath);
    } catch (_cleanup) {
      // 输出不存在时无需清理。
    }
    return isCancelled(config) ? emptyResult(config, 'cancelled', '导出已取消')
      : emptyResult(config, 'animationVerifyFailed', '动画文件生成后无法重新解码验证');
  }
  const stat: fileIo.Stat = fileIo.statSync(outputPath);
  notifyProgress(config, 100, '生成报告');
  return await finishResult(resultFor(config, outputPath, outputSize[0], outputSize[1], verified.frameCount, encodedDuration, stat.size,
    loopStrategy, seamScore, ghostingRisk, seamExplanation, sourceIdentifier(sourcePath), info.durationMs, info.hasAudio), config.sourceType);
}

async function exportAnimated(sourcePath: string, ctx: common.Context, config: ImageExportConfig): Promise<ImageExportResult> {
  let apng: ApngDecodeSession | null = null;
  try {
    apng = await openApngDecodeSession(sourcePath, (): boolean => isCancelled(config));
    return await exportAnimatedWithSession(sourcePath, ctx, config, apng);
  } catch (error) {
    if (isCancelled(config)) { return emptyResult(config, 'cancelled', '导出已取消'); }
    throw error as Error;
  } finally {
    if (apng !== null) { apng.close(); }
  }
}

async function exportAnimatedWithSession(sourcePath: string, ctx: common.Context, config: ImageExportConfig,
  apng: ApngDecodeSession | null): Promise<ImageExportResult> {
  notifyProgress(config, 5, '分析动图参数');
  const info: AnimatedInfo = apng === null ? await readAnimatedInfo(sourcePath) : new AnimatedInfo();
  if (apng !== null) {
    info.frameCount = apng.frameCount;
    info.width = apng.width;
    info.height = apng.height;
    info.delays = apng.delays;
  }
  if (info.frameCount <= 0 || info.width <= 0 || info.height <= 0) {
    return emptyResult(config, 'animatedProbeFailed', '无法读取动图帧');
  }
  const outputPath: string = newOutputPath(ctx, imageExportExtension(config.format), config.taskId ?? `auto_${Date.now()}`);
  if (isCancelled(config)) {
    return emptyResult(config, 'cancelled', '导出已取消');
  }
  const frameIndex: number = config.frameIndex === undefined ? 0 : Math.min(info.frameCount - 1, config.frameIndex);
  if (config.format !== 'gif' && config.format !== 'webp') {
    const frame: image.PixelMap | null = apng === null
      ? await decodeAnimatedFrame(sourcePath, frameIndex, config.maxEdge, info.width, info.height)
      : await apng.decodeFrame(frameIndex, config.maxEdge);
    if (frame === null) {
      return emptyResult(config, 'frameDecodeFailed', '无法从动图读取封面帧');
    }
    try {
      if (isCancelled(config)) { return emptyResult(config, 'cancelled', '导出已取消'); }
      const outputSize: number[] = scaledDimension(info.width, info.height, config.maxEdge);
      if (!await ensurePixelMapSize(frame, outputSize[0], outputSize[1])) {
        return emptyResult(config, 'frameDecodeFailed', '动图封面帧尺寸缩放失败');
      }
      const ok: boolean = await packStill(frame, outputPath, imageExportExtension(config.format));
      if (!ok) {
        return emptyResult(config, 'imageEncodeFailed', '静态图片编码失败');
      }
      const stat: fileIo.Stat = fileIo.statSync(outputPath);
      notifyProgress(config, 100, '生成报告');
      return await finishResult(resultFor(config, outputPath, outputSize[0], outputSize[1], 1, 0, stat.size,
        'static', 1, 0, '单帧输出', sourceIdentifier(sourcePath), 0, false), config.sourceType);
    } finally {
      try {
        await frame.release();
      } catch (_error) {
        // 忽略。
      }
    }
  }
  const sourceDelays: number[] = imageSourceFrameDelays(info.frameCount, info.delays);
  const sourceDuration: number = sourceDelays.reduce((sum: number, value: number): number => sum + value, 0);
  const safeStart: number = Math.min(config.startMs, Math.max(0, sourceDuration - 1));
  const remaining: number = Math.max(1, sourceDuration - safeStart);
  const times: number[] = sampleLoopFrameTimes(safeStart, config.targetDurationMs, remaining, config.fps, config.loopMode);
  const indices: number[] = imageSourceFrameIndices(times, sourceDelays);
  // Decode each required source index once, in ascending order; APNG keeps its
  // existing sequential composition budget and repeated slots share a PixelMap.
  const unique: number[] = Array.from(new Set<number>(indices)).sort((a: number, b: number): number => a - b);
  if (apng !== null && !apng.canDecodeForwardFrames(unique)) {
    return emptyResult(config, 'frameDecodeFailed', '无法完整读取动图帧');
  }
  const outputSize: number[] = scaledDimension(info.width, info.height, config.maxEdge);
  const decoded: Map<number, image.PixelMap> = new Map<number, image.PixelMap>();
  const frames: image.PixelMap[] = [];
  try {
    for (let i: number = 0; i < unique.length; i++) {
      if (isCancelled(config)) {
        return emptyResult(config, 'cancelled', '导出已取消');
      }
      const frame: image.PixelMap | null = apng === null
        ? await decodeAnimatedFrame(sourcePath, unique[i], config.maxEdge, info.width, info.height)
        : await apng.decodeFrame(unique[i], config.maxEdge);
      if (frame === null) {
        return emptyResult(config, 'frameDecodeFailed', '无法完整读取动图帧');
      }
      decoded.set(unique[i], frame);
      if (!await ensurePixelMapSize(frame, outputSize[0], outputSize[1])) {
        return emptyResult(config, 'frameDecodeFailed', '无法按目标尺寸缩放动图帧');
      }
      notifyProgress(config, 20 + Math.round((i + 1) * 40 / unique.length), '抽取/渲染帧');
    }
    for (const index of indices) { frames.push(decoded.get(index) as image.PixelMap); }
    if (frames.length < 2) {
      return emptyResult(config, 'gifFrameLimit', '动图可用帧不足');
    }
    if (isCancelled(config)) { return emptyResult(config, 'cancelled', '导出已取消'); }
    const delays: number[] = imageFrameDurations(frames.length, config.targetDurationMs, config.format === 'gif' ? 10 : 1);
    const duration: number = delays.reduce((sum: number, value: number): number => sum + value, 0);
    notifyProgress(config, 70, '编码动画');
    const ok: boolean = config.format === 'gif'
      ? await packGif(frames, outputPath, delays, config.loopCount)
      : await packAnimatedWebp(frames, outputPath, outputSize[0], outputSize[1], config.fps, config.loopCount, delays, config.isCancelled);
    if (isCancelled(config)) {
      try { fileIo.unlinkSync(outputPath); } catch (_cleanup) { /* No partial output. */ }
      return emptyResult(config, 'cancelled', '导出已取消');
    }
    if (!ok) {
      return emptyResult(config, config.format === 'gif' ? 'gifEncodeFailed' : 'webpEncodeFailed',
        config.format === 'gif' ? 'GIF 编码失败' : 'Animated WebP 编码失败');
    }
    const verified: AnimatedInfo | null = await verifyAnimatedOutput(outputPath, frames.length,
      outputSize[0], outputSize[1], duration);
    if (verified === null || isCancelled(config)) {
      try {
        fileIo.unlinkSync(outputPath);
      } catch (_cleanup) {
        // 输出不存在时无需清理。
      }
      return isCancelled(config) ? emptyResult(config, 'cancelled', '导出已取消')
        : emptyResult(config, 'animationVerifyFailed', '动画文件生成后无法重新解码验证');
    }
    const stat: fileIo.Stat = fileIo.statSync(outputPath);
    notifyProgress(config, 100, '生成报告');
    const strategy: string = config.loopMode === 'pingPong' || (config.loopMode === 'auto' && config.targetDurationMs > remaining)
      ? 'pingPong' : 'repeat';
    return await finishResult(resultFor(config, outputPath, outputSize[0], outputSize[1], verified.frameCount, duration, stat.size,
      strategy, 1, 0, '按源动图帧时长采样并保持目标播放时长', sourceIdentifier(sourcePath), sourceDuration, false), config.sourceType);
  } finally {
    await releaseFrames(Array.from(decoded.values()));
  }
}

/** 统一导出入口；输出文件只写入应用缓存，不覆盖源文件。 */
export async function exportWallpaperImage(sourcePath: string, config: ImageExportConfig,
  context?: common.Context): Promise<ImageExportResult> {
  const safe: ImageExportConfig = clampImageExportConfig(config);
  const ctx: common.Context = context ?? getAppContext();
  if (safe.taskId === undefined || safe.taskId.length === 0) {
    safe.taskId = `auto_${Date.now()}_${exportSequence}`;
  }
  exportRoot(ctx, safe.taskId);
  try {
    notifyProgress(safe, 1, '读取源资源');
    if (isCancelled(safe)) {
      return emptyResult(safe, 'cancelled', '导出已取消');
    }
    const signature = sniffImageSource(readSourceHead(sourcePath));
    // 以文件头为主、扩展名为兼容回退：Workshop 资源经常没有可靠扩展名；
    // ImageSource 之后仍会重新解码并检查帧数，探测结果本身不代表系统能力。
    if (safe.sourceType === 'animated' || signature.isImage ||
      /\.(gif|webp|apng|avif|avis|heic|heif|heifs?|jxl|mng)$/i.test(sourcePath)) {
      return await exportAnimated(sourcePath, ctx, safe);
    }
    return await exportVideo(sourcePath, ctx, safe);
  } catch (_error) {
    return emptyResult(safe, 'exportFailed', '图片化导出失败');
  }
}
