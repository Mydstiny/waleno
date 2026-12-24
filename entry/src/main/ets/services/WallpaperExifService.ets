/**
 * WallpaperExifService.ets — EXIF 方向与 Cover 裁切坐标转换。
 *
 * ImageSource 的 EXIF 方向值描述的是原始像素如何映射到用户看到的方向。
 * 裁切先在“用户看到的方向”计算，再把矩形映射回原始像素，避免手机照片
 * 带有 90/270 度 EXIF 时焦点和壁纸构图被错误交换。
 */
import { WallpaperCropRect } from './WallpaperCropService';

export interface ExifRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface ExifSize {
  width: number;
  height: number;
}

interface ExifPoint {
  x: number;
  y: number;
}

// ImageKit returns these labels in EXIF orientation order (1 to 8).
const EXIF_ORIENTATION_LABELS: string[] = [
  'top-left', 'top-right', 'bottom-right', 'bottom-left',
  'left-top', 'right-top', 'right-bottom', 'left-bottom',
];

function positiveInteger(value: number): number {
  return Number.isFinite(value) && value > 0 ? Math.floor(value) : 0;
}

function clamp(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, value));
}

/** 将系统返回的 EXIF 字符串规范化为 1..8；读取失败按无方向处理。 */
export function normalizeExifOrientation(rawValue: string): number {
  const normalized: string = rawValue.trim().toLowerCase();
  const labelIndex: number = EXIF_ORIENTATION_LABELS.indexOf(normalized);
  if (labelIndex >= 0) { return labelIndex + 1; }
  const match: RegExpMatchArray | null = normalized.match(/\d+/);
  if (match === null) {
    return 1;
  }
  const value: number = Number.parseInt(match[0], 10);
  return Number.isFinite(value) && value >= 1 && value <= 8 ? value : 1;
}

/** EXIF 5..8 会交换宽高轴。 */
export function exifSwapsAxes(orientation: number): boolean {
  return orientation >= 5 && orientation <= 8;
}

export function orientedImageSize(
  sourceWidth: number,
  sourceHeight: number,
  orientation: number,
): ExifSize {
  const width: number = positiveInteger(sourceWidth);
  const height: number = positiveInteger(sourceHeight);
  return exifSwapsAxes(orientation)
    ? { width: height, height: width }
    : { width: width, height: height };
}

/** 将用户方向下的输出尺寸换回 ImageSource 原始像素方向。 */
export function sourceDecodeSize(
  targetWidth: number,
  targetHeight: number,
  orientation: number,
): ExifSize {
  const width: number = positiveInteger(targetWidth);
  const height: number = positiveInteger(targetHeight);
  return exifSwapsAxes(orientation)
    ? { width: height, height: width }
    : { width: width, height: height };
}

/** EXIF 方向下，把用户可见坐标点转换回原始像素坐标。 */
function toSourcePoint(
  point: ExifPoint,
  sourceWidth: number,
  sourceHeight: number,
  orientation: number,
): ExifPoint {
  switch (orientation) {
    case 2:
      return { x: sourceWidth - point.x, y: point.y };
    case 3:
      return { x: sourceWidth - point.x, y: sourceHeight - point.y };
    case 4:
      return { x: point.x, y: sourceHeight - point.y };
    case 5:
      return { x: point.y, y: point.x };
    case 6:
      return { x: point.y, y: sourceHeight - point.x };
    case 7:
      return { x: sourceWidth - point.y, y: sourceHeight - point.x };
    case 8:
      return { x: sourceWidth - point.y, y: point.x };
    default:
      return { x: point.x, y: point.y };
  }
}

/** 将用户方向下的 Cover 矩形映射为安全的原始像素矩形。 */
export function mapOrientedRectToSource(
  rect: WallpaperCropRect,
  sourceWidth: number,
  sourceHeight: number,
  orientation: number,
): ExifRect {
  const width: number = positiveInteger(sourceWidth);
  const height: number = positiveInteger(sourceHeight);
  if (width <= 0 || height <= 0) {
    return { x: 0, y: 0, width: 0, height: 0 };
  }

  const right: number = rect.x + rect.width;
  const bottom: number = rect.y + rect.height;
  const corners: Array<ExifPoint> = [
    toSourcePoint({ x: rect.x, y: rect.y }, width, height, orientation),
    toSourcePoint({ x: right, y: rect.y }, width, height, orientation),
    toSourcePoint({ x: rect.x, y: bottom }, width, height, orientation),
    toSourcePoint({ x: right, y: bottom }, width, height, orientation),
  ];
  let minX: number = width;
  let minY: number = height;
  let maxX: number = 0;
  let maxY: number = 0;
  for (let i = 0; i < corners.length; i++) {
    minX = Math.min(minX, corners[i].x);
    minY = Math.min(minY, corners[i].y);
    maxX = Math.max(maxX, corners[i].x);
    maxY = Math.max(maxY, corners[i].y);
  }

  const startX: number = clamp(Math.floor(minX), 0, Math.max(0, width - 1));
  const startY: number = clamp(Math.floor(minY), 0, Math.max(0, height - 1));
  const endX: number = clamp(Math.ceil(maxX), startX + 1, width);
  const endY: number = clamp(Math.ceil(maxY), startY + 1, height);
  return {
    x: startX,
    y: startY,
    width: endX - startX,
    height: endY - startY,
  };
}
