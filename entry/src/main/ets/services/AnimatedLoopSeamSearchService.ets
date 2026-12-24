/** 动图实际画面比较：最多20个采样，APNG始终向前。 */
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AnimatedInfo, readAnimatedInfo, MAX_ANIMATED_SOURCE_FRAMES } from './FrameCaptureService';
import { ApngDecodeSession, openApngDecodeSession } from './ApngDecodeService';
import { SeamCropRegion, LoopSeamCandidate, LoopSeamMatch, loopSeamEndpoints,
  describeLoopSeamRgba, chooseLoopSeam } from '../model/LoopSeamSearch';

export interface AnimatedLoopSeamSearchOptions {
  sourcePath: string;
  startMs: number;
  endMs: number;
  crop: SeamCropRegion;
  cancelled: () => boolean;
}

const MAX_ANALYSIS_MS: number = 45000;
const MAX_DECODE_PIXELS: number = 16 * 1024 * 1024;

function frameAt(frameCount: number, delays: number[], timeMs: number): number {
  if (delays.length === 0) {
    return Math.min(frameCount - 1, Math.max(0, Math.floor(timeMs / Math.max(1, 1000 / 30))));
  }
  let end: number = 0;
  for (let i: number = 0; i < frameCount; i++) {
    end += Math.max(1, delays[i]);
    if (timeMs < end) { return i; }
  }
  throw new Error('接缝采样超出动图时长');
}

function validateInfo(width: number, height: number, frameCount: number, delays: number[], endMs: number): void {
  if (!Number.isInteger(frameCount) || frameCount < 2 || frameCount > MAX_ANIMATED_SOURCE_FRAMES ||
      !Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
      width * height > MAX_DECODE_PIXELS ||
      (delays.length !== 0 && delays.length !== frameCount) ||
      delays.some((delay: number): boolean => !Number.isFinite(delay) || delay < 0)) {
    throw new Error('无法建立动图接缝分析');
  }
  const duration: number = delays.length === 0 ? frameCount * 1000 / 30
    : delays.reduce((sum: number, delay: number): number => sum + Math.max(1, delay), 0);
  if (!Number.isFinite(duration) || endMs > duration) { throw new Error('接缝区间超出动图时长'); }
}

async function descriptor(map: image.PixelMap, width: number, height: number,
  options: AnimatedLoopSeamSearchOptions, check: () => void): Promise<Uint8Array> {
  try {
    check();
    let info: image.ImageInfo = await map.getImageInfo();
    check();
    if (!Number.isInteger(info.size.width) || !Number.isInteger(info.size.height) ||
        info.size.width < 1 || info.size.height < 1 || info.size.width * info.size.height > MAX_DECODE_PIXELS || info.isHdr) {
      throw new Error('动图接缝像素超出范围');
    }
    if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
      await map.convertPixelFormat(image.PixelMapFormat.RGBA_8888);check();
    }
    // 某些动图解码器忽略desiredSize，先缩小再读取，不分配整幅RGBA副本。
    if (info.size.width !== width || info.size.height !== height) {
      await map.scale(width / info.size.width, height / info.size.height);check();
    }
    info = await map.getImageInfo();check();
    const capacity: number = map.getPixelBytesNumber();
    const packed: number = width * height * 4;
    if (info.size.width !== width || info.size.height !== height ||
        info.pixelFormat !== image.PixelMapFormat.RGBA_8888 || info.isHdr ||
        (info.alphaType !== image.AlphaType.OPAQUE && info.alphaType !== image.AlphaType.PREMUL &&
          info.alphaType !== image.AlphaType.UNPREMUL) ||
        !Number.isInteger(capacity) || capacity < packed || capacity > 256 * 256 * 4) {
      throw new Error('动图接缝像素格式不受支持');
    }
    const storage: ArrayBuffer = new ArrayBuffer(capacity);
    await map.readPixelsToBuffer(storage);check();
    const pixels: Uint8Array = new Uint8Array(storage, 0, packed);
    // 与成品一致合成到黑底；PREMUL不再乘一次alpha，透明像素不参与虚假匹配。
    for (let i: number = 0; i < packed; i += 4) {
      const alpha: number = info.alphaType === image.AlphaType.OPAQUE ? 255 : pixels[i + 3];
      if (alpha === 0) { pixels[i] = 0;pixels[i + 1] = 0;pixels[i + 2] = 0; }
      else if (info.alphaType === image.AlphaType.UNPREMUL) {
        pixels[i] = Math.round(pixels[i] * alpha / 255);
        pixels[i + 1] = Math.round(pixels[i + 1] * alpha / 255);
        pixels[i + 2] = Math.round(pixels[i + 2] * alpha / 255);
      }
      pixels[i + 3] = 255;
    }
    return describeLoopSeamRgba(pixels, width, height, options.crop);
  } finally {
    try { await map.release(); } catch (_error) { /* 不覆盖读取错误。 */ }
  }
}

export async function searchAnimatedLoopSeam(options: AnimatedLoopSeamSearchOptions): Promise<LoopSeamMatch> {
  const endpoints: number[] = loopSeamEndpoints(options.startMs, options.endMs);
  // 在任何解码前检查裁切，不能把错误区域悄悄当作全幅分析。
  describeLoopSeamRgba(new Uint8Array(4), 1, 1, options.crop);
  const started: number = Date.now();
  const check = (): void => {
    if (options.cancelled()) { throw new Error('已取消接缝分析'); }
    if (Date.now() - started > MAX_ANALYSIS_MS) { throw new Error('接缝分析超过时间预算'); }
  };
  let source: image.ImageSource | null = null;
  let apng: ApngDecodeSession | null = null;
  try {
    check();
    // 先尝试直接打开 APNG 会话，避免 APNG 文件先在 readAnimatedInfo 中被完整解析一次。
    apng = await openApngDecodeSession(options.sourcePath,
      (): boolean => options.cancelled() || Date.now() - started > MAX_ANALYSIS_MS);
    check();
    const rawInfo: AnimatedInfo | null = apng === null ? await readAnimatedInfo(options.sourcePath) : null;
    check();
    const srcWidth: number = apng !== null ? apng.width : (rawInfo as AnimatedInfo).width;
    const srcHeight: number = apng !== null ? apng.height : (rawInfo as AnimatedInfo).height;
    const srcFrameCount: number = apng !== null ? apng.frameCount : (rawInfo as AnimatedInfo).frameCount;
    const srcDelays: number[] = apng !== null ? apng.delays : (rawInfo as AnimatedInfo).delays;
    validateInfo(srcWidth, srcHeight, srcFrameCount, srcDelays, options.endMs);
    const scale: number = Math.min(1, 128 / Math.max(srcWidth, srcHeight));
    const width: number = Math.max(1, Math.round(srcWidth * scale));
    const height: number = Math.max(1, Math.round(srcHeight * scale));
    const times: number[] = [options.startMs, options.startMs + 100];
    for (const end of endpoints) { times.push(end - 200, end - 100); }
    const indicesFor = (samples: number[]): number[] => {
      const indices: Set<number> = new Set<number>();
      for (const time of samples) { indices.add(frameAt(srcFrameCount, srcDelays, time)); }
      return Array.from(indices).sort((a: number, b: number): number => a - b);
    };
    const indices: number[] = indicesFor(times);
    const frames: Map<number, Uint8Array> = new Map<number, Uint8Array>();
    if (apng === null) { source = image.createImageSource(options.sourcePath); }
    for (const index of indices) {
      check();
      const map: image.PixelMap = apng !== null ? await apng.decodeFrame(index, 128)
        : await (source as image.ImageSource).createPixelMap({ index, desiredSize: { width, height },
          desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
      frames.set(index, await descriptor(map, width, height, options, check));
    }
    check();
    const at = (time: number): Uint8Array => {
      const value: Uint8Array | undefined = frames.get(frameAt(srcFrameCount, srcDelays, time));
      if (value === undefined) { throw new Error('缺少动图接缝画面'); }
      return value;
    };
    const candidates: LoopSeamCandidate[] = endpoints.map((endMs: number): LoopSeamCandidate =>
      ({ endMs, before: at(endMs - 200), last: at(endMs - 100) }));
    const match: LoopSeamMatch = chooseLoopSeam(at(options.startMs), at(options.startMs + 100), candidates,
      options.startMs, options.endMs);
    // 只记数值结构，不含源路径、标题、像素或用户输入文本。
    hilog.info(0x0013, 'AnimatedSeam', 'sampledFrames=%{public}d apng=%{public}d baselinePpm=%{public}d scorePpm=%{public}d trimmedMs=%{public}d elapsedMs=%{public}d',
      indices.length, apng !== null ? 1 : 0, Math.round(match.baselineScore * 1000000),
      Math.round(match.score * 1000000), match.trimmedMs, Date.now() - started);
    return match;
  } finally {
    if (apng !== null) { apng.close(); }
    if (source !== null) { try { await source.release(); } catch (_error) { /* 不覆盖分析错误。 */ } }
  }
}
