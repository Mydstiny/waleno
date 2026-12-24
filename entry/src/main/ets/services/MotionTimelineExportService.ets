import { fileIo } from '@kit.CoreFileKit';
import { MotionTimelinePlan } from '../model/MotionTimeline';
import { motionSamplingPlan, motionOutputLayout, motionVideoCrossfadeEligible } from '../model/MotionExportPolicy';
import { ClipLayout } from './MovingPhotoLayout';
import { exportAnimatedImageMovingClip, AnimatedMovingClipOptions } from './AnimatedMovingPhotoService';
import { exportMovingClip, ClipResult } from './MovingPhotoService';

/** Bounded raw sampling followed by compressed repetition. Only exact frame-grid cycles are reusable. */
export async function exportMotionTimeline(options: AnimatedMovingClipOptions,
  plan: MotionTimelinePlan): Promise<ClipResult> {
  if (options.sourceKind === 'video' && motionVideoCrossfadeEligible(plan)) {
    if (options.cancelled !== undefined && options.cancelled()) {
      return { ok: false, code: 'cancelled', message: '已取消', frames: 0, durationMs: 0,
        width: 0, height: 0, hasAudio: false };
    }
    return await exportMovingClip(options.sourcePath, options.outputPath, plan.sourceStartMs,
      plan.sourceStartMs + plan.sourceDurationMs, options.layout, false, 0,
      plan.fps, plan.durationMs, 0, 0, plan.transitionMs, options.motionInterpolation === true, options.inputTimelineOffsetUs ?? 0,
      options.highQuality === true);
  }
  const sample: MotionTimelinePlan = motionSamplingPlan(plan, options.sourceKind !== 'video');
  const layout: ClipLayout = motionOutputLayout(options.layout, options.layout.outW, options.layout.outH);
  const repeated: boolean = sample !== plan;
  const cycle: string = `${options.outputPath}.cycle.mp4`;
  try {
    const result = await exportAnimatedImageMovingClip({ sourcePath: options.sourcePath,
      sequencePath: options.sequencePath, outputPath: repeated ? cycle : options.outputPath,
      sourceKind: options.sourceKind, timeline: sample, layout,
      inputTimelineOffsetUs: options.inputTimelineOffsetUs,
      streamFrames: true, highQuality: options.highQuality,
      region: { srcX: layout.srcX, srcY: layout.srcY, srcW: layout.srcW, srcH: layout.srcH,
        outW: layout.dstW, outH: layout.dstH },
      layoutSourceWidth: options.layoutSourceWidth, layoutSourceHeight: options.layoutSourceHeight,
      coverMs: 0, cancelled: options.cancelled });
    const clip: ClipResult | null = result.clip;
    if (!result.ok || clip === null) {
      return { ok: false, code: result.code, message: result.message, frames: 0,
        durationMs: 0, width: 0, height: 0, hasAudio: false };
    }
    if (!repeated) { return clip; }
    if (options.cancelled !== undefined && options.cancelled()) {
      return { ok: false, code: 'cancelled', message: '已取消', frames: 0, durationMs: 0,
        width: 0, height: 0, hasAudio: false };
    }
    const identity: ClipLayout = new ClipLayout();
    identity.outW = clip.width;
    identity.outH = clip.height;
    identity.srcW = clip.width;
    identity.srcH = clip.height;
    identity.dstW = clip.width;
    identity.dstH = clip.height;
    const reused: ClipResult = await exportMovingClip(cycle, options.outputPath, 0, sample.durationMs, identity,
      false, 0, plan.fps, plan.durationMs, 0, 0, 0, false, 0, options.highQuality === true, true);
    const canResample: boolean = reused.code === 'repeatFailed' || reused.code === 'resampleRequired' ||
      reused.code === 'frameRateMismatch';
    if (reused.ok || !canResample || (options.cancelled !== undefined && options.cancelled())) { return reused; }
    return await exportMovingClip(cycle, options.outputPath, 0, sample.durationMs, identity,
      false, 0, plan.fps, plan.durationMs, 0, 0, 0, false, 0, options.highQuality === true);
  } finally {
    if (repeated) { try { fileIo.unlinkSync(cycle); } catch (_error) {} }
  }
}
