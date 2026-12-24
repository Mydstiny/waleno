/**
 * MediaSaveService.ets — 媒体文件保存到系统相册
 *
 * 封装 photoAccessHelper, 将下载的壁纸文件保存到系统相册,
 * 用户可在 系统设置 → 壁纸 → 从相册选 → 手动应用。
 *
 * 两种路径:
 *   1. 直接权限路径: 仅适用于已有媒体权限的受控调用方
 *   2. 安全控件路径: LocalWallpaperPreviewPage 先通过 SaveButton 获取临时授权，
 *      再调用本服务的 createAssetWithShortTermPermission
 *
 * API 23+ 参考:
 *   photoAccessHelper.createAssetWithShortTermPermission(config) → uri
 *   fileIo.open(uri) → fd → write → close
 */
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getAppContext } from './AppContext';

const DOMAIN = 0x0001;
const TAG = 'MediaSaveService';
const VIDEO_MEDIA_EXTENSIONS: string[] = ['mp4', 'mov', 'm4v', 'mkv', 'ts', 'webm'];
const IMAGE_MEDIA_EXTENSIONS: string[] = [
  'jpg', 'jpeg', 'png', 'apng', 'gif', 'webp', 'avif', 'avis', 'heic', 'heif', 'heifs', 'bmp', 'tif', 'tiff',
];

/** 媒体保存结果 */
export interface MediaSaveResult {
  ok: boolean;
  uri: string;         // 成功时返回相册 URI
  errorCode: number;   // 失败时 BusinessError.code
  errorMessage: string;
  fileName: string;    // 保存的文件名
}

function mediaExtension(fileName: string): string {
  const normalized: string = fileName.trim().toLowerCase();
  const dot: number = normalized.lastIndexOf('.');
  return dot >= 0 ? normalized.substring(dot + 1) : '';
}

function isVideoExtension(extension: string): boolean {
  return VIDEO_MEDIA_EXTENSIONS.indexOf(extension.trim().toLowerCase()) >= 0;
}

function mediaTitle(fileName: string): string {
  const raw: string = fileName.trim();
  const dot: number = raw.lastIndexOf('.');
  const title: string = (dot > 0 ? raw.substring(0, dot) : raw)
    .replace(/[.\\/:*?"'`<>|{}\[\]]/g, '_')
    .trim()
    .substring(0, 100);
  return title.length > 0 ? title : 'wallpaper';
}

/** 统一优先使用应用级 filesDir（与 LocalWallpaperStore 一致），未初始化时回退到传入 Context。 */
function resolveOwnedFilesDir(ctx: common.Context): string {
  try {
    const appFilesDir: string = getAppContext().filesDir;
    if (appFilesDir.length > 0) {
      return appFilesDir;
    }
  } catch (_error) {
    // AppContext 尚未初始化时回退到调用方 Context。
  }
  return ctx.filesDir;
}

function isOwnedMediaPath(ctx: common.Context, filePath: string): boolean {
  const normalized: string = filePath.trim();
  const filesDir: string = resolveOwnedFilesDir(ctx).replace(/\/+$/, '');
  if (filesDir.length === 0) {
    return false;
  }
  const root: string = `${filesDir}/wallpapers/`;
  return normalized.length > 0 &&
    normalized.indexOf('..') < 0 &&
    normalized.indexOf('\\') < 0 &&
    normalized.indexOf('\u0000') < 0 &&
    !normalized.startsWith('file://') &&
    normalized.indexOf(root) === 0;
}

/** 异步循环写入全部字节，处理短写；零字节或越界写入时中止。 */
async function writeAllAsync(fd: number, data: ArrayBuffer, length: number, fileOffset: number): Promise<void> {
  let written: number = 0;
  while (written < length) {
    const remaining: number = length - written;
    const pending: ArrayBuffer = written === 0 && length === data.byteLength
      ? data
      : data.slice(written, length);
    const count: number = await fileIo.write(fd, pending, { offset: fileOffset + written, length: remaining });
    if (count <= 0) {
      throw new Error('写入系统相册文件不完整');
    }
    written += count;
  }
}

/** 同步循环写入全部字节，供仅提供同步 I/O 的运行环境回退使用。 */
function writeAllSync(fd: number, data: ArrayBuffer, length: number): void {
  let written: number = 0;
  while (written < length) {
    const remaining: number = length - written;
    const pending: ArrayBuffer = written === 0 && length === data.byteLength
      ? data
      : data.slice(written, length);
    const count: number = fileIo.writeSync(fd, pending, { length: remaining });
    if (count <= 0) {
      throw new Error('写入系统相册文件不完整');
    }
    written += count;
  }
}

/** 写入失败后尽量清理已创建的残缺相册占位资产，不掩盖原始错误。 */
async function cleanupPartialGalleryAsset(ctx: common.Context, uri: string): Promise<void> {
  if (uri.length === 0) {
    return;
  }
  try {
    await photoAccessHelper.MediaAssetChangeRequest.deleteAssets(ctx, [uri]);
    return;
  } catch (_error) {
    // 短时授权下可能缺少删除权限，尝试回退到 unlink。
  }
  try {
    await fileIo.unlink(uri);
  } catch (_unlinkError) {
    // 忽略清理失败，保留原始错误信息。
  }
}

/**
 * 将应用壁纸目录中的图片或视频流式保存到系统相册。
 * 调用方必须在 SaveButton 的成功回调期间调用本方法；本方法不申请持久化媒体权限。
 * 视频使用 PhotoType.VIDEO，避免旧实现把 MP4 当成图片资产，供用户随后
 * 在系统壁纸设置中选择；这不是系统动态壁纸服务注册。
 */
export async function saveLocalMediaToAlbum(
  ctx: common.Context,
  filePath: string,
  fileName: string,
): Promise<MediaSaveResult> {
  if (!isOwnedMediaPath(ctx, filePath)) {
    return {
      ok: false,
      uri: '',
      errorCode: 401,
      errorMessage: '仅支持应用壁纸目录中的本地媒体',
      fileName: '',
    };
  }
  const extension: string = mediaExtension(fileName);
  const isVideo: boolean = isVideoExtension(extension);
  if (!isVideo && IMAGE_MEDIA_EXTENSIONS.indexOf(extension) < 0) {
    return {
      ok: false,
      uri: '',
      errorCode: 401,
      errorMessage: '当前媒体格式不支持导出到系统相册',
      fileName: '',
    };
  }

  let source: fileIo.File | null = null;
  let target: fileIo.File | null = null;
  let uri: string = '';
  try {
    const stat: fileIo.Stat = fileIo.statSync(filePath);
    if (stat.size <= 0) {
      throw new Error('媒体文件为空');
    }
    source = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
    const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
    uri = await helper.createAssetWithShortTermPermission({
      title: mediaTitle(fileName),
      fileNameExtension: extension,
      photoType: isVideo ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE,
    });
    target = fileIo.openSync(uri, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    const chunkSize: number = 1024 * 1024;
    const buffer: ArrayBuffer = new ArrayBuffer(chunkSize);
    const useAsyncIo: boolean = typeof fileIo.read === 'function' && typeof fileIo.write === 'function';
    let totalWritten: number = 0;
    let bytesRead: number = useAsyncIo ? await fileIo.read(source.fd, buffer) : fileIo.readSync(source.fd, buffer);
    while (bytesRead > 0) {
      if (useAsyncIo) {
        await writeAllAsync(target.fd, buffer, bytesRead, totalWritten);
      } else {
        writeAllSync(target.fd, buffer, bytesRead);
      }
      totalWritten += bytesRead;
      bytesRead = useAsyncIo ? await fileIo.read(source.fd, buffer) : fileIo.readSync(source.fd, buffer);
    }
    return {
      ok: true,
      uri: uri,
      errorCode: 0,
      errorMessage: '',
      fileName: `${mediaTitle(fileName)}.${extension}`,
    };
  } catch (error) {
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_closeError) {
        // 关闭失败不影响后续清理。
      }
      target = null;
    }
    if (uri.length > 0) {
      await cleanupPartialGalleryAsset(ctx, uri);
    }
    const bizErr: BusinessError = error as BusinessError;
    return {
      ok: false,
      uri: '',
      errorCode: typeof bizErr.code === 'number' ? bizErr.code : -1,
      errorMessage: typeof bizErr.message === 'string' ? bizErr.message : '保存媒体到系统相册失败',
      fileName: '',
    };
  } finally {
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 关闭失败不覆盖主结果。
      }
      target = null;
    }
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 关闭失败不覆盖主结果。
      }
      source = null;
    }
  }
}

/**
 * 将图片或视频数据保存到系统相册。
 *
 * 流程:
 *   getPhotoAccessHelper → createAsset → open(uri, CREATE|WRITE_ONLY) → write → close
 *
 * @param imageData 媒体二进制数据 (ArrayBuffer)
 * @param fileName 文件名 (不含扩展名, 默认 "wallpaper")
 * @param extension 文件扩展名 (默认 "jpg")
 * @param photoType 可选相册资产类型（未指定时按扩展名自动区分图片/视频）
 * @returns Promise<MediaSaveResult>
 */
export async function saveImageToAlbum(
  ctx: common.Context,
  imageData: ArrayBuffer,
  fileName: string = 'wallpaper',
  extension: string = 'jpg',
  photoType?: photoAccessHelper.PhotoType,
): Promise<MediaSaveResult> {
  hilog.info(DOMAIN, TAG,
    `saveImageToAlbum: size=${imageData.byteLength}`);
  const normalizedExt: string = extension.trim().toLowerCase().replace(/^\./, '') || 'jpg';
  const resolvedPhotoType: photoAccessHelper.PhotoType = photoType !== undefined
    ? photoType
    : (isVideoExtension(normalizedExt) ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE);

  // Step 1: 获取 PhotoAccessHelper
  let phAccessHelper: photoAccessHelper.PhotoAccessHelper;
  try {
    phAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
    hilog.info(DOMAIN, TAG, 'getPhotoAccessHelper OK');
  } catch (err) {
    const bizErr: BusinessError = err as BusinessError;
    hilog.error(DOMAIN, TAG, `getPhotoAccessHelper failed: code=${bizErr.code}`);
    return {
      ok: false,
      uri: '',
      errorCode: typeof bizErr.code === 'number' ? bizErr.code : -1,
      errorMessage: typeof bizErr.message === 'string' ? bizErr.message : 'getPhotoAccessHelper failed',
      fileName: '',
    };
  }

  // Step 2: createAsset — 在相册中创建占位资源, 返回 URI（保留真实 BusinessError 错误码）
  let createErrorCode: number = -3;
  let createErrorMessage: string = 'createAsset returned empty URI';
  const uri: string = await new Promise<string>((resolve: (value: string) => void, reject: (reason: BusinessError) => void) => {
    const options: photoAccessHelper.CreateOptions = {
      title: fileName,
    };
    phAccessHelper.createAsset(resolvedPhotoType, normalizedExt, options, (err: BusinessError, assetUri: string) => {
      if (err) {
        hilog.error(DOMAIN, TAG, `createAsset failed: code=${err.code}`);
        reject(err);
      } else {
        hilog.info(DOMAIN, TAG, 'createAsset OK');
        resolve(assetUri);
      }
    });
  }).catch((err: BusinessError): string => {
    createErrorCode = typeof err.code === 'number' ? err.code : -3;
    createErrorMessage = typeof err.message === 'string' && err.message.length > 0
      ? err.message
      : 'createAsset failed';
    return '';
  });

  if (!uri) {
    return {
      ok: false,
      uri: '',
      errorCode: createErrorCode,
      errorMessage: createErrorMessage,
      fileName: '',
    };
  }

  // Step 3: 打开 URI 并写入完整数据（短写循环 + finally 关闭 + 失败清理残缺资产）
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(uri, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    hilog.info(DOMAIN, TAG, `openSync OK: fd=${file.fd}`);

    if (typeof fileIo.write === 'function') {
      await writeAllAsync(file.fd, imageData, imageData.byteLength, 0);
    } else {
      writeAllSync(file.fd, imageData, imageData.byteLength);
    }
    hilog.info(DOMAIN, TAG, `write OK: ${imageData.byteLength} bytes`);
  } catch (err) {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_closeErr) {
        // 关闭失败不影响后续清理。
      }
      file = null;
    }
    await cleanupPartialGalleryAsset(ctx, uri);
    const bizErr: BusinessError = err as BusinessError;
    hilog.error(DOMAIN, TAG, `file write failed: code=${bizErr.code}`);
    return {
      ok: false,
      uri: '',
      errorCode: typeof bizErr.code === 'number' ? bizErr.code : -1,
      errorMessage: typeof bizErr.message === 'string' ? bizErr.message : 'file write failed',
      fileName: '',
    };
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
        hilog.info(DOMAIN, TAG, 'closeSync OK');
      } catch (_closeErr) {
        // 关闭失败不覆盖主结果。
      }
      file = null;
    }
  }

  return {
    ok: true,
    uri: uri,
    errorCode: 0,
    errorMessage: '',
    fileName: `${fileName}.${normalizedExt}`,
  };
}

/**
 * 下载 URL 内容并保存到系统相册。
 *
 * @param url 下载 URL (后端 /api/v1/storage/{id}.zip 或其他直链)
 * @param fileName 保存文件名
 * @returns Promise<MediaSaveResult>
 */
export async function downloadAndSaveToAlbum(
  ctx: common.Context,
  url: string,
  fileName: string = 'wallpaper'
): Promise<MediaSaveResult> {
  hilog.info(DOMAIN, TAG, 'downloadAndSaveToAlbum: starting URL download');

  // 下载文件到内存
  let imageData: ArrayBuffer;
  const httpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await httpRequest.request(
      url,
      {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 30000,
        readTimeout: 60000,
      }
    );
    if (response.responseCode < 200 || response.responseCode >= 300) {
      return {
        ok: false,
        uri: '',
        errorCode: response.responseCode,
        errorMessage: `HTTP ${response.responseCode}: 下载失败`,
        fileName: '',
      };
    }

    imageData = response.result as ArrayBuffer;
    if (imageData.byteLength === 0) {
      return {
        ok: false,
        uri: '',
        errorCode: -2,
        errorMessage: '下载内容为空',
        fileName: '',
      };
    }
    hilog.info(DOMAIN, TAG, `download OK: ${imageData.byteLength} bytes`);
  } catch (err) {
    const bizErr: BusinessError = err as BusinessError;
    return {
      ok: false,
      uri: '',
      errorCode: typeof bizErr.code === 'number' ? bizErr.code : -1,
      errorMessage: typeof bizErr.message === 'string' ? bizErr.message : 'HTTP download failed',
      fileName: '',
    };
  } finally {
    httpRequest.destroy();
  }

  // 推断扩展名并按图片/视频区分相册资产类型
  const extension: string = _inferExtension(url, imageData);
  const targetPhotoType: photoAccessHelper.PhotoType = isVideoExtension(extension)
    ? photoAccessHelper.PhotoType.VIDEO
    : photoAccessHelper.PhotoType.IMAGE;

  return await saveImageToAlbum(ctx, imageData, fileName, extension, targetPhotoType);
}

/**
 * 从 URL 或数据内容推断文件扩展名。
 */
function _inferExtension(url: string, _data: ArrayBuffer): string {
  const cleanUrl: string = url.split('?')[0].split('#')[0].toLowerCase();
  if (cleanUrl.endsWith('.mp4')) {
    return 'mp4';
  }
  if (cleanUrl.endsWith('.mov')) {
    return 'mov';
  }
  if (cleanUrl.endsWith('.m4v')) {
    return 'm4v';
  }
  if (cleanUrl.endsWith('.mkv')) {
    return 'mkv';
  }
  if (cleanUrl.endsWith('.webm')) {
    return 'webm';
  }
  if (cleanUrl.endsWith('.ts')) {
    return 'ts';
  }
  if (cleanUrl.endsWith('.png') || cleanUrl.includes('.png')) {
    return 'png';
  }
  if (cleanUrl.endsWith('.webp') || cleanUrl.includes('.webp')) {
    return 'webp';
  }
  if (cleanUrl.endsWith('.gif') || cleanUrl.includes('.gif')) {
    return 'gif';
  }
  if (cleanUrl.includes('.mp4')) {
    return 'mp4';
  }
  // 默认 jpg
  return 'jpg';
}
