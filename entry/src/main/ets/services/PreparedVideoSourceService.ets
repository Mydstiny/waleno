/** One operation owns one temporary, correctly colored video source. Analysis,
 * native export and SDK frame sampling share it; none owns the user's original. */
import movingnapi, { VideoColorResult } from 'libmovingphoto.so';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { movingPhotoWorkDir, removeWorkFile } from './MovingPhotoService';

let sequence: number = 0;

export class PreparedVideoError extends Error {}

function stamp(path: string): string {
  const stat = fileIo.statSync(path);
  if (!stat.isFile() || stat.size <= 0) { throw new PreparedVideoError('源视频不可用'); }
  return `${stat.ino}:${stat.size}:${stat.mtime}:${stat.ctime}`;
}

export class PreparedVideoSource {
  path: string = '';
  timelineOffsetUs: number = 0;
  toneMapped: boolean = false;
  sourceFps: number = 0;
  outputWidth: number = 0;
  outputHeight: number = 0;
  originalPath: string = '';
  originalStamp: string = '';
  private ownedPath: string = '';

  current(): boolean {
    try { return stamp(this.originalPath) === this.originalStamp; } catch (_error) { return false; }
  }

  own(path: string): void { this.ownedPath = path; }

  release(ctx: common.Context): void {
    if (this.ownedPath.length > 0) { removeWorkFile(ctx, this.ownedPath);this.ownedPath = ''; }
  }
}

export async function prepareVideoSource(ctx: common.Context, sourcePath: string, startMs: number, endMs: number,
  keepAudio: boolean, cancelled: () => boolean): Promise<PreparedVideoSource> {
  if (cancelled()) { throw new PreparedVideoError('已取消颜色预处理'); }
  if (!Number.isSafeInteger(startMs) || !Number.isSafeInteger(endMs) || startMs < 0 || endMs <= startMs ||
      endMs > 86400000 || endMs - startMs > 300000) { throw new PreparedVideoError('颜色预处理区间无效'); }
  const lease: PreparedVideoSource = new PreparedVideoSource();
  lease.path = sourcePath;lease.originalPath = sourcePath;lease.originalStamp = stamp(sourcePath);
  const destination: string = `${movingPhotoWorkDir(ctx)}/color_${Date.now()}_${++sequence}.mp4`;
  let retained: boolean = false;
  try {
    const result: VideoColorResult = await movingnapi.prepareVideoColor({ srcPath: sourcePath, dstPath: destination,
      startMs, endMs, keepAudio });
    // Only a positive native ownership receipt permits removing this exact file.
    // A destination collision never grants ownership of somebody else's file.
    if (result.ok && result.prepared) { lease.own(destination); }
    if (cancelled()) { throw new PreparedVideoError('已取消颜色预处理'); }
    if (!lease.current()) { throw new PreparedVideoError('源视频已变化，请重新分析'); }
    if (!result.ok) { throw new PreparedVideoError(result.message || '无法完成视频颜色预处理'); }
    lease.sourceFps = result.fps;
    if (result.prepared) {
      if (result.code !== 'colorPrepared' || !Number.isSafeInteger(result.timelineOffsetUs) ||
          result.width < 2 || result.height < 2 || result.width > 8192 || result.height > 8192 ||
          result.timelineOffsetUs < -30000000 || result.timelineOffsetUs > startMs * 1000 ||
          !Number.isInteger(result.frames) || result.frames < 1 || result.frames > 80000 ||
          result.surfaceFrames !== result.frames || result.convertedFrames !== result.frames || result.encodedFrames !== result.frames ||
          result.firstSourcePtsUs !== result.timelineOffsetUs || result.lastSourcePtsUs < startMs * 1000 ||
          result.lastSourcePtsUs >= endMs * 1000 + 100000 || result.cleanupError !== 0 ||
          fileIo.statSync(destination).size <= 0 || fileIo.statSync(destination).size > 256 * 1024 * 1024) {
        throw new PreparedVideoError('HDR转换结果不完整，已清理临时文件');
      }
      lease.path = destination;lease.timelineOffsetUs = result.timelineOffsetUs;lease.toneMapped = true;
      const turned: boolean = result.rotation === 90 || result.rotation === 270;
      lease.outputWidth = turned ? result.height : result.width;
      lease.outputHeight = turned ? result.width : result.height;
    } else if (result.code !== 'sourceReady' || result.timelineOffsetUs !== 0) {
      throw new PreparedVideoError('视频颜色检查未完成');
    }
    retained = true;return lease;
  } finally {
    // The native promise resolves only after the original worker closes, never
    // a timeout race against an encoder that may still write to the pathname.
    if (!retained) { lease.release(ctx); }
  }
}
