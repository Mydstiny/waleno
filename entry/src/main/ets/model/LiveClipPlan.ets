/**
 * LiveClipPlan.ets — 场景与网页壁纸转成视频时的尺寸和帧数规划（纯计算）。
 */
export const LIVE_CLIP_SECONDS: number[] = [3, 5, 10, 15];
export const LIVE_CLIP_EDGES: number[] = [1920, 2560];
const MIN_EDGE: number = 128;

export interface LiveClipPlan {
  width: number;
  height: number;
  fps: number;
  frames: number;
}

function even(value: number): number {
  return Math.max(MIN_EDGE, Math.round(value / 2) * 2);
}

/** 保持比例，把长边缩放到 edge；enlarge 为 false 时不放大（网页截图放大没有意义）。 */
export function planLiveClip(aspectW: number, aspectH: number, edge: number, fps: number, seconds: number,
  enlarge: boolean): LiveClipPlan | null {
  if (!(aspectW > 0) || !(aspectH > 0) || !Number.isFinite(aspectW) || !Number.isFinite(aspectH)) { return null; }
  const ratio: number = Math.max(aspectW, aspectH) / Math.min(aspectW, aspectH);
  if (ratio > 6) { return null; }
  const long: number = enlarge ? edge : Math.min(edge, Math.max(aspectW, aspectH));
  const scale: number = long / Math.max(aspectW, aspectH);
  const rate: number = fps === 60 ? 60 : 30;
  return { width: even(aspectW * scale), height: even(aspectH * scale), fps: rate,
    frames: Math.max(2, Math.round(Math.min(60, Math.max(1, seconds)) * rate)) };
}
