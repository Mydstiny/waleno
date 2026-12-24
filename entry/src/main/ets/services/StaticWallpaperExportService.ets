/**
 * 静态壁纸先在私有缓存中准备，用户随后通过 SaveButton 保存并在图库确认设置。
 * 不调用已废弃的壁纸设置/尺寸查询接口，不覆盖源文件。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ensureDirectory } from './FileDirectory';
import { calculateWallpaperCrop, WallpaperCropPlan } from './WallpaperCropService';
import { ExifSize, mapOrientedRectToSource, normalizeExifOrientation,
  orientedImageSize, sourceDecodeSize } from './WallpaperExifService';

export interface StaticWallpaperOptions {
  viewportWidth: number;
  viewportHeight: number;
  focusX: number;
  focusY: number;
  zoom: number;
}

export class StaticWallpaperResult {
  ok: boolean = false;
  path: string = '';
  width: number = 0;
  height: number = 0;
}

const DOMAIN = 0x0013;
const TAG = 'StaticWallpaper';
const EXPORT_DIRECTORY: string = 'static-wallpaper';
const MAX_OUTPUT_SIDE: number = 4096;
let exportSequence: number = 0;
/** 未完成保存/清理的输出独占准备通道，避免跨页面堆积缓存与图像内存。 */
let retainedPath: string = '';

/** 只清理由本服务命名的缓存文件；禁止把源图片或图库资产传给删除接口。 */
export function removePreparedWallpaper(ctx: common.Context, path: string): void {
  const root: string = `${ctx.cacheDir}/${EXPORT_DIRECTORY}/`;
  if (!path.startsWith(root) || !/^wallpaper_[0-9]+_[0-9]+\.png$/.test(path.substring(root.length))) {
    return;
  }
  try { fileIo.unlinkSync(path); } catch (_error) { /* 文件可能已清理。 */ }
  if (retainedPath === path) { retainedPath = ''; }
}

/** 无在途准备/保存时清理本服务遗留文件；清理失败不继续累积新输出。 */
function cleanupPreparedWallpapers(ctx: common.Context): boolean {
  const root: string = `${ctx.cacheDir}/${EXPORT_DIRECTORY}`;
  const ownName: RegExp = /^wallpaper_[0-9]+_[0-9]+\.png$/;
  try {
    ensureDirectory(root);
    for (const name of fileIo.listFileSync(root)) {
      if (ownName.test(name)) { removePreparedWallpaper(ctx, `${root}/${name}`); }
    }
    return !fileIo.listFileSync(root).some((name: string): boolean => ownName.test(name));
  } catch (error) {
    hilog.warn(DOMAIN, TAG, 'cleanup failed code=%{public}d', (error as BusinessError).code ?? -1);
    return false;
  }
}

/** 解码首帧、按 EXIF 正向坐标裁切并写成 PNG；失败不退回未裁切原图。 */
export async function prepareStaticWallpaper(ctx: common.Context, path: string, options: StaticWallpaperOptions,
  isCancelled: () => boolean): Promise<StaticWallpaperResult> {
  const result: StaticWallpaperResult = new StaticWallpaperResult();
  const ownedRoot: string = `${ctx.filesDir.replace(/\/+$/, '')}/wallpapers/`;
  if (!path.startsWith(ownedRoot) || path.indexOf('..') >= 0 ||
    !Number.isFinite(options.viewportWidth) || !Number.isFinite(options.viewportHeight) ||
    options.viewportWidth <= 0 || options.viewportHeight <= 0 || retainedPath.length > 0 || isCancelled()) { return result; }
  if (!cleanupPreparedWallpapers(ctx)) { return result; }
  exportSequence = (exportSequence + 1) % 100000;
  const output: string = `${ctx.cacheDir}/${EXPORT_DIRECTORY}/wallpaper_${Date.now()}_${exportSequence}.png`;
  retainedPath = output;
  let source: image.ImageSource | null = null;
  let pixels: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  let readback: image.ImageSource | null = null;
  let file: fileIo.File | null = null;
  let stage: string = 'source';
  try {
    source = image.createImageSource(path);
    const info: image.ImageInfo = await source.getImageInfo(0);
    if (isCancelled()) { return result; }
    let orientation: number = 1;
    try { orientation = normalizeExifOrientation(await source.getImageProperty(image.PropertyKey.ORIENTATION)); }
    catch (_error) { /* 没有 EXIF 的图片按正常方向处理。 */ }
    const size: ExifSize = orientedImageSize(info.size.width, info.size.height, orientation);
    if (size.width > 32768 || size.height > 32768 || size.width * size.height > 100000000) { return result; }
    const plan: WallpaperCropPlan | null = calculateWallpaperCrop(size.width, size.height,
      options.viewportWidth, options.viewportHeight, options.focusX, options.focusY, options.zoom);
    if (plan === null || isCancelled()) { return result; }
    const scale: number = Math.min(1, MAX_OUTPUT_SIDE / Math.max(plan.rect.width, plan.rect.height));
    const width: number = Math.max(1, Math.round(plan.rect.width * scale));
    const height: number = Math.max(1, Math.round(plan.rect.height * scale));
    const decode: ExifSize = sourceDecodeSize(width, height, orientation);
    const rect = mapOrientedRectToSource(plan.rect, info.size.width, info.size.height, orientation);
    stage = 'decode';
    pixels = await source.createPixelMap({ index: 0, desiredSize: { width: decode.width, height: decode.height },
      desiredRegion: { x: rect.x, y: rect.y, size: { width: rect.width, height: rect.height } },
      cropAndScaleStrategy: image.CropAndScaleStrategy.CROP_FIRST });
    await applyExifOrientation(pixels, orientation);
    if (isCancelled()) { return result; }
    stage = 'encode';
    file = fileIo.openSync(output, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    packer = image.createImagePacker();
    await packer.packToFile(pixels, file.fd, { format: 'image/png', quality: 100 });
    fileIo.fsyncSync(file.fd);
    fileIo.closeSync(file);
    file = null;
    if (isCancelled() || fileIo.statSync(output).size <= 0) { return result; }
    stage = 'readback';
    readback = image.createImageSource(output);
    const actual: image.ImageInfo = await readback.getImageInfo(0);
    if (isCancelled() || actual.size.width !== width || actual.size.height !== height) { return result; }
    result.ok = true;
    result.path = output;
    result.width = width;
    result.height = height;
  } catch (error) {
    // 只记录阶段和错误码，不记录用户文件名、内容或沙箱路径。
    hilog.warn(DOMAIN, TAG, 'prepare failed stage=%{public}s code=%{public}d', stage, (error as BusinessError).code ?? -1);
  } finally {
    if (file !== null) { try { fileIo.closeSync(file); } catch (_error) { /* 继续释放图像对象。 */ } }
    if (packer !== null) { try { await packer.release(); } catch (_error) { /* 继续释放。 */ } }
    if (pixels !== null) { try { await pixels.release(); } catch (_error) { /* 继续释放。 */ } }
    if (readback !== null) { try { await readback.release(); } catch (_error) {} }
    if (source !== null) { try { await source.release(); } catch (_error) { /* 释放失败不覆盖结果。 */ } }
    if (!result.ok) { removePreparedWallpaper(ctx, output); }
  }
  return result;
}

/** 在源坐标裁切后恢复图片方向，避免把带 EXIF 的照片横置。 */
async function applyExifOrientation(pixels: image.PixelMap, orientation: number): Promise<void> {
  switch (orientation) {
    case 2: await pixels.flip(true, false); break;
    case 3: await pixels.rotate(180); break;
    case 4: await pixels.flip(false, true); break;
    case 5: await pixels.flip(true, false); await pixels.rotate(270); break;
    case 6: await pixels.rotate(90); break;
    case 7: await pixels.flip(true, false); await pixels.rotate(90); break;
    case 8: await pixels.rotate(270); break;
    default: break;
  }
}
