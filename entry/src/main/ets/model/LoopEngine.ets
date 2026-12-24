/** LoopEngine.ets — 可解释的接缝评分与策略选择纯函数。 */

export type LoopStrategy = 'naturalCut' | 'crossfade' | 'pingPong' | 'motionCompensated' | 'interpolatedSeam';

export interface LoopFrameFeatures {
  luminance: number;
  color: number;
  structure: number;
  motionX: number;
  motionY: number;
  speed: number;
  subject: number;
  exposure: number;
  hardCut: boolean;
  blur: number;
  textChange: number;
}

export interface SeamScore {
  visualScore: number;
  motionScore: number;
  colorScore: number;
  structureScore: number;
  subjectScore: number;
  exposureScore: number;
  score: number;
  cutPenalty: number;
  blurPenalty: number;
  textChangePenalty: number;
  ghostingRisk: number;
}

export interface LoopPlan {
  strategy: LoopStrategy;
  seamScore: SeamScore;
  seamDurationMs: number;
  repeated: boolean;
  explanation: string;
}

interface SeamWeights {
  visual: number;
  motion: number;
  color: number;
  structure: number;
  subject: number;
  exposure: number;
}

const WEIGHTS: SeamWeights = {
  visual: 0.30,
  motion: 0.25,
  color: 0.15,
  structure: 0.15,
  subject: 0.10,
  exposure: 0.05,
};

function similarity(a: number, b: number): number {
  return Math.max(0, Math.min(1, 1 - Math.abs(a - b)));
}

export function scoreLoopSeam(start: LoopFrameFeatures, end: LoopFrameFeatures): SeamScore {
  const visualScore: number = similarity(start.luminance, end.luminance) * 0.5
    + similarity(start.structure, end.structure) * 0.5;
  const motionDelta: number = Math.min(1, Math.hypot(start.motionX - end.motionX, start.motionY - end.motionY));
  const motionScore: number = 1 - motionDelta * 0.7 - Math.min(0.3, Math.abs(start.speed - end.speed));
  const colorScore: number = similarity(start.color, end.color);
  const structureScore: number = similarity(start.structure, end.structure);
  const subjectScore: number = similarity(start.subject, end.subject);
  const exposureScore: number = similarity(start.exposure, end.exposure);
  const cutPenalty: number = start.hardCut || end.hardCut ? 0.25 : 0;
  const blurPenalty: number = Math.min(0.2, Math.max(start.blur, end.blur) * 0.2);
  const textChangePenalty: number = Math.min(0.25, Math.max(start.textChange, end.textChange) * 0.25);
  const ghostingRisk: number = Math.max(0, Math.min(1, motionDelta * 0.7 + Math.abs(start.subject - end.subject) * 0.3));
  const weighted: number = WEIGHTS.visual * visualScore + WEIGHTS.motion * motionScore
    + WEIGHTS.color * colorScore + WEIGHTS.structure * structureScore
    + WEIGHTS.subject * subjectScore + WEIGHTS.exposure * exposureScore;
  return {
    visualScore: Math.max(0, Math.min(1, visualScore)),
    motionScore: Math.max(0, Math.min(1, motionScore)),
    colorScore: Math.max(0, Math.min(1, colorScore)),
    structureScore: Math.max(0, Math.min(1, structureScore)),
    subjectScore: Math.max(0, Math.min(1, subjectScore)),
    exposureScore: Math.max(0, Math.min(1, exposureScore)),
    score: Math.max(0, Math.min(1, weighted - cutPenalty - blurPenalty - textChangePenalty)),
    cutPenalty,
    blurPenalty,
    textChangePenalty,
    ghostingRisk,
  };
}

export function chooseLoopPlan(score: SeamScore, sourceDurationMs: number, targetDurationMs: number): LoopPlan {
  const repeated: boolean = targetDurationMs > sourceDurationMs;
  let strategy: LoopStrategy;
  let explanation: string;
  if (score.score >= 0.82) {
    strategy = 'naturalCut';
    explanation = '首尾视觉和运动接近，使用自然匹配剪切';
  } else if (score.score >= 0.65) {
    strategy = 'crossfade';
    explanation = '接缝差异中等，使用固定帧数内短交叉溶解';
  } else {
    strategy = 'pingPong';
    explanation = '接缝差异较大，回退到不重复端点的往返播放';
  }
  if (strategy === 'crossfade' && score.ghostingRisk > 0.55) {
    strategy = 'pingPong';
    explanation = '运动残差较大，交叉溶解重影风险高，回退到往返播放';
  }
  return {
    strategy,
    seamScore: score,
    seamDurationMs: strategy === 'crossfade' ? Math.max(100, Math.min(600, Math.round(sourceDurationMs * 0.15))) : 0,
    repeated,
    explanation,
  };
}
