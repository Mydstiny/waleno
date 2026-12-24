/**
 * WallpaperCropService.ets — 静态壁纸 Cover 裁切计划。
 *
 * 只负责可测试的几何计算；真正的 ImageSource 解码和 PixelMap 生命周期由
 * WallpaperApplyService 管理，避免 UI 层持有 native 图像对象。
 */

export interface WallpaperCropRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface WallpaperCropPlan {
  sourceWidth: number;
  sourceHeight: number;
  targetWidth: number;
  targetHeight: number;
  rect: WallpaperCropRect;
}

function safeDimension(value: number): number {
  return Number.isFinite(value) && value > 0 ? Math.floor(value) : 0;
}

function clampUnit(value: number): number {
  if (!Number.isFinite(value)) {
    return 0.5;
  }
  return Math.max(0, Math.min(1, value));
}

/** 预览允许的最大放大倍数，与 LocalWallpaperPreviewPage 的手势上限保持一致。 */
export const MAX_WALLPAPER_ZOOM: number = 4;

function clampZoom(value: number): number {
  if (!Number.isFinite(value) || value < 1) {
    return 1;
  }
  return Math.min(MAX_WALLPAPER_ZOOM, value);
}

/**
 * 计算保持比例的 Cover 裁切区域。
 * focusX/focusY 是可移动余量中的相对位置（0=最左/最上，1=最右/最下），默认居中；
 * zoom 是预览中在 Cover 基础上的额外放大倍数，与预览页 coverWidth()*imageScale 的数学定义一致：
 * 放大 zoom 倍时，可见区域在原图中缩小为 Cover 裁切区域的 1/zoom。
 */
export function calculateWallpaperCrop(
  sourceWidth: number,
  sourceHeight: number,
  targetWidth: number,
  targetHeight: number,
  focusX: number = 0.5,
  focusY: number = 0.5,
  zoom: number = 1,
): WallpaperCropPlan | null {
  const sourceW: number = safeDimension(sourceWidth);
  const sourceH: number = safeDimension(sourceHeight);
  const targetW: number = safeDimension(targetWidth);
  const targetH: number = safeDimension(targetHeight);
  if (sourceW <= 0 || sourceH <= 0 || targetW <= 0 || targetH <= 0) {
    return null;
  }

  const sourceAspect: number = sourceW / sourceH;
  const targetAspect: number = targetW / targetH;
  let cropW: number = sourceW;
  let cropH: number = sourceH;
  if (sourceAspect > targetAspect) {
    cropW = Math.max(1, Math.min(sourceW, Math.round(sourceH * targetAspect)));
  } else if (sourceAspect < targetAspect) {
    cropH = Math.max(1, Math.min(sourceH, Math.round(sourceW / targetAspect)));
  }
  const scale: number = clampZoom(zoom);
  if (scale > 1) {
    cropW = Math.max(1, Math.min(sourceW, Math.round(cropW / scale)));
    cropH = Math.max(1, Math.min(sourceH, Math.round(cropH / scale)));
  }

  const availableX: number = Math.max(0, sourceW - cropW);
  const availableY: number = Math.max(0, sourceH - cropH);
  return {
    sourceWidth: sourceW,
    sourceHeight: sourceH,
    targetWidth: targetW,
    targetHeight: targetH,
    rect: {
      x: Math.max(0, Math.min(availableX, Math.round(availableX * clampUnit(focusX)))),
      y: Math.max(0, Math.min(availableY, Math.round(availableY * clampUnit(focusY)))),
      width: cropW,
      height: cropH,
    },
  };
}
