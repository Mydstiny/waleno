/**
 * FrameCaptureService.ets — 从任意类型的壁纸中截取一帧，交给系统静态壁纸设置。
 *
 * 设计：
 * - 视频：AVImageGenerator 按毫秒取最接近的帧（VideoThumbnailService.captureVideoFrame）。
 * - 动图（GIF / 动态 WebP，含互动壁纸的预览动画）：ImageSource 按帧序号解码（createPixelMap({ index })），
 *   不一次性展开所有帧；显示用缩小解码，保存用原尺寸解码。
 * - Web / Scene 预览：由页面取当前画面的 PixelMap（WebviewController.webPageSnapshot / componentSnapshot）。
 * 所有截取结果统一编码为 JPEG，写入应用壁纸目录下的 frames/ 临时目录，随后进入与图片相同的构图 + 设置流程；
 * 临时帧在离开构图页时删除，并在下次截取前清理一小时以前的残留。
 *
 * ArkTS strict mode: 禁止 any
 */
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { getAppContext } from './AppContext';
import { ensureDirectory } from './FileDirectory';
import { ApngDocument, ApngFrame } from '../model/ApngDecoder';
import { ApngDecodeSession, openApngDecodeSession, readApngDocument } from './ApngDecodeService';

const FRAMES_DIRECTORY: string = 'frames';
const STALE_FRAME_MS: number = 60 * 60 * 1000;
/** 旧整段原始帧缓存的预算；不用于截断源文件元数据。 */
export const MAX_ANIMATED_FRAMES: number = 600;
/** Metadata only; output/raw caches retain their own smaller budgets. */
export const MAX_ANIMATED_SOURCE_FRAMES: number = 18000;

export class AnimatedInfo {
  frameCount: number = 0;
  /** 每帧显示时长（毫秒）；读取失败时为空数组。 */
  delays: number[] = [];
  width: number = 0;
  height: number = 0;
}

let animatedMetadataSequence: number = 0;

function framesRoot(): string {
  return `${getAppContext().filesDir}/wallpapers/${FRAMES_DIRECTORY}`;
}

/** 新的临时帧路径（frames/frame_<时间戳>_<序号>.jpg），目录不存在时创建；同时清理过期残留。 */
let frameSequence: number = 0;
export function newFramePath(): string {
  const root: string = framesRoot();
  ensureDirectory(root);
  cleanupStaleFrames();
  frameSequence = (frameSequence + 1) % 100000;
  return `${root}/frame_${Date.now()}_${frameSequence}.jpg`;
}

/** 是否为本服务生成的临时帧（只允许删除这类文件）。 */
export function isTemporaryFramePath(path: string): boolean {
  const root: string = `${framesRoot()}/`;
  return path.indexOf(root) === 0 && path.indexOf('..') < 0 && /\/frame_\d+_\d+\.jpg$/.test(path);
}

export function removeTemporaryFrame(path: string): void {
  if (!isTemporaryFramePath(path)) {
    return;
  }
  try {
    fileIo.unlinkSync(path);
  } catch (_error) {
    // 已删除。
  }
}

/** 删除一小时以前的临时帧（应用被杀等原因留下的残留）。 */
export function cleanupStaleFrames(): void {
  const root: string = framesRoot();
  try {
    const names: string[] = fileIo.listFileSync(root);
    const now: number = Date.now();
    for (let i: number = 0; i < names.length; i++) {
      const path: string = `${root}/${names[i]}`;
      if (!isTemporaryFramePath(path)) {
        continue;
      }
      try {
        const stat: fileIo.Stat = fileIo.statSync(path);
        if (now - stat.mtime * 1000 > STALE_FRAME_MS) {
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

/** 把 PixelMap 编码为 JPEG 写入 outPath；成功返回 true（不释放 pixelMap，由调用方负责）。 */
export async function savePixelMapJpeg(pixelMap: image.PixelMap, outPath: string): Promise<boolean> {
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    target = fileIo.openSync(outPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    packer = image.createImagePacker();
    await packer.packToFile(pixelMap, target.fd, { format: 'image/jpeg', quality: 95 });
    return true;
  } catch (_error) {
    try {
      fileIo.unlinkSync(outPath);
    } catch (_cleanup) {
      // 没写出时无需清理。
    }
    return false;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // 忽略。
      }
    }
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 忽略。
      }
    }
  }
}

/** 读取动图的帧数、每帧时长与尺寸；不是动图或读取失败时 frameCount 为 0/1。 */
export async function readAnimatedInfo(path: string): Promise<AnimatedInfo> {
  const info: AnimatedInfo = new AnimatedInfo();
  const sequence: number = ++animatedMetadataSequence;
  let nativeFrames: number = -1;
  let metadataError: number = 0;
  let delayError: number = 0;
  let apngFallback: boolean = false;
  let source: image.ImageSource | null = null;
  try {
    source = image.createImageSource(path);
    const count: number = await source.getFrameCount();
    nativeFrames = count;
    if (!Number.isSafeInteger(count) || count < 1 || count > MAX_ANIMATED_SOURCE_FRAMES) {
      throw new Error('ANIMATED_SOURCE_FRAME_BUDGET');
    }
    info.frameCount = count;
    const size: image.ImageInfo = await source.getImageInfo(0);
    info.width = size.size.width;
    info.height = size.size.height;
    if (info.frameCount > 1) {
      try {
        const delays: number[] = await source.getDelayTimeList();
        // A partial delay list would shorten the selected source in the editor.
        // Keep unknown timing empty so all consumers use the same CFR fallback.
        info.delays = delays.length === info.frameCount && delays.every((delay: number): boolean =>
          Number.isFinite(delay) && delay >= 0) ? delays.slice() : [];
        if (info.delays.length !== info.frameCount) { delayError = -2; }
      } catch (_error) {
        delayError = _error !== null && typeof _error === 'object' &&
          typeof (_error as BusinessError).code === 'number' ? (_error as BusinessError).code : -1;
        info.delays = [];
      }
    }
  } catch (_error) {
    metadataError = _error !== null && typeof _error === 'object' &&
      typeof (_error as BusinessError).code === 'number' ? (_error as BusinessError).code : -1;
    info.frameCount = 0;
  } finally {
    if (source !== null) {
      try {
        await source.release();
      } catch (_error) {
        // 忽略。
      }
    }
  }
  if (info.frameCount <= 1) {
    try {
      const apng: ApngDocument | null = await readApngDocument(path);
      if (apng !== null) {
        apngFallback = true;
        info.frameCount = apng.frames.length;
        info.width = apng.width;
        info.height = apng.height;
        info.delays = apng.frames.map((frame: ApngFrame): number => frame.delayMs);
      }
    } catch (error) {
      // 仅明确判定为损坏或超预算的 APNG 才清零帧数；普通静态图探测失败时保留原生单帧信息。
      const message: string = error !== null && typeof error === 'object' &&
        typeof (error as Error).message === 'string' ? (error as Error).message : '';
      const isApngError: boolean = message.indexOf('APNG_') === 0;
      if (isApngError || info.frameCount < 1) {
        info.frameCount = 0;
        info.delays = [];
      }
    }
  }
  // Numeric structure only: never include source paths, user titles or errors' text.
  hilog.info(0x0013, 'AnimatedMetadata', 'seq=%{public}d nativeFrames=%{public}d frames=%{public}d width=%{public}d height=%{public}d delays=%{public}d durationMs=%{public}d metadataError=%{public}d delayError=%{public}d apng=%{public}d',
    sequence, nativeFrames, info.frameCount, info.width, info.height, info.delays.length,
    info.delays.reduce((sum: number, delay: number): number => sum + delay, 0), metadataError, delayError,
    apngFallback ? 1 : 0);
  return info;
}

/**
 * 解码动图的第 index 帧。maxEdge > 0 时按最长边缩小（用于预览显示），0 表示原尺寸（用于保存）。
 * 返回的 PixelMap 由调用方释放；失败返回 null。
 */
export async function decodeAnimatedFrame(path: string, index: number, maxEdge: number,
  width: number, height: number): Promise<image.PixelMap | null> {
  let source: image.ImageSource | null = null;
  let apng: ApngDecodeSession | null = null;
  try {
    apng = await openApngDecodeSession(path);
    if (apng !== null) { return await apng.decodeFrame(Math.max(0, Math.floor(index)), maxEdge); }
    source = image.createImageSource(path);
    const options: image.DecodingOptions = { index: Math.max(0, Math.floor(index)) };
    if (maxEdge > 0 && width > 0 && height > 0 && Math.max(width, height) > maxEdge) {
      const scale: number = maxEdge / Math.max(width, height);
      options.desiredSize = { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
    }
    return await source.createPixelMap(options);
  } catch (_error) {
    return null;
  } finally {
    if (apng !== null) { apng.close(); }
    if (source !== null) {
      try {
        await source.release();
      } catch (_error) {
        // 忽略。
      }
    }
  }
}

/** 把动图的第 index 帧以原尺寸保存为 JPEG。 */
export async function saveAnimatedFrame(path: string, index: number, outPath: string): Promise<boolean> {
  const pixelMap: image.PixelMap | null = await decodeAnimatedFrame(path, index, 0, 0, 0);
  if (pixelMap === null) {
    return false;
  }
  try {
    return await savePixelMapJpeg(pixelMap, outPath);
  } finally {
    try {
      await pixelMap.release();
    } catch (_error) {
      // 忽略。
    }
  }
}
