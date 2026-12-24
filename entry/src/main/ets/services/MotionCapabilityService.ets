/**
 * MotionCapabilityService.ets — 长周期动态壁纸设备能力的检测、持久化与发布。
 *
 * 结果保存在应用偏好 WallpaperEngineCapability：覆盖安装和应用更新会保留，卸载后清空。
 * 页面通过 AppStorage 的 motionAdvancedEnabled / motionCapabilityRevision 读取；
 */
import { bundleManager } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { camera } from '@kit.CameraKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  CameraMovingPhotoSupport, MotionCapabilityAccess, MotionCapabilityRecord, MotionOnboardingKind,
  MovingPhotoPlaybackSupport, createAutoRecord, createManualRecord, isFreshInstall, motionCapabilityAccess,
  motionOnboardingKind, motionProbeStale, parseMotionCapability, serializeMotionCapability,
  targetObservation, emptyMotionObservations, readMotionObservations, MotionObservation, MotionObservations, MotionObservationResult,
} from '../model/MotionCapability';
import { APP_RELEASE_VERSION } from './ReleaseNotesRegistry';

const DOMAIN: number = 0x0000;
const TAG: string = 'MotionCapability';
const PREFS_NAME: string = 'WallpaperEngineCapability';
const KEY_RECORD: string = 'record';
const KEY_FORCED: string = 'forced';
const KEY_ONBOARDING_SHOWN: string = 'onboardingShown';
const KEY_PROBE_OFFERED: string = 'playbackProbeOffered';
const KEY_OBSERVATIONS: string = 'playbackObservations';

export interface MotionCapabilitySnapshot {
  record: MotionCapabilityRecord | null;
  access: MotionCapabilityAccess;
  observations: MotionObservations;
}

let currentRecord: MotionCapabilityRecord | null = null;
let currentForced: boolean = false;
let onboardingShown: boolean = false;
/** 旧记录补测播放探测的引导已弹过（只补一次）。 */
let probeOffered: boolean = false;
let observations: MotionObservations = emptyMotionObservations('', '');
let observationsNeedReview: boolean = false;
let freshInstall: boolean = false;
let revision: number = 0;
let detectionSeq: number = 0;
let loaded: boolean = false;
let storedContext: Context | null = null;

function open(context: Context): preferences.Preferences {
  return preferences.getPreferencesSync(context, { name: PREFS_NAME });
}

/** 当前系统版本：displayVersion 随每次系统更新变化，读不到时退回系统全名。 */
export function currentOsVersion(): string {
  try {
    const display: string = deviceInfo.displayVersion;
    if (display.length > 0) { return display; }
  } catch (_error) {
    // 读不到展示版本时退回系统全名。
  }
  try { return deviceInfo.osFullName; } catch (_error) { return ''; }
}

function currentDeviceModel(): string {
  try { return deviceInfo.productModel; } catch (_error) { return ''; }
}

function currentDeviceType(): string {
  try { return deviceInfo.deviceType; } catch (_error) { return ''; }
}

function readFreshInstall(): boolean {
  try {
    const info: bundleManager.BundleInfo =
      bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    return isFreshInstall(info.installTime, info.updateTime);
  } catch (_error) {
    return false;
  }
}

function publish(): void {
  revision += 1;
  const access: MotionCapabilityAccess = motionCapabilityAccess(currentRecord, currentForced, currentOsVersion());
  AppStorage.setOrCreate<boolean>('motionAdvancedEnabled', access.advancedMotion);
  AppStorage.setOrCreate<number>('motionCapabilityRevision', revision);
}

/** 入口在加载页面之前同步调用，保证首帧前权限状态已确定。 */
export function loadMotionCapability(context: Context): void {
  storedContext = context;
  detectionSeq += 1;
  try {
    const prefs: preferences.Preferences = open(context);
    currentRecord = parseMotionCapability(prefs.getSync(KEY_RECORD, '') as string);
    currentForced = prefs.getSync(KEY_FORCED, false) as boolean;
    onboardingShown = prefs.getSync(KEY_ONBOARDING_SHOWN, false) as boolean;
    const model: string = currentDeviceModel();
    const os: string = currentOsVersion();
    const saved: MotionObservations | null = readMotionObservations(
      prefs.getSync(KEY_OBSERVATIONS, '') as string, model, os);
    observationsNeedReview = saved === null && currentRecord !== null;
    if (currentRecord?.source === 'manual' && saved !== null && saved.lockScreen !== 'passed' &&
      saved.desktop !== 'passed' && currentRecord.verdict === 'supported') {
      currentRecord = null;
      observationsNeedReview = true;
    }
    if (saved === null && currentRecord !== null && currentRecord.osVersion === os) {
      // Missing target evidence cannot restore an old global success.
      currentRecord = null;
    }
    observations = saved ?? emptyMotionObservations(model, os);
    probeOffered = saved !== null && (prefs.getSync(KEY_PROBE_OFFERED, false) as boolean);
  } catch (_error) {
    currentRecord = null;
    currentForced = false;
    onboardingShown = false;
    probeOffered = false;
    observations = emptyMotionObservations(currentDeviceModel(), currentOsVersion());
    observationsNeedReview = false;
  }
  freshInstall = readFreshInstall();
  loaded = true;
  publish();
  hilog.info(DOMAIN, TAG, 'loaded detected=%{public}d verdict=%{public}s forced=%{public}d fresh=%{public}d',
    currentRecord !== null ? 1 : 0, currentRecord !== null ? currentRecord.verdict : 'none', currentForced ? 1 : 0,
    freshInstall ? 1 : 0);
}

export function motionCapabilitySnapshot(): MotionCapabilitySnapshot {
  return { record: currentRecord, access: motionCapabilityAccess(currentRecord, currentForced, currentOsVersion()),
    observations: observations };
}

/** 启动时要弹出的引导类型；已检测或已弹过时返回 none。 */
export function pendingMotionOnboarding(): MotionOnboardingKind {
  if (!loaded) { return 'none'; }
  return motionOnboardingKind(currentRecord !== null, onboardingShown, freshInstall);
}

function context(): Context | null {
  return storedContext;
}

function persist(): boolean {
  const ctx: Context | null = context();
  if (ctx === null) { return false; }
  try {
    const prefs: preferences.Preferences = open(ctx);
    prefs.putSync(KEY_RECORD, currentRecord !== null ? serializeMotionCapability(currentRecord) : '');
    prefs.putSync(KEY_FORCED, currentForced);
    prefs.putSync(KEY_ONBOARDING_SHOWN, onboardingShown);
    prefs.putSync(KEY_PROBE_OFFERED, probeOffered);
    prefs.putSync(KEY_OBSERVATIONS, JSON.stringify(observations));
    prefs.flushSync();
    return true;
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, 'persist failed');
    return false;
  }
}

/** 旧的自动检测记录缺少动态照片播放探测，且还没补测过：启动引导补一次能力探测页。 */
export function pendingPlaybackProbe(): boolean {
  return loaded && !probeOffered && (observationsNeedReview || motionProbeStale(currentRecord));
}

export function markPlaybackProbeOffered(): void {
  if (probeOffered) { return; }
  probeOffered = true;
  persist();
}

/** 引导弹出即记录，避免用户中途关闭后每次启动都打扰。 */
export function markMotionOnboardingShown(): void {
  if (onboardingShown) { return; }
  onboardingShown = true;
  persist();
}

/**
 * 相机实况拍摄能力的无权限查询：只创建拍照输出查询，不打开相机。
 * 接口需要会话或权限而失败时返回 unknown，由设备类型决定结果。
 */
export async function probeCameraMovingPhoto(ctx: Context): Promise<CameraMovingPhotoSupport> {
  try {
    const manager: camera.CameraManager = camera.getCameraManager(ctx);
    const devices: camera.CameraDevice[] = manager.getSupportedCameras();
    if (devices.length === 0) { return 'unsupported'; }
    let answered: boolean = false;
    for (const device of devices) {
      let output: camera.PhotoOutput | null = null;
      try {
        const capability: camera.CameraOutputCapability =
          manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
        if (capability.photoProfiles.length === 0) { continue; }
        output = manager.createPhotoOutput(capability.photoProfiles[0]);
        const supported: boolean = output.isMovingPhotoSupported();
        if (supported === true) { return 'supported'; }
        if (supported === false) { answered = true; }
      } catch (_error) {
        // 单个相机查询失败不影响其它相机。
      } finally {
        if (output !== null) {
          try { await output.release(); } catch (_error) { /* 释放失败不影响结果。 */ }
        }
      }
    }
    return answered ? 'unsupported' : 'unknown';
  } catch (_error) {
    return 'unknown';
  }
}

/**
 * 自动检测并保存：设备类型 + 相机实况能力 + 动态照片播放探测；仅更新自动建议，保留本系统的实测结果。
 * 没有界面（设置里重新检测、启动静默检测）时不传播放结果，沿用上一次的探测，没有则记为未确认。
 */
export async function runAutoMotionDetection(ctx: Context,
  playback?: MovingPhotoPlaybackSupport): Promise<MotionCapabilitySnapshot> {
  const seq: number = ++detectionSeq;
  const cameraSupport: CameraMovingPhotoSupport = await probeCameraMovingPhoto(ctx);
  // 期间若有更新的实测或新一轮探测写入，则丢弃过期的后台自动探测结果。
  if (seq !== detectionSeq) {
    return motionCapabilitySnapshot();
  }
  const previousPlayback: MovingPhotoPlaybackSupport | undefined =
    currentRecord !== null && currentRecord.osVersion === currentOsVersion() ? currentRecord.movingPhotoPlayback : undefined;
  const effectivePlayback: MovingPhotoPlaybackSupport = playback !== undefined ? playback
    : previousPlayback !== undefined ? previousPlayback : 'unknown';
  if (currentRecord?.source === 'manual' && currentRecord.osVersion === currentOsVersion()) {
    if (playback !== undefined) { currentRecord.movingPhotoPlayback = playback; probeOffered = true; }
    currentRecord.cameraMovingPhoto = cameraSupport;
    persist();
    publish();
    return motionCapabilitySnapshot();
  }
  currentRecord = createAutoRecord(currentDeviceType(), cameraSupport, currentOsVersion(), APP_RELEASE_VERSION, Date.now(),
    effectivePlayback);
  onboardingShown = true;
  if (playback !== undefined) { probeOffered = true; }
  persist();
  publish();
  hilog.info(DOMAIN, TAG, 'auto verdict=%{public}s basis=%{public}s camera=%{public}s playback=%{public}s',
    currentRecord.verdict, currentRecord.basis, cameraSupport, effectivePlayback);
  return motionCapabilitySnapshot();
}

/** 实测确认：在动即支持，没动即不支持；实测结果覆盖自动判定。 */
export function recordMotionObservation(stage: MotionObservation, passed: boolean): void {
  if (!loaded) { return; }
  const previous: MotionObservationResult = observations.gallery;
  const status: MotionObservationResult = passed ? 'passed' : 'failed';
  if (stage === 'encoder') { observations.encoder = status; }
  else if (stage === 'gallery') { observations.gallery = status; }
  else if (stage === 'lockScreen') { observations.lockScreen = status; }
  else { observations.desktop = status; }
  if (!persist() && stage === 'gallery') {
    observations.gallery = previous;
    throw new Error('保存实测结果失败，请重试。');
  }
  publish();
}

export async function recordManualMotionResult(ctx: Context, moving: boolean,
  stage: 'lockScreen' | 'desktop' = 'lockScreen', trigger: number = 0, repeated: boolean = false): Promise<MotionCapabilitySnapshot> {
  const seq: number = ++detectionSeq;
  const cameraSupport: CameraMovingPhotoSupport = currentRecord !== null && currentRecord.osVersion === currentOsVersion() ? currentRecord.cameraMovingPhoto
    : await probeCameraMovingPhoto(ctx);
  if (seq !== detectionSeq) {
    return motionCapabilitySnapshot();
  }
  const previousOnboarding: boolean = onboardingShown;
  const before: MotionCapabilityRecord | null = currentRecord;
  const previous: MotionObservations = observations;
  observations = targetObservation(previous, stage === 'lockScreen', moving, trigger, repeated);
  const verified: boolean = observations.lockScreen === 'passed' || observations.desktop === 'passed';
  currentRecord = createManualRecord(verified, currentDeviceType(), cameraSupport, currentOsVersion(),
    APP_RELEASE_VERSION, Date.now(), currentRecord?.osVersion === currentOsVersion() ? currentRecord?.movingPhotoPlayback : undefined);
  onboardingShown = true;
  if (!persist()) {
    onboardingShown = previousOnboarding;
    observations = previous;
    currentRecord = before;
    throw new Error('保存实测结果失败，请重试。');
  }
  publish();
  hilog.info(DOMAIN, TAG, 'manual moving=%{public}d', moving ? 1 : 0);
  return motionCapabilitySnapshot();
}

/** 强制打开动态壁纸组件；只放开功能，不改变检测结果。 */
export function setMotionCapabilityForced(forced: boolean): void {
  if (currentForced === forced) { return; }
  currentForced = forced;
  persist();
  publish();
}
