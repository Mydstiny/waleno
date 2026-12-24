/** 有界的首尾接缝比较。逐位置比较 RGB 及时间差分，不用平均亮度代替画面匹配。 */
import { MotionTimelinePlan, planMotionTimeline, motionSampleAt } from './MotionTimeline';
export interface SeamCropRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface LoopSeamCandidate {
  /** 区间右端点，不包含该时间。 */
  endMs: number;
  before: Uint8Array;
  last: Uint8Array;
}

export interface LoopSeamMatch {
  startMs: number;
  endMs: number;
  trimmedMs: number;
  baselineScore: number;
  score: number;
  improvement: number;
  improved: boolean;
  transition?: LoopTransitionChoice;
  transitionAnalysisLimited?: boolean;
  boundary?: LoopBoundaryContinuity;
}

/** 输出帧网格上的回接与附近正常步进；只对同一原始选区、帧率有效。 */
export interface LoopBoundaryContinuity {
  startMs: number;
  endMs: number;
  fps: number;
  boundaryScore: number;
  normalStepScore: number;
  excessScore: number;
}

/** 只对同一选区/帧率有效的内容过渡建议，分数越低越接近。 */
export interface LoopTransitionChoice {
  startMs: number;
  endMs: number;
  fps: number;
  transitionMs: number;
  baselineTransitionMs: number;
  peakScore: number;
  boundaryScore: number;
  baselinePeakScore: number;
  score: number;
  baselineScore: number;
  improved: boolean;
  /** 有足够稳定背景与持续动态残差时，额外核对空间分布步长。 */
  motionAnalyzed?: boolean;
  motionPeakScore?: number;
  baselineMotionPeakScore?: number;
}

const GRID: number = 16;
const DESCRIPTOR_BYTES: number = GRID * GRID * 3;
export const SEAM_MAX_CANDIDATES: number = 9;

/** 仅在结尾附近搜索，最多裁去15%或1.5秒；原端点始终是第一项。 */
export function loopSeamEndpoints(startMs: number, endMs: number): number[] {
  if (!Number.isFinite(startMs) || !Number.isFinite(endMs) || startMs < 0 ||
      endMs - startMs < 1000 || endMs > 86400000) {
    throw new Error('循环片段至少需要 1 秒');
  }
  const trim: number = Math.min(1500, Math.floor((endMs - startMs) * 0.15 / 100) * 100);
  const result: number[] = [endMs];
  for (let i: number = 1; i < SEAM_MAX_CANDIDATES; i++) {
    const candidate: number = endMs - Math.round(trim * i / (SEAM_MAX_CANDIDATES - 1) / 100) * 100;
    if (candidate - startMs >= 1000 && result.indexOf(candidate) < 0) { result.push(candidate); }
  }
  return result;
}

/** 对每个网格覆盖的像素按面积积分，避免小物体刚好落在点采样间隙。 */
export function describeLoopSeamRgba(bytes: Uint8Array, width: number, height: number,
  crop: SeamCropRegion): Uint8Array {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
      width > 256 || height > 256 || bytes.length !== width * height * 4 ||
      !Number.isFinite(crop.x) || !Number.isFinite(crop.y) || !Number.isFinite(crop.width) ||
      !Number.isFinite(crop.height) || crop.x < 0 || crop.y < 0 || crop.width <= 0 || crop.height <= 0 ||
      crop.x + crop.width > 1.000001 || crop.y + crop.height > 1.000001) {
    throw new Error('接缝分析像素范围无效');
  }
  const result: Uint8Array = new Uint8Array(DESCRIPTOR_BYTES);
  for (let y: number = 0; y < GRID; y++) {
    const top: number = (crop.y + y * crop.height / GRID) * height;
    const bottom: number = Math.min(height, (crop.y + (y + 1) * crop.height / GRID) * height);
    for (let x: number = 0; x < GRID; x++) {
      const left: number = (crop.x + x * crop.width / GRID) * width;
      const right: number = Math.min(width, (crop.x + (x + 1) * crop.width / GRID) * width);
      const target: number = (y * GRID + x) * 3;
      let red: number = 0;
      let green: number = 0;
      let blue: number = 0;
      let area: number = 0;
      for (let sy: number = Math.floor(top); sy < Math.ceil(bottom); sy++) {
        const wy: number = Math.min(bottom, sy + 1) - Math.max(top, sy);
        for (let sx: number = Math.floor(left); sx < Math.ceil(right); sx++) {
          const weight: number = wy * (Math.min(right, sx + 1) - Math.max(left, sx));
          const source: number = (sy * width + sx) * 4;
          red += bytes[source] * weight;green += bytes[source + 1] * weight;blue += bytes[source + 2] * weight;
          area += weight;
        }
      }
      if (area <= 0) { throw new Error('接缝裁切区域为空'); }
      result[target] = Math.round(red / area);
      result[target + 1] = Math.round(green / area);
      result[target + 2] = Math.round(blue / area);
    }
  }
  return result;
}

/** 全图与滑动局部窗口共同计分：静止背景不能稀释小面积的明显跳变。
 * 局部窗口跨越固定分块边界；保留一半权重，避免微弱量化噪声主导建议。
 */
function spatialError(pixels: Float64Array): number {
  let total: number = 0;
  for (const value of pixels) { total += value; }
  let peak: number = 0;
  for (let y: number = 0; y <= GRID - 3; y++) {
    for (let x: number = 0; x <= GRID - 3; x++) {
      let local: number = 0;
      for (let dy: number = 0; dy < 3; dy++) {
        for (let dx: number = 0; dx < 3; dx++) { local += pixels[(y + dy) * GRID + x + dx]; }
      }
      peak = Math.max(peak, local / 9);
    }
  }
  return Math.max(total / (GRID * GRID), peak * 0.5) / 255;
}

/** 行列累计差衡量颜色在空间中的转移，远距离位移不再等价于两处像素变化。
 * 每条线先去掉整体明暗差；均匀曝光/量化变化仍由原像素差衡量。
 */
function transportDifference(first: Uint8Array, second: Uint8Array): number {
  let peak: number = 0;
  for (let axis: number = 0; axis < 2; axis++) {
    const lines: Float64Array = new Float64Array(GRID);
    for (let line: number = 0; line < GRID; line++) {
      for (let c: number = 0; c < 3; c++) {
        let mean: number = 0;
        for (let position: number = 0; position < GRID; position++) {
          const index: number = (axis === 0 ? line * GRID + position : position * GRID + line) * 3 + c;
          mean += first[index] - second[index];
        }
        mean /= GRID;
        let cumulative: number = 0;
        for (let position: number = 0; position < GRID; position++) {
          const index: number = (axis === 0 ? line * GRID + position : position * GRID + line) * 3 + c;
          cumulative += first[index] - second[index] - mean;
          lines[line] += Math.abs(cumulative) / (GRID * 3);
        }
      }
    }
    for (let line: number = 0; line <= GRID - 3; line++) {
      peak = Math.max(peak, (lines[line] + lines[line + 1] + lines[line + 2]) / 3);
    }
  }
  return Math.min(1, peak / 255);
}

/** 与接缝评分使用相同空间权重，过渡择时也须看到局部运动。 */
export function loopFrameDifference(first: Uint8Array, second: Uint8Array): number {
  if (first.length !== DESCRIPTOR_BYTES || second.length !== first.length) {
    throw new Error('接缝描述长度不一致');
  }
  const pixels: Float64Array = new Float64Array(GRID * GRID);
  for (let p: number = 0; p < pixels.length; p++) {
    for (let c: number = 0; c < 3; c++) { pixels[p] += Math.abs(first[p * 3 + c] - second[p * 3 + c]) / 3; }
  }
  return Math.max(spatialError(pixels), transportDifference(first, second));
}

function boundaryPlan(startMs: number, endMs: number, fps: number): MotionTimelinePlan {
  if ((fps !== 30 && fps !== 60) || endMs - startMs < 1000 || endMs - startMs > 300000) {
    throw new Error('回接分析范围无效');
  }
  return planMotionTimeline({ sourceDurationMs: endMs, startMs, endMs, mode: 'count', repeatCount: 1,
    totalDurationMs: endMs - startMs, quality: fps === 60 ? 'smooth60' : 'smooth30', seam: 'cut', transitionMs: 0 });
}

/** 与真正导出相同的CFR网格，包含首尾各100ms，保留30→60fps的正常持帧。 */
export function loopBoundaryTimes(startMs: number, endMs: number, fps: number): number[] {
  const plan: MotionTimelinePlan = boundaryPlan(startMs, endMs, fps);
  const count: number = Math.round(fps / 10);
  const times: number[] = [];
  for (let i: number = 0; i <= count; i++) { times.push(motionSampleAt(plan, i * 1000 / fps).firstMs); }
  for (let i: number = plan.frameCount - count - 1; i < plan.frameCount; i++) {
    times.push(motionSampleAt(plan, i * 1000 / fps).firstMs);
  }
  return times;
}

export function inspectLoopBoundary(startMs: number, endMs: number, fps: number,
  at: (timeMs: number) => Uint8Array): LoopBoundaryContinuity {
  const times: number[] = loopBoundaryTimes(startMs, endMs, fps);
  const count: number = times.length / 2;
  const first: Uint8Array = at(times[0]);
  const last: Uint8Array = at(times[times.length - 1]);
  const steps: number[] = [];
  // 两侧分别取非噪声步进的中位数，再取较大一侧；不让持帧压低参考或单个坏帧抬高参考。
  for (let side: number = 0; side < 2; side++) {
    const active: number[] = [];
    for (let i: number = side * count + 1; i < (side + 1) * count; i++) {
      const step: number = loopFrameDifference(at(times[i - 1]), at(times[i]));
      if (step > 2 / 255) { active.push(step); }
    }
    active.sort((a: number, b: number): number => a - b);
    steps.push(active.length === 0 ? 0 : active[Math.floor(active.length / 2)]);
  }
  const boundaryScore: number = loopFrameDifference(last, first);
  const normalStepScore: number = Math.max(steps[0], steps[1]);
  return { startMs, endMs, fps, boundaryScore, normalStepScore,
    excessScore: Math.max(0, boundaryScore - normalStepScore * 1.5 - 2 / 255) };
}

/** 缺少逐帧证据时仍保留粗采样的保守建议；不把分析预算不足标成连续性通过。 */
export function loopSeamNeedsTransition(match: LoopSeamMatch, fps: number): boolean {
  const boundary: LoopBoundaryContinuity | undefined = match.boundary;
  if (boundary !== undefined && boundary.startMs === match.startMs && boundary.endMs === match.endMs &&
      boundary.fps === fps && [boundary.boundaryScore, boundary.normalStepScore, boundary.excessScore]
      .every((value: number): boolean => Number.isFinite(value) && value >= 0 && value <= 1) &&
      Math.abs(boundary.excessScore - Math.max(0, boundary.boundaryScore - boundary.normalStepScore * 1.5 - 2 / 255)) < 0.000001) {
    return boundary.excessScore > 0.01;
  }
  return !Number.isFinite(match.score) || match.score < 0 || match.score > 0.01;
}

/** 原始循环已在实际帧网格连续时优先保留，避免粗采样把正常运动误作跳变后裁切。 */
export function refineLoopSeamBoundary(match: LoopSeamMatch, fps: number,
  at: (timeMs: number) => Uint8Array): LoopSeamMatch {
  const originalEnd: number = match.endMs + match.trimmedMs;
  const original: LoopBoundaryContinuity = inspectLoopBoundary(match.startMs, originalEnd, fps, at);
  const baseline: LoopSeamMatch = { startMs: match.startMs, endMs: originalEnd, trimmedMs: 0,
    baselineScore: match.baselineScore, score: match.baselineScore, improvement: 0, improved: false, boundary: original };
  if (!loopSeamNeedsTransition(baseline, fps)) { return baseline; }
  match.boundary = match.endMs === originalEnd ? original : inspectLoopBoundary(match.startMs, match.endMs, fps, at);
  return match;
}

/** 比较尾部预测的下一帧、两侧运动趋势及超出正常步长的跳变。低分更接近。 */
export function loopSeamError(first: Uint8Array, next: Uint8Array,
  before: Uint8Array, last: Uint8Array): number {
  if (first.length !== DESCRIPTOR_BYTES || next.length !== first.length ||
      before.length !== first.length || last.length !== first.length) {
    throw new Error('接缝描述长度不一致');
  }
  const pixels: Float64Array = new Float64Array(GRID * GRID);
  for (let i: number = 0; i < first.length; i++) {
    const headMotion: number = next[i] - first[i];
    const tailMotion: number = last[i] - before[i];
    const prediction: number = Math.abs(first[i] - (last[i] + tailMotion));
    const motion: number = Math.abs(headMotion - tailMotion);
    const jump: number = Math.max(0, Math.abs(first[i] - last[i]) -
      Math.max(Math.abs(headMotion), Math.abs(tailMotion)) * 1.5);
    pixels[Math.floor(i / 3)] += (prediction * 0.5 + motion * 0.3 + jump * 0.2) / 3;
  }
  return spatialError(pixels);
}

/** 没有足够收益就保留原区间；相同分数优先保留更长内容，不自动改用户参数。 */
export function chooseLoopSeam(first: Uint8Array, next: Uint8Array, candidates: LoopSeamCandidate[],
  startMs: number, originalEndMs: number): LoopSeamMatch {
  const allowed: number[] = loopSeamEndpoints(startMs, originalEndMs);
  if (candidates.length < 1 || candidates.length > SEAM_MAX_CANDIDATES ||
      candidates[0].endMs !== originalEndMs) { throw new Error('缺少原接缝对照'); }
  const baseline: number = loopSeamError(first, next, candidates[0].before, candidates[0].last);
  let best: number = baseline;
  let end: number = originalEndMs;
  const seen: Set<number> = new Set<number>();
  for (let i: number = 0; i < candidates.length; i++) {
    const candidate: LoopSeamCandidate = candidates[i];
    if (allowed.indexOf(candidate.endMs) < 0 || seen.has(candidate.endMs)) {
      throw new Error('接缝候选超出搜索范围');
    }
    seen.add(candidate.endMs);
    const score: number = loopSeamError(first, next, candidate.before, candidate.last);
    if (score < best - 0.000001 || (Math.abs(score - best) <= 0.000001 && candidate.endMs > end)) {
      best = score; end = candidate.endMs;
    }
  }
  const improved: boolean = baseline - best >= 0.01 && best <= baseline * 0.8;
  return { startMs, endMs: improved ? end : originalEndMs, trimmedMs: improved ? originalEndMs - end : 0,
    baselineScore: baseline, score: improved ? best : baseline,
    improvement: improved && baseline > 0 ? (baseline - best) / baseline : 0, improved };
}

/** Lower costs prefer visible endpoints and steady motion over abrupt cuts. */
export function shortClipCost(samples: Uint8Array[]): number {
  if (samples.length !== 5) { return Number.POSITIVE_INFINITY; }
  let total: number = 0;
  let peak: number = 0;
  let edge: number = 0;
  for (let i: number = 0; i < samples.length; i++) {
    const frame: Uint8Array = samples[i];
    if (frame.length !== DESCRIPTOR_BYTES) { return Number.POSITIVE_INFINITY; }
    let lit: number = 0;
    for (let j: number = 0; j < frame.length; j += 3) {
      if (Math.max(frame[j], frame[j + 1], frame[j + 2]) > 24) { lit++; }
    }
    if (lit < GRID * GRID / 10) { return Number.POSITIVE_INFINITY; }
    if (i > 0) {
      const delta: number = 255 * loopFrameDifference(samples[i - 1], frame);
      total += delta;
      peak = Math.max(peak, delta);
      if (i === 1 || i === 4) { edge += delta; }
    }
  }
  if (peak > 85 || total < 2) { return Number.POSITIVE_INFINITY; }
  return peak - total / 4 + edge * 0.2 - Math.min(total, 50) * 0.1;
}
