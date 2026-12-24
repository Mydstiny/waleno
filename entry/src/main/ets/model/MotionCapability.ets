/**
 * MotionCapability.ets — 长周期动态壁纸设备能力的判定与持久化格式（纯逻辑，Node 可测）。
 *
 * 同一系统版本下，Pad 壁纸编辑器跳过相机离线实况处理而原样播放长视频；手机会进入该处理，
 * 超过约 180 帧即退回静态。第三方应用读不到编辑器使用的系统参数，因此结合设备类型、
 * 相机实况拍摄能力和用户实测结果判定，并允许用户强制打开。
 */

export type MotionCapabilityVerdict = 'supported' | 'unsupported';
export type MotionCapabilitySource = 'auto' | 'manual';
export type CameraMovingPhotoSupport = 'supported' | 'unsupported' | 'unknown';
/** 本机能否播放动态照片：在应用沙箱载入测试动态照片并用系统控件播放，不写入图库。 */
export type MovingPhotoPlaybackSupport = 'supported' | 'unsupported' | 'unknown';

/**
 * 设备画像（由两项探测组合）：
 * - play-without-processing：能播放动态照片，相机不做实况处理 —— 即麒麟 9020 及以下 Pad 的情况，系统原样播放长视频；
 * - play-with-processing：能播放，但系统会按相机实况处理，超过约 180 帧退回静态（手机、更新芯片的 Pad）；
 * - no-playback：系统控件无法播放动态照片；
 * - unknown：探测没有给出结论。
 */
export type MotionDeviceProfile = 'play-without-processing' | 'play-with-processing' | 'no-playback' | 'unknown';

export const MOTION_CAPABILITY_SCHEMA: number = 1;

export type MotionObservation = 'encoder' | 'gallery' | 'lockScreen' | 'desktop';
export type MotionObservationResult = 'unknown' | 'passed' | 'failed';

export interface MotionObservations {
  model: string;
  osVersion: string;
  encoder: MotionObservationResult;
  gallery: MotionObservationResult;
  lockScreen: MotionObservationResult;
  desktop: MotionObservationResult;
  lockTrigger?: number;
  homeTrigger?: number;
  lockRepeated?: boolean;
  homeRepeated?: boolean;
}

function triggerValue(value: number | undefined): number {
  return value === 1 || value === 2 || value === 3 ? value : 0;
}

export function targetObservation(base: MotionObservations, lock: boolean, moving: boolean,
  trigger: number, repeated: boolean): MotionObservations {
  const result: MotionObservationResult = moving ? 'passed' : 'failed';
  return { model: base.model, osVersion: base.osVersion, encoder: base.encoder, gallery: base.gallery,
    lockScreen: lock ? result : base.lockScreen, desktop: lock ? base.desktop : result,
    lockTrigger: lock ? triggerValue(trigger) : base.lockTrigger,
    homeTrigger: lock ? base.homeTrigger : triggerValue(trigger),
    lockRepeated: lock ? moving && repeated : base.lockRepeated,
    homeRepeated: lock ? base.homeRepeated : moving && repeated };
}

export function emptyMotionObservations(model: string, osVersion: string): MotionObservations {
  return { model, osVersion, encoder: 'unknown', gallery: 'unknown', lockScreen: 'unknown', desktop: 'unknown' };
}

function checkedObservation(value: string): MotionObservationResult {
  return value === 'passed' || value === 'failed' ? value : 'unknown';
}

export function readMotionObservations(value: string, model: string, osVersion: string): MotionObservations | null {
  if (value.length < 2 || value.length > 2048 || model.length === 0 || osVersion.length === 0) { return null; }
  try {
    const record: MotionObservations = JSON.parse(value) as MotionObservations;
    if (record.model !== model || record.osVersion !== osVersion) { return null; }
    return { model, osVersion, encoder: checkedObservation(record.encoder), gallery: checkedObservation(record.gallery),
      lockScreen: checkedObservation(record.lockScreen), desktop: checkedObservation(record.desktop),
      lockTrigger: triggerValue(record.lockTrigger), homeTrigger: triggerValue(record.homeTrigger),
      lockRepeated: record.lockScreen === 'passed' && record.lockRepeated === true,
      homeRepeated: record.desktop === 'passed' && record.homeRepeated === true };
  } catch (_error) { return null; }
}

export interface MotionCapabilityRecord {
  schema: number;
  verdict: MotionCapabilityVerdict;
  source: MotionCapabilitySource;
  /** 判定依据代码，界面据此显示说明。 */
  basis: string;
  deviceType: string;
  cameraMovingPhoto: CameraMovingPhotoSupport;
  /** 动态照片播放探测结果；1.0.1 及更早的记录没有这一项，启动时会补测一次。 */
  movingPhotoPlayback?: MovingPhotoPlaybackSupport;
  /** 检测时的系统版本，用于提示系统升级后重新检测。 */
  osVersion: string;
  appVersion: string;
  detectedAtMs: number;
}

export interface MotionCapabilityAccess {
  /** 是否已有检测结果；没有时启动引导会补做一次。 */
  detected: boolean;
  /** 检测（含实测）是否判定支持。 */
  supported: boolean;
  /** 用户是否打开了强制开关；只有不支持时才有意义。 */
  forced: boolean;
  /** 是否开放 30/60fps、补帧、自适应、长片段等长周期功能。 */
  advancedMotion: boolean;
  /** 检测后系统版本已变化，建议重新检测。 */
  osChanged: boolean;
}

export interface AutoCapabilityResult {
  verdict: MotionCapabilityVerdict;
  basis: string;
}

/**
 * 自动判定：只有平板且相机不支持实况拍摄（且已验证应用内播放）时判定支持。
 * 手机与其它设备类型默认不支持；平板相机若明确支持实况拍摄，系统可能走与手机相同的处理，判为不支持。
 */
export function evaluateAutoCapability(deviceType: string, camera: CameraMovingPhotoSupport,
  playback: MovingPhotoPlaybackSupport = 'unknown'): AutoCapabilityResult {
  const type: string = deviceType.trim().toLowerCase();
  // 系统控件连动态照片都播放不了：任何设备都不开放长周期。
  if (playback === 'unsupported') {
    return { verdict: 'unsupported', basis: 'no-moving-photo-playback' };
  }
  if (type !== 'tablet') {
    return { verdict: 'unsupported', basis: type === 'phone' ? 'phone' : 'other-device' };
  }
  if (camera === 'supported') {
    return { verdict: 'unsupported', basis: 'tablet-camera-moving-photo' };
  }
  if (camera !== 'unsupported' || playback !== 'supported') {
    return { verdict: 'unsupported', basis: 'tablet' };
  }
  return { verdict: 'supported', basis: 'tablet-no-camera-moving-photo' };
}

export function createAutoRecord(deviceType: string, camera: CameraMovingPhotoSupport, osVersion: string,
  appVersion: string, nowMs: number, playback: MovingPhotoPlaybackSupport = 'unknown'): MotionCapabilityRecord {
  const result: AutoCapabilityResult = evaluateAutoCapability(deviceType, camera, playback);
  return {
    schema: MOTION_CAPABILITY_SCHEMA, verdict: result.verdict, source: 'auto', basis: result.basis,
    deviceType: deviceType.trim().toLowerCase(), cameraMovingPhoto: camera, movingPhotoPlayback: playback,
    osVersion, appVersion, detectedAtMs: nowMs,
  };
}

/**
 * 设备类型与两项探测组合成设备画像。
 * 相机实况查询在未打开相机会话时，手机也可能回答“不支持”（Mate 80 实测），因此手机一律按“会处理”判断；
 * 只有 Pad 能播放动态照片、且相机不做实况处理时，才是麒麟 9020 及以下 Pad 的情况。
 */
export function motionDeviceProfile(deviceType: string, playback: MovingPhotoPlaybackSupport,
  camera: CameraMovingPhotoSupport): MotionDeviceProfile {
  const type: string = deviceType.trim().toLowerCase();
  if (playback === 'unsupported') { return 'no-playback'; }
  // 未实际确认可播放动态照片前，不宣称“能播放动态照片”。
  if (playback !== 'supported') { return 'unknown'; }
  if (type === 'phone' || camera === 'supported') { return 'play-with-processing'; }
  if (type === 'tablet' && camera === 'unsupported') { return 'play-without-processing'; }
  return 'unknown';
}

/** 设备画像的说明（中文原文，界面经翻译表输出）。 */
export function motionDeviceProfileText(profile: MotionDeviceProfile): string {
  if (profile === 'play-without-processing') {
    return '平板可试做长片段，实际播放由系统决定。';
  }
  if (profile === 'play-with-processing') {
    return '系统可能缩短片段或显示静态画面。建议先试短片。';
  }
  if (profile === 'no-playback') {
    return '系统控件无法播放测试动态照片，这台设备暂不支持动态壁纸。';
  }
  return '探测没有给出明确结论，按设备类型判断；可在设置中实测确认。';
}

/** 1.0.1 及更早的自动检测记录缺少播放探测：启动引导补测一次（实测结果不覆盖）。 */
export function motionProbeStale(record: MotionCapabilityRecord | null): boolean {
  return record !== null && record.source === 'auto' && record.movingPhotoPlayback === undefined;
}

/** 实测结果覆盖自动判定：用户确认测试壁纸在动即支持，没动即不支持。 */
export function createManualRecord(moving: boolean, deviceType: string, camera: CameraMovingPhotoSupport,
  osVersion: string, appVersion: string, nowMs: number, playback?: MovingPhotoPlaybackSupport): MotionCapabilityRecord {
  const record: MotionCapabilityRecord = {
    schema: MOTION_CAPABILITY_SCHEMA, verdict: moving ? 'supported' : 'unsupported', source: 'manual',
    basis: moving ? 'manual-moving' : 'manual-static', deviceType: deviceType.trim().toLowerCase(),
    cameraMovingPhoto: camera, osVersion, appVersion, detectedAtMs: nowMs,
  };
  if (playback !== undefined) { record.movingPhotoPlayback = playback; }
  return record;
}

export function serializeMotionCapability(record: MotionCapabilityRecord): string {
  return JSON.stringify(record);
}

/** 解析持久化记录；格式不符时返回 null，让启动引导重新检测而不是猜测结果。 */
export function parseMotionCapability(text: string): MotionCapabilityRecord | null {
  if (text.length === 0 || text.length > 4096) { return null; }
  try {
    const value: MotionCapabilityRecord = JSON.parse(text) as MotionCapabilityRecord;
    if (value === null || typeof value !== 'object' || value.schema !== MOTION_CAPABILITY_SCHEMA) { return null; }
    if (value.verdict !== 'supported' && value.verdict !== 'unsupported') { return null; }
    if (value.source !== 'auto' && value.source !== 'manual') { return null; }
    if (value.cameraMovingPhoto !== 'supported' && value.cameraMovingPhoto !== 'unsupported' &&
      value.cameraMovingPhoto !== 'unknown') { return null; }
    const playback: MovingPhotoPlaybackSupport | undefined = value.movingPhotoPlayback;
    if (playback !== undefined && playback !== 'supported' && playback !== 'unsupported' && playback !== 'unknown') {
      return null;
    }
    if (typeof value.basis !== 'string' || typeof value.deviceType !== 'string' || typeof value.osVersion !== 'string' ||
      typeof value.appVersion !== 'string' || typeof value.detectedAtMs !== 'number' || !Number.isFinite(value.detectedAtMs)) {
      return null;
    }
    const parsed: MotionCapabilityRecord = {
      schema: value.schema, verdict: value.verdict, source: value.source, basis: value.basis,
      deviceType: value.deviceType, cameraMovingPhoto: value.cameraMovingPhoto, osVersion: value.osVersion,
      appVersion: value.appVersion, detectedAtMs: value.detectedAtMs,
    };
    if (playback !== undefined) { parsed.movingPhotoPlayback = playback; }
    return parsed;
  } catch (_error) {
    return null;
  }
}

/** 计算当前有效权限：强制开关只放开功能，不改变检测结果。 */
export function motionCapabilityAccess(record: MotionCapabilityRecord | null, forced: boolean,
  currentOsVersion: string): MotionCapabilityAccess {
  const supported: boolean = record !== null && currentOsVersion.length > 0 &&
    record.osVersion === currentOsVersion && record.verdict === 'supported' &&
    (record.source === 'manual' || evaluateAutoCapability(record.deviceType, record.cameraMovingPhoto,
      record.movingPhotoPlayback).verdict === 'supported');
  const forcedActive: boolean = forced && !supported;
  return {
    detected: record !== null,
    supported,
    forced: forcedActive,
    advancedMotion: supported || forcedActive,
    osChanged: record !== null && record.osVersion.length > 0 && currentOsVersion.length > 0 &&
      record.osVersion !== currentOsVersion,
  };
}

/** 启动引导：全新安装走完整介绍（末页检测）；升级的老用户只弹一次检测页；已检测过不再弹。 */
export type MotionOnboardingKind = 'none' | 'full-intro' | 'capability-only';

export function motionOnboardingKind(detected: boolean, onboardingShown: boolean, freshInstall: boolean): MotionOnboardingKind {
  if (detected || onboardingShown) { return 'none'; }
  return freshInstall ? 'full-intro' : 'capability-only';
}

/** 依据 BundleInfo 的安装/更新时间判断全新安装；无法确认时按老用户处理，只弹检测页。 */
export function isFreshInstall(installTimeMs: number, updateTimeMs: number): boolean {
  if (!Number.isFinite(installTimeMs) || !Number.isFinite(updateTimeMs) || installTimeMs <= 0 || updateTimeMs <= 0) {
    return false;
  }
  return Math.abs(updateTimeMs - installTimeMs) < 1000;
}

/** 判定依据的说明文字（中文原文，界面经翻译表输出）。 */
export function motionCapabilityBasisText(basis: string): string {
  if (basis === 'tablet-no-camera-moving-photo') {
    return '平板可试做长片段，实际播放由系统决定。';
  }
  if (basis === 'tablet') {
    return '仅验证应用内播放，系统效果待确认。';
  }
  if (basis === 'tablet-camera-moving-photo') {
    return '这台平板支持实况照片拍摄，系统可能像手机一样限制壁纸帧数。';
  }
  if (basis === 'phone') {
    return '系统可能缩短片段或显示静态画面。建议先试短片。';
  }
  if (basis === 'no-moving-photo-playback') {
    return '系统控件无法播放测试动态照片，暂不开放长周期动态壁纸。';
  }
  if (basis === 'manual-moving') {
    return '实测确认测试壁纸在动。';
  }
  if (basis === 'manual-static') {
    return '实测确认测试壁纸没有动。';
  }
  return '暂未确认这类设备的系统壁纸处理方式。';
}
