import { MotionQuality, MotionTimelinePlan } from './MotionTimeline';
import { ClipLayout } from '../services/MovingPhotoLayout';

export const MOTION_RAW_FRAME_LIMIT: number = 600;
export const MOTION_STREAM_FRAME_LIMIT: number = 18000;
export const MOTION_RAW_BYTES: number = 256 * 1024 * 1024;
export const MOTION_CROSSFADE_BYTES: number = 128 * 1024 * 1024;

/** Reserve padded head frames plus render/blend scratch, never a whole raw cycle. */
export function motionVideoTransitionLimit(width: number, height: number, fps: number, sourceMs: number): number {
  if (![width, height, fps, sourceMs].every((value: number): boolean => Number.isFinite(value)) ||
      width < 64 || height < 64 || width > 4096 || height > 4096 ||
      (fps !== 30 && fps !== 60) || sourceMs < 100) { return 0; }
  const frameBytes: number = Math.ceil(width / 64) * 64 * Math.ceil(height / 16) * 16 * 1.5;
  const step: number = fps === 60 ? 50 : 100;
  const frames: number = Math.floor(MOTION_CROSSFADE_BYTES / frameBytes) - 2;
  return Math.max(0, Math.floor(Math.min(1500, sourceMs / 3, frames * 1000 / fps) / step) * step);
}

export function motionVideoCrossfadeEligible(plan: MotionTimelinePlan): boolean {
  const integral = (value: number): boolean => Number.isFinite(value) && Math.abs(value - Math.round(value)) < 0.000001;
  return plan.seam === 'crossfade' && plan.quality !== 'compatibility' && (plan.fps === 30 || plan.fps === 60) &&
    plan.sourceDurationMs >= 50 && plan.sourceDurationMs <= 300000 &&
    integral(plan.transitionMs * plan.fps / 1000) &&
    Math.abs(plan.cycleDurationMs * plan.fps / 1000 -
      (Math.round(plan.sourceDurationMs * plan.fps / 1000) - Math.round(plan.transitionMs * plan.fps / 1000))) < 0.000001 &&
    plan.transitionMs * plan.fps / 1000 >= 3;
}

export function motionDurationLimit(quality: MotionQuality): number {
  return quality === 'compatibility' ? 30000 : 86400000;
}

/** 平板与 PC（2in1）的壁纸目标跟随真实屏幕方向；手机固定竖屏。 */
export function followsDisplayOrientation(deviceType: string): boolean {
  return deviceType === 'tablet' || deviceType === '2in1' || deviceType === 'pc';
}

/** Phone keeps its portrait wallpaper target; tablet and PC follow their actual display orientation. */
export function motionScreenSize(deviceType: string, width: number, height: number): number[] {
  if (!Number.isFinite(width) || !Number.isFinite(height) || width < 64 || height < 64) { return [1080, 2330]; }
  return followsDisplayOrientation(deviceType) ? [width, height] : [Math.min(width, height), Math.max(width, height)];
}

/**
 * 画布方向：auto 按设备规则（手机竖向，平板与 PC 跟随屏幕）；portrait / landscape 由用户指定。
 * 折叠屏展开、横握手机等场景系统报告的设备类型仍是手机，需要用户自己选择横向。
 */
export type MotionCanvasOrientation = 'auto' | 'portrait' | 'landscape';
export const MOTION_CANVAS_ORIENTATIONS: MotionCanvasOrientation[] = ['auto', 'portrait', 'landscape'];

/** 解析保存的方向；未知值回退为自动。 */
export function parseMotionCanvasOrientation(value: string): MotionCanvasOrientation {
  return value === 'portrait' || value === 'landscape' ? value : 'auto';
}

/** 按用户选择的方向得到壁纸目标尺寸；指定方向时只交换长短边，不改变像素量。 */
export function motionCanvasSize(deviceType: string, width: number, height: number,
  orientation: MotionCanvasOrientation): number[] {
  const base: number[] = motionScreenSize(deviceType, width, height);
  const shortEdge: number = Math.min(base[0], base[1]);
  const longEdge: number = Math.max(base[0], base[1]);
  if (orientation === 'portrait') { return [shortEdge, longEdge]; }
  if (orientation === 'landscape') { return [longEdge, shortEdge]; }
  return base;
}

/**
 * 输出画质：
 * - lossless（近无损）：按屏幕原生像素输出（手机不再缩到 1080 宽），H.264 高码率；
 * - standard（一般压缩）：原有 1080 宽锁屏画布（平板按屏幕）与常规码率，文件更小、系统处理最稳。
 * 默认近无损（用户 2026-11-18 决定）。
 * H.264 没有数学意义上的无损，界面文案写作「近无损」。
 */
export type MotionOutputQuality = 'lossless' | 'standard';
export const MOTION_OUTPUT_QUALITIES: MotionOutputQuality[] = ['lossless', 'standard'];

/** 解析保存的画质；默认近无损，只有用户明确选过一般压缩才使用一般压缩。 */
export function parseMotionOutputQuality(value: string): MotionOutputQuality {
  return value === 'standard' ? 'standard' : 'lossless';
}

/** 是否按屏幕像素输出：跟随屏幕的设备（平板、PC）一直如此；手机只在近无损时放开 1080 宽画布。 */
export function motionUsesScreenPixels(followsScreen: boolean, quality: MotionOutputQuality): boolean {
  return followsScreen || quality === 'lossless';
}

/** 画质说明：附带最终输出尺寸，让用户看到两档的真实差别。 */
export function motionOutputQualityHint(quality: MotionOutputQuality, width: number, height: number): string {
  const size: string = width > 0 && height > 0 ? ` · ${width}×${height}` : '';
  return (quality === 'lossless' ? '近无损优先使用高分辨率和高码率' :
    '一般压缩使用较低码率，节省空间') + size;
}

/** Disclose when filling the selected canvas requires materially enlarging the visible source crop. */
export function motionEnlargesSource(layout: ClipLayout): boolean {
  return layout.srcW > 0 && layout.srcH > 0 &&
    (layout.dstW > layout.srcW * 1.1 || layout.dstH > layout.srcH * 1.1);
}

/** 目标尺寸实际是横向还是竖向（正方形按竖向），界面据此说明「自动」落到了哪个方向。 */
export function motionCanvasIsLandscape(size: number[]): boolean {
  return size.length >= 2 && size[0] > size[1];
}

/** Fit both axes: a landscape tablet preview must not extend under its controls. */
export function fitMotionPreview(width: number, height: number, boxW: number, boxH: number): number[] {
  const w: number = boxW > 0 ? boxW : 180;
  const h: number = boxH > 0 ? boxH : 180 * height / width;
  const scale: number = Math.min(w / width, h / height);
  return [width * scale, height * scale];
}

/** Materialize one cycle on the selected CFR grid, including sub-millisecond frame periods. */
export function motionSamplingPlan(plan: MotionTimelinePlan, streaming: boolean = false): MotionTimelinePlan {
  if (plan.quality === 'compatibility') { return plan; }
  const limit: number = streaming ? MOTION_STREAM_FRAME_LIMIT : MOTION_RAW_FRAME_LIMIT;
  const frames: number = plan.cycleDurationMs * plan.fps / 1000;
  if ((plan.fps !== 30 && plan.fps !== 60) ||
      Math.abs(frames - Math.round(frames)) > 0.000001 ||
      frames < 2 || frames > limit || (streaming && plan.cycleDurationMs > 300000) || plan.cycleDurationMs >= plan.durationMs) {
    if (plan.frameCount <= limit && (!streaming || plan.durationMs <= 300000)) { return plan; }
    if (streaming) { throw new Error('单轮动图处理最长5分钟，请缩短源区间后重试。'); }
    throw new Error('此区间无法复用完整周期；动图或溶解请缩短至600帧以内，或调整源区间与时长。');
  }
  return { sourceDurationMs: plan.sourceDurationMs, sourceStartMs: plan.sourceStartMs,
    durationMs: plan.cycleDurationMs, cycleDurationMs: plan.cycleDurationMs, repeatCount: 1,
    frameCount: Math.round(frames), fps: plan.fps, seam: plan.seam,
    transitionMs: plan.transitionMs, quality: plan.quality };
}

/** Apply the same uniform fit as the native encoder when alignment changes output aspect. */
export function fitMotionCanvas(layout: ClipLayout, width: number, height: number): ClipLayout {
  const out: ClipLayout = new ClipLayout();
  out.outW = width;out.outH = height;
  out.srcX = layout.srcX;out.srcY = layout.srcY;out.srcW = layout.srcW;out.srcH = layout.srcH;
  const scale: number = Math.min(width / layout.outW, height / layout.outH);
  const left: number = (width - layout.outW * scale) / 2;
  const top: number = (height - layout.outH * scale) / 2;
  const evenRound = (value: number): number => 2 * Math.round(value / 2);
  out.dstW = Math.min(width, Math.max(2, evenRound(layout.dstW * scale)));
  out.dstH = Math.min(height, Math.max(2, evenRound(layout.dstH * scale)));
  out.dstX = Math.min(width - out.dstW, Math.max(0, evenRound(left + layout.dstX * scale)));
  out.dstY = Math.min(height - out.dstH, Math.max(0, evenRound(top + layout.dstY * scale)));
  return out;
}

/** Scale the whole output canvas, preserving the selected source crop and black bars. */
export function motionOutputLayout(layout: ClipLayout, width: number, height: number,
  rawFrames: number = 0): ClipLayout {
  if (!(layout.outW > 0) || !(layout.outH > 0)) { return layout; }
  const maxPixels: number = rawFrames > 0 ? (MOTION_RAW_BYTES - 40) / (rawFrames * 1.5) : 4096 * 4096;
  const scale: number = Math.min(1, 4096 / width, 4096 / height, Math.sqrt(maxPixels / (width * height)));
  const evenFloor = (value: number): number => Math.floor(value / 2) * 2;
  const out: ClipLayout = new ClipLayout();
  out.outW = evenFloor(width * scale);out.outH = evenFloor(height * scale);
  if (out.outW < 64 || out.outH < 64) { throw new Error('当前画幅无法在帧序列安全预算内输出。'); }
  out.srcX = layout.srcX;out.srcY = layout.srcY;out.srcW = layout.srcW;out.srcH = layout.srcH;
  out.dstW = Math.min(out.outW, Math.max(2, evenFloor(layout.dstW / layout.outW * out.outW)));
  out.dstH = Math.min(out.outH, Math.max(2, evenFloor(layout.dstH / layout.outH * out.outH)));
  out.dstX = Math.min(out.outW - out.dstW, Math.max(0, evenFloor(layout.dstX / layout.outW * out.outW)));
  out.dstY = Math.min(out.outH - out.dstH, Math.max(0, evenFloor(layout.dstY / layout.outH * out.outH)));
  return out;
}
