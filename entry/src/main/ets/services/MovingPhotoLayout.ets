/**
 * MovingPhotoLayout.ets — 动态照片画面布局与片段范围（纯函数，可在 Node 中测试）。
 *
 * 编辑器预览与原生导出共用同一套数学：
 * - fill（填充屏幕，默认）：画布为锁屏比例，源画面裁切到画布比例，再按 zoom 放大、focus 定位（0=最左/最上，1=最右/最下）；
 * - fit（适应完整画面）：画布为锁屏比例，源画面完整缩放放入，上下或左右填黑；
 * - original（保持原始比例）：画布即源画面比例（最长边不超过 1920），不裁切。
 * 片段范围：开始 < 结束、不超过源时长、不超过 3 秒（内部安全上限 2.9 秒）。
 * 真机证据（SGT-AL10）：系统壁纸编辑器的动态照片离线算法缓存池为 91 帧；297 帧（9.9 秒）时直接放弃、只显示静态封面，
 * 56 帧（1.9 秒）时成功。相机实况为 54 帧。按 30fps 上限导出，2.9 秒 ≈ 87 帧。
 *
 * ArkTS strict mode: 禁止 any
 */

export const MODE_FILL: string = 'fill';
export const MODE_FIT: string = 'fit';
export const MODE_ORIGINAL: string = 'original';

/** 界面显示的系统上限。 */
export const MAX_CLIP_MS_DISPLAY: number = 3000;
/** 内部安全上限：30fps 下约 87 帧，低于系统壁纸算法 91 帧的缓存上限。 */
export const MAX_CLIP_MS: number = 2900;
export const MIN_CLIP_MS: number = 500;
export const MAX_ZOOM: number = 4;
/** 输出画布宽度（锁屏比例时）与原始比例时的最长边。 */
export const CANVAS_WIDTH: number = 1080;
export const ORIGINAL_MAX_EDGE: number = 1920;
export const CANVAS_MAX_HEIGHT: number = 2400;
export const CANVAS_LANDSCAPE_LONG_EDGE: number = 1920;

export class ClipLayout {
  outW: number = 0;
  outH: number = 0;
  srcX: number = 0;
  srcY: number = 0;
  srcW: number = 0;
  srcH: number = 0;
  dstX: number = 0;
  dstY: number = 0;
  dstW: number = 0;
  dstH: number = 0;
}

export class ClipRange {
  startMs: number = 0;
  endMs: number = 0;
}

function even(value: number): number {
  const v: number = Math.max(2, Math.round(value));
  return v % 2 === 0 ? v : v - 1;
}

function clampUnit(value: number): number {
  return Number.isFinite(value) ? Math.max(0, Math.min(1, value)) : 0.5;
}

/** 锁屏比例画布尺寸：宽 1080，高按屏幕比例（偶数，不超过 2400）。 */
export function lockscreenCanvas(screenW: number, screenH: number): number[] {
  const ratio: number = screenW > 0 && screenH > 0 ? screenH / screenW : 16 / 9;
  if (ratio < 1) {
    // 横向屏幕（PC/横屏平板）：以长边 1920 为准，保持与竖屏相近的像素量。
    const w: number = even(CANVAS_LANDSCAPE_LONG_EDGE);
    return [w, even(w * ratio)];
  }
  const h: number = even(Math.min(CANVAS_MAX_HEIGHT, CANVAS_WIDTH * ratio));
  const w: number = even(Math.min(CANVAS_WIDTH, h / ratio));
  return [w, h];
}

/**
 * 计算导出布局。srcW/srcH 为源视频显示尺寸（已考虑旋转），screenW/screenH 为设备屏幕尺寸（任意单位，只取比例）。
 */
export function computeClipLayout(mode: string, srcW: number, srcH: number, screenW: number, screenH: number,
  zoom: number, focusX: number, focusY: number): ClipLayout {
  const layout: ClipLayout = new ClipLayout();
  if (!(srcW > 0) || !(srcH > 0)) {
    return layout;
  }
  if (mode === MODE_ORIGINAL) {
    const scale: number = Math.min(1, ORIGINAL_MAX_EDGE / Math.max(srcW, srcH));
    layout.outW = even(srcW * scale);
    layout.outH = even(srcH * scale);
    layout.srcW = srcW;
    layout.srcH = srcH;
    layout.dstW = layout.outW;
    layout.dstH = layout.outH;
    return layout;
  }
  const canvas: number[] = lockscreenCanvas(screenW, screenH);
  layout.outW = canvas[0];
  layout.outH = canvas[1];
  const canvasAspect: number = layout.outW / layout.outH;
  const srcAspect: number = srcW / srcH;
  if (mode === MODE_FIT) {
    let dw: number = layout.outW;
    let dh: number = layout.outW / srcAspect;
    if (dh > layout.outH) {
      dh = layout.outH;
      dw = layout.outH * srcAspect;
    }
    layout.dstW = even(dw);
    layout.dstH = even(dh);
    layout.dstX = Math.max(0, Math.min(layout.outW - layout.dstW, Math.floor((layout.outW - layout.dstW) / 2 / 2) * 2));
    layout.dstY = Math.max(0, Math.min(layout.outH - layout.dstH, Math.floor((layout.outH - layout.dstH) / 2 / 2) * 2));
    layout.srcW = srcW;
    layout.srcH = srcH;
    return layout;
  }
  // 填充屏幕：先按画布比例裁切，再按 zoom 缩小源区域。
  let cw: number = srcW;
  let ch: number = srcH;
  if (srcAspect > canvasAspect) {
    cw = srcH * canvasAspect;
  } else {
    ch = srcW / canvasAspect;
  }
  const z: number = Number.isFinite(zoom) ? Math.max(1, Math.min(MAX_ZOOM, zoom)) : 1;
  cw = cw / z;
  ch = ch / z;
  layout.srcW = cw;
  layout.srcH = ch;
  layout.srcX = (srcW - cw) * clampUnit(focusX);
  layout.srcY = (srcH - ch) * clampUnit(focusY);
  layout.dstW = layout.outW;
  layout.dstH = layout.outH;
  return layout;
}

/** 规范化片段：保证 0 ≤ start < end ≤ duration、长度在 [0.5s, 9.9s]。 */
export function clampRange(startMs: number, endMs: number, durationMs: number,
  maxClipMs: number = MAX_CLIP_MS): ClipRange {
  const range: ClipRange = new ClipRange();
  const total: number = Number.isFinite(durationMs) && durationMs > 0 ? durationMs : 0;
  if (total <= 0) {
    return range;
  }
  const maxLen: number = Math.min(maxClipMs, total);
  let start: number = Number.isFinite(startMs) ? Math.max(0, Math.min(total, startMs)) : 0;
  let end: number = Number.isFinite(endMs) ? Math.max(0, Math.min(total, endMs)) : start + maxLen;
  if (end - start > maxLen) {
    end = start + maxLen;
  }
  const minLen: number = Math.min(MIN_CLIP_MS, total);
  if (end - start < minLen) {
    end = Math.min(total, start + minLen);
    start = Math.max(0, end - minLen);
  }
  range.startMs = Math.round(start);
  range.endMs = Math.round(end);
  return range;
}

/** 拖动开始控制点：结束点随之推移，保证不超过上限。 */
export function moveStart(range: ClipRange, newStart: number, durationMs: number,
  maxClipMs: number = MAX_CLIP_MS): ClipRange {
  const maxLen: number = Math.min(maxClipMs, durationMs);
  const start: number = Math.max(0, Math.min(durationMs - Math.min(MIN_CLIP_MS, durationMs), newStart));
  let end: number = range.endMs;
  if (end - start > maxLen) {
    end = start + maxLen;
  }
  if (end - start < Math.min(MIN_CLIP_MS, durationMs)) {
    end = start + Math.min(MIN_CLIP_MS, durationMs);
  }
  return clampRange(start, end, durationMs, maxClipMs);
}

/** 拖动结束控制点：开始点随之推移，保证不超过上限。 */
export function moveEnd(range: ClipRange, newEnd: number, durationMs: number,
  maxClipMs: number = MAX_CLIP_MS): ClipRange {
  const maxLen: number = Math.min(maxClipMs, durationMs);
  const end: number = Math.max(Math.min(MIN_CLIP_MS, durationMs), Math.min(durationMs, newEnd));
  let start: number = range.startMs;
  if (end - start > maxLen) {
    start = end - maxLen;
  }
  if (end - start < Math.min(MIN_CLIP_MS, durationMs)) {
    start = end - Math.min(MIN_CLIP_MS, durationMs);
  }
  return clampRange(start, end, durationMs, maxClipMs);
}

/** “已选择 2.4 秒 / 最长 3 秒” */
export function selectionLabel(range: ClipRange): string {
  const seconds: number = Math.max(0, range.endMs - range.startMs) / 1000;
  return `已选择 ${seconds.toFixed(1)} 秒 / 最长 ${MAX_CLIP_MS_DISPLAY / 1000} 秒`;
}

/** 去重键：同一素材、片段、画面与声音设置视为相同导出。 */
export function exportKey(sourcePath: string, range: ClipRange, mode: string, zoom: number, focusX: number,
  focusY: number, keepAudio: boolean): string {
  return [sourcePath, range.startMs, range.endMs, mode, zoom.toFixed(2), focusX.toFixed(3), focusY.toFixed(3),
    keepAudio ? 1 : 0].join('|');
}

/** 连续取景滑块的上限：0=完整画面，1=铺满屏幕，FRAMING_MAX=铺满后再放大 3 倍。 */
export const FRAMING_FILL: number = 1;
export const FRAMING_MAX: number = 3;

/**
 * 连续取景：framing ∈ [0, FRAMING_MAX]。
 * 0→1 在“完整画面（留黑边）”与“铺满屏幕（裁切）”之间按几何插值缩放；1→FRAMING_MAX 为铺满后再放大到 3 倍。
 * 输出画布固定为锁屏比例；画面小于画布的方向居中留黑，大于画布的方向按 focus 选择可见区域。
 */
export function computeFramingLayout(srcW: number, srcH: number, screenW: number, screenH: number,
  framing: number, focusX: number, focusY: number): ClipLayout {
  const layout: ClipLayout = new ClipLayout();
  if (!(srcW > 0) || !(srcH > 0)) {
    return layout;
  }
  const canvas: number[] = lockscreenCanvas(screenW, screenH);
  layout.outW = canvas[0];
  layout.outH = canvas[1];
  const t: number = Number.isFinite(framing) ? Math.max(0, Math.min(FRAMING_MAX, framing)) : FRAMING_FILL;
  const fitScale: number = Math.min(layout.outW / srcW, layout.outH / srcH);
  const fillScale: number = Math.max(layout.outW / srcW, layout.outH / srcH);
  const scale: number = t <= FRAMING_FILL
    ? fitScale * Math.pow(fillScale / fitScale, t)
    : fillScale * (1 + (t - FRAMING_FILL));
  // 目标区域：画面覆盖不到的方向留黑居中；超出画布的方向裁到画布。
  layout.dstW = even(Math.min(layout.outW, srcW * scale));
  layout.dstH = even(Math.min(layout.outH, srcH * scale));
  layout.dstX = Math.max(0, Math.floor((layout.outW - layout.dstW) / 4) * 2);
  layout.dstY = Math.max(0, Math.floor((layout.outH - layout.dstH) / 4) * 2);
  layout.srcW = Math.min(srcW, layout.dstW / scale);
  layout.srcH = Math.min(srcH, layout.dstH / scale);
  layout.srcX = (srcW - layout.srcW) * clampUnit(focusX);
  layout.srcY = (srcH - layout.srcH) * clampUnit(focusY);
  return layout;
}

export function parseClipTimeInput(text: string): number {
  const value: string = text.trim();
  if (!/^\d{1,6}(?:[.,]\d{0,3})?$/.test(value)) { return -1; }
  return Math.round(Number(value.replace(',', '.')) * 1000);
}
