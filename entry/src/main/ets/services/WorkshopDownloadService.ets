/**
 * WorkshopDownloadService.ets — 将公开 Workshop 预览资源保存到本地库。
 *
 * Workshop 原始 Scene/Video 包需要 Steam 会话和 DepotDownloader；公开详情页通常只
 * 提供预览图。此服务把可直接取得的预览图保存为应用副本，供“我的壁纸”和系统静态
 * 壁纸 API 使用，并把失败原因返回给 UI。
 */
import { DeviceSpaceClaim, DeviceSpaceSlot } from '../model/DeviceSpaceLedger';
import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  DownloadTask,
  DownloadTaskStatus,
  WallpaperItemDetail,
  WallpaperResourceSource,
  WallpaperType,
} from '../model/WallpaperItem';
import { ApiClient, ApiClientException } from './ApiClient';
import {
  ensureLocalWallpaperCapacity,
  existsByPath,
  insertWallpaper,
  LOCAL_WALLPAPER_CACHE_LIMIT_BYTES,
  formatLocalWallpaperLimit,
  getLocalWallpaperLimitBytes,
  createDirectoryInspector,
  listPackageFiles,
  PackageFileListing,
  projectKindToWallpaperType,
  readProjectManifestText,
  displayNameFor,
  upsertPackageEntryRecord,
  requireLocalWallpaperDiskSpace,
  claimLocalWallpaperDiskSpace,
  writtenTreeBytes,
} from './LocalWallpaperStore';
import { isPlayableCompatStatus, ProjectEntryResolution, resolvePackageEntry,
  MpkgManifestMeta, readMpkgManifestMeta,
} from './WallpaperProjectResolver';
import { ProxyHttpPolicy } from './proxy/ProxyHttpPolicy';
import { getAppContext } from './AppContext';

const DOMAIN = 0x0013;
const TAG = 'WorkshopDownloadService';

/** 与后端技术规范一致的默认任务上限；旧版后端没有能力字段时使用。 */
const DEFAULT_DOWNLOAD_TIMEOUT_SECONDS: number = 1200;
const DOWNLOAD_TIMEOUT_GRACE_MS: number = 60000;
const MAX_CLIENT_DOWNLOAD_WAIT_MS: number = 24 * 60 * 60 * 1000;
const WORKSHOP_ID_PATTERN: RegExp = /^\d+$/;

/** 原始 Workshop 包目录的硬上限，按 zip 修改时间自动清理旧包。 */
const PACKAGE_CACHE_LIMIT_BYTES: number = 1024 * 1024 * 1024;
/** 暴露给设置页的原始包缓存上限；与下载服务内部配额保持同一来源。 */
export const WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES: number = PACKAGE_CACHE_LIMIT_BYTES;
const WORKSHOP_DOWNLOAD_ACTIVITY_VERSION: string = 'workshopDownloadActivityVersion';
const WORKSHOP_PACKAGE_CACHE_VERSION: string = 'workshopPackageCacheVersion';
const PACKAGE_METADATA_STORE_NAME: string = 'workshop_package_metadata';
const PACKAGE_METADATA_KEY: string = 'items';
const PACKAGE_METADATA_LIMIT: number = 256;
const LOCAL_PACKAGE_TEMP_TTL_MS: number = 60 * 60 * 1000;
const activeWorkshopDownloads: WorkshopPackageDownloadActivity[] = [];
const cancelledWorkshopDownloads: string[] = [];
/** 正在等待后端确认取消的 taskId；未确认前轮询循环不提前退出。 */
const pendingCancelTaskIds: Set<string> = new Set<string>();
/** 已由后端确认取消的 taskId；按 taskId 精确匹配，避免误伤后续同 ID 新任务。 */
const confirmedCancelTaskIds: Set<string> = new Set<string>();
/** 同步占位的在途下载 ID，消除配置查询/缓存检查 await 之间的重复下载竞态。 */
const inFlightWorkshopDownloads: Set<string> = new Set<string>();
const activePackageTransfers: Map<string, () => void> = new Map<string, () => void>();
const inFlightPreviews: Map<string, Promise<WorkshopDownloadResult>> = new Map<string, Promise<WorkshopDownloadResult>>();
const DISPLAY_PREVIEW_MAX_BYTES: number = 64 * 1024 * 1024;
const DISPLAY_PREVIEW_MAX_FILES: number = 16;
const MAX_CONSECUTIVE_POLL_ERRORS: number = 3;
let localPackageImportSequence: number = 0;
/** Workshop 解包暂存目录序号；暂存目录解析成功后才替换正式目录。 */
let workshopStagingSequence: number = 0;
/** 正在解包的 Workshop ID：同一 ID 并发解包会互相清理暂存目录，因此只允许一个在途。 */
const activeWorkshopExtractions: Set<string> = new Set<string>();

export interface WorkshopDownloadResult {
  ok: boolean;
  filePath: string;
  fileName: string;
  bytes: number;
  errorMessage: string;
  resourceSource: WallpaperResourceSource;
}

export interface WorkshopPackageDownloadResult {
  ok: boolean;
  filePath: string;
  fileName: string;
  bytes: number;
  progress: number;
  errorMessage: string;
  resourceSource: WallpaperResourceSource;
}

export type WorkshopPackageDownloadPhase = 'queued' | 'downloading' | 'packaging' | 'transferring' | 'saving' | 'cancelling';

/** 当前进程内的原始包下载活动；仅用于下载页反馈，不持久化凭据或远端任务响应。 */
export interface WorkshopPackageDownloadActivity {
  workshopId: string;
  title: string;
  taskId: string;
  phase: WorkshopPackageDownloadPhase;
  phaseText: string;
  progress: number;
}

export interface WorkshopPackageCancelResult {
  ok: boolean;
  errorMessage: string;
}

/** 已落盘的 Workshop 原始包，仅暴露可展示的文件元数据。 */
export interface WorkshopPackageRecord {
  workshopId: string;
  filePath: string;
  fileName: string;
  bytes: number;
  modifiedAt: number;
  titleHint: string;
  validation: 'zip-structure' | 'invalid';
  status: 'ready' | 'invalid';
  downloadedAt: number;
  lastAccessedAt: number;
  resourceSource: WallpaperResourceSource;
}

interface WorkshopPackageMetadata {
  workshopId: string;
  titleHint: string;
  bytes: number;
  validation: 'zip-structure' | 'invalid';
  status: 'ready' | 'invalid';
  downloadedAt: number;
  lastAccessedAt: number;
}

/** 原始包导入本地库后的主文件结果；zip 本身仍保留在独立下载缓存。 */
export interface WorkshopPackageExtractResult {
  ok: boolean;
  libraryId?: number;
  filePath: string;
  fileName: string;
  wallpaperType: WallpaperType | null;
  bytes: number;
  errorMessage: string;
  resourceSource: WallpaperResourceSource;
}

interface FileIoError {
  code?: number;
  message?: string;
}

function boundedPackageTitle(title: string, workshopId: string): string {
  const normalized: string = title.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().substring(0, 120);
  return normalized.length > 0 ? normalized : `Workshop 壁纸 ${workshopId}`;
}

function readPackageMetadata(): WorkshopPackageMetadata[] {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(
      getAppContext(), { name: PACKAGE_METADATA_STORE_NAME },
    );
    const raw: string = store.getSync(PACKAGE_METADATA_KEY, '[]') as string;
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const values: Object[] = parsed as Object[];
    const records: WorkshopPackageMetadata[] = [];
    for (let i: number = 0; i < values.length && records.length < PACKAGE_METADATA_LIMIT; i++) {
      const value: Record<string, Object> = values[i] as Record<string, Object>;
      const workshopId: string = String(value['workshopId'] ?? '').trim();
      if (!WORKSHOP_ID_PATTERN.test(workshopId)) {
        continue;
      }
      const bytes: number = Number(value['bytes'] ?? 0);
      const downloadedAt: number = Number(value['downloadedAt'] ?? 0);
      const lastAccessedAt: number = Number(value['lastAccessedAt'] ?? 0);
      records.push({
        workshopId: workshopId,
        titleHint: boundedPackageTitle(String(value['titleHint'] ?? ''), workshopId),
        bytes: Number.isFinite(bytes) && bytes >= 0 ? bytes : 0,
        validation: String(value['validation'] ?? '') === 'zip-structure' ? 'zip-structure' : 'invalid',
        status: String(value['status'] ?? '') === 'ready' ? 'ready' : 'invalid',
        downloadedAt: Number.isFinite(downloadedAt) && downloadedAt > 0 ? downloadedAt : 0,
        lastAccessedAt: Number.isFinite(lastAccessedAt) && lastAccessedAt > 0 ? lastAccessedAt : 0,
      });
    }
    return records;
  } catch (_error) {
    return [];
  }
}

function packageMetadataFor(workshopId: string): WorkshopPackageMetadata | null {
  const records: WorkshopPackageMetadata[] = readPackageMetadata();
  return records.find((record: WorkshopPackageMetadata): boolean => record.workshopId === workshopId) ?? null;
}

function upsertPackageMetadata(workshopId: string, title: string, bytes: number): void {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(
      getAppContext(), { name: PACKAGE_METADATA_STORE_NAME },
    );
    const records: WorkshopPackageMetadata[] = readPackageMetadata()
      .filter((record: WorkshopPackageMetadata): boolean => record.workshopId !== workshopId);
    const previous: WorkshopPackageMetadata | null = packageMetadataFor(workshopId);
    const now: number = Date.now();
    records.unshift({
      workshopId: workshopId,
      titleHint: boundedPackageTitle(title, workshopId),
      bytes: Math.max(0, bytes),
      validation: 'zip-structure',
      status: 'ready',
      downloadedAt: previous !== null && previous.downloadedAt > 0 ? previous.downloadedAt : now,
      lastAccessedAt: now,
    });
    store.putSync(PACKAGE_METADATA_KEY, JSON.stringify(records.slice(0, PACKAGE_METADATA_LIMIT)));
    store.flushSync();
  } catch (_error) {
    // 元数据是可恢复索引，写入失败不能把已校验的 zip 伪装成下载失败。
  }
}

function removePackageMetadata(workshopId: string): void {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(
      getAppContext(), { name: PACKAGE_METADATA_STORE_NAME },
    );
    const records: WorkshopPackageMetadata[] = readPackageMetadata()
      .filter((record: WorkshopPackageMetadata): boolean => record.workshopId !== workshopId);
    store.putSync(PACKAGE_METADATA_KEY, JSON.stringify(records));
    store.flushSync();
  } catch (_error) {
    // 下次查询仍会按文件真实性过滤，不把残留元数据当成可用包。
  }
}

function touchPackageMetadata(workshopId: string): void {
  const previous: WorkshopPackageMetadata | null = packageMetadataFor(workshopId);
  if (previous !== null) {
    upsertPackageMetadata(workshopId, previous.titleHint, previous.bytes);
  }
}

/** 查询当前进程内正在运行的原始包下载，返回副本避免页面修改服务状态。 */
export function queryActiveWorkshopDownloads(): WorkshopPackageDownloadActivity[] {
  return activeWorkshopDownloads.map((activity: WorkshopPackageDownloadActivity): WorkshopPackageDownloadActivity => ({
    workshopId: activity.workshopId,
    title: activity.title,
    taskId: activity.taskId,
    phase: activity.phase,
    phaseText: activity.phaseText,
    progress: activity.progress,
  }));
}

/** 服务器从 Steam 取回占前一半，传到本机占后一半，显示成一条不倒退的进度。 */
export function overallDownloadProgress(phase: WorkshopPackageDownloadPhase, progress: number): number {
  const share: number = Math.max(0, Math.min(100, Number.isFinite(progress) ? progress : 0));
  if (phase === 'transferring') { return Math.floor(50 + share / 2); }
  return phase === 'queued' || phase === 'downloading' || phase === 'packaging' ? Math.floor(share / 2) : Math.floor(share);
}

function publishDownloadActivity(
  workshopId: string,
  title: string,
  taskId: string,
  phase: WorkshopPackageDownloadPhase,
  progress: number,
): void {
  const normalizedProgress: number = overallDownloadProgress(phase, progress);
  const next: WorkshopPackageDownloadActivity = {
    workshopId: workshopId,
    title: title,
    taskId: taskId,
    phase: phase,
    phaseText: phase === 'queued'
      ? '排队中'
      : (phase === 'downloading'
        ? '下载中'
        : (phase === 'packaging'
          ? '打包中'
          : (phase === 'transferring' ? '接收资源中' : (phase === 'saving' ? '保存中' : '正在取消')))),
    progress: normalizedProgress,
  };
  let foundIndex: number = -1;
  for (let i: number = 0; i < activeWorkshopDownloads.length; i++) {
    if (activeWorkshopDownloads[i].workshopId === workshopId) {
      foundIndex = i;
      break;
    }
  }
  if (foundIndex >= 0) {
    activeWorkshopDownloads[foundIndex] = next;
  } else {
    activeWorkshopDownloads.push(next);
  }
  const version: number = AppStorage.get<number>(WORKSHOP_DOWNLOAD_ACTIVITY_VERSION) ?? 0;
  AppStorage.setOrCreate<number>(WORKSHOP_DOWNLOAD_ACTIVITY_VERSION, version + 1);
}

function clearDownloadActivity(workshopId: string): void {
  for (let i: number = activeWorkshopDownloads.length - 1; i >= 0; i--) {
    if (activeWorkshopDownloads[i].workshopId === workshopId) {
      activeWorkshopDownloads.splice(i, 1);
    }
  }
  const version: number = AppStorage.get<number>(WORKSHOP_DOWNLOAD_ACTIVITY_VERSION) ?? 0;
  AppStorage.setOrCreate<number>(WORKSHOP_DOWNLOAD_ACTIVITY_VERSION, version + 1);
}

/** 通知设置页和下载页重新读取原始包目录统计。 */
function notifyWorkshopPackageCacheChanged(): void {
  const version: number = AppStorage.get<number>(WORKSHOP_PACKAGE_CACHE_VERSION) ?? 0;
  AppStorage.setOrCreate<number>(WORKSHOP_PACKAGE_CACHE_VERSION, version + 1);
}

function removeCancellationRequest(workshopId: string): void {
  for (let i: number = cancelledWorkshopDownloads.length - 1; i >= 0; i--) {
    if (cancelledWorkshopDownloads[i] === workshopId) {
      cancelledWorkshopDownloads.splice(i, 1);
    }
  }
}

function consumeCancellationRequest(workshopId: string, taskId: string): boolean {
  if (taskId.length > 0 && confirmedCancelTaskIds.has(taskId)) {
    confirmedCancelTaskIds.delete(taskId);
    removeCancellationRequest(workshopId);
    return true;
  }
  return false;
}

/** 完整写入二进制缓冲，处理短写并显式维护文件偏移（CODEWALK #21）。 */
function writeBufferFully(fd: number, data: ArrayBuffer, offset: number = 0): void {
  const totalBytes: number = data.byteLength;
  let written: number = 0;
  while (written < totalBytes) {
    const chunk: ArrayBuffer = written === 0
      ? data
      : data.slice(written);
    const count: number = fileIo.writeSync(fd, chunk, { offset: offset + written });
    if (count <= 0 || count > chunk.byteLength) {
      throw new Error('文件写入中断');
    }
    written += count;
  }
}

/** 请求取消应用内的原始包下载；不会修改系统代理或其他应用的网络状态。 */
export async function cancelWorkshopPackage(workshopId: string): Promise<WorkshopPackageCancelResult> {
  const normalizedWorkshopId: string = workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(normalizedWorkshopId)) {
    return { ok: false, errorMessage: '缺少 Workshop ID' };
  }
  let taskId: string = '';
  let phase: WorkshopPackageDownloadPhase = 'queued';
  for (let i: number = 0; i < activeWorkshopDownloads.length; i++) {
    const activity: WorkshopPackageDownloadActivity = activeWorkshopDownloads[i];
    if (activity.workshopId === normalizedWorkshopId) {
      taskId = activity.taskId;
      phase = activity.phase;
      break;
    }
  }
  if (taskId.length === 0) {
    return { ok: false, errorMessage: '当前没有可取消的下载' };
  }
  if (phase === 'transferring') {
    const cancel: (() => void) | undefined = activePackageTransfers.get(taskId);
    if (cancel === undefined) { return { ok: false, errorMessage: '资源正在保存，暂时无法取消' }; }
    cancel();
    return { ok: true, errorMessage: '' };
  }
  if (phase === 'saving') {
    return { ok: false, errorMessage: '资源正在保存，暂时无法取消' };
  }
  if (phase === 'cancelling') {
    return { ok: false, errorMessage: '取消请求已提交，请等待当前任务收敛' };
  }
  const currentActivity: WorkshopPackageDownloadActivity | undefined =
    activeWorkshopDownloads.find((activity: WorkshopPackageDownloadActivity): boolean =>
      activity.workshopId === normalizedWorkshopId && activity.taskId === taskId);
  if (currentActivity !== undefined) {
    pendingCancelTaskIds.add(taskId);
    // 保留活动记录，直到后端确认且轮询真正退出；这样用户不会在旧任务
    // 尚未退出时启动同一 ID 的第二个任务并被旧任务误清理。
    publishDownloadActivity(
      normalizedWorkshopId,
      currentActivity.title,
      currentActivity.taskId,
      'cancelling',
      currentActivity.progress,
    );
  }
  try {
    await ApiClient.cancelDownloadTask(taskId);
    pendingCancelTaskIds.delete(taskId);
    confirmedCancelTaskIds.add(taskId);
    if (cancelledWorkshopDownloads.indexOf(normalizedWorkshopId) < 0) {
      cancelledWorkshopDownloads.push(normalizedWorkshopId);
    }
    return { ok: true, errorMessage: '' };
  } catch (_error) {
    pendingCancelTaskIds.delete(taskId);
    confirmedCancelTaskIds.delete(taskId);
    removeCancellationRequest(normalizedWorkshopId);
    const stillActive: boolean = activeWorkshopDownloads.some(
      (activity: WorkshopPackageDownloadActivity): boolean =>
        activity.workshopId === normalizedWorkshopId && activity.taskId === taskId,
    );
    if (currentActivity !== undefined && stillActive) {
      // 仅当同一 taskId 的轮询仍在运行才恢复活动阶段，避免把已退出任务复活成僵尸锁。
      publishDownloadActivity(
        normalizedWorkshopId,
        currentActivity.title,
        currentActivity.taskId,
        currentActivity.phase,
        currentActivity.progress,
      );
    }
    return { ok: false, errorMessage: '取消请求未确认，已恢复等待当前任务；请稍后重试' };
  }
}

function phaseForTask(status: DownloadTaskStatus): WorkshopPackageDownloadPhase {
  if (status === DownloadTaskStatus.QUEUED) {
    return 'queued';
  }
  if (status === DownloadTaskStatus.PACKAGING) {
    return 'packaging';
  }
  return 'downloading';
}

/** 返回某个 Workshop 预览图的应用沙箱缓存路径；失败时返回空字符串。 */
export async function getWorkshopPreviewCachePath(item: WallpaperItemDetail): Promise<string> {
  const normalizedWorkshopId: string = item.workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(normalizedWorkshopId) || item.previewUrl.length === 0) {
    return '';
  }
  const context: Context = getAppContext();
  const filePath: string = await findCachedWorkshopPreviewPath(
    normalizedWorkshopId,
    item.previewUrl,
    `${context.filesDir}/wallpapers`,
  );
  if (filePath.length === 0) {
    return '';
  }
  return await existsByPath(filePath) ? filePath : '';
}

/**
 * 在详情请求失败时按 Workshop ID 查找已经保存的公开预览图。
 * 该路径不依赖当前远程 previewUrl，允许详情页在离线状态继续显示本地副本。
 */
export async function getCachedWorkshopPreviewPathById(workshopId: string): Promise<string> {
  const normalizedWorkshopId: string = workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(normalizedWorkshopId)) {
    return '';
  }
  const context: Context = getAppContext();
  const directory: string = `${context.filesDir}/wallpapers`;
  const filePath: string = await findCachedWorkshopPreviewPath(
    normalizedWorkshopId,
    '',
    directory,
  );
  if (filePath.length === 0) {
    return '';
  }
  return await existsByPath(filePath) ? filePath : '';
}

/** 检查某个 Workshop 公开预览图是否已经保存到应用本地壁纸库。 */
export async function isWorkshopPreviewCached(item: WallpaperItemDetail): Promise<boolean> {
  return (await getWorkshopPreviewCachePath(item)).length > 0;
}

/** 下载公开预览图并登记到本地壁纸库。 */
export async function downloadWorkshopPreview(item: WallpaperItemDetail): Promise<WorkshopDownloadResult> {
  return await requestWorkshopPreview(item, false);
}

export async function loadWorkshopDisplayPreview(item: WallpaperItemDetail): Promise<WorkshopDownloadResult> {
  return await requestWorkshopPreview(item, true);
}

function requestWorkshopPreview(item: WallpaperItemDetail, displayOnly: boolean): Promise<WorkshopDownloadResult> {
  const id: string = item.workshopId.trim();
  const key: string = displayOnly ? `display:${id}` : `library:${id}`;
  const active: Promise<WorkshopDownloadResult> | undefined = inFlightPreviews.get(key);
  if (active !== undefined) { return active; }
  if (displayOnly && inFlightPreviews.size >= 6) {
    return Promise.resolve<WorkshopDownloadResult>(failure('预览请求较多，请稍后重试'));
  }
  const result: Promise<WorkshopDownloadResult> = downloadWorkshopPreviewFile(item, displayOnly).finally((): void => {
    inFlightPreviews.delete(key);
  });
  inFlightPreviews.set(key, result);
  return result;
}

async function downloadWorkshopPreviewFile(item: WallpaperItemDetail, displayOnly: boolean): Promise<WorkshopDownloadResult> {
  if (item.previewUrl.length === 0) {
    return failure('该条目没有可下载的公开预览图');
  }
  const normalizedWorkshopId: string = item.workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(normalizedWorkshopId)) {
    return failure('缺少 Workshop ID');
  }

  const context: Context = getAppContext();
  const directory: string = displayOnly ? workshopDisplayPreviewDirectory() : `${context.filesDir}/wallpapers`;
  // URL 经常是无后缀 CDN 地址；先用 URL 作为缓存探测兜底，收到响应后
  // 再按 Content-Type 选择最终扩展名，避免把 WebP/GIF 伪装成 JPEG。
  const fallbackExtension: string = extensionForUrl(item.previewUrl);
  let filePath: string = `${directory}/steam_${normalizedWorkshopId}${fallbackExtension}`;
  let tempFilePath: string = `${filePath}.part`;
  let fileName: string = `${item.title.length > 0 ? item.title : `Workshop 壁纸 ${item.workshopId}`}${fallbackExtension}`;

  try {
    fileIo.mkdirSync(directory);
  } catch (error) {
    const mkdirError: FileIoError = error as FileIoError;
    if (mkdirError.code !== 13900015) {
      return failure(mkdirError.message ?? '无法创建本地壁纸目录');
    }
  }

  let committedFile: boolean = false;
  try {
    const cachedPath: string = await findCachedWorkshopPreviewPath(
      normalizedWorkshopId,
      item.previewUrl,
      directory,
    );
    if (cachedPath.length > 0) {
      const cachedExtension: string = cachedPath.substring(cachedPath.lastIndexOf('.'));
      const cachedFileName: string = `${item.title.length > 0 ? item.title : `Workshop 壁纸 ${item.workshopId}`}${cachedExtension}`;
      try {
        // 文件移动成功但进程在写入 RDB 前退出时，缓存文件仍然可用；
        // 命中时补建索引，避免详情页显示“已保存”而下载页找不到它。
        if (!displayOnly) { await ensureWorkshopPreviewIndex(cachedPath, cachedFileName, normalizedWorkshopId); }
      } catch (_error) {
        return failure('预览图已存在，但本地索引无法恢复，请稍后重试');
      }
      return {
        ok: true,
        filePath: cachedPath,
        fileName: cachedFileName,
        bytes: 0,
        errorMessage: '',
        resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      };
    }

    const request: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await request.request(item.previewUrl, {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'image/jpeg,image/png,image/gif,image/webp,image/apng' },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
        maxLimit: displayOnly ? 16777216 : 52428800,
        usingProxy: ProxyHttpPolicy.proxyForUrl(item.previewUrl),
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        return failure(`预览图下载失败（HTTP ${response.responseCode}）`);
      }

      const imageData: ArrayBuffer = response.result as ArrayBuffer;
      if (imageData.byteLength === 0) {
        return failure('Steam 返回了空预览图');
      }

      const contentType: string = responseContentType(response.header);
      const normalizedContentType: string = contentType.toLowerCase().split(';')[0].trim();
      const sniffedContentType: string = sniffPreviewContentType(imageData);
      const effectiveContentType: string = normalizedContentType === 'image/apng' && sniffedContentType === 'image/png'
        ? normalizedContentType : sniffedContentType;
      if (effectiveContentType.length === 0) {
        return failure('Steam 返回了无法识别的预览图，请稍后重试或改用其他壁纸');
      }
      if (!isSupportedPreviewContentType(effectiveContentType)) {
        return failure('Steam 返回了暂不支持的预览格式，请稍后重试或改用其他壁纸');
      }
      const extension: string = extensionForContentType(effectiveContentType, fallbackExtension);
      filePath = `${directory}/steam_${normalizedWorkshopId}${extension}`;
      tempFilePath = `${filePath}.part`;
      fileName = `${item.title.length > 0 ? item.title : `Workshop 壁纸 ${item.workshopId}`}${extension}`;
      if (!displayOnly && await existsByPath(filePath) && previewFileHasImageHeader(filePath)) {
        return {
          ok: true,
          filePath: filePath,
          fileName: fileName,
          bytes: 0,
          errorMessage: '',
          resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
        };
      }

      if (!displayOnly) { await ensureLocalWallpaperCapacity(imageData.byteLength); }
      requireLocalWallpaperDiskSpace(imageData.byteLength, context);
      const target: fileIo.File = fileIo.openSync(
        tempFilePath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
      );
      try {
        writeBufferFully(target.fd, imageData);
      } finally {
        fileIo.closeSync(target);
      }
      if (displayOnly) { ensureDisplayPreviewCapacity(directory, imageData.byteLength); }
      fileIo.renameSync(tempFilePath, filePath);
      committedFile = true;

      if (!displayOnly) { await ensureWorkshopPreviewIndex(filePath, fileName, normalizedWorkshopId); }
      hilog.info(DOMAIN, TAG, 'Cached Workshop preview');
      return {
        ok: true,
        filePath: filePath,
        fileName: fileName,
        bytes: imageData.byteLength,
        errorMessage: '',
        resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      };
    } finally {
      request.destroy();
    }
  } catch (error) {
    const downloadError: FileIoError = error as FileIoError;
    try {
      await fileIo.unlink(tempFilePath);
    } catch (_cleanupError) {
      // 保留原始错误。
    }
    if (committedFile) {
      try {
        await fileIo.unlink(filePath);
      } catch (_cleanupError) {
        // 目标文件不存在或已经被清理时忽略。
      }
    }
    return failure(downloadError.message ?? '无法保存 Workshop 预览图');
  }
}

/**
 * 通过可选后端获取 DepotDownloader 生成的原始 Workshop zip。
 * zip 保存在独立目录，不会伪装成可直接预览的壁纸记录。
 */
export async function downloadWorkshopPackage(
  workshopId: string,
  title: string,
  onProgress?: (progress: number) => void,
): Promise<WorkshopPackageDownloadResult> {
  const normalizedWorkshopId: string = workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(normalizedWorkshopId)) {
    return packageFailure('缺少 Workshop ID');
  }

  // 在第一个 await 之前同步占位，杜绝快速连点在 config/校验间隙创建重复任务。
  if (inFlightWorkshopDownloads.has(normalizedWorkshopId) ||
    activeWorkshopDownloads.some((activity: WorkshopPackageDownloadActivity): boolean =>
      activity.workshopId === normalizedWorkshopId)) {
    return packageFailure('该资源正在下载，请前往“下载”页查看进度');
  }
  inFlightWorkshopDownloads.add(normalizedWorkshopId);
  let taskIdForCleanup: string = '';
  try {
    // 下载操作保持幂等：已有完整缓存时不重复消耗后端任务和网络流量。
    const cachedFilePath: string = `${packageDirectory()}/${normalizedWorkshopId}.zip`;
    try {
      const cachedStat: fileIo.Stat = fileIo.statSync(cachedFilePath);
      if (cachedStat.size > 0 && await isValidWorkshopPackage(cachedFilePath)) {
        upsertPackageMetadata(normalizedWorkshopId, title, cachedStat.size);
        if (onProgress) {
          onProgress(100);
        }
        return {
          ok: true,
          filePath: cachedFilePath,
          fileName: title.length > 0 ? `${title}.zip` : `${normalizedWorkshopId}.zip`,
          bytes: cachedStat.size,
          progress: 100,
          errorMessage: '',
          resourceSource: WallpaperResourceSource.ORIGINAL_PACKAGE,
        };
      }
    } catch (_error) {
      // 缓存不存在或无法读取时继续走后端下载流程。
    }

    removeCancellationRequest(normalizedWorkshopId);

    let task: DownloadTask;
    let activityStarted: boolean = false;
    let downloadTimeoutSeconds: number = DEFAULT_DOWNLOAD_TIMEOUT_SECONDS;
    try {
      const config = await ApiClient.config(normalizedWorkshopId);
      if (!config.downloadEnabled) {
        return packageFailure('原始资源下载服务尚未开启；当前仍可保存公开预览图，请稍后重新检查。');
      }
      if (!config.downloaderAvailable && !config.cachedPackageAvailable) {
        return packageFailure('原始资源下载器未配置或不可执行；当前仍可保存公开预览图，请稍后重新检查。');
      }
      if (Number.isFinite(config.downloadTimeoutSeconds) && config.downloadTimeoutSeconds > 0) {
        downloadTimeoutSeconds = config.downloadTimeoutSeconds;
      }
      task = await ApiClient.createDownloadTask(normalizedWorkshopId);
    } catch (error) {
      return packageFailure(downloadErrorMessage(error, '无法创建原始资源下载任务'));
    }
    taskIdForCleanup = task.taskId;
    publishDownloadActivity(
      normalizedWorkshopId,
      title,
      task.taskId,
      phaseForTask(task.status),
      task.progress,
    );
    activityStarted = true;

    const clientTimeoutMs: number = clientDownloadTimeoutMs(downloadTimeoutSeconds);
    const deadline: number = Date.now() + clientTimeoutMs;
    let consecutivePollErrors: number = 0;
    while (task.status === DownloadTaskStatus.QUEUED ||
      task.status === DownloadTaskStatus.DOWNLOADING ||
      task.status === DownloadTaskStatus.PACKAGING) {
      if (consumeCancellationRequest(normalizedWorkshopId, task.taskId)) {
        clearDownloadActivity(normalizedWorkshopId);
        return packageFailure('已取消原始资源下载');
      }
      const nextPhase: WorkshopPackageDownloadPhase = pendingCancelTaskIds.has(task.taskId)
        ? 'cancelling'
        : phaseForTask(task.status);
      publishDownloadActivity(
        normalizedWorkshopId,
        title,
        task.taskId,
        nextPhase,
        task.progress,
      );
      if (onProgress) {
        onProgress(overallDownloadProgress('downloading', task.progress));
      }
      if (Date.now() >= deadline) {
        try {
          await ApiClient.cancelDownloadTask(task.taskId);
        } catch (_cancelError) {
          // 超时仍返回明确的本地状态，取消失败不覆盖原始结果。
        }
        clearDownloadActivity(normalizedWorkshopId);
        return packageFailure('原始资源下载超时，请稍后重试');
      }
      await delay(1200);
      if (consumeCancellationRequest(normalizedWorkshopId, task.taskId)) {
        clearDownloadActivity(normalizedWorkshopId);
        return packageFailure('已取消原始资源下载');
      }
      try {
        task = await ApiClient.downloadTaskStatus(task.taskId);
        consecutivePollErrors = 0;
      } catch (error) {
        const retryablePollError: boolean = error instanceof ApiClientException
          ? error.retryable
          : true;
        if (retryablePollError &&
          consecutivePollErrors < MAX_CONSECUTIVE_POLL_ERRORS &&
          Date.now() < deadline) {
          consecutivePollErrors += 1;
          hilog.warn(DOMAIN, TAG,
            `Download status poll failed transiently, retry=${consecutivePollErrors}`);
          await delay(consecutivePollErrors * 1000);
          continue;
        }
        clearDownloadActivity(normalizedWorkshopId);
        return packageFailure(downloadErrorMessage(error, '无法读取下载进度'));
      }
    }

    if (task.status !== DownloadTaskStatus.READY || task.downloadUrl.length === 0) {
      clearDownloadActivity(normalizedWorkshopId);
      return packageFailure(workshopTaskErrorMessage(task.error, `下载任务状态为 ${task.status}`));
    }

    if (consumeCancellationRequest(normalizedWorkshopId, task.taskId)) {
      clearDownloadActivity(normalizedWorkshopId);
      return packageFailure('已取消原始资源下载');
    }

    const directory: string = packageDirectory();
    const fileName: string = `${normalizedWorkshopId}.zip`;
    const filePath: string = `${directory}/${fileName}`;
    const tempFilePath: string = `${filePath}.part`;
    let committedPackageFile: boolean = false;
    try {
      try {
        fileIo.mkdirSync(directory);
      } catch (error) {
        const mkdirError: FileIoError = error as FileIoError;
        if (mkdirError.code !== 13900015) {
          clearDownloadActivity(normalizedWorkshopId);
          return packageFailure(mkdirError.message ?? '无法创建原始资源目录');
        }
      }
      const target: fileIo.File = fileIo.openSync(
        tempFilePath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
      );
      let transferBytes: number;
      let displayedProgress: number = 0;
      const space: DeviceSpaceSlot = new DeviceSpaceSlot();
      publishDownloadActivity(normalizedWorkshopId, title, task.taskId, 'transferring', 0);
      try {
        transferBytes = await ApiClient.streamDownload(task.downloadUrl, PACKAGE_CACHE_LIMIT_BYTES, clientTimeoutMs,
          (chunk: ArrayBuffer, offset: number, total: number): void => {
            if (total === 0) { requireLocalWallpaperDiskSpace(chunk.byteLength); }
            writeBufferFully(target.fd, chunk, offset);
            const progress: number = total > 0 ? Math.floor((offset + chunk.byteLength) * 100 / total) : 0;
            if (displayedProgress !== progress) {
              displayedProgress = progress;
              publishDownloadActivity(normalizedWorkshopId, title, task.taskId, 'transferring', progress);
              if (onProgress !== undefined) { onProgress(overallDownloadProgress('transferring', progress)); }
            }
          }, (total: number): void => {
            space.release();
            space.hold(claimLocalWallpaperDiskSpace(total, (): number => fileIo.statSync(target.fd).size));
          },
          (cancel: (() => void) | null): void => {
            if (cancel === null) { activePackageTransfers.delete(task.taskId); }
            else { activePackageTransfers.set(task.taskId, cancel); }
          });
        fileIo.fsyncSync(target.fd);
      } finally {
        space.release();
        fileIo.closeSync(target);
      }
      publishDownloadActivity(normalizedWorkshopId, title, task.taskId, 'saving', 100);
      if (!await isValidWorkshopPackage(tempFilePath)) {
        throw new Error('后端返回的资源不是有效 Workshop zip');
      }
      await ensurePackageCacheCapacity(directory, filePath, transferBytes);
      fileIo.moveFileSync(tempFilePath, filePath, 0);
      committedPackageFile = true;
      upsertPackageMetadata(normalizedWorkshopId, title, transferBytes);
      notifyWorkshopPackageCacheChanged();
      if (onProgress) {
        onProgress(100);
      }
      clearDownloadActivity(normalizedWorkshopId);
      hilog.info(DOMAIN, TAG, 'Saved Workshop package');
      return {
        ok: true,
        filePath: filePath,
        fileName: title.length > 0 ? `${title}.zip` : fileName,
        bytes: transferBytes,
        progress: 100,
        errorMessage: '',
        resourceSource: WallpaperResourceSource.ORIGINAL_PACKAGE,
      };
    } catch (error) {
      if (activityStarted) {
        clearDownloadActivity(normalizedWorkshopId);
      }
      try {
        await fileIo.unlink(tempFilePath);
      } catch (_cleanupError) {
        // 保留原始错误。
      }
      if (committedPackageFile) {
        try {
          await fileIo.unlink(filePath);
        } catch (_cleanupError) {
          // 目标文件不存在或已经被清理时忽略。
        }
      }
      return packageFailure(downloadErrorMessage(error, '无法保存原始资源'));
    }
  } finally {
    inFlightWorkshopDownloads.delete(normalizedWorkshopId);
    if (taskIdForCleanup.length > 0) {
      pendingCancelTaskIds.delete(taskIdForCleanup);
      confirmedCancelTaskIds.delete(taskIdForCleanup);
    }
  }
}

/** 使用系统 zip 校验读取缓存文件，避免把 HTML/错误页误登记为可导入资源。 */
async function isValidWorkshopPackage(filePath: string): Promise<boolean> {
  try {
    const originalSize: number = await zlib.getOriginalSize(filePath);
    return Number.isFinite(originalSize) && originalSize > 0;
  } catch (_error) {
    return false;
  }
}

/**
 * 查询应用沙箱内已经保存的原始 Workshop 包。
 *
 * 目录只由本服务写入，仍然只接受数字 Workshop ID 的 zip 文件；不读取包内容，
 * 也不把 zip 伪装成本地可预览壁纸。
 */
export async function queryCachedWorkshopPackages(): Promise<WorkshopPackageRecord[]> {
  const directory: string = packageDirectory();
  await cleanupStalePackageParts(directory);
  const records: WorkshopPackageRecord[] = [];
  let removedInvalidPackage: boolean = false;
  let names: string[];
  try {
    names = fileIo.listFileSync(directory);
  } catch (_error) {
    return records;
  }

  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i];
    if (!name.toLowerCase().endsWith('.zip')) {
      continue;
    }
    const workshopId: string = name.substring(0, name.length - 4);
    if (!/^\d+$/.test(workshopId)) {
      continue;
    }
    const filePath: string = `${directory}/${name}`;
    try {
      if (!await isValidWorkshopPackage(filePath)) {
        try {
          await fileIo.unlink(filePath);
          removePackageMetadata(workshopId);
          removedInvalidPackage = true;
        } catch (_cleanupError) {
          // 无效包清理失败时不把它伪装成可用缓存，下一次查询继续重试清理。
        }
        continue;
      }
      const stat: fileIo.Stat = fileIo.statSync(filePath);
      const modifiedAtMs: number = stat.mtime * 1000;
      const metadata: WorkshopPackageMetadata | null = packageMetadataFor(workshopId);
      records.push({
        workshopId: workshopId,
        filePath: filePath,
        fileName: name,
        bytes: Math.max(0, stat.size),
        modifiedAt: modifiedAtMs,
        titleHint: metadata?.titleHint ?? `Workshop 壁纸 ${workshopId}`,
        validation: metadata?.validation ?? 'zip-structure',
        status: metadata?.status ?? 'ready',
        downloadedAt: metadata !== null && metadata.downloadedAt > 0 ? metadata.downloadedAt : modifiedAtMs,
        lastAccessedAt: metadata !== null && metadata.lastAccessedAt > 0 ? metadata.lastAccessedAt : modifiedAtMs,
        resourceSource: WallpaperResourceSource.ORIGINAL_PACKAGE,
      });
    } catch (_error) {
      // 并发清理或损坏条目不阻止其余缓存展示。
    }
  }

  if (removedInvalidPackage) {
    notifyWorkshopPackageCacheChanged();
  }

  records.sort((left: WorkshopPackageRecord, right: WorkshopPackageRecord): number => {
    return right.modifiedAt - left.modifiedAt;
  });
  return records;
}

/**
 * 将已缓存的 Workshop zip 安全解包到应用壁纸目录，并登记一个可预览主文件。
 *
 * 解包总大小受本地壁纸缓存上限约束；zlib API 负责拒绝 ../ 路径，客户端仍会
 * 再次检查相对路径和应用目录边界。Scene/Web 的依赖文件留在同一私有目录，
 * 但数据库只登记按项目清单解析出的入口文件（视频、HTML 或场景 JSON），project.json 本身不作为入口，
 * 也不把 zip 伪装成一张壁纸。
 */
export async function extractWorkshopPackage(
  item: WorkshopPackageRecord,
): Promise<WorkshopPackageExtractResult> {
  const workshopId: string = item.workshopId.trim();
  if (!WORKSHOP_ID_PATTERN.test(workshopId)) {
    return extractFailure('缺少 Workshop ID');
  }
  const packagePath: string = `${packageDirectory()}/${workshopId}.zip`;
  if (item.filePath !== packagePath) {
    return extractFailure('原始资源包路径无效，请重新下载');
  }

  const context: Context = getAppContext();
  const wallpaperDirectory: string = `${context.filesDir}/wallpapers`;
  const committedDirectory: string = `${wallpaperDirectory}/workshop_${workshopId}`;
  try {
    fileIo.statSync(packagePath);
  } catch (_error) {
    return extractFailure('原始资源包不存在，请重新下载');
  }

  try {
    const existing: ExtractedMainResolution = resolveExtractedMainFile(committedDirectory);
    if (existing.file !== null) {
      await ensureExtractedMainIndex(existing.file, workshopId, existing.file.storageBytes);
      touchPackageMetadata(workshopId);
      return extractSuccess(existing.file);
    }
  } catch (_error) {
    // 目录可能是上次中断留下的半成品，下面会安全清理后重新解包。
  }

  let expandedBytes: number;
  try {
    expandedBytes = await zlib.getOriginalSize(packagePath);
  } catch (_error) {
    return extractFailure('原始资源包损坏，无法读取解包大小');
  }
  if (!Number.isSafeInteger(expandedBytes) || expandedBytes <= 0) {
    return extractFailure('原始资源包为空，无法导入本地库');
  }
  if (expandedBytes > getLocalWallpaperLimitBytes()) {
    return extractFailure(`解包内容超过本地壁纸缓存上限（${formatLocalWallpaperLimit(getLocalWallpaperLimitBytes())}），可在下载页扩容`);
  }
  // 先解包到本次独占的暂存目录；只有暂存内容解析出可用入口后才替换正式目录。
  // 解包或入口解析失败时只删除暂存目录：原包、已有解包目录和旧记录保持原样（计划第05节第12条）。
  if (activeWorkshopExtractions.has(workshopId)) {
    return extractFailure('该原始资源包正在导入本地库，请稍候');
  }
  activeWorkshopExtractions.add(workshopId);
  let extractionDirectory: string = '';
  let claim: DeviceSpaceClaim | null = null;
  try {
    await ensureLocalWallpaperCapacity(expandedBytes);
    claim = claimLocalWallpaperDiskSpace(expandedBytes, (): number => writtenTreeBytes(extractionDirectory), context);
    ensureDirectory(wallpaperDirectory);
    await cleanupWorkshopStaging(wallpaperDirectory, workshopId, committedDirectory);
    workshopStagingSequence = (workshopStagingSequence + 1) % 1000000;
    extractionDirectory =
      `${wallpaperDirectory}/.staging_workshop_${workshopId}_${Date.now()}_${workshopStagingSequence}`;
    ensureDirectory(extractionDirectory);
    await zlib.decompressFile(packagePath, extractionDirectory, {
      pathSeparatorStrategy: zlib.PathSeparatorStrategy.PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH,
    });

    claim.release();
    const staged: ExtractedMainResolution = resolveExtractedMainFile(extractionDirectory);
    if (staged.file === null) {
      throw new Error(staged.reason);
    }
    await replaceDirectory(extractionDirectory, committedDirectory, wallpaperDirectory, workshopId);
    extractionDirectory = '';

    const resolved: ExtractedMainResolution = resolveExtractedMainFile(committedDirectory);
    const mainFile: ExtractedMainFile | null = resolved.file;
    if (mainFile === null) {
      throw new Error(resolved.reason);
    }
    await ensureExtractedMainIndex(mainFile, workshopId, Math.max(expandedBytes, mainFile.storageBytes));
    touchPackageMetadata(workshopId);
    hilog.info(DOMAIN, TAG, 'Imported Workshop package into local library');
    return extractSuccess(mainFile);
  } catch (error) {
    if (extractionDirectory.length > 0) {
      try {
        await fileIo.rmdir(extractionDirectory);
      } catch (_cleanupError) {
        // 保留主错误；只清理本次暂存目录，不触碰正式解包目录。
      }
    }
    const extractError: FileIoError = error as FileIoError;
    return extractFailure(extractError.message ?? '原始资源包无法导入本地库');
  } finally {
    claim?.release();
    activeWorkshopExtractions.delete(workshopId);
  }
}

/**
 * 从系统文件选择器导入一个本地 Workshop zip。
 *
 * 本地 zip 只在应用沙箱内短暂落盘，验证后解包到受控的 wallpapers 子目录；
 * 主入口沿用调用方的导入来源；Web/Scene 的同包依赖继续保存在解包目录内。
 */
export async function importPickedWorkshopPackage(
  uri: string,
  fileName: string,
  resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT,
): Promise<WorkshopPackageExtractResult> {
  const sourceUri: string = uri.trim();
  const normalizedName: string = fileName.trim().toLowerCase();
  if (sourceUri.length === 0 || !normalizedName.endsWith('.zip')) {
    return extractFailure('请选择有效的 Workshop zip 文件');
  }

  const context: Context = getAppContext();
  const temporaryDirectory: string = `${context.filesDir}/workshop_imports`;
  const wallpaperDirectory: string = `${context.filesDir}/wallpapers`;
  const cacheManaged: boolean = resourceSource !== WallpaperResourceSource.LOCAL_IMPORT;
  localPackageImportSequence = (localPackageImportSequence + 1) % 1000000;
  const importId: string = `${Date.now()}_${localPackageImportSequence}`;
  let sourceFile: fileIo.File | null = null;
  let temporaryFile: fileIo.File | null = null;
  let temporaryPath: string = '';
  let extractionDirectory: string = '';
  let claim: DeviceSpaceClaim | null = null;
  try {
    sourceFile = fileIo.openSync(sourceUri, fileIo.OpenMode.READ_ONLY);
    const sourceStat: fileIo.Stat = fileIo.statSync(sourceFile.fd);
    if (!Number.isSafeInteger(sourceStat.size) || sourceStat.size <= 0) {
      throw new Error('本地 Workshop zip 为空');
    }
    if (cacheManaged && sourceStat.size > PACKAGE_CACHE_LIMIT_BYTES) {
      throw new Error('本地 Workshop zip 超过应用包缓存上限（1 GB）');
    }

    claim = claimLocalWallpaperDiskSpace(sourceStat.size,
      (): number => temporaryFile === null ? 0 : fileIo.statSync(temporaryFile.fd).size, context);
    ensureDirectory(temporaryDirectory);
    await cleanupLocalPackageTemps(temporaryDirectory);
    temporaryPath = `${temporaryDirectory}/local_${importId}.zip.part`;
    temporaryFile = fileIo.openSync(
      temporaryPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY,
    );
    await fileIo.copyFile(sourceFile.fd, temporaryFile.fd);
    if (fileIo.statSync(temporaryFile.fd).size !== sourceStat.size) {
      throw new Error('导入文件没有完整复制，请重试');
    }
    fileIo.closeSync(temporaryFile);
    temporaryFile = null;
    claim.release();
    const packagePath: string = temporaryPath;
    if (!await isValidWorkshopPackage(packagePath)) {
      throw new Error('本地 Workshop zip 不是有效压缩包');
    }
    const expandedBytes: number = await zlib.getOriginalSize(packagePath);
    if (!Number.isSafeInteger(expandedBytes) || expandedBytes <= 0) {
      throw new Error('本地 Workshop zip 为空，无法导入本地库');
    }
    if (cacheManaged && expandedBytes > getLocalWallpaperLimitBytes()) {
      throw new Error(`本地 Workshop zip 解包内容超过本地缓存上限（${formatLocalWallpaperLimit(getLocalWallpaperLimitBytes())}），可在下载页扩容`);
    }

    if (cacheManaged) {
      await ensureLocalWallpaperCapacity(expandedBytes);
    }
    claim = claimLocalWallpaperDiskSpace(expandedBytes, (): number => writtenTreeBytes(extractionDirectory), context);
    ensureDirectory(wallpaperDirectory);
    extractionDirectory = `${wallpaperDirectory}/local_package_${importId}`;
    ensureDirectory(extractionDirectory);
    await zlib.decompressFile(packagePath, extractionDirectory, {
      pathSeparatorStrategy: zlib.PathSeparatorStrategy.PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH,
    });

    claim.release();
    const resolved: ExtractedMainResolution = resolveExtractedMainFile(extractionDirectory);
    const mainFile: ExtractedMainFile | null = resolved.file;
    if (mainFile === null) {
      throw new Error(resolved.reason);
    }
    const libraryId: number = await ensureLocalExtractedMainIndex(
      mainFile, Math.max(expandedBytes, mainFile.storageBytes), resourceSource);
    if (libraryId < 1) { throw new Error('无法写入本地壁纸索引'); }
    hilog.info(DOMAIN, TAG, 'Imported local Workshop package into local library');
    return extractSuccess(mainFile, resourceSource, libraryId);
  } catch (error) {
    if (extractionDirectory.length > 0) {
      try {
        await fileIo.rmdir(extractionDirectory);
      } catch (_cleanupError) {
        // 保留主错误；清理失败不会越界删除其它应用文件。
      }
    }
    const importError: FileIoError = error as FileIoError;
    return extractFailure(importError.message ?? '本地 Workshop zip 无法导入');
  } finally {
    claim?.release();
    if (temporaryFile !== null) {
      try {
        fileIo.closeSync(temporaryFile);
      } catch (_closeError) {
        // 继续清理临时文件。
      }
    }
    if (sourceFile !== null) {
      try {
        fileIo.closeSync(sourceFile);
      } catch (_closeError) {
        // 关闭失败不改变已经返回的导入结果。
      }
    }
    if (temporaryPath.length > 0) {
      try {
        await fileIo.unlink(temporaryPath);
      } catch (_cleanupError) {
        // 临时文件可能已被系统清理，下一次导入仍会再次检查。
      }
    }
  }
}

interface ExtractedMainFile {
  filePath: string;
  fileName: string;
  wallpaperType: WallpaperType;
  bytes: number;
  /** 主文件所在解包目录的总文件大小，包含 Web/Scene 依赖。 */
  storageBytes: number;
  /** 类型来源：declared / inspected / legacy-fallback，写入本地库用于重识别与诊断。 */
  typeSource: string;
  /** 兼容状态；能返回的主文件为 ready 或 readyWithLimitations（Scene 基础预览）。 */
  compatStatus: string;
  /** 主文件所属的包目录（解包根）；登记时用于把同包旧记录就地改路由。 */
  packageDirectory: string;
  /** 作者预览图；没有时为空，由列表显示类型占位。 */
  previewPath: string;
}

/** 解包目录的主文件解析结果：file 为空时 reason 为面向用户的原因。 */
interface ExtractedMainResolution {
  file: ExtractedMainFile | null;
  reason: string;
}

function ensureDirectory(path: string): void {
  try {
    fileIo.mkdirSync(path);
  } catch (error) {
    const mkdirError: FileIoError = error as FileIoError;
    if (mkdirError.code !== 13900015) {
      throw new Error(mkdirError.message ?? '无法创建 Workshop 解包目录');
    }
  }
}

/**
 * 解析解包目录的主文件：先列出包内真实文件，再按项目清单（或无清单时的旧式回退）选入口，
 * 并读取入口实际内容（场景结构、视频文件头）。不再把 project.json 当作 Scene 或按“排名第一”碰运气；
 * 入口不可用时返回原因，不登记错误类型。Scene 只有基础预览，状态为 readyWithLimitations。
 */
function resolveExtractedMainFile(directory: string): ExtractedMainResolution {
  const unavailable: string = '原始资源包内没有可预览的图片、视频、Web 或 Scene 主文件';
  const listing: PackageFileListing = listPackageFiles(directory);
  if (listing.paths.length === 0) {
    return { file: null, reason: unavailable };
  }
  let resolution: ProjectEntryResolution;
  try {
    resolution = resolvePackageEntry(listing.paths, (manifestPath: string): string => {
      return readProjectManifestText(`${directory}/${manifestPath}`);
    }, createDirectoryInspector(directory));
  } catch (_error) {
    return { file: null, reason: '项目清单无法读取，请重新下载或重新导入' };
  }
  if (!isPlayableCompatStatus(resolution.status) || resolution.entryPath.length === 0) {
    return { file: null, reason: resolution.reason.length > 0 ? resolution.reason : unavailable };
  }
  const filePath: string = `${directory}/${resolution.entryPath}`;
  let bytes: number;
  try {
    bytes = Math.max(0, fileIo.statSync(filePath).size);
  } catch (_error) {
    return { file: null, reason: `声明的入口文件无法读取：${resolution.entryPath}` };
  }
  const entryName: string = resolution.entryPath.substring(resolution.entryPath.lastIndexOf('/') + 1);
  // 场景与网页的入口都叫 scene.pkg / index.html，用清单标题和作者预览图才能在库里认出来。
  const described: boolean = resolution.kind === 'scene' || resolution.kind === 'web';
  const meta: MpkgManifestMeta = readMpkgManifestMeta(described ? listing.paths : [], createDirectoryInspector(directory));
  return {
    file: {
      filePath: filePath,
      fileName: meta.title.length > 0 ? displayNameFor(meta.title, entryName, entryName.substring(entryName.lastIndexOf('.'))) : entryName,
      wallpaperType: projectKindToWallpaperType(resolution.kind),
      bytes: bytes,
      storageBytes: listing.storageBytes,
      typeSource: resolution.typeSource,
      compatStatus: resolution.status,
      packageDirectory: directory,
      previewPath: meta.previewEntry.length > 0 ? `${directory}/${meta.previewEntry}` : '',
    },
    reason: '',
  };
}

/**
 * 清理本 Workshop ID 上次中断留下的暂存/备份目录（只匹配本服务生成的点前缀名）。
 * 正式目录缺失而备份仍在时（替换中途被杀），先把备份还原为正式目录，而不是删掉旧内容。
 */
async function cleanupWorkshopStaging(parent: string, workshopId: string, committedDirectory: string): Promise<void> {
  let names: string[];
  try {
    names = fileIo.listFileSync(parent);
  } catch (_error) {
    return;
  }
  const stagingPrefix: string = `.staging_workshop_${workshopId}_`;
  const replacedPrefix: string = `.replaced_workshop_${workshopId}_`;
  let committedExists: boolean = pathExists(committedDirectory);
  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i];
    if (!name.startsWith(stagingPrefix) && !name.startsWith(replacedPrefix)) {
      continue;
    }
    if (name.startsWith(replacedPrefix) && !committedExists) {
      try {
        await fileIo.rename(`${parent}/${name}`, committedDirectory);
        committedExists = true;
        continue;
      } catch (_restoreError) {
        // 还原失败时按普通残留清理；原包仍在，可以重新解包。
      }
    }
    try {
      await fileIo.rmdir(`${parent}/${name}`);
    } catch (_cleanupError) {
      // 清理失败不阻止本次解包，下次再试。
    }
  }
}

function pathExists(path: string): boolean {
  try {
    fileIo.statSync(path);
    return true;
  } catch (_error) {
    return false;
  }
}

/**
 * 用已验证的暂存目录替换正式解包目录：旧目录先改名为备份，暂存目录改名到位后再删除备份；
 * 改名失败时还原备份并抛出，旧目录与引用它的记录不受影响。
 */
async function replaceDirectory(
  staging: string,
  target: string,
  parent: string,
  workshopId: string,
): Promise<void> {
  let backup: string = '';
  if (pathExists(target)) {
    backup = `${parent}/.replaced_workshop_${workshopId}_${Date.now()}`;
    await fileIo.rename(target, backup);
  }
  try {
    await fileIo.rename(staging, target);
  } catch (error) {
    if (backup.length > 0) {
      try {
        await fileIo.rename(backup, target);
      } catch (_restoreError) {
        // 还原失败时备份保留，下次解包前 cleanupWorkshopStaging 会优先还原。
      }
    }
    throw error as Error;
  }
  if (backup.length > 0) {
    try {
      await fileIo.rmdir(backup);
    } catch (_cleanupError) {
      // 备份清理失败不影响新内容；下次解包前再清理。
    }
  }
}

async function ensureExtractedMainIndex(
  mainFile: ExtractedMainFile,
  workshopId: string,
  storageBytes: number,
): Promise<void> {
  // 同一包目录内若已有不可用的旧记录（如迁移后标为 unknown 的 project.json），就地改路由而不是新增重复作品。
  await upsertPackageEntryRecord({
    fileName: mainFile.fileName,
    filePath: mainFile.filePath,
    fileSizeBytes: Math.max(mainFile.bytes, storageBytes),
    wallpaperType: mainFile.wallpaperType,
    tags: `steam:${workshopId}`,
    resourceSource: WallpaperResourceSource.EXTRACTED_PACKAGE,
    compatStatus: mainFile.compatStatus,
    typeSource: mainFile.typeSource,
    previewPath: mainFile.previewPath.length > 0 ? mainFile.previewPath : undefined,
  }, mainFile.packageDirectory);
}

async function ensureLocalExtractedMainIndex(
  mainFile: ExtractedMainFile,
  storageBytes: number,
  resourceSource: WallpaperResourceSource,
): Promise<number> {
  return await upsertPackageEntryRecord({
    fileName: mainFile.fileName,
    filePath: mainFile.filePath,
    fileSizeBytes: Math.max(mainFile.bytes, storageBytes),
    wallpaperType: mainFile.wallpaperType,
    tags: 'local-workshop-package',
    resourceSource,
    compatStatus: mainFile.compatStatus,
    typeSource: mainFile.typeSource,
    previewPath: mainFile.previewPath.length > 0 ? mainFile.previewPath : undefined,
  }, mainFile.packageDirectory);
}

function extractSuccess(
  mainFile: ExtractedMainFile,
  resourceSource: WallpaperResourceSource = WallpaperResourceSource.EXTRACTED_PACKAGE,
  libraryId?: number,
): WorkshopPackageExtractResult {
  return {
    ok: true,
    libraryId,
    filePath: mainFile.filePath,
    fileName: mainFile.fileName,
    wallpaperType: mainFile.wallpaperType,
    bytes: mainFile.bytes,
    errorMessage: '',
    resourceSource: resourceSource,
  };
}

function extractFailure(errorMessage: string): WorkshopPackageExtractResult {
  return {
    ok: false,
    filePath: '',
    fileName: '',
    wallpaperType: null,
    bytes: 0,
    errorMessage: errorMessage,
    resourceSource: WallpaperResourceSource.ORIGINAL_PACKAGE,
  };
}

/** 删除一个已缓存的原始包，只允许删除本服务目录内的数字 Workshop ID。 */
export async function deleteCachedWorkshopPackage(workshopId: string): Promise<boolean> {
  if (!/^\d+$/.test(workshopId)) {
    return false;
  }
  const filePath: string = `${packageDirectory()}/${workshopId}.zip`;
  try {
    fileIo.statSync(filePath);
    await fileIo.unlink(filePath);
    removePackageMetadata(workshopId);
    notifyWorkshopPackageCacheChanged();
    return true;
  } catch (_error) {
    return false;
  }
}

/**
 * 清空已完成的原始 Workshop zip 缓存。
 *
 * 只遍历本服务登记的数字 Workshop ID 文件，不触碰 wallpapers 目录中的
 * 已导入壁纸，也不取消进程内正在进行的下载任务。
 */
export async function clearCachedWorkshopPackages(): Promise<number> {
  const records: WorkshopPackageRecord[] = await queryCachedWorkshopPackages();
  let deletedCount: number = 0;
  for (let i: number = 0; i < records.length; i++) {
    if (await deleteCachedWorkshopPackage(records[i].workshopId)) {
      deletedCount++;
    }
  }
  return deletedCount;
}

function packageDirectory(): string {
  const context: Context = getAppContext();
  return `${context.filesDir}/workshop_packages`;
}

interface PackageCacheCandidate {
  workshopId: string;
  path: string;
  size: number;
  modifiedAt: number;
}

/** 为新的原始包腾出空间，避免 Workshop 内容在应用目录中无限增长。 */
async function ensurePackageCacheCapacity(
  directory: string,
  currentPath: string,
  requiredBytes: number,
): Promise<void> {
  await cleanupStalePackageParts(directory);
  if (requiredBytes > PACKAGE_CACHE_LIMIT_BYTES) {
    throw new Error('原始资源超过应用包缓存上限（1 GB）');
  }

  const candidates: PackageCacheCandidate[] = [];
  let usedBytes: number = 0;
  const names: string[] = fileIo.listFileSync(directory);
  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i];
    if (!name.toLowerCase().endsWith('.zip')) {
      continue;
    }
    const path: string = `${directory}/${name}`;
    if (path === currentPath) {
      // 目标文件会被原子覆盖，旧大小不应再次计入预算。
      continue;
    }
    const candidateWorkshopId: string = name.substring(0, name.length - 4);
    try {
      const stat: fileIo.Stat = fileIo.statSync(path);
      const size: number = Math.max(0, stat.size);
      usedBytes += size;
      candidates.push({
        workshopId: candidateWorkshopId,
        path: path,
        size: size,
        modifiedAt: stat.mtime * 1000,
      });
    } catch (_error) {
      // 并发删除或损坏条目不阻止新的包进入受控目录。
    }
  }

  // currentPath 已从 usedBytes 中排除，预算就是其它 zip 与新内容之和。
  const projectedBytes: number = usedBytes + requiredBytes;
  if (projectedBytes <= PACKAGE_CACHE_LIMIT_BYTES) {
    return;
  }

  candidates.sort((left: PackageCacheCandidate, right: PackageCacheCandidate): number => {
    return left.modifiedAt - right.modifiedAt;
  });
  let evictedAny: boolean = false;
  for (let i: number = 0; i < candidates.length; i++) {
    const candidate: PackageCacheCandidate = candidates[i];
    try {
      await fileIo.unlink(candidate.path);
      if (WORKSHOP_ID_PATTERN.test(candidate.workshopId)) {
        removePackageMetadata(candidate.workshopId);
      }
      usedBytes = Math.max(0, usedBytes - candidate.size);
      evictedAny = true;
    } catch (_error) {
      // 清理失败时保留候选项，继续尝试更旧的包。
    }
    if (usedBytes + requiredBytes <= PACKAGE_CACHE_LIMIT_BYTES) {
      if (evictedAny) {
        notifyWorkshopPackageCacheChanged();
      }
      return;
    }
  }

  if (evictedAny) {
    notifyWorkshopPackageCacheChanged();
  }
  throw new Error('原始资源缓存空间不足，请稍后清理旧下载后重试');
}

/**
 * 清理进程中断遗留的原始包临时文件。
 * 只处理本服务生成的“数字 ID.zip.part”，并跳过当前进程仍在活动的任务。
 */
async function cleanupStalePackageParts(directory: string): Promise<void> {
  let names: string[];
  try {
    names = fileIo.listFileSync(directory);
  } catch (_error) {
    return;
  }
  let removed: boolean = false;
  const suffix: string = '.zip.part';
  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i];
    if (!name.toLowerCase().endsWith(suffix)) {
      continue;
    }
    const workshopId: string = name.substring(0, name.length - suffix.length);
    if (!/^\d+$/.test(workshopId)) {
      continue;
    }
    const isActive: boolean = activeWorkshopDownloads.some(
      (activity: WorkshopPackageDownloadActivity): boolean => activity.workshopId === workshopId
    );
    if (isActive) {
      continue;
    }
    try {
      await fileIo.unlink(`${directory}/${name}`);
      removed = true;
    } catch (_error) {
      // 临时文件可能已经被另一个清理/下载路径移走，继续处理其它条目。
    }
  }
  if (removed) {
    notifyWorkshopPackageCacheChanged();
  }
}

/** 清理上次进程中断遗留的本地 zip 导入临时文件。 */
async function cleanupLocalPackageTemps(directory: string): Promise<void> {
  let names: string[];
  try {
    names = fileIo.listFileSync(directory);
  } catch (_error) {
    return;
  }
  const now: number = Date.now();
  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i];
    if (!name.startsWith('local_') || !name.endsWith('.zip.part')) {
      continue;
    }
    const path: string = `${directory}/${name}`;
    try {
      const stat: fileIo.Stat = fileIo.statSync(path);
      const modifiedAtMs: number = stat.mtime * 1000;
      if (modifiedAtMs > 0 && now - modifiedAtMs < LOCAL_PACKAGE_TEMP_TTL_MS) {
        continue;
      }
      await fileIo.unlink(path);
    } catch (_error) {
      // 并发清理或文件损坏不阻止新的本地包导入。
    }
  }
}

function extensionForUrl(url: string): string {
  const lower: string = url.toLowerCase();
  if (lower.indexOf('.avif') >= 0) {
    return '.avif';
  }
  if (lower.indexOf('.avis') >= 0) {
    return '.avis';
  }
  if (lower.indexOf('.heic') >= 0) {
    return '.heic';
  }
  if (lower.indexOf('.heif') >= 0) {
    return '.heif';
  }
  if (lower.indexOf('.apng') >= 0) {
    return '.apng';
  }
  if (lower.indexOf('.png') >= 0) {
    return '.png';
  }
  if (lower.indexOf('.webp') >= 0) {
    return '.webp';
  }
  return '.jpg';
}

function workshopDisplayPreviewDirectory(): string {
  return `${getAppContext().cacheDir}/workshop_display_previews`;
}

export function discardWorkshopDisplayPreview(path: string): void {
  const directory: string = workshopDisplayPreviewDirectory();
  if (path.startsWith(`${directory}/`) && /^steam_\d+\.[a-z0-9]+$/i.test(path.slice(directory.length + 1))) {
    try { fileIo.unlinkSync(path); } catch (_error) {}
  }
}

function previewFileHasImageHeader(path: string): boolean {
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
    const headers: ArrayBuffer = new ArrayBuffer(64);
    const bytes: number = fileIo.readSync(file.fd, headers);
    return bytes > 0 && sniffPreviewContentType(headers.slice(0, bytes)).length > 0;
  } catch (_error) {
    return false;
  } finally {
    if (file !== null) {
      try { fileIo.closeSync(file); } catch (_error) {}
    }
  }
}

interface DisplayPreviewFile {
  path: string;
  bytes: number;
  modifiedAt: number;
}

function ensureDisplayPreviewCapacity(directory: string, incomingBytes: number): void {
  const files: DisplayPreviewFile[] = [];
  let bytes: number = incomingBytes;
  for (const name of fileIo.listFileSync(directory)) {
    if (!/^steam_\d+\.[a-z0-9]+$/i.test(name)) { continue; }
    const path: string = `${directory}/${name}`;
    try {
      const stat: fileIo.Stat = fileIo.lstatSync(path);
      if (!stat.isFile()) { continue; }
      files.push({ path, bytes: stat.size, modifiedAt: stat.mtime });
      bytes += stat.size;
    } catch (_error) {}
  }
  files.sort((a: DisplayPreviewFile, b: DisplayPreviewFile): number => a.modifiedAt - b.modifiedAt);
  let count: number = files.length + 1;
  for (const file of files) {
    if (count <= DISPLAY_PREVIEW_MAX_FILES && bytes <= DISPLAY_PREVIEW_MAX_BYTES) { break; }
    fileIo.unlinkSync(file.path);
    count--;
    bytes -= file.bytes;
  }
  if (bytes > DISPLAY_PREVIEW_MAX_BYTES) { throw new Error('公开预览图超过临时缓存上限'); }
}

/** 查找同一 Workshop 预览图的所有受支持扩展名，兼容无后缀 CDN URL。 */
async function findCachedWorkshopPreviewPath(
  workshopId: string,
  previewUrl: string,
  directory: string,
): Promise<string> {
  const candidates: string[] = [];
  const preferred: string = extensionForUrl(previewUrl);
  candidates.push(preferred);
  const supported: string[] = ['.jpg', '.png', '.apng', '.gif', '.webp', '.avif', '.avis', '.heic', '.heif'];
  for (let i: number = 0; i < supported.length; i++) {
    if (candidates.indexOf(supported[i]) < 0) {
      candidates.push(supported[i]);
    }
  }
  for (let i: number = 0; i < candidates.length; i++) {
    const filePath: string = `${directory}/steam_${workshopId}${candidates[i]}`;
    try {
      const stat: fileIo.Stat = fileIo.statSync(filePath);
      if (stat.size > 0 && previewFileHasImageHeader(filePath)) {
        return filePath;
      }
      if (directory === workshopDisplayPreviewDirectory()) { discardWorkshopDisplayPreview(filePath); }
    } catch (_error) {
      // 文件不存在或正在被清理，继续检查其它扩展名。
    }
  }
  return '';
}

/** 缓存文件先于 RDB 写入完成时，补齐可展示的本地壁纸索引。 */
async function ensureWorkshopPreviewIndex(
  filePath: string,
  fileName: string,
  workshopId: string,
): Promise<void> {
  if (await existsByPath(filePath)) {
    return;
  }
  const stat: fileIo.Stat = fileIo.statSync(filePath);
  if (stat.size <= 0) {
    throw new Error('cached preview file is empty');
  }
  await insertWallpaper({
    fileName: fileName,
    filePath: filePath,
    fileSizeBytes: stat.size,
    wallpaperType: WallpaperType.IMAGE,
    tags: `steam:${workshopId}`,
    resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
  });
}

/** 从响应 Content-Type 推断可预览图片扩展名；未知类型沿用 URL 兜底。 */
function extensionForContentType(contentType: string, fallback: string): string {
  const normalized: string = contentType.toLowerCase().split(';')[0].trim();
  if (normalized === 'image/png') {
    return '.png';
  }
  if (normalized === 'image/apng') {
    return '.apng';
  }
  if (normalized === 'image/gif') {
    return '.gif';
  }
  if (normalized === 'image/webp') {
    return '.webp';
  }
  if (normalized === 'image/avif') {
    return '.avif';
  }
  if (normalized === 'image/heic') {
    return '.heic';
  }
  if (normalized === 'image/heif') {
    return '.heif';
  }
  if (normalized === 'image/jpeg' || normalized === 'image/jpg') {
    return '.jpg';
  }
  return fallback;
}

/** 只允许本地预览和缓存明确支持的图片响应，避免把 HTML/AVIF 伪装成 JPG。 */
function isSupportedPreviewContentType(contentType: string): boolean {
  const normalized: string = contentType.toLowerCase().split(';')[0].trim();
  if (normalized.length === 0) {
    return true;
  }
  return normalized === 'image/jpeg' || normalized === 'image/jpg' ||
    normalized === 'image/png' || normalized === 'image/apng' ||
    normalized === 'image/gif' || normalized === 'image/webp' || normalized === 'image/avif' ||
    normalized === 'image/heic' || normalized === 'image/heif';
}

function responseContentType(header: Object): string {
  const headers: Record<string, Object> = header as Record<string, Object>;
  const raw: Object = headers['content-type'] ?? headers['Content-Type'] ?? '';
  return typeof raw === 'string' ? raw : '';
}

/** CDN 缺少可靠 Content-Type 时，用文件头确认内容仍是支持的图片。 */
function sniffPreviewContentType(data: ArrayBuffer): string {
  const bytes: Uint8Array = new Uint8Array(data);
  if (bytes.length >= 3 && bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 &&
    bytes[2] === 0x4E && bytes[3] === 0x47 && bytes[4] === 0x0D &&
    bytes[5] === 0x0A && bytes[6] === 0x1A && bytes[7] === 0x0A) {
    return 'image/png';
  }
  if (bytes.length >= 4 && bytes[0] === 0x47 && bytes[1] === 0x49 &&
    bytes[2] === 0x46 && bytes[3] === 0x38) {
    return 'image/gif';
  }
  if (bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 &&
    bytes[2] === 0x46 && bytes[3] === 0x46 && bytes[8] === 0x57 &&
    bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) {
    return 'image/webp';
  }
  // ISO-BMFF image containers (AVIF/HEIF): ftyp starts at byte 4 and the
  // major brand occupies bytes 8..11. The decoder still remains the final
  // capability check; this only prevents a valid file from being rejected as
  // an unknown preview response.
  if (bytes.length >= 12 && bytes[4] === 0x66 && bytes[5] === 0x74 &&
    bytes[6] === 0x79 && bytes[7] === 0x70) {
    const brand: string = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
    if (brand === 'avif' || brand === 'avis') {
      return 'image/avif';
    }
    if (brand === 'heic' || brand === 'heix' || brand === 'hevc' || brand === 'hevx' ||
      brand === 'mif1' || brand === 'msf1') {
      return 'image/heif';
    }
  }
  return '';
}

function failure(message: string): WorkshopDownloadResult {
  return {
    ok: false,
    filePath: '',
    fileName: '',
    bytes: 0,
    errorMessage: message,
    resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
  };
}

function packageFailure(message: string): WorkshopPackageDownloadResult {
  return {
    ok: false,
    filePath: '',
    fileName: '',
    bytes: 0,
    progress: 0,
    errorMessage: message,
    resourceSource: WallpaperResourceSource.ORIGINAL_PACKAGE,
  };
}

function downloadErrorMessage(error: Object, fallback: string): string {
  if (error instanceof ApiClientException) {
    return error.message;
  }
  const fileError: FileIoError = error as FileIoError;
  return fileError.message ?? fallback;
}

/** 将后端任务内部错误码转换成不泄露实现细节的用户提示。 */
function workshopTaskErrorMessage(errorMessage: string, fallback: string): string {
  const normalized: string = errorMessage.trim();
  if (normalized.indexOf('DEPOT_EMPTY') >= 0 ||
    normalized.indexOf('Unable to locate manifest ID') >= 0) {
    return 'Steam 当前没有返回可用的原始资源；可能是条目受限、已下架或 manifest 暂不可用。可保存公开预览图，稍后重试。';
  }
  if (normalized.indexOf('STEAM_LOGIN_REQUIRED') >= 0) { return '后端的 Steam 登录已失效，请在“设置 → 我的后端”查看如何重新扫码。'; }
  if (normalized.indexOf('STEAM_NOT_OWNED') >= 0) { return '后端登录的 Steam 账号没有 Wallpaper Engine，无法取回原件。'; }
  if (normalized.indexOf('DEPOT_NOT_FOUND') >= 0) {
    return '原始资源下载服务暂未配置，请稍后重试。';
  }
  if (normalized.indexOf('DEPOT_CRASH') >= 0) {
    return '原始资源下载器运行异常，请让后端更换受支持的平台版本后重试。';
  }
  if (normalized.indexOf('DOWNLOAD_TIMEOUT') >= 0) {
    return '原始资源下载超时，请稍后重试。';
  }
  if (normalized.includes('TASK_INTERRUPTED')) { return '任务已中断，请重新提交'; }
  if (normalized.includes('DISK_RESERVE') || normalized.includes('DISK_UNKNOWN')) {
    return '服务端存储空间不足或暂时不可用';
  }
  if (normalized.indexOf('CACHE_QUOTA_EXCEEDED') >= 0) {
    return '原始资源缓存空间不足，请先清理旧下载后重试。';
  }
  if (normalized.indexOf('DOWNLOAD_CANCELLED') >= 0) {
    return '已取消原始资源下载';
  }
  if (normalized.indexOf('DOWNLOAD_FAILED') >= 0 ||
    normalized.indexOf('PACKAGE_') >= 0) {
    return '原始资源下载失败，请稍后重试。';
  }
  return normalized.length > 0 ? normalized : fallback;
}

function delay(milliseconds: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, milliseconds);
  });
}

/** 轮询和 zip 传输都至少覆盖后端任务时限，并留出打包/网络收尾时间。 */
function clientDownloadTimeoutMs(timeoutSeconds: number): number {
  const seconds: number = Number.isFinite(timeoutSeconds) && timeoutSeconds > 0
    ? timeoutSeconds
    : DEFAULT_DOWNLOAD_TIMEOUT_SECONDS;
  const requested: number = seconds * 1000 + DOWNLOAD_TIMEOUT_GRACE_MS;
  return Math.min(Math.max(requested, 120000), MAX_CLIENT_DOWNLOAD_WAIT_MS);
}
