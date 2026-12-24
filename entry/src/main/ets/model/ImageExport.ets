/**
 * ImageExport.ets — Wallpaper Engine 动态内容图片化的稳定数据模型。
 *
 * 稳定路线包含普通静态图片、GIF 和 Animated WebP。APNG、HEIF sequence
 * 和复合图片保持独立的实验开关，不能由扩展名推导系统入口能力。
 */

export type ImageExportFormat = 'jpg' | 'png' | 'heic' | 'gif' | 'webp';
export type ImageExportSourceType = 'video' | 'animated' | 'scene';
export type ImageLoopMode = 'auto' | 'repeat' | 'pingPong';
export type ImageExportProgress = (progress: number, phase: string) => void;

export interface ImageExportConfig {
  format: ImageExportFormat;
  sourceType: ImageExportSourceType;
  startMs: number;
  targetDurationMs: number;
  fps: number;
  maxEdge: number;
  frameIndex?: number;
  loopCount: number;
  loopMode?: ImageLoopMode;
  taskId?: string;
  progress?: ImageExportProgress;
  isCancelled?: () => boolean;
}

export interface ImageExportResult {
  ok: boolean;
  outputPath: string;
  format: ImageExportFormat;
  sourceType: ImageExportSourceType;
  sourceId: string;
  sourceDurationMs: number;
  hasAudio: boolean;
  /** 静态封面对应源时间（毫秒）；无法映射到时间轴时为 -1。 */
  frameTimeMs: number;
  width: number;
  height: number;
  frameCount: number;
  durationMs: number;
  fps: number;
  fileSizeBytes: number;
  reportPath: string;
  imageDecoded: boolean;
  animationDecoded: boolean;
  galleryImportValid: boolean;
  galleryAnimationValid: boolean;
  loopStrategy: string;
  seamScore: number;
  ghostingRisk: number;
  seamExplanation: string;
  errorCode: string;
  message: string;
}

export interface ImageExportReport {
  sourceType: string;
  sourceId: string;
  outputType: string;
  sourceDurationMs: number;
  outputDurationMs: number;
  /** 静态封面对应源时间（毫秒）；无法映射到时间轴时为 -1。 */
  frameTimeMs: number;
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
  loopStrategy: string;
  seamScore: number;
  ghostingRisk: number;
  seamExplanation: string;
  aodSelectable: boolean;
  aodAnimationValid: boolean;
  lockscreenSelectable: boolean;
  lockscreenAnimationValid: boolean;
  rebootPersistent: boolean;
  deviceModel: string;
  harmonyVersion: string;
  failureReason: string | null;
  createdAt: string;
}

export const IMAGE_EXPORT_MAX_DURATION_MS: number = 10000;
export const IMAGE_EXPORT_MIN_FPS: number = 1;
export const IMAGE_EXPORT_MAX_FPS: number = 24;
export const IMAGE_EXPORT_MAX_GIF_FRAMES: number = 150;
export const IMAGE_EXPORT_MAX_ANIMATED_FRAMES: number = 150;
export const IMAGE_EXPORT_MAX_GIF_EDGE: number = 720;

export function clampImageExportConfig(config: ImageExportConfig): ImageExportConfig {
  const fps: number = Math.max(IMAGE_EXPORT_MIN_FPS, Math.min(IMAGE_EXPORT_MAX_FPS, Math.round(config.fps)));
  const duration: number = Math.max(1, Math.min(IMAGE_EXPORT_MAX_DURATION_MS, Math.round(config.targetDurationMs)));
  const maxEdge: number = Math.max(64, Math.min(IMAGE_EXPORT_MAX_GIF_EDGE, Math.round(config.maxEdge)));
  const startMs: number = Math.max(0, Math.round(config.startMs));
  const frameIndex: number | undefined = config.frameIndex === undefined
    ? undefined : Math.max(0, Math.round(config.frameIndex));
  return {
    format: config.format,
    sourceType: config.sourceType,
    startMs: startMs,
    targetDurationMs: duration,
    fps: fps,
    maxEdge: maxEdge,
    frameIndex: frameIndex,
    loopCount: Math.max(0, Math.min(65535, Math.round(config.loopCount))),
    loopMode: config.loopMode === 'repeat' || config.loopMode === 'pingPong' ? config.loopMode : 'auto',
    taskId: config.taskId,
    progress: config.progress,
    isCancelled: config.isCancelled,
  };
}

/** 固定 CFR 采样位置；不会重复额外首帧。 */
export function sampleFrameTimes(startMs: number, durationMs: number, fps: number): number[] {
  const safeFps: number = Math.max(IMAGE_EXPORT_MIN_FPS, Math.min(IMAGE_EXPORT_MAX_FPS, Math.round(fps)));
  const safeDuration: number = Math.max(1, Math.min(IMAGE_EXPORT_MAX_DURATION_MS, Math.round(durationMs)));
  const count: number = Math.max(1, Math.min(IMAGE_EXPORT_MAX_GIF_FRAMES,
    Math.round(safeDuration * safeFps / 1000)));
  const frameDuration: number = safeDuration / count;
  const times: number[] = [];
  for (let i: number = 0; i < count; i++) {
    times.push(Math.max(0, Math.round(startMs + i * frameDuration)));
  }
  return times;
}

/** Quantize cumulative timestamps, so the frame budget never speeds up playback.
 * GIF uses 10ms ticks; WebP/APNG use 1ms. Positive delays include the last frame. */
export function imageFrameDurations(frameCount: number, durationMs: number, quantumMs: number = 1): number[] {
  if (!Number.isInteger(frameCount) || frameCount < 1 || frameCount > IMAGE_EXPORT_MAX_ANIMATED_FRAMES ||
      !Number.isFinite(durationMs) || durationMs <= 0 || durationMs > IMAGE_EXPORT_MAX_DURATION_MS ||
      (quantumMs !== 1 && quantumMs !== 10)) { throw new Error('动画时间范围无效'); }
  const ticks: number = Math.max(frameCount, Math.round(durationMs / quantumMs));
  const delays: number[] = [];
  let previous: number = 0;
  for (let i: number = 1; i <= frameCount; i++) {
    const current: number = Math.round(i * ticks / frameCount);
    delays.push((current - previous) * quantumMs);
    previous = current;
  }
  return delays;
}

/** Unknown source timing shares the moving-photo converter's 30fps fallback. */
export function imageSourceFrameDelays(frameCount: number, delaysMs: number[]): number[] {
  if (!Number.isInteger(frameCount) || frameCount < 1 || frameCount > 18000) { throw new Error('动图帧数无效'); }
  if (delaysMs.length === frameCount && delaysMs.every((v: number): boolean => Number.isFinite(v) && v >= 0)) {
    return delaysMs.map((v: number): number => Math.max(1, v));
  }
  const fallback: number[] = [];
  for (let i: number = 0; i < frameCount; i++) { fallback.push(1000 / 30); }
  return fallback;
}

/** Source timestamps retain variable frame delays rather than treating indices as time. */
export function imageSourceFrameIndices(timesMs: number[], delaysMs: number[]): number[] {
  if (delaysMs.length < 1 || !delaysMs.every((v: number): boolean => Number.isFinite(v) && v > 0)) {
    throw new Error('动图源时间无效');
  }
  const ends: number[] = [];
  let total: number = 0;
  for (const delay of delaysMs) { total += delay; ends.push(total); }
  return timesMs.map((time: number): number => {
    if (!Number.isFinite(time) || time < 0 || time >= total) { throw new Error('动图取帧超出源范围'); }
    let low: number = 0;
    let high: number = ends.length - 1;
    while (low < high) {
      const middle: number = Math.floor((low + high) / 2);
      if (time < ends[middle]) { high = middle; } else { low = middle + 1; }
    }
    return low;
  });
}

/**
 * 在固定输出帧数内展开循环时间轴。pingPong 不重复两个端点，避免往返连接处停顿一帧。
 * sourceDurationMs is the remaining duration after startMs; apply the absolute
 * start only after clipping the local source time.
 */
export function sampleLoopFrameTimes(startMs: number, targetDurationMs: number, sourceDurationMs: number,
  fps: number, mode: ImageLoopMode = 'auto'): number[] {
  const safeSource: number = Math.max(1, Math.round(sourceDurationMs));
  const times: number[] = sampleFrameTimes(0, targetDurationMs, fps);
  const effective: ImageLoopMode = mode === 'auto'
    ? (targetDurationMs > safeSource ? 'pingPong' : 'repeat') : mode;
  const result: number[] = [];
  const outputDuration: number = Math.max(1, Math.min(IMAGE_EXPORT_MAX_DURATION_MS, Math.round(targetDurationMs)));
  const interval: number = outputDuration / times.length;
  const sourceFrames: number = Math.max(1, Math.round(safeSource / interval));
  const periodFrames: number = Math.max(1, sourceFrames * 2 - 2);
  for (let i: number = 0; i < times.length; i++) {
    const offset: number = times[i];
    if (effective === 'pingPong' && safeSource > 1) {
      const phase: number = i % periodFrames;
      const reflected: number = phase < sourceFrames ? phase : periodFrames - phase;
      result.push(startMs + Math.max(0, Math.min(safeSource - 1, Math.round(reflected * interval))));
    } else {
      result.push(startMs + Math.max(0, Math.min(safeSource - 1, Math.round(offset % safeSource))));
    }
  }
  return result;
}

export function imageExportExtension(format: ImageExportFormat): string {
  if (format === 'jpg') {
    return 'jpg';
  }
  if (format === 'png') {
    return 'png';
  }
  if (format === 'heic') {
    return 'heic';
  }
  if (format === 'webp') {
    return 'webp';
  }
  return 'gif';
}

export function imageExportMime(format: ImageExportFormat): string {
  if (format === 'jpg') {
    return 'image/jpeg';
  }
  if (format === 'png') {
    return 'image/png';
  }
  if (format === 'heic') {
    return 'image/heic';
  }
  if (format === 'webp') {
    return 'image/webp';
  }
  return 'image/gif';
}
