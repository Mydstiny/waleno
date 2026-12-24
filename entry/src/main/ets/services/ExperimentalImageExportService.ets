/**
 * ExperimentalImageExportService.ets — APNG/HEIF-sequence/复合图片实验隔离层。
 *
 * 任何输出都写入 image-export/experiments/<taskId>/，不复用稳定输出目录，
 * 不默认导入图库，也不把实验结果解释为系统壁纸能力。
 */
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { getAppContext } from './AppContext';
import { ensureDirectory } from './FileDirectory';
import { fetchFramesAt, probeVideoInfo, VideoInfo } from './VideoThumbnailService';
import { decodeAnimatedFrame, readAnimatedInfo, AnimatedInfo } from './FrameCaptureService';
import { buildAnimatedPng } from '../model/AnimatedPng';
import { clampImageExportConfig, ImageExportConfig, imageFrameDurations, sampleLoopFrameTimes } from '../model/ImageExport';

export type ExperimentalImageFormat = 'apng' | 'heif_sequence' | 'composite';

export interface ExperimentalExportResult {
  ok: boolean;
  format: ExperimentalImageFormat;
  outputPath: string;
  reportPath: string;
  frameCount: number;
  fileSizeBytes: number;
  sourceDurationMs: number;
  outputDurationMs: number;
  width: number;
  height: number;
  fps: number;
  hasAudio: boolean;
  structureValid: boolean;
  imageDecodeValid: boolean;
  animationDecodeValid: boolean;
  galleryImportValid: boolean;
  aodSelectable: boolean;
  lockscreenSelectable: boolean;
  message: string;
}

interface ExperimentalReport {
  sourceType: string;
  sourceId: string;
  outputType: string;
  sourceDurationMs: number;
  outputDurationMs: number;
  width: number;
  height: number;
  fps: number;
  frameCount: number;
  fileSize: number;
  hasAudio: boolean;
  structureValid: boolean;
  imageDecodeValid: boolean;
  animationDecodeValid: boolean;
  galleryImportValid: boolean;
  galleryAnimationValid: boolean;
  aodSelectable: boolean;
  aodAnimationValid: boolean;
  lockscreenSelectable: boolean;
  lockscreenAnimationValid: boolean;
  rebootPersistent: boolean;
  deviceModel: string;
  harmonyVersion: string;
  experimental: boolean;
  failureReason: string | null;
  createdAt: string;
}

function root(ctx: common.Context, taskId: string): string {
  const path: string = `${ctx.cacheDir}/image-export/experiments/${taskId}`;
  try {
    ensureDirectory(`${path}/outputs`);
    ensureDirectory(`${path}/reports`);
  } catch (_error) {
    // 目录不可用时由后续写入按导出失败处理。
  }
  return path;
}

function writeExactBytes(fd: number, data: ArrayBuffer): void {
  let offset: number = 0;
  while (offset < data.byteLength) {
    const chunk: ArrayBuffer = offset === 0 ? data : data.slice(offset);
    const written: number | undefined = fileIo.writeSync(fd, chunk);
    if (written === undefined) {
      return;
    }
    if (!Number.isInteger(written) || written <= 0 || written > data.byteLength - offset) {
      throw new Error('实验输出写入不完整');
    }
    offset += written;
  }
}

function writeBytes(path: string, bytes: ArrayBuffer): void {
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    writeExactBytes(file.fd, bytes);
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

function writeText(path: string, content: string): void {
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    fileIo.writeSync(file.fd, content);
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

/** 核验解码帧的实际尺寸；若解码器忽略 desiredSize，则在 PNG 编码前显式缩放到目标尺寸。 */
async function ensurePixelMapSize(map: image.PixelMap, targetW: number, targetH: number): Promise<boolean> {
  if (targetW <= 0 || targetH <= 0) {
    return false;
  }
  let actual: image.ImageInfo;
  try {
    actual = await map.getImageInfo();
  } catch (error) {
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

function writeReport(result: ExperimentalExportResult, sourcePath: string): void {
  const report: ExperimentalReport = {
    sourceType: 'video',
    sourceId: sourcePath,
    outputType: result.format,
    sourceDurationMs: result.sourceDurationMs,
    outputDurationMs: result.outputDurationMs,
    width: result.width,
    height: result.height,
    fps: result.fps,
    frameCount: result.frameCount,
    fileSize: result.fileSizeBytes,
    hasAudio: result.hasAudio,
    structureValid: result.structureValid,
    imageDecodeValid: result.imageDecodeValid,
    animationDecodeValid: result.animationDecodeValid,
    galleryImportValid: result.galleryImportValid,
    galleryAnimationValid: false,
    aodSelectable: result.aodSelectable,
    aodAnimationValid: false,
    lockscreenSelectable: result.lockscreenSelectable,
    lockscreenAnimationValid: false,
    rebootPersistent: false,
    deviceModel: deviceInfo.productModel,
    harmonyVersion: deviceInfo.osFullName,
    experimental: true,
    failureReason: result.ok ? null : result.message,
    createdAt: new Date().toISOString(),
  };
  try {
    writeText(result.reportPath, JSON.stringify(report, null, 2));
  } catch (_error) {
    // 报告失败不删除实验输出。
  }
}

async function encodePngFrames(frames: image.PixelMap[], cancelled?: () => boolean): Promise<ArrayBuffer[]> {
  const encoded: ArrayBuffer[] = [];
  let packer: image.ImagePacker | null = null;
  try {
    packer = image.createImagePacker();
    for (let i: number = 0; i < frames.length; i++) {
      if (cancelled !== undefined && cancelled()) { throw new Error('导出已取消'); }
      encoded.push(await packer.packToData(frames[i], { format: 'image/png', quality: 100 }));
    }
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // ignore
      }
    }
  }
  return encoded;
}

async function releaseFrames(frames: image.PixelMap[]): Promise<void> {
  for (let i: number = 0; i < frames.length; i++) {
    try {
      await frames[i].release();
    } catch (_error) {
      // ignore
    }
  }
}

function scaledDimensions(width: number, height: number, maxEdge: number): number[] {
  if (width <= 0 || height <= 0 || maxEdge <= 0 || Math.max(width, height) <= maxEdge) {
    return [width, height];
  }
  const scale: number = maxEdge / Math.max(width, height);
  return [Math.max(1, Math.round(width * scale)), Math.max(1, Math.round(height * scale))];
}

/** APNG 写出后必须重新通过 ImageSource 解码，避免只凭封装结构宣称可用。 */
async function verifyAnimatedPng(path: string, expectedFrames: number,
  expectedWidth: number, expectedHeight: number, expectedDurationMs: number): Promise<boolean> {
  let info: AnimatedInfo;
  try {
    info = await readAnimatedInfo(path);
  } catch (_error) {
    return false;
  }
  if (info.frameCount !== expectedFrames || info.width !== expectedWidth || info.height !== expectedHeight ||
      info.delays.length !== expectedFrames ||
      !info.delays.every((value: number): boolean => Number.isFinite(value) && value > 0) ||
      Math.abs(info.delays.reduce((sum: number, value: number): number => sum + value, 0) - expectedDurationMs) > 1) {
    return false;
  }
  const indexes: number[] = expectedFrames > 1 ? [0, expectedFrames - 1] : [0];
  const checked: image.PixelMap[] = [];
  try {
    for (let i: number = 0; i < indexes.length; i++) {
      const frame: image.PixelMap | null = await decodeAnimatedFrame(path, indexes[i], 0, info.width, info.height);
      if (frame === null) {
        return false;
      }
      checked.push(frame);
    }
    return true;
  } finally {
    await releaseFrames(checked);
  }
}

function failure(format: ExperimentalImageFormat, taskRoot: string, message: string): ExperimentalExportResult {
  return {
    ok: false, format, outputPath: '', reportPath: `${taskRoot}/reports/result.json`, frameCount: 0,
    fileSizeBytes: 0, sourceDurationMs: 0, outputDurationMs: 0, width: 0, height: 0, fps: 0, hasAudio: false,
    structureValid: false, imageDecodeValid: false, animationDecodeValid: false,
    galleryImportValid: false, aodSelectable: false, lockscreenSelectable: false, message,
  };
}

export async function exportExperimentalApng(sourcePath: string, config: ImageExportConfig,
  context?: common.Context): Promise<ExperimentalExportResult> {
  config = clampImageExportConfig(config);
  const ctx: common.Context = context ?? getAppContext();
  const taskRoot: string = root(ctx, config.taskId ?? `apng_${Date.now()}`);
  const info: VideoInfo = await probeVideoInfo(sourcePath);
  if (info.durationMs <= 0 || info.width <= 0 || info.height <= 0) {
    const result: ExperimentalExportResult = failure('apng', taskRoot, '无法读取源视频');
    writeReport(result, sourcePath);
    return result;
  }
  const duration: number = Math.min(10000, Math.max(1, config.targetDurationMs));
  const safeStart: number = Math.min(config.startMs, Math.max(0, info.durationMs - 1));
  const sourceDuration: number = Math.max(1, info.durationMs - safeStart);
  const times: number[] = sampleLoopFrameTimes(safeStart, duration, sourceDuration, config.fps, config.loopMode);
  const decoded: (image.PixelMap | null)[] = await fetchFramesAt(sourcePath, times, config.maxEdge, info, true, config.isCancelled);
  const frames: image.PixelMap[] = [];
  for (let i: number = 0; i < decoded.length; i++) {
    if (decoded[i] !== null) {
      frames.push(decoded[i] as image.PixelMap);
    }
  }
  if ((config.isCancelled !== undefined && config.isCancelled()) || frames.length !== times.length || frames.length < 2) {
    await releaseFrames(frames);
    const result: ExperimentalExportResult = failure('apng', taskRoot,
      config.isCancelled !== undefined && config.isCancelled() ? '导出已取消' : '可用帧不足');
    writeReport(result, sourcePath);
    return result;
  }
  try {
    const outputSize: number[] = scaledDimensions(info.width, info.height, config.maxEdge);
    for (let i: number = 0; i < frames.length; i++) {
      if (!await ensurePixelMapSize(frames[i], outputSize[0], outputSize[1])) {
        const result: ExperimentalExportResult = failure('apng', taskRoot, '无法按目标尺寸缩放 APNG 帧');
        writeReport(result, sourcePath);
        return result;
      }
    }
    const pngFrames: ArrayBuffer[] = await encodePngFrames(frames, config.isCancelled);
    if (config.isCancelled !== undefined && config.isCancelled()) {
      return failure('apng', taskRoot, '导出已取消');
    }
    const delays: number[] = imageFrameDurations(frames.length, duration);
    const encodedDuration: number = delays.reduce((sum: number, value: number): number => sum + value, 0);
    const encoded: ArrayBuffer | null = buildAnimatedPng(pngFrames, config.fps, config.loopCount, delays);
    if (encoded === null) {
      const result: ExperimentalExportResult = failure('apng', taskRoot, 'APNG 封装失败');
      writeReport(result, sourcePath);
      return result;
    }
    const outputPath: string = `${taskRoot}/outputs/experiment_${Date.now()}.apng`;
    writeBytes(outputPath, encoded);
    const decodeValid: boolean = await verifyAnimatedPng(outputPath, frames.length, outputSize[0], outputSize[1], encodedDuration);
    if (!decodeValid || (config.isCancelled !== undefined && config.isCancelled())) {
      try {
        fileIo.unlinkSync(outputPath);
      } catch (_cleanup) {
        // 输出不存在时无需清理。
      }
      const result: ExperimentalExportResult = failure('apng', taskRoot,
        config.isCancelled !== undefined && config.isCancelled() ? '导出已取消' : 'APNG 生成后无法重新解码验证');
      writeReport(result, sourcePath);
      return result;
    }
    const stat: fileIo.Stat = fileIo.statSync(outputPath);
    const result: ExperimentalExportResult = {
      ok: true, format: 'apng', outputPath, reportPath: `${taskRoot}/reports/result.json`,
      frameCount: frames.length, fileSizeBytes: stat.size,
      sourceDurationMs: info.durationMs, outputDurationMs: encodedDuration,
      width: outputSize[0], height: outputSize[1],
      fps: frames.length * 1000 / encodedDuration, hasAudio: info.hasAudio, structureValid: true,
      imageDecodeValid: true, animationDecodeValid: true, galleryImportValid: false,
      aodSelectable: false, lockscreenSelectable: false,
      message: 'APNG 实验结果：结构生成并重新解码成功，系统入口兼容性待验证',
    };
    writeReport(result, sourcePath);
    return result;
  } catch (_error) {
    const result: ExperimentalExportResult = failure('apng', taskRoot,
      config.isCancelled !== undefined && config.isCancelled() ? '导出已取消' : 'APNG 实验失败');
    writeReport(result, sourcePath);
    return result;
  } finally {
    await releaseFrames(frames);
  }
}

export async function exportExperimentalHeifSequence(sourcePath: string, config: ImageExportConfig,
  context?: common.Context): Promise<ExperimentalExportResult> {
  const ctx: common.Context = context ?? getAppContext();
  const taskRoot: string = root(ctx, config.taskId ?? `heifs_${Date.now()}`);
  const result: ExperimentalExportResult = failure('heif_sequence', taskRoot,
    '当前公开 ImagePacker 序列接口只保证 GIF；HEIF sequence 仅记录为待设备验证实验');
  writeReport(result, sourcePath);
  return result;
}

export async function exportExperimentalComposite(sourcePath: string, config: ImageExportConfig,
  context?: common.Context): Promise<ExperimentalExportResult> {
  const ctx: common.Context = context ?? getAppContext();
  const taskRoot: string = root(ctx, config.taskId ?? `composite_${Date.now()}`);
  const result: ExperimentalExportResult = failure('composite', taskRoot,
    '复合图片实验需要独立的图片/视频配对验证，未写入图库');
  writeReport(result, sourcePath);
  return result;
}
