/**
 * LiveClipService.ets — 把能按时间取帧的壁纸（场景、网页）逐帧编码为 MP4。
 *
 * 画面时间只由帧序号决定，与设备快慢无关，因此不会丢帧；编码沿用实况照片的 H.264 流式通道。
 */
import movingnapi, { ClipResult, FrameStreamSession, MotionCanvasResult } from 'libmovingphoto.so';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { frameSequenceHeader, PIXEL_FORMAT_NV12 } from './AnimatedMovingPhotoService';
import { LiveClipPlan } from '../model/LiveClipPlan';

/** 返回第 index 帧（时间 seconds）的紧凑 NV12；取不到时为 null。 */
export type LiveFrameReader = (index: number, seconds: number, plan: LiveClipPlan) => Promise<ArrayBuffer | null>;

export interface LiveClipResult {
  ok: boolean;
  cancelled: boolean;
  message: string;
  path: string;
  bytes: number;
  plan: LiveClipPlan;
}

/** 编码器支持不了所选尺寸时改用它能接受的最大同比例尺寸。 */
export async function fitLiveClip(plan: LiveClipPlan): Promise<LiveClipPlan> {
  if (Math.max(plan.width, plan.height) <= 1920) { return plan; }
  try {
    const canvas: MotionCanvasResult = await movingnapi.probeMotionCanvas({
      width: plan.width, height: plan.height, fps: plan.fps, durationMs: Math.round(plan.frames * 1000 / plan.fps), highQuality: true,
    });
    if (canvas.ok && canvas.width > 1 && canvas.height > 1) {
      return { width: canvas.width, height: canvas.height, fps: plan.fps, frames: plan.frames };
    }
  } catch (_error) {
    // 探测失败时由正式编码给出结果。
  }
  return plan;
}

export async function encodeLiveClip(read: LiveFrameReader, plan: LiveClipPlan, outputPath: string,
  onProgress: (value: number) => void, cancelled: () => boolean): Promise<LiveClipResult> {
  const finish = (ok: boolean, message: string, bytes: number): LiveClipResult => {
    if (!ok) { try { fileIo.unlinkSync(outputPath); } catch (_error) {} }
    return { ok, cancelled: !ok && cancelled(), message, path: outputPath, bytes, plan };
  };
  const now: number = Date.now();
  let session: FrameStreamSession | null = null;
  let stopped: string = '';
  try {
    session = movingnapi.beginFrameStream({
      srcPath: '', dstPath: outputPath, outW: plan.width, outH: plan.height,
      dstX: 0, dstY: 0, dstW: plan.width, dstH: plan.height, srcX: 0, srcY: 0, srcW: plan.width, srcH: plan.height,
      fps: plan.fps, extendedTimeline: true, highFrameRate: true, highQuality: true,
      coverMs: 0, startEpochMs: now, videoId: `${now}`,
    }, frameSequenceHeader(plan.width, plan.height, plan.width, plan.frames, PIXEL_FORMAT_NV12, plan.width * plan.height * 3 / 2));
    if (session.id > 0) {
      for (let i: number = 0; i < plan.frames && stopped.length === 0; i++) {
        if (cancelled()) { stopped = '已取消转换'; break; }
        const pixels: ArrayBuffer | null = await read(i, i / plan.fps, plan);
        if (pixels === null) { stopped = '画面读取中断，请重试'; break; }
        if (!(await movingnapi.pushFrameStream(session.id, i, pixels))) { break; }
        onProgress((i + 1) / plan.frames);
      }
      if (stopped.length > 0) { movingnapi.cancelFrameStream(session.id); }
    }
    const clip: ClipResult = await session.completion;
    hilog.info(0x0013, 'LiveClip', '%{public}dx%{public}d frames=%{public}d ms=%{public}d ok=%{public}d code=%{public}s',
      plan.width, plan.height, clip.frames, Date.now() - now, clip.ok ? 1 : 0, clip.code);
    if (stopped.length > 0 || !clip.ok) {
      return finish(false, stopped.length > 0 ? stopped : clip.message.length > 0 ? clip.message : '视频编码失败，请降低画质后重试', 0);
    }
    return finish(true, '', fileIo.statSync(outputPath).size);
  } catch (_error) {
    return finish(false, stopped.length > 0 ? stopped : '视频编码失败，请降低画质后重试', 0);
  } finally {
    if (session !== null && session.id > 0) { try { movingnapi.cancelFrameStream(session.id); } catch (_error) {} }
  }
}
