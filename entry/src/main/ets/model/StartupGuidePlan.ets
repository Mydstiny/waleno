/**
 * StartupGuidePlan.ets — 启动引导的步骤编排（纯逻辑，Node 可测；参照 RemoteDesk 的首装引导 → 更新说明）。
 *
 * 全新安装：快速认识 → 设备能力检测。
 * 升级：新功能（每个版本一次）→ 能力检测（尚未检测，或旧记录缺少播放探测时）。
 */
import { MotionOnboardingKind } from './MotionCapability';

export type StartupStep = 'intro' | 'release' | 'capability';

function versionParts(value: string): number[] | null {
  const parts: string[] = value.split('.');
  if (parts.length < 2 || parts.length > 4) { return null; }
  const values: number[] = [];
  for (const part of parts) {
    if (!/^\d+$/.test(part)) { return null; }
    values.push(Number(part));
  }
  return values;
}

/** 比较版本号；无法解析时视为相等，避免误弹。 */
export function compareAppVersion(left: string, right: string): number {
  const a: number[] | null = versionParts(left);
  const b: number[] | null = versionParts(right);
  if (a === null || b === null) { return 0; }
  for (let i: number = 0; i < Math.max(a.length, b.length); i++) {
    const x: number = i < a.length ? a[i] : 0;
    const y: number = i < b.length ? b[i] : 0;
    if (x !== y) { return x < y ? -1 : 1; }
  }
  return 0;
}

/**
 * probeStale：已有自动检测结果但缺少新的动态照片播放探测（1.0.1 及更早），升级后补一次能力探测页。
 */
export function startupSteps(kind: MotionOnboardingKind, lastSeenRelease: string, currentVersion: string,
  hasReleaseNotes: boolean, probeStale: boolean = false): StartupStep[] {
  if (kind === 'full-intro') { return ['intro', 'capability']; }
  const steps: StartupStep[] = [];
  const previous: string = lastSeenRelease.length > 0 ? lastSeenRelease : '0.0.0';
  if (hasReleaseNotes && compareAppVersion(previous, currentVersion) < 0) { steps.push('release'); }
  if (kind === 'capability-only' || probeStale) { steps.push('capability'); }
  return steps;
}

/** 从 from 开始的下一个步骤；全部结束返回 -1。 */
export function nextStartupStepIndex(steps: StartupStep[], from: number): number {
  const index: number = Math.max(0, from);
  return index < steps.length ? index : -1;
}
