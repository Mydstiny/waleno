/**
 * DiagnosticsService.ets — 可观测性与诊断服务
 *
 * 功能:
 *   - 脱敏日志 (移除 token/cookie/path/username)
 *   - 诊断报告生成 (JSON)
 *   - 后端 request ID 追踪
 *
 * ArkTS strict mode: 禁止 any
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { bundleManager } from '@kit.AbilityKit';
import { APP_RELEASE_VERSION } from './ReleaseNotesRegistry';

const DOMAIN = 0x0008;
const TAG = 'DiagnosticsService';

/** 诊断输出只保留固定分类，不把调用方原文写入日志或报告。 */
const REDACTED_ERROR_LABEL: string = 'API request failed';

/** 诊断报告结构 */
export interface DiagnosticsReport {
  appVersion: string;
  timestamp: number;
  backendStatus: string;
  lastError: string;
  requestCount: number;
  errorCount: number;
  cacheSizeBytes: number;
  requestId: string;
  media: MediaDiagnostics | null;
}

/** 请求追踪器 */
class RequestTracker {
  private _requestCount: number = 0;
  private _errorCount: number = 0;
  private _lastError: string = '';
  private _lastRequestId: string = '';

  get requestCount(): number { return this._requestCount; }
  get errorCount(): number { return this._errorCount; }
  get lastError(): string { return this._lastError; }
  get lastRequestId(): string { return this._lastRequestId; }

  /** 记录一次请求 */
  trackRequest(requestId: string): void {
    this._requestCount++;
    this._lastRequestId = /^[a-f0-9]{12}$/.test(requestId) ? requestId : '';
  }

  /** 记录一次错误 */
  trackError(_message: string): void {
    this._errorCount++;
    this._lastError = REDACTED_ERROR_LABEL;
  }

  /** 重置计数 */
  reset(): void {
    this._requestCount = 0;
    this._errorCount = 0;
    this._lastError = '';
    this._lastRequestId = '';
  }
}

/** 全局单例 */
const tracker: RequestTracker = new RequestTracker();

/**
 * 脱敏日志 — 移除敏感信息后输出。
 */
export function sanitizedLog(_message: string): void {
  hilog.info(DOMAIN, TAG, REDACTED_ERROR_LABEL);
}

/**
 * 记录 API 请求 (用于追踪)。
 */
export function trackApiRequest(requestId: string): void {
  tracker.trackRequest(requestId);
  hilog.info(DOMAIN, TAG, 'backend request id=%{public}s', tracker.lastRequestId);
}

/**
 * 记录 API 错误 (用于诊断)。
 */
export function trackApiError(_message: string): void {
  sanitizedLog(REDACTED_ERROR_LABEL);
  tracker.trackError(REDACTED_ERROR_LABEL);
}

export type MediaHandoff = 'pending' | 'saved' | 'saveFailed' | 'galleryOpened' | 'galleryOpenFailed' | 'lockScreenConfirmed';
export type MediaDiagnosticStage = 'encoding' | 'source' | 'hdr' | 'encoderSetup' | 'encoderFrames' | 'storage' |
  'cover' | 'container' | 'cancelled' | 'ready';

export interface MediaDiagnostics {
  sourceWidth: number;
  sourceHeight: number;
  sourceFps: number;
  outputWidth: number;
  outputHeight: number;
  outputFps: number;
  stage: MediaDiagnosticStage;
  hdrToSdr: boolean;
  handoff: MediaHandoff;
  recognition?: 'motion' | 'still' | 'unknown';
  destination?: 'home' | 'lock' | 'both';
}

let mediaGeneration: number = 0;
let latestMedia: MediaDiagnostics | null = null;
let lastBackendStatus: string = 'unknown';

function finiteInteger(value: number, limit: number): number {
  return Number.isFinite(value) && value > 0 && value <= limit ? Math.round(value) : 0;
}

function fpsValue(value: number): number { return finiteInteger(value * 1000, 240000) / 1000; }

function appVersion(): string {
  try {
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    if (/^\d+(?:\.\d+){1,3}$/.test(info.versionName)) { return info.versionName; }
  } catch (_error) {}
  return APP_RELEASE_VERSION;
}

export function trackBackendResponse(requestId: string, ok: boolean): void {
  trackApiRequest(requestId);
  lastBackendStatus = ok ? 'available' : 'unavailable';
  if (!ok) { trackApiError(''); }
}

export function beginMediaDiagnostics(width: number, height: number, fps: number): number {
  latestMedia = { sourceWidth: finiteInteger(width, 32768), sourceHeight: finiteInteger(height, 32768),
    sourceFps: fpsValue(fps), outputWidth: 0, outputHeight: 0, outputFps: 0,
    stage: 'encoding', hdrToSdr: false, handoff: 'pending' };
  return ++mediaGeneration;
}

export function updateMediaDiagnostics(generation: number, stage: MediaDiagnosticStage, width: number = 0,
  height: number = 0, fps: number = 0, hdr: boolean = false): void {
  if (generation !== mediaGeneration || latestMedia === null) { return; }
  latestMedia.stage = stage;
  if (width > 0 && height > 0) {
    latestMedia.outputWidth = finiteInteger(width, 32768);
    latestMedia.outputHeight = finiteInteger(height, 32768);
    latestMedia.outputFps = fpsValue(fps);
  }
  if (hdr === true) { latestMedia.hdrToSdr = true; }
}

export function updateMediaSourceRate(generation: number, fps: number): void {
  if (generation === mediaGeneration && latestMedia !== null) { latestMedia.sourceFps = fpsValue(fps); }
}

export function mediaFailureStage(code: string): MediaDiagnosticStage {
  if (code === 'cancelled') { return 'cancelled'; }
  if (code === 'storage' || code === 'outputLimit' || code === 'outputCreateFailed') { return 'storage'; }
  if (code.startsWith('color') || code === 'hdrUnavailable') { return 'hdr'; }
  if (code.startsWith('encoder') || code === 'codecUnsupported' || code === 'nativeUnavailable') { return 'encoderSetup'; }
  if (['sourceUnreadable', 'sourceRangeChanged', 'noVideo', 'videoDecodeFailed', 'frameDecodeFailed'].includes(code)) {
    return 'source';
  }
  return 'encoderFrames';
}

export function recordMediaHandoff(generation: number, handoff: MediaHandoff,
  recognition?: string, destination?: number): void {
  if (generation === mediaGeneration && latestMedia !== null && recognition !== undefined) {
    latestMedia.recognition = recognition === 'motion' || recognition === 'still' ? recognition : 'unknown';
    latestMedia.destination = destination === 0 ? 'home' : destination === 1 ? 'lock' : 'both';
    if (handoff === 'saved' && (latestMedia.handoff === 'galleryOpened' ||
        latestMedia.handoff === 'galleryOpenFailed')) { return; }
  }
  if (generation === mediaGeneration && latestMedia !== null) { latestMedia.handoff = handoff; }
}

export function currentDiagnosticsText(): string {
  return exportDiagnostics(lastBackendStatus, 0);
}

/**
 * 生成诊断报告 JSON。
 */
export function generateDiagnosticsReport(
  backendStatus: string,
  cacheSizeBytes: number
): DiagnosticsReport {
  return {
    appVersion: appVersion(),
    timestamp: Date.now(),
    backendStatus: backendStatus === 'available' || backendStatus === 'unavailable' ? backendStatus : 'unknown',
    lastError: tracker.lastError,
    requestCount: tracker.requestCount,
    errorCount: tracker.errorCount,
    cacheSizeBytes: finiteInteger(cacheSizeBytes, 20 * 1024 * 1024 * 1024),
    requestId: tracker.lastRequestId,
    media: latestMedia,
  };
}

/**
 * 导出诊断报告为 JSON 字符串。
 */
export function exportDiagnostics(
  backendStatus: string,
  cacheSizeBytes: number
): string {
  const report: DiagnosticsReport = generateDiagnosticsReport(backendStatus, cacheSizeBytes);
  const exportObj: Record<string, Object> = {
    'appVersion': report.appVersion,
    'timestamp': report.timestamp,
    'backendStatus': report.backendStatus,
    'lastError': report.lastError,
    'requestCount': report.requestCount,
    'errorCount': report.errorCount,
    'cacheSizeBytes': report.cacheSizeBytes,
    'requestId': report.requestId,
    '_meta': 'Waleno 诊断报告',
    '_redacted': '敏感信息已脱敏',
  };
  if (report.media !== null) { exportObj['media'] = report.media; }
  return JSON.stringify(exportObj, null, 2);
}
