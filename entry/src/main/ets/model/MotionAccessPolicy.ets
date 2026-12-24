/** 转换限制：源片段最长 10 秒，最多重复 3 次，成片最长 30 秒。 */
import { MotionTimelinePlan, MotionSeam } from './MotionTimeline';

export const MOTION_MAX_SOURCE_MS: number = 10000;
export const MOTION_MAX_REPEATS: number = 3;

export function motionSourceEndLimit(sourceDurationMs: number, startMs: number): number {
  if (!Number.isFinite(sourceDurationMs) || !Number.isFinite(startMs) || sourceDurationMs < 0 || startMs < 0 || startMs > sourceDurationMs) {
    throw new Error('无法确定有效的源片段范围');
  }
  return Math.min(sourceDurationMs, startMs + MOTION_MAX_SOURCE_MS);
}

/** 可选长视频中的任意 10 秒，不能用播放时长、溶解或往返绕过次数限制。 */
export function motionPlanWithinLimits(plan: MotionTimelinePlan): boolean {
  // 固定 30/60fps 的一轮可能多保留或裁去半帧，不代表额外的源区间或重复。
  const sourceGrid: number = plan.quality !== 'compatibility' && (plan.fps === 30 || plan.fps === 60)
    ? Math.max(2, Math.round(plan.sourceDurationMs * plan.fps / 1000)) * 1000 / plan.fps : plan.sourceDurationMs;
  return plan.sourceDurationMs <= MOTION_MAX_SOURCE_MS + 0.001 &&
    plan.repeatCount <= MOTION_MAX_REPEATS + 0.000001 &&
    plan.durationMs <= Math.min(30000, Math.max(plan.sourceDurationMs, sourceGrid) * MOTION_MAX_REPEATS) + 0.001;
}

export function assertMotionPlanLimits(plan: MotionTimelinePlan): void {
  if (!Number.isFinite(plan.sourceStartMs) || plan.sourceStartMs < 0 ||
      !Number.isFinite(plan.sourceDurationMs) || plan.sourceDurationMs <= 0 ||
      !Number.isFinite(plan.durationMs) || plan.durationMs <= 0 ||
      !Number.isFinite(plan.repeatCount) || plan.repeatCount <= 0 ||
      !Number.isFinite(plan.cycleDurationMs) || plan.cycleDurationMs <= 0) {
    throw new Error('无法确定有效的转换计划');
  }
  if (!motionPlanWithinLimits(plan)) {
    throw new Error('可选取最多 10 秒，最多重复 3 次。');
  }
}

export function motionDurationLimitFor(sourceMs: number, seam: MotionSeam, transitionMs: number): number {
  const source: number = Math.min(MOTION_MAX_SOURCE_MS, Math.max(0, sourceMs));
  const cycle: number = seam === 'pingPong' ? source * 2
    : seam === 'crossfade' ? source - Math.min(Math.max(0, transitionMs), source / 2) : source;
  return Math.min(source * MOTION_MAX_REPEATS, cycle * MOTION_MAX_REPEATS);
}
