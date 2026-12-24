/**
 * AnimatedMovingPhotoService.ets — ImageKit 动图帧 → 原生 H.264 → MOVING_PHOTO 的桥接。
 *
 * ImageKit 负责解码 GIF/WebP/APNG 等格式，输出只在应用缓存中短暂存在的 WPEF 帧序列；
 * `libmovingphoto.so` 负责短片及显式、有界扩展时间线的 H.264 编码。该服务不调用系统壁纸 API，
 * 也不把“已编码/已保存图库”解释为“锁屏动态壁纸已生效”。
 */
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import movingnapi, { FrameStreamSession, MotionCanvasResult } from 'libmovingphoto.so';
import { ClipLayout } from './MovingPhotoLayout';
import { fitMotionCanvas } from '../model/MotionExportPolicy';
import type { ClipResult } from './MovingPhotoService';
import { readAnimatedInfo, AnimatedInfo } from './FrameCaptureService';
import { ApngDecodeSession, openApngDecodeSession } from './ApngDecodeService';
import { probeVideoInfo, VideoInfo, VideoFrameSession } from './VideoThumbnailService';
import { blendMotionRgba, motionSampleAt, MotionTimelinePlan, MotionSample } from '../model/MotionTimeline';
import { rgbaToNv12 } from '../model/PixelConvert';
import { MotionFrameCache, MotionCachedFrame } from '../model/MotionFrameCache';

const MAX_FRAME_COUNT: number = 90;
const MAX_DURATION_MS: number = 2900;
const MAX_SEQUENCE_BYTES: number = 256 * 1024 * 1024;
const MIN_FRAME_COUNT: number = 2;
const WPEF_VERSION: number = 1;
export const PIXEL_FORMAT_NV12: number = 1;
const PIXEL_FORMAT_RGBA8888: number = 2;

export interface AnimatedFrameSequenceOptions {
  sourcePath: string;
  inputTimelineOffsetUs?: number;
  sequencePath: string;
  fps?: number;
  targetDurationMs?: number;
  maxEdge?: number;
  cancelled?: () => boolean;
  sourceKind?: 'video' | 'animated';
  timeline?: MotionTimelinePlan;
  /**
   * 高清模式：先按源坐标裁出可见区域，再直接缩放到 outW×outH 并以 NV12 存储。
   * 不设时沿用旧路径（整帧缩到最长边 720，原生端再裁切放大）。
   */
  region?: SequenceRegion;
}

/** 高清序列的源裁切区域（完整源画布坐标）与序列输出尺寸。 */
export interface SequenceRegion {
  srcX: number;
  srcY: number;
  srcW: number;
  srcH: number;
  outW: number;
  outH: number;
}

/** 解码尺寸下的裁切矩形，由 SequenceRegion 换算。 */
interface DecodeCrop {
  decW: number;
  decH: number;
  x: number;
  y: number;
  width: number;
  height: number;
  outW: number;
  outH: number;
}

export interface AnimatedFrameSequenceResult {
  ok: boolean;
  code: string;
  message: string;
  sequencePath: string;
  frameCount: number;
  durationMs: number;
  width: number;
  height: number;
  pixelFormat: number;
  fps?: number;
}

export interface AnimatedMovingClipOptions extends AnimatedFrameSequenceOptions {
  outputPath: string;
  layout: ClipLayout;
  /** Bounded in-process NV12 producer; no whole raw-cycle file or canvas reduction. */
  streamFrames?: boolean;
  /** 仅视频原生60fps路径使用，帧序列降级不冒称运动补帧。 */
  motionInterpolation?: boolean;
  /** 近无损画质：原生编码使用高码率档。 */
  highQuality?: boolean;
  /** layout 的源裁切坐标所属完整画布；与输出画布尺寸无关。 */
  layoutSourceWidth?: number;
  layoutSourceHeight?: number;
  coverMs?: number;
  startEpochMs?: number;
  videoId?: string;
}

export interface AnimatedFrameSink {
  start(sequence: AnimatedFrameSequenceResult): boolean;
  write(bytes: ArrayBuffer, index: number): Promise<boolean>;
}

export type AnimatedClipResult = ClipResult;

export interface AnimatedMovingClipResult extends AnimatedFrameSequenceResult {
  outputPath: string;
  clip: AnimatedClipResult | null;
}

// 使用缓存公开的同一名义类型，避免 ArkTS 将字段相同的两个接口视为结构化转换。
type FrameBytes = MotionCachedFrame;

interface NativeFrameSequenceOptions {
  srcPath: string;
  dstPath: string;
  outW: number;
  outH: number;
  dstX: number;
  dstY: number;
  dstW: number;
  dstH: number;
  srcX: number;
  srcY: number;
  srcW: number;
  srcH: number;
  fps: number;
  coverMs: number;
  startEpochMs: number;
  videoId: string;
  extendedTimeline?: boolean;
  highFrameRate?: boolean;
  highQuality?: boolean;
}

function even(value: number): number {
  const rounded: number = Math.max(2, Math.round(value));
  return rounded % 2 === 0 ? rounded : rounded - 1;
}

function scaledSize(width: number, height: number, maxEdge: number): number[] {
  const edge: number = Math.max(2, Math.min(720, Math.round(maxEdge)));
  const scale: number = Math.max(width, height) > edge ? edge / Math.max(width, height) : 1;
  return [even(width * scale), even(height * scale)];
}

function sequenceCount(info: AnimatedInfo, fps: number, targetDurationMs: number): number {
  const duration: number = Math.min(MAX_DURATION_MS, Math.max(1000 / fps, targetDurationMs));
  return Math.max(MIN_FRAME_COUNT, Math.min(MAX_FRAME_COUNT, Math.floor(duration * fps / 1000), info.frameCount > 1 ? MAX_FRAME_COUNT : 0));
}

function frameIndexAt(info: AnimatedInfo, timeMs: number): number {
  if (info.frameCount <= 1 || info.delays.length < info.frameCount) {
    return Math.max(0, Math.min(info.frameCount - 1, Math.floor(timeMs / Math.max(1, 1000 / 30))));
  }
  const total: number = info.delays.reduce((sum: number, value: number): number => sum + Math.max(1, value), 0);
  let cursor: number = total > 0 ? timeMs % total : timeMs;
  for (let i = 0; i < info.frameCount; i++) {
    cursor -= Math.max(1, info.delays[i]);
    if (cursor < 0) {
      return i;
    }
  }
  return info.frameCount - 1;
}

/** WPEF 帧序列头。 */
export function frameSequenceHeader(width: number, height: number, stride: number, frameCount: number,
  pixelFormat: number, payloadBytes: number): ArrayBuffer {
  const bytes: ArrayBuffer = new ArrayBuffer(40);
  const view: DataView = new DataView(bytes);
  view.setUint8(0, 0x57); // W
  view.setUint8(1, 0x50); // P
  view.setUint8(2, 0x45); // E
  view.setUint8(3, 0x46); // F
  view.setUint32(4, WPEF_VERSION, true);
  view.setUint32(8, width, true);
  view.setUint32(12, height, true);
  view.setUint32(16, stride, true);
  view.setUint32(20, frameCount, true);
  view.setUint32(24, pixelFormat, true);
  view.setUint32(28, payloadBytes, true);
  view.setUint32(32, 0, true);
  view.setUint32(36, 0, true);
  return bytes;
}

async function releaseMap(map: image.PixelMap | null): Promise<void> {
  if (map !== null) {
    try {
      await map.release();
    } catch (_error) {
      // 单帧释放失败不影响临时文件清理。
    }
  }
}

async function decodeFrame(path: string, index: number, width: number, height: number,
  retainedSource: image.ImageSource | null = null): Promise<image.PixelMap | null> {
  let source: image.ImageSource | null = null;
  try {
    source = retainedSource ?? image.createImageSource(path);
    const options: image.DecodingOptions = {
      index,
      desiredSize: { width, height },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
    };
    return await source.createPixelMap(options);
  } catch (_error) {
    return null;
  } finally {
    if (source !== null && retainedSource === null) {
      try {
        await source.release();
      } catch (_error) {
        // ignore
      }
    }
  }
}

async function decodeSequenceFrame(path: string, apng: ApngDecodeSession | null, index: number,
  width: number, height: number, retainedSource: image.ImageSource | null = null): Promise<image.PixelMap | null> {
  if (apng === null) { return decodeFrame(path, index, width, height, retainedSource); }
  let map: image.PixelMap | null = null;
  try {
    map = await apng.decodeFrame(index, Math.max(width, height));
    const info: image.ImageInfo = await map.getImageInfo();
    if (info.size.width !== width || info.size.height !== height) {
      await map.scale(width / info.size.width, height / info.size.height);
    }
    return map;
  } catch (_error) {
    await releaseMap(map);
    return null;
  }
}

async function readFrameBytes(map: image.PixelMap, requestedWidth: number, requestedHeight: number,
  diagnostic: boolean = false): Promise<FrameBytes | null> {
  try {
    const info: image.ImageInfo = await map.getImageInfo();
    const width: number = info.size.width;
    const height: number = info.size.height;
    const byteCount: number = map.getPixelBytesNumber();
    const stride: number = width * 4;
    const packedBytes: number = stride * height;
    if (diagnostic) {
      hilog.info(0x0013, 'MovingFrames', 'RGBA requested=%{public}dx%{public}d actual=%{public}dx%{public}d sourceStride=%{public}d bufferBytes=%{public}d packedStride=%{public}d packedBytes=%{public}d format=%{public}d alpha=%{public}d',
        requestedWidth, requestedHeight, width, height, info.stride, byteCount, stride, packedBytes,
        info.pixelFormat, info.alphaType);
    }
    if (!Number.isInteger(width) || !Number.isInteger(height) || width < 2 || height < 2 ||
        width > 4096 || height > 4096 || width % 2 !== 0 || height % 2 !== 0 ||
        info.pixelFormat !== image.PixelMapFormat.RGBA_8888 ||
        (info.alphaType !== image.AlphaType.PREMUL && info.alphaType !== image.AlphaType.UNPREMUL &&
          info.alphaType !== image.AlphaType.OPAQUE) ||
        !Number.isInteger(byteCount) || byteCount < packedBytes || byteCount > MAX_SEQUENCE_BYTES) {
      return null;
    }
    // ReadPixels(bufferSize, dst) 按 rowDataSize 逐行去掉内部 rowStride padding，
    // 保留原 RGBA/alpha 语义。申请 API 要求的容量，但只把紧密像素写入 WPEF。
    const storage: ArrayBuffer = new ArrayBuffer(byteCount);
    await map.readPixelsToBuffer(storage);
    const bytes: ArrayBuffer = byteCount === packedBytes ? storage : storage.slice(0, packedBytes);
    const pixels: Uint8Array = new Uint8Array(bytes);
    if (typeof movingnapi.normalizePackedRgba === 'function') {
      movingnapi.normalizePackedRgba(bytes, info.alphaType === image.AlphaType.OPAQUE ? 0
        : info.alphaType === image.AlphaType.UNPREMUL ? 2 : 1);
    } else { for (let offset: number = 0; offset < pixels.length; offset += 4) {
      const alpha: number = info.alphaType === image.AlphaType.OPAQUE ? 255 : pixels[offset + 3];
      if (alpha === 0) {
        pixels[offset] = 0;
        pixels[offset + 1] = 0;
        pixels[offset + 2] = 0;
      } else if (info.alphaType === image.AlphaType.UNPREMUL) {
        pixels[offset] = Math.round(pixels[offset] * alpha / 255);
        pixels[offset + 1] = Math.round(pixels[offset + 1] * alpha / 255);
        pixels[offset + 2] = Math.round(pixels[offset + 2] * alpha / 255);
      }
      // H.264 无 alpha；PREMUL 的 RGB 本身就是合成到黑底的值，不再重复预乘。
      pixels[offset + 3] = 255;
    } }
    return { bytes, width, height, stride, format: PIXEL_FORMAT_RGBA8888 };
  } catch (_error) {
    return null;
  }
}

function removeSequence(path: string): void {
  try {
    fileIo.unlinkSync(path);
  } catch (_error) {
    // 已清理或输出尚不存在。
  }
}

function writeExact(fd: number, bytes: ArrayBuffer): void {
  let offset: number = 0;
  while (offset < bytes.byteLength) {
    const written: number = fileIo.writeSync(fd, offset === 0 ? bytes : bytes.slice(offset));
    if (!Number.isInteger(written) || written <= 0 || written > bytes.byteLength - offset) {
      throw new Error('帧序列写入不完整');
    }
    offset += written;
  }
}

/** 时间键与VideoFrameSession.fetch的微秒舍入一致，不改变实际解码请求或混合权重。 */
function repeatedVideoTimes(options: AnimatedFrameSequenceOptions, count: number, fps: number): number[] {
  if (options.timeline === undefined) { return []; }
  const uses: Map<number, number> = new Map<number, number>();
  for (let i: number = 0; i < count; i++) {
    const sample: MotionSample = motionSampleAt(options.timeline, i * 1000 / fps);
    const times: number[] = sample.secondMs >= 0 && sample.mix > 0 ? [sample.firstMs, sample.secondMs] : [sample.firstMs];
    for (let j: number = 0; j < times.length; j++) {
      const key: number = Math.max(0, Math.round(times[j] * 1000));
      uses.set(key, (uses.get(key) ?? 0) + 1);
    }
  }
  const repeated: number[] = [];
  uses.forEach((count: number, key: number): void => { if (count > 1) { repeated.push(key); } });
  return repeated;
}

async function timelineFrame(options: AnimatedFrameSequenceOptions, info: AnimatedInfo,
  video: VideoFrameSession | null, apng: ApngDecodeSession | null, timeMs: number, size: number[],
  crop: DecodeCrop | null, cache: MotionFrameCache | null,
  retainedSource: image.ImageSource | null = null, headApng: ApngDecodeSession | null = null,
  headSource: image.ImageSource | null = null, streamTiming: boolean = false): Promise<FrameBytes | null> {
  const measure: boolean = streamTiming && Math.abs(timeMs / 2000 - Math.round(timeMs / 2000)) < 0.000001;
  const outputFrame = (frame: FrameBytes | null): FrameBytes | null => {
    const start: number = Date.now();
    const result: FrameBytes | null = crop !== null ? toNv12(frame) : frame;
    if (measure) { hilog.info(0x0013, 'MovingFrameTiming', 'outputMs=%{public}d nv12Ms=%{public}d', timeMs, Date.now() - start); }
    return result;
  };
  const sample: MotionSample = options.timeline !== undefined
    ? motionSampleAt(options.timeline, timeMs) : { firstMs: timeMs, secondMs: -1, mix: 0 };
  const decode = async (sourceMs: number, head: boolean = false): Promise<FrameBytes | null> => {
    const key: number = Math.max(0, Math.round(sourceMs * 1000));
    const cached: FrameBytes | null = cache !== null ? cache.get(key) : null;
    if (cached !== null) { return cached; }
    let map: image.PixelMap | null = null;
    try {
      const started: number = Date.now();
      map = video !== null
        ? await video.fetch(sourceMs)
        : await decodeSequenceFrame(options.sourcePath, head && headApng !== null ? headApng : apng,
          frameIndexAt(info, sourceMs), size[0], size[1], head && headSource !== null ? headSource : retainedSource);
      if (map === null) { return null; }
      const decoded: number = Date.now();
      if (video !== null) {
        const original: image.ImageInfo = await map.getImageInfo();
        if (timeMs === 0) {
          hilog.info(0x0013, 'MovingFrames', 'Video sample format=%{public}d alpha=%{public}d size=%{public}dx%{public}d',
            original.pixelFormat, original.alphaType, original.size.width, original.size.height);
        }
        if (original.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
          await map.convertPixelFormat(image.PixelMapFormat.RGBA_8888);
        }
        const decoded: image.ImageInfo = await map.getImageInfo();
        if (decoded.size.width !== size[0] || decoded.size.height !== size[1]) {
          await map.scale(size[0] / decoded.size.width, size[1] / decoded.size.height);
        }
      }
      if (crop !== null) {
        await map.crop({ x: crop.x, y: crop.y, size: { width: crop.width, height: crop.height } });
        await map.scale(crop.outW / crop.width, crop.outH / crop.height, image.AntiAliasingLevel.HIGH);
        const cropped: image.ImageInfo = await map.getImageInfo();
        if (cropped.size.width !== crop.outW || cropped.size.height !== crop.outH) {
          return null;
        }
      }
      const scaled: number = Date.now();
      const frame: FrameBytes | null = await readFrameBytes(map, crop !== null ? crop.outW : size[0],
        crop !== null ? crop.outH : size[1], timeMs === 0);
      if (measure) {
        hilog.info(0x0013, 'MovingFrameTiming', 'outputMs=%{public}d head=%{public}d decodeMs=%{public}d cropScaleMs=%{public}d readNormalizeMs=%{public}d',
          timeMs, head ? 1 : 0, decoded - started, scaled - decoded, Date.now() - scaled);
      }
      if (cache !== null && frame !== null) { cache.put(key, frame); }
      return frame;
    } catch (_error) {
      return null;
    } finally {
      await releaseMap(map);
    }
  };
  const first: FrameBytes | null = await decode(sample.firstMs);
  if (first === null || sample.secondMs < 0 || sample.mix <= 0) { return outputFrame(first); }
  if (options.cancelled !== undefined && options.cancelled()) { return null; }
  const second: FrameBytes | null = await decode(sample.secondMs, true);
  if (second === null || first.width !== second.width || first.height !== second.height || first.stride !== second.stride) {
    return null;
  }
  const started: number = Date.now();
  const nativeBlend: boolean = typeof movingnapi.blendPackedRgba === 'function';
  const blended: ArrayBuffer = nativeBlend
    ? movingnapi.blendPackedRgba(first.bytes, second.bytes, sample.mix)
    : blendMotionRgba(new Uint8Array(first.bytes), new Uint8Array(second.bytes), sample.mix).buffer as ArrayBuffer;
  if (blended.byteLength !== first.bytes.byteLength) { throw new Error('过渡帧的像素布局不一致'); }
  if (measure) {
    hilog.info(0x0013, 'MovingFrameTiming', 'outputMs=%{public}d blendMs=%{public}d native=%{public}d',
      timeMs, Date.now() - started, nativeBlend ? 1 : 0);
  }
  first.bytes = blended;
  return outputFrame(first);
}

/** 高清序列在混合完成后转 NV12，原生端无需再做 RGBA 转换。 */
function toNv12(frame: FrameBytes | null): FrameBytes | null {
  if (frame === null) { return null; }
  try {
    if (typeof movingnapi.convertPackedRgbaToNv12 === 'function') {
      const bytes: ArrayBuffer = movingnapi.convertPackedRgbaToNv12(frame.bytes, frame.width, frame.height);
      if (bytes.byteLength !== frame.width * frame.height * 3 / 2) { return null; }
      return { bytes, width: frame.width, height: frame.height, stride: frame.width, format: PIXEL_FORMAT_NV12 };
    }
    const nv12: Uint8Array = rgbaToNv12(new Uint8Array(frame.bytes), frame.width, frame.height);
    return { bytes: nv12.buffer as ArrayBuffer, width: frame.width, height: frame.height, stride: frame.width,
      format: PIXEL_FORMAT_NV12 };
  } catch (_error) {
    return null;
  }
}

/** 解码尺寸取“裁切区域放大到输出后不低于原分辨率”的最小值，避免 4K 源无谓地满尺寸解码。 */
function regionDecodePlan(info: AnimatedInfo, region: SequenceRegion): DecodeCrop | null {
  const outW: number = even(region.outW);
  const outH: number = even(region.outH);
  if (!(region.srcW > 0) || !(region.srcH > 0) || region.srcX < 0 || region.srcY < 0 ||
      region.srcX + region.srcW > info.width + 0.5 || region.srcY + region.srcH > info.height + 0.5 ||
      outW < 2 || outH < 2 || outW > 4096 || outH > 4096) {
    return null;
  }
  const scale: number = Math.min(1, 4096 / Math.max(info.width, info.height),
    Math.max(outW / region.srcW, outH / region.srcH));
  const decW: number = even(info.width * scale);
  const decH: number = even(info.height * scale);
  const sx: number = decW / info.width;
  const sy: number = decH / info.height;
  const x: number = Math.max(0, Math.min(decW - 2, Math.floor(region.srcX * sx)));
  const y: number = Math.max(0, Math.min(decH - 2, Math.floor(region.srcY * sy)));
  const width: number = Math.max(2, Math.min(decW - x, Math.round(region.srcW * sx)));
  const height: number = Math.max(2, Math.min(decH - y, Math.round(region.srcH * sy)));
  return { decW, decH, x, y, width, height, outW, outH };
}

function failure(options: AnimatedFrameSequenceOptions, code: string, message: string): AnimatedFrameSequenceResult {
  return { ok: false, code, message, sequencePath: options.sequencePath, frameCount: 0, durationMs: 0,
    width: 0, height: 0, pixelFormat: 0 };
}

function movingResult(sequence: AnimatedFrameSequenceResult, outputPath: string,
  clip: AnimatedClipResult | null): AnimatedMovingClipResult {
  return {
    ok: sequence.ok && clip !== null && clip.ok,
    code: clip !== null ? clip.code : sequence.code,
    message: clip !== null ? clip.message : sequence.message,
    sequencePath: sequence.sequencePath,
    frameCount: sequence.frameCount,
    durationMs: sequence.durationMs,
    width: sequence.width,
    height: sequence.height,
    pixelFormat: sequence.pixelFormat,
    outputPath,
    clip,
  };
}

/** 高清序列已是可见区域本身：源取整幅序列，目标仍按原布局放置。 */
function regionLayout(layout: ClipLayout, sequence: AnimatedFrameSequenceResult): ClipLayout | null {
  const mapped: ClipLayout = new ClipLayout();
  mapped.outW = layout.outW;
  mapped.outH = layout.outH;
  mapped.dstX = layout.dstX;
  mapped.dstY = layout.dstY;
  mapped.dstW = layout.dstW;
  mapped.dstH = layout.dstH;
  mapped.srcW = sequence.width;
  mapped.srcH = sequence.height;
  return sequence.width > 0 && sequence.height > 0 ? mapped : null;
}

function sequenceLayout(options: AnimatedMovingClipOptions, sequence: AnimatedFrameSequenceResult): ClipLayout | null {
  const layout: ClipLayout = options.layout;
  // 旧调用仅可省略全幅布局的基准；裁切不能用 crop 宽高冒充完整源画布。
  const fullFrame: boolean = layout.srcX === 0 && layout.srcY === 0;
  const basisW: number = options.layoutSourceWidth ?? (fullFrame ? layout.srcW : 0);
  const basisH: number = options.layoutSourceHeight ?? (fullFrame ? layout.srcH : 0);
  if (!Number.isFinite(basisW) || !Number.isFinite(basisH) || basisW <= 0 || basisH <= 0 ||
      !Number.isFinite(layout.srcX) || !Number.isFinite(layout.srcY) ||
      !Number.isFinite(layout.srcW) || !Number.isFinite(layout.srcH) ||
      layout.srcX < 0 || layout.srcY < 0 || layout.srcW <= 0 || layout.srcH <= 0 ||
      layout.srcX + layout.srcW > basisW + 0.000001 || layout.srcY + layout.srcH > basisH + 0.000001) {
    return null;
  }
  const mapped: ClipLayout = new ClipLayout();
  mapped.outW = layout.outW;
  mapped.outH = layout.outH;
  mapped.dstX = layout.dstX;
  mapped.dstY = layout.dstY;
  mapped.dstW = layout.dstW;
  mapped.dstH = layout.dstH;
  const scaleX: number = sequence.width / basisW;
  const scaleY: number = sequence.height / basisH;
  mapped.srcX = layout.srcX * scaleX;
  mapped.srcY = layout.srcY * scaleY;
  mapped.srcW = Math.min(layout.srcW * scaleX, sequence.width - mapped.srcX);
  mapped.srcH = Math.min(layout.srcH * scaleY, sequence.height - mapped.srcY);
  // 消除边缘裁切的浮点舍入差异，保持 native 的严格边界校验。
  mapped.srcX = Math.min(mapped.srcX, sequence.width - mapped.srcW);
  mapped.srcY = Math.min(mapped.srcY, sequence.height - mapped.srcH);
  return mapped.srcW > 0 && mapped.srcH > 0 ? mapped : null;
}

/** 写入 WPEF v1 帧序列；成功后由调用方立即交给原生编码器并删除。 */
export async function writeAnimatedFrameSequence(options: AnimatedFrameSequenceOptions,
  sink: AnimatedFrameSink | null = null, region: SequenceRegion | undefined = options.region): Promise<AnimatedFrameSequenceResult> {
  let apng: ApngDecodeSession | null = null;
  let video: VideoInfo | null = null;
  let videoSession: VideoFrameSession | null = null;
  let frameCache: MotionFrameCache | null = null;
  // 只保留最近一个已完成的NV12输出；不把可被溶解修改的RGBA帧放进此槽。
  let lastUnmixedFrame: FrameBytes | null = null;
  let lastUnmixedSourceIndex: number = -1;
  let reusedOutputFrames: number = 0;
  let retainedSource: image.ImageSource | null = null;
  let headSource: image.ImageSource | null = null;
  let headApng: ApngDecodeSession | null = null;
  let info: AnimatedInfo;
  try {
    if (options.sourceKind === 'video') {
      video = await probeVideoInfo(options.sourcePath);
      if (video.width < 2 || video.height < 2 || video.durationMs <= 0) {
        return failure(options, 'videoProbeFailed', '无法读取视频或视频解码器不可用');
      }
      info = { width: video.width, height: video.height, frameCount: 2, delays: [video.durationMs / 2, video.durationMs / 2] };
    } else {
      apng = await openApngDecodeSession(options.sourcePath, options.cancelled);
      info = apng !== null
      ? { frameCount: apng.frameCount, width: apng.width, height: apng.height, delays: apng.delays }
      : await readAnimatedInfo(options.sourcePath);
    }
  } catch (_error) {
    if (apng !== null) { apng.close(); }
    return failure(options, 'frameDecodeFailed', '无法读取动图，或动图超过处理上限');
  }
  if (info.frameCount < 2 || info.width < 2 || info.height < 2) {
    if (apng !== null) { apng.close(); }
    return failure(options, 'notAnimated', '源图片没有可用的动图帧');
  }
  const fps: number = options.timeline?.fps ?? Math.min(30, Math.max(1, options.fps ?? 24));
  const targetDurationMs: number = options.timeline?.durationMs ??
    Math.min(MAX_DURATION_MS, Math.max(1000 / fps, options.targetDurationMs ?? MAX_DURATION_MS));
  const count: number = options.timeline?.frameCount ?? sequenceCount(info, fps, targetDurationMs);
  const smooth: boolean = options.timeline !== undefined && options.timeline.quality !== 'compatibility';
  const smoothFrameLimit: number = sink !== null ? 18000 : 600;
  if (!Number.isInteger(count) || count < MIN_FRAME_COUNT || count > (smooth ? smoothFrameLimit : options.timeline !== undefined ? 60 : MAX_FRAME_COUNT) ||
      !Number.isFinite(fps) || fps < 0.2 || fps > (smooth ? 60 : 30) || !Number.isFinite(targetDurationMs) || targetDurationMs <= 0 ||
      targetDurationMs > (options.timeline !== undefined ? 300000 : MAX_DURATION_MS)) {
    if (apng !== null) { apng.close(); }
    return failure(options, 'frameLimit', smooth ? `动图与过渡处理最多 ${smoothFrameLimit} 帧，请缩短时长或改用兼容模式` : '动图帧数不足');
  }
  const crop: DecodeCrop | null = region !== undefined ? regionDecodePlan(info, region) : null;
  if (region !== undefined && crop === null) {
    if (apng !== null) { apng.close(); }
    return failure(options, 'invalidLayout', '裁切区域超出源画布');
  }
  if (sink !== null && (options.timeline === undefined || crop === null)) {
    if (apng !== null) { apng.close(); }
    return failure(options, 'invalidLayout', '逐帧编码需要有效的 NV12 画布');
  }
  const size: number[] = crop !== null ? [crop.decW, crop.decH] : scaledSize(info.width, info.height, options.maxEdge ?? 720);
  let file: fileIo.File | null = null;
  let success: boolean = false;
  try {
    if (options.cancelled !== undefined && options.cancelled()) { return failure(options, 'cancelled', '动图转换已取消'); }
    if (video !== null) {
      videoSession = new VideoFrameSession();
      if (!await videoSession.open(options.sourcePath, Math.max(size[0], size[1]), video, options.inputTimelineOffsetUs ?? 0)) {
        return failure(options, 'videoDecodeFailed', '无法打开视频解码器');
      }
      frameCache = new MotionFrameCache(repeatedVideoTimes(options, count, fps));
    }
    if (sink !== null && video === null && apng === null) { retainedSource = image.createImageSource(options.sourcePath); }
    if (sink !== null && video === null && options.timeline?.seam === 'crossfade') {
      if (apng !== null) { headApng = apng.fork(); }
      else { headSource = image.createImageSource(options.sourcePath); }
    }
    if (sink === null) { file = fileIo.openSync(options.sequencePath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY); }
    const render = async (timeMs: number): Promise<FrameBytes | null> => {
      const sample: MotionSample = options.timeline !== undefined
        ? motionSampleAt(options.timeline, timeMs) : { firstMs: timeMs, secondMs: -1, mix: 0 };
      // 只有已确认会先复制输入的原生sink借用此缓冲；外部sink仍每次得到新帧。
      const unmixed: boolean = sink !== null && sink instanceof NativeAnimatedFrameSink && videoSession === null && crop !== null &&
        (sample.secondMs < 0 || sample.mix <= 0);
      const sourceIndex: number = unmixed ? frameIndexAt(info, sample.firstMs) : -1;
      if (sourceIndex >= 0 && sourceIndex === lastUnmixedSourceIndex && lastUnmixedFrame !== null) {
        reusedOutputFrames++;
        return lastUnmixedFrame;
      }
      // 更换源帧或进入混合段即释放旧槽；空间与输出时长无关。
      lastUnmixedFrame = null;
      lastUnmixedSourceIndex = -1;
      const frame: FrameBytes | null = await timelineFrame(options, info, videoSession, apng, timeMs, size, crop, frameCache,
        retainedSource, headApng, headSource, sink !== null);
      if (unmixed && frame !== null && frame.format === PIXEL_FORMAT_NV12 &&
        frame.bytes.byteLength > 0 && frame.bytes.byteLength <= 32 * 1024 * 1024) {
        lastUnmixedFrame = frame;
        lastUnmixedSourceIndex = sourceIndex;
      }
      return frame;
    };
    const first: FrameBytes | null = await render(0);
    if (first === null || first.stride <= 0 || first.bytes.byteLength <= 0) {
      return failure(options, 'pixelReadFailed', '无法读取首帧像素');
    }
    if (sink === null && 40 + first.bytes.byteLength * count > MAX_SEQUENCE_BYTES) {
      return failure(options, 'sequenceTooLarge', '帧序列超过 256 MiB 安全上限');
    }
    const metadata: AnimatedFrameSequenceResult = { ok: true, code: 'ok', message: '帧已供给编码器',
      sequencePath: options.sequencePath, frameCount: count, durationMs: Math.round(count * 1000 / fps),
      width: first.width, height: first.height, pixelFormat: first.format, fps };
    if (options.cancelled !== undefined && options.cancelled()) { return failure(options, 'cancelled', '动图转换已取消'); }
    if (sink !== null) {
      if (!sink.start(metadata) || !await sink.write(first.bytes, 0)) { return failure(options, 'nativeStreamStopped', '流式编码器未接收首帧'); }
    } else if (file !== null) {
      writeExact(file.fd, frameSequenceHeader(first.width, first.height, first.stride, count, first.format, first.bytes.byteLength));
      writeExact(file.fd, first.bytes);
    }
    for (let i = 1; i < count; i++) {
      if (options.cancelled !== undefined && options.cancelled()) {
        return failure(options, 'cancelled', '动图转换已取消');
      }
      const frame: FrameBytes | null = await render(i * 1000 / fps);
      if (frame === null) {
        return failure(options, 'frameDecodeFailed', `第 ${i} 帧解码失败`);
      }
      if (frame.format !== first.format || frame.stride !== first.stride ||
          frame.bytes.byteLength !== first.bytes.byteLength || frame.width !== first.width || frame.height !== first.height) {
        return failure(options, 'frameLayoutChanged', '动图帧的像素布局不一致');
      }
      if (sink !== null) {
        if (!await sink.write(frame.bytes, i)) { return failure(options, 'nativeStreamStopped', '流式帧编码已中断'); }
      } else if (file !== null) { writeExact(file.fd, frame.bytes); }
    }
    success = true;
    return { ok: true, code: 'ok', message: 'WPEF 帧序列已生成', sequencePath: options.sequencePath,
      frameCount: count, durationMs: Math.round(count * 1000 / fps), width: first.width, height: first.height,
      pixelFormat: first.format, fps };
  } catch (_error) {
    return failure(options, sink !== null ? 'nativeStreamStopped' : 'sequenceWriteFailed',
      sink !== null ? '流式帧编码已中断' : '无法写入帧序列');
  } finally {
    lastUnmixedFrame = null;
    lastUnmixedSourceIndex = -1;
    if (sink !== null) {
      hilog.info(0x0013, 'MovingFrameTiming', 'plannedOutputFrames=%{public}d reusedUnmixedFrames=%{public}d', count, reusedOutputFrames);
    }
    if (frameCache !== null) { frameCache.clear(); }
    if (videoSession !== null) { await videoSession.close(); }
    if (apng !== null) { apng.close(); }
    if (retainedSource !== null) { try { await retainedSource.release(); } catch (_error) {} }
    if (headSource !== null) { try { await headSource.release(); } catch (_error) {} }
    if (headApng !== null) { headApng.close(); }
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_error) {
        // ignore
      }
    }
    if (!success && sink === null) {
      removeSequence(options.sequencePath);
    }
  }
}

class NativeAnimatedFrameSink implements AnimatedFrameSink {
  session: FrameStreamSession | null = null;
  private readonly options: AnimatedMovingClipOptions;
  private readonly layout: ClipLayout;
  constructor(options: AnimatedMovingClipOptions, layout: ClipLayout) { this.options = options;this.layout = layout; }
  start(sequence: AnimatedFrameSequenceResult): boolean {
    if (this.options.cancelled !== undefined && this.options.cancelled()) { return false; }
    const layout: ClipLayout | null = regionLayout(this.layout, sequence);
    if (layout === null || sequence.pixelFormat !== PIXEL_FORMAT_NV12) { return false; }
    const now: number = this.options.startEpochMs ?? Date.now();
    const date: Date = new Date(now);
    const pad = (value: number, digits: number): string => `${value}`.padStart(digits, '0');
    const videoId: string = `${date.getFullYear()}${pad(date.getMonth() + 1, 2)}${pad(date.getDate(), 2)}` +
      `${pad(date.getHours(), 2)}${pad(date.getMinutes(), 2)}${pad(date.getSeconds(), 2)}${pad(date.getMilliseconds(), 3)}`;
    const session: FrameStreamSession = (movingnapi.beginFrameStream as (value: NativeFrameSequenceOptions,
      bytes: ArrayBuffer) => FrameStreamSession)({
      srcPath: '', dstPath: this.options.outputPath, outW: layout.outW, outH: layout.outH,
      dstX: layout.dstX, dstY: layout.dstY, dstW: layout.dstW, dstH: layout.dstH,
      srcX: layout.srcX, srcY: layout.srcY, srcW: layout.srcW, srcH: layout.srcH,
      fps: sequence.fps ?? 30, coverMs: this.options.coverMs ?? 0,
      startEpochMs: now, videoId: this.options.videoId ?? videoId, highQuality: this.options.highQuality === true,
      highFrameRate: this.options.timeline !== undefined && this.options.timeline.quality !== 'compatibility',
    }, frameSequenceHeader(sequence.width, sequence.height, sequence.width, sequence.frameCount,
      sequence.pixelFormat, sequence.width * sequence.height * 3 / 2));
    this.session = session;
    return session.id > 0;
  }
  async write(bytes: ArrayBuffer, index: number): Promise<boolean> {
    if (this.session === null || (this.options.cancelled !== undefined && this.options.cancelled())) { return false; }
    const started: number = Date.now();
    const accepted: boolean = await movingnapi.pushFrameStream(this.session.id, index, bytes);
    if (index % 120 === 0) {
      hilog.info(0x0013, 'MovingFrameTiming', 'frame=%{public}d pushWaitMs=%{public}d accepted=%{public}d',
        index, Date.now() - started, accepted ? 1 : 0);
    }
    return accepted;
  }
}

async function exportAnimatedFrameStream(options: AnimatedMovingClipOptions): Promise<AnimatedMovingClipResult> {
  let layout: ClipLayout = options.layout;
  let region: SequenceRegion | undefined = options.region;
  const plan: MotionTimelinePlan | undefined = options.timeline;
  if (plan !== undefined && region !== undefined && Math.max(layout.outW, layout.outH) > 2160 &&
    typeof movingnapi.probeMotionCanvas === 'function' && !options.cancelled?.()) {
    try {
      const canvas: MotionCanvasResult = await movingnapi.probeMotionCanvas({
        width: layout.outW, height: layout.outH, fps: plan.fps,
        durationMs: Math.round(plan.durationMs), highQuality: options.highQuality === true,
      });
      if (canvas.ok && (canvas.width !== layout.outW || canvas.height !== layout.outH)) {
        layout = fitMotionCanvas(layout, canvas.width, canvas.height);
        region = { srcX: region.srcX, srcY: region.srcY, srcW: region.srcW, srcH: region.srcH,
          outW: layout.dstW, outH: layout.dstH };
      }
    } catch (_error) {
      // The actual encoder still performs its normal negotiation.
    }
  }
  const sink: NativeAnimatedFrameSink = new NativeAnimatedFrameSink(options, layout);
  const sequence: AnimatedFrameSequenceResult = await writeAnimatedFrameSequence(options, sink, region);
  const session: FrameStreamSession | null = sink.session;
  if (session === null) { return movingResult(sequence, options.outputPath, null); }
  try {
    if (session.id > 0 && (!sequence.ok || (options.cancelled !== undefined && options.cancelled()))) {
      try { movingnapi.cancelFrameStream(session.id); } catch (_error) {}
    }
    const clip: AnimatedClipResult = await session.completion;
    // Cleanup cancellation must not replace a producer failure with "user cancelled".
    const cleanupOnly: boolean = clip.code === 'cancelled' &&
      !(options.cancelled !== undefined && options.cancelled());
    if (!sequence.ok && (sequence.code !== 'nativeStreamStopped' || cleanupOnly)) {
      return movingResult(sequence, options.outputPath, null);
    }
    return movingResult(sequence, options.outputPath, clip);
  } catch (_error) {
    if (!sequence.ok) {
      return movingResult(sequence, options.outputPath, null);
    }
    return movingResult(sequence, options.outputPath, { ok: false, code: 'nativeStreamStopped',
      message: '流式帧编码已中断', frames: 0, durationMs: 0, width: 0, height: 0, hasAudio: false });
  } finally {
    if (session.id > 0) { try { movingnapi.cancelFrameStream(session.id); } catch (_error) {} }
  }
}

/** 生成 MP4；临时 WPEF 始终在 finally 清理。 */
export async function exportAnimatedImageMovingClip(options: AnimatedMovingClipOptions): Promise<AnimatedMovingClipResult> {
  if (options.streamFrames === true) { return await exportAnimatedFrameStream(options); }
  const sequence: AnimatedFrameSequenceResult = await writeAnimatedFrameSequence(options);
  const empty = (): AnimatedMovingClipResult => movingResult(sequence, options.outputPath, null);
  if (!sequence.ok) {
    return empty();
  }
  const now: Date = new Date();
  const pad = (value: number, digits: number): string => `${value}`.padStart(digits, '0');
  const videoId: string = options.videoId ?? `${now.getFullYear()}${pad(now.getMonth() + 1, 2)}${pad(now.getDate(), 2)}` +
    `${pad(now.getHours(), 2)}${pad(now.getMinutes(), 2)}${pad(now.getSeconds(), 2)}${pad(now.getMilliseconds(), 3)}`;
  try {
    const layout: ClipLayout | null = options.region !== undefined ? regionLayout(options.layout, sequence)
      : sequenceLayout(options, sequence);
    if (layout === null) {
      return movingResult(sequence, options.outputPath, { ok: false, code: 'invalidLayout',
        message: '动图裁切区域超出源画布', frames: 0, durationMs: 0, width: 0, height: 0, hasAudio: false });
    }
    const clip = await (movingnapi.exportFrameSequence as (value: NativeFrameSequenceOptions) => Promise<AnimatedClipResult>)({
      srcPath: options.sequencePath, dstPath: options.outputPath, outW: layout.outW, outH: layout.outH,
      dstX: layout.dstX, dstY: layout.dstY, dstW: layout.dstW, dstH: layout.dstH,
      srcX: layout.srcX, srcY: layout.srcY, srcW: layout.srcW, srcH: layout.srcH,
      fps: sequence.fps ?? Math.max(1, Math.min(30, options.fps ?? 24)), coverMs: options.coverMs ?? 0,
      extendedTimeline: options.timeline !== undefined,
      highFrameRate: options.timeline !== undefined && options.timeline.quality !== 'compatibility',
      highQuality: options.highQuality === true,
      startEpochMs: options.startEpochMs ?? now.getTime(), videoId,
    });
    return movingResult(sequence, options.outputPath, clip);
  } catch (_error) {
    const unavailable: AnimatedFrameSequenceResult = {
      ok: false,
      code: 'nativeUnavailable',
      message: '当前设备暂不支持帧序列编码',
      sequencePath: sequence.sequencePath,
      frameCount: sequence.frameCount,
      durationMs: sequence.durationMs,
      width: sequence.width,
      height: sequence.height,
      pixelFormat: sequence.pixelFormat,
    };
    return movingResult(unavailable, options.outputPath, null);
  } finally {
    removeSequence(options.sequencePath);
  }
}
