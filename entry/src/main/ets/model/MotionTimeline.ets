/** 有限实况时间线。保持源运动速度；重复写入视频不等于系统无限循环。 */
export type MotionSeam = 'cut' | 'crossfade' | 'pingPong';
export type MotionLengthMode = 'count' | 'duration';
export type MotionQuality = 'compatibility' | 'smooth30' | 'smooth60';
export const MOTION_MAX_DURATION_MS: number = 86400000;
export const MOTION_SYSTEM_FRAME_BUDGET: number = 60;
export const MOTION_MAX_SMOOTH_FRAMES: number = 5184000;

export interface MotionTimelineOptions {
  sourceDurationMs: number;
  mode: MotionLengthMode;
  repeatCount: number;
  totalDurationMs: number;
  seam: MotionSeam;
  transitionMs: number;
  quality?: MotionQuality;
  /** 源片段起点；时间线只使用 [startMs, 源结尾]。 */
  startMs?: number;
  /** 可选源区间右端点（不包含）；默认源结尾，裁切不改变运动速度。 */
  endMs?: number;
}

export interface MotionTimelinePlan {
  /** 所选源区间长度。 */
  sourceDurationMs: number;
  sourceStartMs: number;
  durationMs: number;
  cycleDurationMs: number;
  repeatCount: number;
  frameCount: number;
  fps: number;
  seam: MotionSeam;
  transitionMs: number;
  quality: MotionQuality;
}

export interface MotionSample {
  firstMs: number;
  secondMs: number;
  mix: number;
}

export function planMotionTimeline(options: MotionTimelineOptions): MotionTimelinePlan {
  const start: number = options.startMs ?? 0;
  const end: number = options.endMs ?? options.sourceDurationMs;
  if (!Number.isFinite(options.sourceDurationMs) || options.sourceDurationMs > 86400000 ||
      !Number.isFinite(start) || !Number.isFinite(end) ||
      end > options.sourceDurationMs || end > 86400000 || start < 0 || start > end - 50) {
    throw new Error('起点超出源片段范围');
  }
  const source: number = end - start;
  const quality: MotionQuality = options.quality ?? 'compatibility';
  const rate: number = quality === 'smooth60' ? 60 : 30;
  const budget: number = quality === 'compatibility' ? MOTION_SYSTEM_FRAME_BUDGET : MOTION_MAX_SMOOTH_FRAMES;
  if (!Number.isFinite(source) || source < 50 || source > 24 * 60 * 60 * 1000 ||
      (quality !== 'compatibility' && quality !== 'smooth30' && quality !== 'smooth60') ||
      (options.mode !== 'count' && options.mode !== 'duration') ||
      (options.seam !== 'cut' && options.seam !== 'crossfade' && options.seam !== 'pingPong') ||
      !Number.isFinite(options.transitionMs) || options.transitionMs < 0 ||
      (options.seam === 'crossfade' && options.transitionMs <= 0)) {
    throw new Error('无法建立有效的运动时间线');
  }
  if (quality !== 'compatibility') { return regularMotionPlan(options, source, start, rate, quality); }
  let transition: number = options.seam === 'crossfade'
    ? Math.min(source / 3, Math.max(1, options.transitionMs)) : 0;
  if (options.seam === 'crossfade') {
    const initialDuration: number = options.mode === 'count' ? options.repeatCount * (source - transition) : options.totalDurationMs;
    const initialFrames: number = Math.max(2, Math.min(budget, Math.floor(initialDuration * rate / 1000)));
    // 至少预留约三次采样给溶解。低 fps 下仅一个几乎未混合的帧会退化成硬切。
    transition = Math.min(source / 3, Math.max(transition, 3 * initialDuration / initialFrames));
  }
  const cycle: number = options.seam === 'pingPong' ? source * 2 : source - transition;
  const duration: number = options.mode === 'count' ? options.repeatCount * cycle : options.totalDurationMs;
  if ((options.mode === 'count' && (!Number.isInteger(options.repeatCount) || options.repeatCount < 1)) ||
      !Number.isFinite(duration) || duration < 100 ||
      duration > (quality === 'compatibility' ? 300000 : MOTION_MAX_DURATION_MS)) {
    throw new Error('总播放时长超出编码预算：兼容档5分钟，高帧率档24小时');
  }
  const frames: number = Math.max(2, Math.min(budget, Math.floor(duration * rate / 1000)));
  if (options.seam === 'crossfade' && transition * frames / duration < 2) {
    throw new Error('当前时长无法为过渡保留足够帧，请缩短总时长、减少重复次数或选择原速重复');
  }
  return { sourceDurationMs: source, sourceStartMs: start, durationMs: duration, cycleDurationMs: cycle,
    repeatCount: options.mode === 'count' ? options.repeatCount : duration / cycle,
    frameCount: frames, fps: frames * 1000 / duration,
    seam: options.seam, transitionMs: transition, quality };
}

/** Keep a fixed CFR grid. A source cycle rounds to its nearest whole frame;
 * only the final hold/trim changes by at most half a frame, never source speed. */
function regularMotionPlan(options: MotionTimelineOptions, source: number, start: number,
  rate: number, quality: MotionQuality): MotionTimelinePlan {
  const sourceFrames: number = Math.max(2, Math.round(source * rate / 1000));
  const overlap: number = options.seam === 'crossfade'
    ? Math.min(Math.floor(sourceFrames / 3), Math.max(3, Math.round(options.transitionMs * rate / 1000))) : 0;
  if (options.seam === 'crossfade' && overlap < 3) {
    throw new Error('当前源区间无法为过渡保留足够帧，请扩大源区间或选择直接重复');
  }
  // Discrete traversal:0..N-1,N-2..1. Each endpoint occupies one interval.
  const cycleFrames: number = options.seam === 'pingPong' ? sourceFrames * 2 - 2 : sourceFrames - overlap;
  const requested: number = options.mode === 'count'
    ? options.repeatCount * cycleFrames * 1000 / rate : options.totalDurationMs;
  if ((options.mode === 'count' && (!Number.isInteger(options.repeatCount) || options.repeatCount < 1)) ||
      !Number.isFinite(requested) || requested < 100 || requested > MOTION_MAX_DURATION_MS) {
    throw new Error('总播放时长超出编码预算：兼容档5分钟，高帧率档24小时');
  }
  const frames: number = options.mode === 'count' ? options.repeatCount * cycleFrames
    : Math.max(2, Math.floor(requested * rate / 1000 + 0.000001));
  return { sourceDurationMs: source, sourceStartMs: start, durationMs: frames * 1000 / rate,
    cycleDurationMs: cycleFrames * 1000 / rate,
    repeatCount: options.mode === 'count' ? options.repeatCount : frames / cycleFrames,
    frameCount: frames, fps: rate, seam: options.seam, transitionMs: overlap * 1000 / rate, quality };
}

/** 溶解时首部重叠段从周期末尾进入，下一周期从重叠结束继续，避免溶解后跳回第一帧。 */
export function motionSampleAt(plan: MotionTimelinePlan, outputMs: number): MotionSample {
  const local: MotionSample = localSampleAt(plan, outputMs);
  const start: number = plan.sourceStartMs ?? 0;
  return { firstMs: local.firstMs + start, secondMs: local.secondMs >= 0 ? local.secondMs + start : -1, mix: local.mix };
}

function localSampleAt(plan: MotionTimelinePlan, outputMs: number): MotionSample {
  const phase: number = Math.max(0, outputMs) % plan.cycleDurationMs;
  const time: number = plan.cycleDurationMs - phase < 0.000001 ? 0 : phase;
  const last: number = Math.max(0, plan.sourceDurationMs - 1);
  const source: number = plan.quality === 'compatibility' ? plan.sourceDurationMs
    : plan.seam === 'pingPong' ? plan.cycleDurationMs / 2 : plan.cycleDurationMs + plan.transitionMs;
  if (plan.seam === 'pingPong') {
    return { firstMs: Math.min(last, time < source ? time : plan.cycleDurationMs - time),
      secondMs: -1, mix: 0 };
  }
  if (plan.seam === 'crossfade') {
    const seamStart: number = source - 2 * plan.transitionMs;
    if (time >= seamStart) {
      const overlap: number = time - seamStart;
      const linear: number = overlap / plan.transitionMs;
      return { firstMs: Math.min(last, time + plan.transitionMs), secondMs: overlap,
        mix: linear * linear * (3 - 2 * linear) };
    }
    return { firstMs: Math.min(last, time + plan.transitionMs), secondMs: -1, mix: 0 };
  }
  return { firstMs: Math.min(last, time), secondMs: -1, mix: 0 };
}

/** 逐像素溶解，不改变时间线速度；输入为已经合成到背景的紧密 RGBA。 */
export function blendMotionRgba(first: Uint8Array, second: Uint8Array, mix: number): Uint8Array {
  if (first.length !== second.length || first.length % 4 !== 0 || !Number.isFinite(mix)) {
    throw new Error('过渡帧的像素布局不一致');
  }
  const ratio: number = Math.max(0, Math.min(1, mix));
  const output: Uint8Array = new Uint8Array(first.length);
  for (let i: number = 0; i < first.length; i += 4) {
    output[i] = Math.round(first[i] * (1 - ratio) + second[i] * ratio);
    output[i + 1] = Math.round(first[i + 1] * (1 - ratio) + second[i + 1] * ratio);
    output[i + 2] = Math.round(first[i + 2] * (1 - ratio) + second[i + 2] * ratio);
    output[i + 3] = 255;
  }
  return output;
}
