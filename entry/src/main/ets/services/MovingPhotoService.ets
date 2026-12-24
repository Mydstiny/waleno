/**
 * MovingPhotoService.ets — 动态照片导出、保存到系统图库与系统交接。
 *
 * - exportMovingClip：按布局导出 H.264 MP4；配对实况走短片，高帧率有限时间线可复用一轮压缩数据。
 * - generateCover：从“导出后的视频”中按封面时间取帧，保证封面与视频的裁剪、缩放、方向完全一致。
 * - saveMovingPhoto：必须在 SaveButton 授权回调中调用；以 MediaAssetChangeRequest 创建 MOVING_PHOTO 资产，
 *   图片与视频作为同一个系统动态照片资产写入图库，并读取资产子类型做验证。
 * - saveMediaFile：普通图片/视频保存（同样走安全控件授权 + MediaAssetChangeRequest）。
 * - openGallery：尝试打开系统图库查看刚保存的动态照片；失败返回 false，由页面显示手动指引。
 * 状态严格分开：已生成 ≠ 已保存到图库 ≠ 已打开系统页面 ≠ 用户已完成设置（本应用拿不到系统设置结果）。
 *
 * ArkTS strict mode: 禁止 any
 */
import movingnapi from 'libmovingphoto.so';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { captureVideoFrame } from './VideoThumbnailService';
import { ClipLayout } from './MovingPhotoLayout';

const DOMAIN = 0x0013;
const TAG = 'MovingPhoto';
const WORK_DIRECTORY: string = 'movingphoto';
const STALE_WORK_MS: number = 24 * 60 * 60 * 1000;
const PHOTOS_BUNDLE: string = 'com.huawei.hmos.photos';
const PHOTOS_ABILITY: string = 'com.huawei.hmos.photos.MainAbility';

/** 与 libmovingphoto.so 的 ClipOptions 一致。 */
export interface ClipOptions {
  srcPath: string;
  dstPath: string;
  startMs: number;
  endMs: number;
  srcX: number;
  srcY: number;
  srcW: number;
  srcH: number;
  outW: number;
  outH: number;
  dstX: number;
  dstY: number;
  dstW: number;
  dstH: number;
  keepAudio: boolean;
  highFrameRate?: boolean;
  maxFps?: number;
  totalDurationMs?: number;
  reuseEncodedCycle?: boolean;
  systemBudget?: boolean;
  /** 近无损画质：原生编码使用高码率档。 */
  highQuality?: boolean;
  motionBlur?: number;
  crossfadeMs?: number;
  motionInterpolation?: boolean;
  inputTimelineOffsetUs?: number;
  coverMs: number;
  startEpochMs: number;
  videoId: string;
}

export interface ClipResult {
  ok: boolean;
  code: string;
  message: string;
  frames: number;
  durationMs: number;
  width: number;
  height: number;
  hasAudio: boolean;
  hdrToneMapped?: boolean;
  /** 只统计一轮实际编码的中间帧，不乘压缩重复次数。 */
  encoderBitrate?: number;
  bitrateFallback?: boolean;
  interpolatedFrames?: number;
  interpolationFallback?: string;
}

export class GallerySaveResult {
  ok: boolean = false;
  uri: string = '';
  /** 资产子类型读回为 MOVING_PHOTO（无法读取时为 false，不代表失败）。 */
  verifiedMovingPhoto: boolean = false;
  verifyChecked: boolean = false;
  errorCode: number = 0;
  errorMessage: string = '';
}

/** 本次导出的工作目录（应用缓存内）。 */
export function movingPhotoWorkDir(ctx: common.Context): string {
  const dir: string = `${ctx.cacheDir}/${WORK_DIRECTORY}`;
  try {
    fileIo.mkdirSync(dir, true);
  } catch (_error) {
    // 已存在。
  }
  return dir;
}

/** 清理一天以前的导出残留（应用在导出中途退出时留下的文件）。图库中的资产不受影响。 */
export function cleanupStaleWork(ctx: common.Context): void {
  const dir: string = movingPhotoWorkDir(ctx);
  try {
    const names: string[] = fileIo.listFileSync(dir);
    const now: number = Date.now();
    for (let i: number = 0; i < names.length; i++) {
      const path: string = `${dir}/${names[i]}`;
      try {
        if (now - fileIo.statSync(path).mtime * 1000 > STALE_WORK_MS) {
          fileIo.unlinkSync(path);
        }
      } catch (_error) {
        // 单个文件失败不影响其它。
      }
    }
  } catch (_error) {
    // 目录不存在。
  }
}

export function removeWorkFile(ctx: common.Context, path: string): void {
  if (path.length === 0 || path.indexOf(movingPhotoWorkDir(ctx)) !== 0 || path.indexOf('..') >= 0) {
    return;
  }
  try {
    fileIo.unlinkSync(path);
  } catch (_error) {
    // 已删除。
  }
}

export function exportMovingClip(sourcePath: string, outPath: string, startMs: number, endMs: number,
  layout: ClipLayout, keepAudio: boolean, coverMs: number, smoothFps: number = 0,
  totalDurationMs: number = 0, budgetFps: number = 0, motionBlur: number = 0,
  crossfadeMs: number = 0, motionInterpolation: boolean = false, inputTimelineOffsetUs: number = 0,
  highQuality: boolean = false, reuseEncodedCycle: boolean = false): Promise<ClipResult> {
  const now: Date = new Date();
  const pad = (v: number, n: number): string => `${v}`.padStart(n, '0');
  const videoId: string = `${now.getFullYear()}${pad(now.getMonth() + 1, 2)}${pad(now.getDate(), 2)}` +
    `${pad(now.getHours(), 2)}${pad(now.getMinutes(), 2)}${pad(now.getSeconds(), 2)}${pad(now.getMilliseconds(), 3)}`;
  const options: ClipOptions = {
    srcPath: sourcePath,
    dstPath: outPath,
    startMs: Math.round(startMs),
    endMs: Math.round(endMs),
    srcX: layout.srcX,
    srcY: layout.srcY,
    srcW: layout.srcW,
    srcH: layout.srcH,
    outW: layout.outW,
    outH: layout.outH,
    dstX: layout.dstX,
    dstY: layout.dstY,
    dstW: layout.dstW,
    dstH: layout.dstH,
    keepAudio: keepAudio,
    highFrameRate: smoothFps > 0,
    maxFps: smoothFps > 0 ? smoothFps : (budgetFps > 0 ? budgetFps : 30),
    systemBudget: budgetFps > 0,
    highQuality: highQuality === true,
    motionBlur: budgetFps > 0 ? Math.max(0, Math.min(1, motionBlur)) : 0,
    totalDurationMs: Math.round(totalDurationMs),
    reuseEncodedCycle,
    crossfadeMs: Math.round(crossfadeMs),
    motionInterpolation: motionInterpolation === true && smoothFps === 60 && budgetFps === 0 && !keepAudio,
    inputTimelineOffsetUs,
    coverMs: coverMs,
    startEpochMs: now.getTime(),
    videoId: videoId,
  };
  try {
    return movingnapi.exportClip(options) as Promise<ClipResult>;
  } catch (_error) {
    const failed: ClipResult = {
      ok: false, code: 'nativeUnavailable', message: '当前设备暂不支持动态照片导出', frames: 0, durationMs: 0,
      width: 0, height: 0, hasAudio: false,
    };
    return Promise.resolve(failed);
  }
}

export function cancelMovingClip(): void {
  try {
    movingnapi.cancelExport();
  } catch (_error) {
    // 原生模块不可用时无需取消。
  }
}

export function movingClipProgress(): number {
  try {
    const value: number = movingnapi.exportProgress() as number;
    return Number.isFinite(value) ? value : 0;
  } catch (_error) {
    return 0;
  }
}

/** 封面：从导出的视频中取片段内相对时间 coverMs 的画面。 */
export function generateCover(clipPath: string, coverMs: number, outPath: string): Promise<boolean> {
  return captureVideoFrame(clipPath, Math.max(0, coverMs), outPath);
}

function safeTitle(raw: string): string {
  const title: string = raw.replace(/[.\\/:*?"'`<>|{}\[\]]/g, ' ').trim().substring(0, 80);
  return title.length > 0 ? title : 'Waleno';
}

/** 读回资产子类型：MOVING_PHOTO 即系统识别为动态照片。 */
function readSubtype(asset: photoAccessHelper.PhotoAsset, result: GallerySaveResult): void {
  try {
    const subtype: photoAccessHelper.MemberType = asset.get(photoAccessHelper.PhotoKeys.PHOTO_SUBTYPE);
    result.verifyChecked = typeof subtype === 'number' && Number.isInteger(subtype);
    result.verifiedMovingPhoto = Number(subtype) === photoAccessHelper.PhotoSubtype.MOVING_PHOTO;
  } catch (_error) {
    result.verifyChecked = false;
  }
}

/** 保存动态照片（必须在 SaveButton 授权回调中立即调用）。 */
export async function saveMovingPhoto(ctx: common.UIAbilityContext, coverPath: string, clipPath: string,
  title: string): Promise<GallerySaveResult> {
  const result: GallerySaveResult = new GallerySaveResult();
  try {
    const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
    const options: photoAccessHelper.CreateOptions = {
      title: safeTitle(title),
      subtype: photoAccessHelper.PhotoSubtype.MOVING_PHOTO,
    };
    const request: photoAccessHelper.MediaAssetChangeRequest =
      photoAccessHelper.MediaAssetChangeRequest.createAssetRequest(ctx, photoAccessHelper.PhotoType.IMAGE, 'jpg', options);
    request.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, fileUri.getUriFromPath(coverPath));
    request.addResource(photoAccessHelper.ResourceType.VIDEO_RESOURCE, fileUri.getUriFromPath(clipPath));
    await helper.applyChanges(request);
    result.ok = true;
    const asset: photoAccessHelper.PhotoAsset = request.getAsset();
    result.uri = asset.uri;
    readSubtype(asset, result);
    hilog.info(DOMAIN, TAG, 'moving photo saved, verified=%{public}d', result.verifiedMovingPhoto ? 1 : 0);
  } catch (error) {
    const err: BusinessError = error as BusinessError;
    result.errorCode = typeof err.code === 'number' ? err.code : -1;
    result.errorMessage = typeof err.message === 'string' ? err.message : '';
    hilog.warn(DOMAIN, TAG, 'moving photo save failed code=%{public}d', result.errorCode);
  }
  return result;
}

/** 普通图片/视频保存到图库（必须在 SaveButton 授权回调中立即调用）。 */
export async function saveMediaFile(ctx: common.UIAbilityContext, path: string, title: string,
  isVideo: boolean): Promise<GallerySaveResult> {
  const result: GallerySaveResult = new GallerySaveResult();
  try {
    const dot: number = path.lastIndexOf('.');
    const ext: string = dot >= 0 ? path.substring(dot + 1).toLowerCase() : (isVideo ? 'mp4' : 'jpg');
    const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
    const options: photoAccessHelper.CreateOptions = { title: safeTitle(title) };
    const request: photoAccessHelper.MediaAssetChangeRequest = photoAccessHelper.MediaAssetChangeRequest.createAssetRequest(
      ctx, isVideo ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE, ext, options);
    request.addResource(isVideo ? photoAccessHelper.ResourceType.VIDEO_RESOURCE
      : photoAccessHelper.ResourceType.IMAGE_RESOURCE, fileUri.getUriFromPath(path));
    await helper.applyChanges(request);
    result.ok = true;
    const asset: photoAccessHelper.PhotoAsset = request.getAsset();
    result.uri = asset.uri;
    if (!isVideo) { readSubtype(asset, result); }
  } catch (error) {
    const err: BusinessError = error as BusinessError;
    result.errorCode = typeof err.code === 'number' ? err.code : -1;
    result.errorMessage = typeof err.message === 'string' ? err.message : '';
    hilog.warn(DOMAIN, TAG, 'media save failed code=%{public}d', result.errorCode);
  }
  return result;
}

/** 普通图片交接保留原容器类型，不把动画图片作为 Moving Photo 或 JPEG 打开。 */
export function imageGalleryMime(path: string): string {
  const dot: number = path.lastIndexOf('.');
  const extension: string = dot >= 0 ? path.substring(dot + 1).toLowerCase() : '';
  const types: [string, string][] = [
    ['jpg', 'image/jpeg'], ['jpeg', 'image/jpeg'], ['png', 'image/png'], ['apng', 'image/png'],
    ['gif', 'image/gif'], ['webp', 'image/webp'], ['avif', 'image/avif'], ['avis', 'image/avif'],
    ['heic', 'image/heic'], ['heif', 'image/heif'], ['heics', 'image/heic-sequence'], ['heifs', 'image/heif-sequence'],
    ['bmp', 'image/bmp'], ['tif', 'image/tiff'], ['tiff', 'image/tiff'],
  ];
  for (const entry of types) { if (extension === entry[0]) { return entry[1]; } }
  return '';
}

/** 只打开本次保存的准确图片；启动失败不跳到无关图库首页。 */
export async function openGalleryImage(ctx: common.UIAbilityContext, assetUri: string, mime: string): Promise<boolean> {
  if (!/^file:\/\/media\/Photo\/[1-9][0-9]*\/[^?#\s]+$/.test(assetUri) ||
    ['image/jpeg', 'image/png', 'image/gif', 'image/webp', 'image/avif', 'image/heic', 'image/heif', 'image/heic-sequence', 'image/heif-sequence',
      'image/bmp', 'image/tiff'].indexOf(mime) < 0) { return false; }
  try {
    const want: Want = { bundleName: PHOTOS_BUNDLE, abilityName: PHOTOS_ABILITY,
      action: 'ohos.want.action.viewData', uri: assetUri, type: mime };
    await ctx.startAbility(want);
    return true;
  } catch (_error) {
    return false;
  }
}

/** 尝试打开系统图库查看刚保存的资产；不能打开时返回 false。 */
export async function openGallery(ctx: common.UIAbilityContext, assetUri: string): Promise<boolean> {
  // 先用系统定义的动态照片 MIME 交接，避免图库把 MOVING_PHOTO 资产降级成普通 JPEG。
  // 部分系统版本的图库只接受 image/jpeg，因此保留兼容回退；两次都失败才打开图库首页。
  const movingPhotoWant: Want = {
    bundleName: PHOTOS_BUNDLE,
    abilityName: PHOTOS_ABILITY,
    action: 'ohos.want.action.viewData',
    uri: assetUri,
    type: photoAccessHelper.PhotoViewMIMETypes.MOVING_PHOTO_IMAGE_TYPE,
  };
  try {
    await ctx.startAbility(movingPhotoWant);
    return true;
  } catch (_error) {
    // 兼容旧版图库：按普通图片 MIME 再尝试一次同一资产。
  }
  const jpegWant: Want = {
    bundleName: PHOTOS_BUNDLE,
    abilityName: PHOTOS_ABILITY,
    action: 'ohos.want.action.viewData',
    uri: assetUri,
    type: 'image/jpeg',
  };
  try {
    await ctx.startAbility(jpegWant);
    return true;
  } catch (_error) {
    // 退回到只打开图库首页。
  }
  try {
    const homeWant: Want = { bundleName: PHOTOS_BUNDLE, abilityName: PHOTOS_ABILITY };
    await ctx.startAbility(homeWant);
    // Opening the library home is not proof that this asset was handed off.
    return false;
  } catch (_error) {
    return false;
  }
}
