/**
 * MovingPhotoPlaybackProbe.ets — 动态照片播放探测的素材准备：把打包的测试封面与视频复制到应用缓存，
 * 用 MediaAssetManager.loadMovingPhoto 在沙箱内组装成动态照片，交给系统 MovingPhotoView 播放。
 *
 * 全程不写入图库、不需要相册权限，也不会改动当前壁纸；探测结束后删除缓存文件。
 */
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'MovingPhotoProbe';
const PROBE_DIR: string = 'capability-probe';
const PROBE_CLIP: string = 'capability/motion_test.mp4';
const PROBE_COVER: string = 'capability/motion_test_cover.jpg';
/** 没有收到开始或出错回调时，最多等待这么久后记为未确认。 */
export const PLAYBACK_PROBE_TIMEOUT_MS: number = 6000;

function copyRaw(context: Context, rawPath: string, target: string): void {
  const content: Uint8Array = context.resourceManager.getRawFileContentSync(rawPath);
  const file: fileIo.File = fileIo.openSync(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let written: number = 0;
    while (written < content.byteLength) {
      const chunk: ArrayBuffer = content.buffer.slice(content.byteOffset + written, content.byteOffset + content.byteLength);
      const count: number = fileIo.writeSync(file.fd, chunk, { offset: written });
      if (count <= 0) { throw new Error('写入探测素材失败'); }
      written += count;
    }
  } finally {
    fileIo.closeSync(file);
  }
}

function probeDir(context: Context): string {
  return `${context.cacheDir}/${PROBE_DIR}`;
}

/** 载入沙箱测试动态照片；任何一步失败都返回 null（播放探测记为未确认，而不是不支持）。 */
export async function loadProbeMovingPhoto(context: Context): Promise<photoAccessHelper.MovingPhoto | null> {
  const dir: string = probeDir(context);
  const cover: string = `${dir}/probe_cover.jpg`;
  const clip: string = `${dir}/probe_clip.mp4`;
  try {
    if (!fileIo.accessSync(dir)) { fileIo.mkdirSync(dir); }
    copyRaw(context, PROBE_COVER, cover);
    copyRaw(context, PROBE_CLIP, clip);
    return await photoAccessHelper.MediaAssetManager.loadMovingPhoto(context,
      fileUri.getUriFromPath(cover), fileUri.getUriFromPath(clip));
  } catch (error) {
    hilog.warn(DOMAIN, TAG, 'load failed %{public}s', JSON.stringify(error));
    return null;
  }
}

/** 探测页关闭时删除测试素材。 */
export function cleanupProbeMovingPhoto(context: Context): void {
  const dir: string = probeDir(context);
  for (const name of ['probe_cover.jpg', 'probe_clip.mp4']) {
    try {
      const path: string = `${dir}/${name}`;
      if (fileIo.accessSync(path)) { fileIo.unlinkSync(path); }
    } catch (_error) {
      // 缓存清理失败不影响探测结果。
    }
  }
}
