/** LoopAnalysisService.ets — 低分辨率首尾分析，不把高分辨率视频全读入内存。 */
import { image } from '@kit.ImageKit';
import { fetchExactFrame, probeVideoInfo, VideoInfo } from './VideoThumbnailService';
import { LoopFrameFeatures, LoopPlan, chooseLoopPlan, scoreLoopSeam } from '../model/LoopEngine';

const MAX_ANALYSIS_EDGE: number = 160;
const MAX_ANALYSIS_BUFFER_BYTES: number = 512 * 512 * 4;

async function releasePixelMap(map: image.PixelMap | null): Promise<void> {
  if (map !== null) {
    try {
      await map.release();
    } catch (_error) {
      // 单帧释放失败不影响另一帧释放。
    }
  }
}

async function featuresOf(map: image.PixelMap): Promise<LoopFrameFeatures> {
  let info: image.ImageInfo = await map.getImageInfo();
  if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
    await map.convertPixelFormat(image.PixelMapFormat.RGBA_8888);
  }
  if (info.size.width > MAX_ANALYSIS_EDGE || info.size.height > MAX_ANALYSIS_EDGE) {
    const scale: number = MAX_ANALYSIS_EDGE / Math.max(info.size.width, info.size.height);
    await map.scale(scale, scale);
  }
  info = await map.getImageInfo();
  const width: number = info.size.width;
  const height: number = info.size.height;
  const packedBytes: number = width * height * 4;
  const capacity: number = map.getPixelBytesNumber();
  if (!Number.isInteger(width) || !Number.isInteger(height) || width <= 0 || height <= 0 ||
      !Number.isInteger(capacity) || capacity < packedBytes || capacity > MAX_ANALYSIS_BUFFER_BYTES) {
    throw new Error('首尾分析帧缓冲超出安全范围');
  }
  const buffer: ArrayBuffer = new ArrayBuffer(capacity);
  await map.readPixelsToBuffer(buffer);
  const bytes: Uint8Array = new Uint8Array(buffer, 0, packedBytes);
  let luminance: number = 0;
  let color: number = 0;
  let structure: number = 0;
  const samples: number = Math.max(1, Math.floor(packedBytes / 4));
  for (let i: number = 0; i < samples; i++) {
    const offset: number = i * 4;
    const r: number = bytes[offset] / 255;
    const g: number = bytes[offset + 1] / 255;
    const b: number = bytes[offset + 2] / 255;
    luminance += (r * 0.299 + g * 0.587 + b * 0.114) / samples;
    color += (Math.abs(r - g) + Math.abs(g - b) + Math.abs(b - r)) / 3 / samples;
    if (i > 0) {
      structure += Math.abs(bytes[offset] - bytes[offset - 4]) / 255 / samples;
    }
  }
  return {
    luminance: Math.max(0, Math.min(1, luminance)),
    color: Math.max(0, Math.min(1, color)),
    structure: Math.max(0, Math.min(1, structure)),
    motionX: 0,
    motionY: 0,
    speed: 0,
    subject: structure,
    exposure: luminance,
    hardCut: false,
    blur: Math.max(0, 1 - structure),
    textChange: 0,
  };
}

function fallbackLoopPlan(sourceDurationMs: number): LoopPlan {
  const fallback: LoopFrameFeatures = {
    luminance: 0.5, color: 0.5, structure: 0.5, motionX: 0, motionY: 0,
    speed: 0.5, subject: 0.5, exposure: 0.5, hardCut: true, blur: 0.5, textChange: 0,
  };
  return chooseLoopPlan(scoreLoopSeam(fallback, fallback), sourceDurationMs, sourceDurationMs * 2);
}

export async function analyzeVideoSeam(sourcePath: string, startMs: number, sourceDurationMs: number,
  info?: VideoInfo): Promise<LoopPlan> {
  const video: VideoInfo = info ?? await probeVideoInfo(sourcePath);
  const start: number = Math.max(0, Math.min(video.durationMs - 1, startMs));
  const end: number = Math.max(start, Math.min(video.durationMs - 1, start + sourceDurationMs - 1));
  let first: image.PixelMap | null = null;
  let last: image.PixelMap | null = null;
  try {
    first = await fetchExactFrame(sourcePath, start, MAX_ANALYSIS_EDGE, video);
    last = await fetchExactFrame(sourcePath, end, MAX_ANALYSIS_EDGE, video);
    if (first === null || last === null) {
      return fallbackLoopPlan(sourceDurationMs);
    }
    const firstFeatures: LoopFrameFeatures = await featuresOf(first);
    const lastFeatures: LoopFrameFeatures = await featuresOf(last);
    return chooseLoopPlan(scoreLoopSeam(firstFeatures, lastFeatures), sourceDurationMs, sourceDurationMs * 2);
  } catch (_error) {
    return fallbackLoopPlan(sourceDurationMs);
  } finally {
    await releasePixelMap(first);
    await releasePixelMap(last);
  }
}
