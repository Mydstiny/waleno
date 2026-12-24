/**
 * VideoThumbnailService.ets — 本地视频的封面与基本信息。
 *
 * - generateVideoPoster：用 AVImageGenerator 取视频约 1 秒处最近的关键帧，按最长边 720 缩放后编码为 JPEG，
 *   写入调用方给定的应用内路径，作为本地库卡片缩略图（没有包内预览图时使用）。
 * - probeVideoInfo：用 AVMetadataExtractor 读取宽高、时长与旋转，供详情页显示。
 * 两者都只读本 App 管理的文件；任何失败返回 false / 空信息，不影响导入与播放。
 *
 * ArkTS strict mode: 禁止 any
 */
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';

const POSTER_MAX_EDGE: number = 720;
const POSTER_TIME_US: number = 1000000;

export class VideoInfo {
  width: number = 0;
  height: number = 0;
  durationMs: number = 0;
  rotation: number = 0;
  /** 是否包含音轨（AVMetadata.hasAudio）。 */
  hasAudio: boolean = false;
}

/** 转换任务复用一个解码器，避免每个采样点重新打开视频。返回的 PixelMap 由调用方释放。 */
export class VideoFrameSession {
  private source: fileIo.File | null = null;
  private generator: media.AVImageGenerator | null = null;
  private params: media.PixelMapParams = {};
  private timelineOffsetUs: number = 0;

  async open(path: string, maxEdge: number, info: VideoInfo, timelineOffsetUs: number = 0): Promise<boolean> {
    await this.close();
    try {
      if (!Number.isSafeInteger(timelineOffsetUs) || timelineOffsetUs < -30000000 || timelineOffsetUs > 86400000000) {
        return false;
      }
      this.timelineOffsetUs = timelineOffsetUs;
      this.source = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      this.generator = await media.createAVImageGenerator();
      this.generator.fdSrc = { fd: this.source.fd, offset: 0, length: fileIo.statSync(this.source.fd).size };
      if (info.width > 0 && info.height > 0 && maxEdge > 0) {
        const scale: number = Math.min(1, maxEdge / Math.max(info.width, info.height));
        this.params = { width: Math.max(1, Math.round(info.width * scale)), height: Math.max(1, Math.round(info.height * scale)) };
      } else {
        this.params = {};
      }
      return true;
    } catch (_error) { await this.close(); return false; }
  }

  async fetch(timeMs: number): Promise<image.PixelMap | null> {
    if (this.generator === null) { return null; }
    try {
      const localUs: number = Math.round(timeMs * 1000) - this.timelineOffsetUs;
      if (!Number.isSafeInteger(localUs) || localUs < 0) { return null; }
      return await this.generator.fetchFrameByTime(localUs,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, this.params);
    } catch (_error) { return null; }
  }

  async close(): Promise<void> {
    this.timelineOffsetUs = 0;
    this.params = {};
    if (this.generator !== null) {
      try { await this.generator.release(); } catch (_error) {}
      this.generator = null;
    }
    if (this.source !== null) {
      try { fileIo.closeSync(this.source); } catch (_error) {}
      this.source = null;
    }
  }
}

/** 生成视频封面 JPEG；成功返回 true。目标文件已存在时覆盖。 */
export async function generateVideoPoster(videoPath: string, posterPath: string): Promise<boolean> {
  let source: fileIo.File | null = null;
  let generator: media.AVImageGenerator | null = null;
  let pixelMap: image.PixelMap | null = null;
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    source = fileIo.openSync(videoPath, fileIo.OpenMode.READ_ONLY);
    const length: number = fileIo.statSync(source.fd).size;
    const info: VideoInfo = await probeVideoInfoFd(source.fd, length);
    generator = await media.createAVImageGenerator();
    generator.fdSrc = { fd: source.fd, offset: 0, length: length };
    const scale: number = info.width > 0 && info.height > 0
      ? Math.min(1, POSTER_MAX_EDGE / Math.max(info.width, info.height)) : 1;
    const param: media.PixelMapParams = info.width > 0 && info.height > 0
      ? { width: Math.max(1, Math.round(info.width * scale)), height: Math.max(1, Math.round(info.height * scale)) }
      : {};
    const timeUs: number = info.durationMs > 0 ? Math.min(POSTER_TIME_US, info.durationMs * 500) : 0;
    pixelMap = await generator.fetchFrameByTime(timeUs, media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param);
    target = fileIo.openSync(posterPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    packer = image.createImagePacker();
    await packer.packToFile(pixelMap, target.fd, { format: 'image/jpeg', quality: 85 });
    return true;
  } catch (_error) {
    try {
      fileIo.unlinkSync(posterPath);
    } catch (_cleanup) {
      // 封面没有写出时无需清理。
    }
    return false;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_error) {
        // 忽略释放失败。
      }
    }
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (_error) {
        // 忽略释放失败。
      }
    }
    if (generator !== null) {
      try {
        await generator.release();
      } catch (_error) {
        // 忽略释放失败。
      }
    }
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

/** 读取视频宽高、时长与旋转；失败返回全 0。 */
export async function probeVideoInfo(videoPath: string): Promise<VideoInfo> {
  let source: fileIo.File | null = null;
  try {
    source = fileIo.openSync(videoPath, fileIo.OpenMode.READ_ONLY);
    const length: number = fileIo.statSync(source.fd).size;
    return await probeVideoInfoFd(source.fd, length);
  } catch (_error) {
    return new VideoInfo();
  } finally {
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

async function probeVideoInfoFd(fd: number, length: number): Promise<VideoInfo> {
  const info: VideoInfo = new VideoInfo();
  let extractor: media.AVMetadataExtractor | null = null;
  try {
    extractor = await media.createAVMetadataExtractor();
    extractor.fdSrc = { fd: fd, offset: 0, length: length };
    const meta: media.AVMetadata = await extractor.fetchMetadata();
    info.width = Number(meta.videoWidth ?? '0') || 0;
    info.height = Number(meta.videoHeight ?? '0') || 0;
    info.durationMs = Number(meta.duration ?? '0') || 0;
    info.rotation = Number(meta.videoOrientation ?? '0') || 0;
    info.hasAudio = (meta.hasAudio ?? '') === 'yes' || (meta.hasAudio ?? '') === '1' || (meta.hasAudio ?? '') === 'true';
    if (info.rotation === 90 || info.rotation === 270) {
      const w: number = info.width;
      info.width = info.height;
      info.height = w;
    }
  } catch (_error) {
    // 读取失败时返回已知部分。
  } finally {
    if (extractor !== null) {
      try {
        await extractor.release();
      } catch (_error) {
        // 忽略释放失败。
      }
    }
  }
  return info;
}

/** 按播放位置截取一帧原尺寸画面写成 JPEG（用于“设为壁纸（当前画面）”）；成功返回 true。 */
export async function captureVideoFrame(videoPath: string, timeMs: number, outPath: string): Promise<boolean> {
  let source: fileIo.File | null = null;
  let generator: media.AVImageGenerator | null = null;
  let pixelMap: image.PixelMap | null = null;
  let target: fileIo.File | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    source = fileIo.openSync(videoPath, fileIo.OpenMode.READ_ONLY);
    const length: number = fileIo.statSync(source.fd).size;
    generator = await media.createAVImageGenerator();
    generator.fdSrc = { fd: source.fd, offset: 0, length: length };
    const param: media.PixelMapParams = {};
    pixelMap = await generator.fetchFrameByTime(Math.max(0, Math.round(timeMs * 1000)),
      media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, param);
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
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (_error) {
        // 忽略。
      }
    }
    if (generator !== null) {
      try {
        await generator.release();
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
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略。
      }
    }
  }
}

/**
 * 在给定时间点取若干缩小帧（时间轴胶片条 / 封面预览）。返回的 PixelMap 由调用方释放；单帧失败时跳过。
 * timesMs 中的每个时间对应返回数组中的一项（失败项为 null）。
 */
export async function fetchFramesAt(videoPath: string, timesMs: number[], maxEdge: number,
  info: VideoInfo, accurate: boolean = false, cancelled?: () => boolean): Promise<(image.PixelMap | null)[]> {
  const out: (image.PixelMap | null)[] = [];
  let source: fileIo.File | null = null;
  let generator: media.AVImageGenerator | null = null;
  try {
    source = fileIo.openSync(videoPath, fileIo.OpenMode.READ_ONLY);
    generator = await media.createAVImageGenerator();
    generator.fdSrc = { fd: source.fd, offset: 0, length: fileIo.statSync(source.fd).size };
    const scale: number = info.width > 0 && info.height > 0 ? Math.min(1, maxEdge / Math.max(info.width, info.height)) : 1;
    const param: media.PixelMapParams = info.width > 0 && info.height > 0
      ? { width: Math.max(1, Math.round(info.width * scale)), height: Math.max(1, Math.round(info.height * scale)) }
      : {};
    for (let i: number = 0; i < timesMs.length; i++) {
      if (cancelled !== undefined && cancelled()) { break; }
      try {
        out.push(await generator.fetchFrameByTime(Math.max(0, Math.round(timesMs[i] * 1000)),
          accurate ? media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST : media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param));
      } catch (_error) {
        out.push(null);
      }
    }
  } catch (_error) {
    while (out.length < timesMs.length) {
      out.push(null);
    }
  } finally {
    if (generator !== null) {
      try {
        await generator.release();
      } catch (_error) {
        // 忽略。
      }
    }
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略。
      }
    }
  }
  while (out.length < timesMs.length) { out.push(null); }
  return out;
}

/** 精确时间点取一帧缩小画面（封面预览用）。 */
export async function fetchExactFrame(videoPath: string, timeMs: number, maxEdge: number,
  info: VideoInfo): Promise<image.PixelMap | null> {
  let source: fileIo.File | null = null;
  let generator: media.AVImageGenerator | null = null;
  try {
    source = fileIo.openSync(videoPath, fileIo.OpenMode.READ_ONLY);
    generator = await media.createAVImageGenerator();
    generator.fdSrc = { fd: source.fd, offset: 0, length: fileIo.statSync(source.fd).size };
    const scale: number = info.width > 0 && info.height > 0 ? Math.min(1, maxEdge / Math.max(info.width, info.height)) : 1;
    const param: media.PixelMapParams = info.width > 0 && info.height > 0
      ? { width: Math.max(1, Math.round(info.width * scale)), height: Math.max(1, Math.round(info.height * scale)) }
      : {};
    return await generator.fetchFrameByTime(Math.max(0, Math.round(timeMs * 1000)),
      media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, param);
  } catch (_error) {
    return null;
  } finally {
    if (generator !== null) {
      try {
        await generator.release();
      } catch (_error) {
        // 忽略。
      }
    }
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略。
      }
    }
  }
}
