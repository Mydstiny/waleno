/** 视频首尾搜索：最多20次；一个会话，最长边128。 */
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VideoFrameSession, VideoInfo } from './VideoThumbnailService';
import { SeamCropRegion, LoopSeamCandidate, LoopSeamMatch, loopSeamEndpoints,
  shortClipCost, describeLoopSeamRgba, chooseLoopSeam } from '../model/LoopSeamSearch';

export interface LoopSeamSearchOptions {
  sourcePath: string;
  inputTimelineOffsetUs?: number;
  info: VideoInfo;
  startMs: number;
  endMs: number;
  crop: SeamCropRegion;
  cancelled: () => boolean;
}

async function descriptor(session: VideoFrameSession, timeMs: number, options: LoopSeamSearchOptions,
  check: () => void): Promise<Uint8Array> {
  check();
  let map: image.PixelMap | null = await session.fetch(timeMs);
  // 播放器切换/解码器初始化时允许一次短暂重试；不以相邻帧或静态图代替缺失帧。
  if (map === null && !options.cancelled()) {
    check();
    await new Promise<void>((resolve): void => { setTimeout(resolve, 50); });
    if (!options.cancelled()) { map = await session.fetch(timeMs); }
  }
  if (map === null && options.cancelled()) { throw new Error('已取消接缝分析'); }
  if (map === null) { throw new Error('无法读取接缝画面，请手动调整过渡'); }
  try {
    check();
    let info: image.ImageInfo = await map.getImageInfo();
    if (info.size.width < 1 || info.size.height < 1 || info.size.width > 256 || info.size.height > 256) {
      throw new Error('设备返回的分析画面超过大小限制');
    }
    if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
      await map.convertPixelFormat(image.PixelMapFormat.RGBA_8888);
      info = await map.getImageInfo();
    }
    const capacity: number = map.getPixelBytesNumber();
    const packed: number = info.size.width * info.size.height * 4;
    if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888 || !Number.isInteger(capacity) ||
        capacity < packed || capacity > 256 * 256 * 4) { throw new Error('设备返回的分析像素格式不受支持'); }
    const storage: ArrayBuffer = new ArrayBuffer(capacity);
    await map.readPixelsToBuffer(storage);
    check();
    // readPixelsToBuffer逐行写入紧密数据，额外容量仅供平台内部stride使用。
    return describeLoopSeamRgba(new Uint8Array(storage, 0, packed), info.size.width, info.size.height, options.crop);
  } finally {
    await map.release();
  }
}

export async function searchVideoLoopSeam(options: LoopSeamSearchOptions): Promise<LoopSeamMatch> {
  const endpoints: number[] = loopSeamEndpoints(options.startMs, options.endMs);
  if (!Number.isFinite(options.info.durationMs) || options.endMs > options.info.durationMs ||
      !Number.isFinite(options.info.width) || !Number.isFinite(options.info.height) ||
      options.info.width < 1 || options.info.height < 1) { throw new Error('无法建立视频接缝分析'); }
  const session: VideoFrameSession = new VideoFrameSession();
  const started: number = Date.now();
  const check = (): void => {
    if (options.cancelled()) { throw new Error('已取消接缝分析'); }
    if (Date.now() - started > 45000) { throw new Error('接缝分析超过时间预算'); }
  };
  try {
    check();
    if (!await session.open(options.sourcePath, 128, options.info, options.inputTimelineOffsetUs ?? 0)) {
      throw new Error('无法打开接缝分析');
    }
    const basic: Set<number> = new Set<number>([Math.round(options.startMs * 1000), Math.round((options.startMs + 100) * 1000)]);
    for (const end of endpoints) { basic.add(Math.round((end - 200) * 1000));basic.add(Math.round((end - 100) * 1000)); }
    const times: number[] = Array.from(basic);
    times.sort((a: number, b: number): number => a - b);
    const frames: Map<number, Uint8Array> = new Map<number, Uint8Array>();
    for (const time of times) { frames.set(time, await descriptor(session, time / 1000, options, check)); }
    const at = (timeMs: number): Uint8Array => {
      const value: Uint8Array | undefined = frames.get(Math.round(timeMs * 1000));
      if (value === undefined) { throw new Error('缺少视频接缝画面'); }
      return value;
    };
    const candidates: LoopSeamCandidate[] = [];
    for (let i: number = 0; i < endpoints.length; i++) {
      const endMs: number = endpoints[i];
      const before: Uint8Array = at(endMs - 200);
      const last: Uint8Array = at(endMs - 100);
      candidates.push({ endMs, before, last });
    }
    check();
    return chooseLoopSeam(at(options.startMs), at(options.startMs + 100), candidates, options.startMs, options.endMs);
  } finally {
    await session.close();
  }
}

/** Sample at most six candidates inside the current selection. Never modify the edit. */
export async function suggestShortClip(options: LoopSeamSearchOptions): Promise<number> {
  const session: VideoFrameSession = new VideoFrameSession();
  const deadline: number = Date.now() + 30000;
  const check = (): void => {
    if (options.cancelled() || Date.now() > deadline) { throw new Error('已取消接缝分析'); }
  };
  let best: number = -1;
  let cost: number = Number.POSITIVE_INFINITY;
  try {
    check();
    const span: number = options.endMs - options.startMs - 2000;
    if (span < 0 || !await session.open(options.sourcePath, 128, options.info,
      options.inputTimelineOffsetUs ?? 0)) { return -1; }
    const steps: number = Math.min(5, Math.ceil(span / 200));
    for (let i: number = 0; i <= steps; i++) {
      const start: number = options.startMs + Math.floor(span * i / Math.max(1, steps));
      const samples: Uint8Array[] = [];
      for (const t of [0, 100, 1000, 1850, 1950]) {
        samples.push(await descriptor(session, start + t, options, check));
      }
      const next: number = shortClipCost(samples);
      if (next < cost) { best = start; cost = next; }
    }
    check();
    return best;
  } finally {
    await session.close();
  }
}
