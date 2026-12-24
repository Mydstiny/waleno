/**
 * WallpaperItem.ets — 数据模型
 *
 * 对应后端 API 契约, ArkTS strict mode 兼容,
 * 禁止使用 any 类型。
 */

// ==================== 枚举 ====================

/** 壁纸类型 — 对应 Workshop 标签推断 */
export enum WallpaperType {
  IMAGE = 'image',
  VIDEO = 'video',
  SCENE = 'scene',
  WEB = 'web',
  AUDIO = 'audio',
  /** 公开列表无法可靠判断类型时使用，UI 不展示误导性的类型角标。 */
  UNKNOWN = 'unknown',
}

/** 资源来源；预览图、原始包解包内容和本地导入必须保持可区分。 */
export enum WallpaperResourceSource {
  PUBLIC_PREVIEW = 'public-preview',
  ORIGINAL_PACKAGE = 'original-package',
  EXTRACTED_PACKAGE = 'extracted-package',
  LOCAL_IMPORT = 'local-import',
}

export function wallpaperResourceSourceLabel(source: WallpaperResourceSource): string {
  switch (source) {
    case WallpaperResourceSource.PUBLIC_PREVIEW:
      return '公开预览';
    case WallpaperResourceSource.ORIGINAL_PACKAGE:
      return '原始包';
    case WallpaperResourceSource.EXTRACTED_PACKAGE:
      return '原始包解包';
    default:
      return '本地导入';
  }
}

/** 将路由/本地索引中的来源字符串收敛为安全的展示枚举。 */
export function parseWallpaperResourceSource(raw: string): WallpaperResourceSource {
  switch (raw.trim().toLowerCase()) {
    case WallpaperResourceSource.PUBLIC_PREVIEW:
      return WallpaperResourceSource.PUBLIC_PREVIEW;
    case WallpaperResourceSource.ORIGINAL_PACKAGE:
      return WallpaperResourceSource.ORIGINAL_PACKAGE;
    case WallpaperResourceSource.EXTRACTED_PACKAGE:
      return WallpaperResourceSource.EXTRACTED_PACKAGE;
    default:
      return WallpaperResourceSource.LOCAL_IMPORT;
  }
}

/** 下载任务状态 */
export enum DownloadTaskStatus {
  QUEUED = 'queued',
  DOWNLOADING = 'downloading',
  PACKAGING = 'packaging',
  READY = 'ready',
  FAILED = 'failed',
  CANCELLED = 'cancelled',
}

// ==================== 接口 ====================

/** 壁纸卡片 (搜索列表项) */
export interface WallpaperItem {
  workshopId: string;
  title: string;
  author: string;
  previewUrl: string;
  fileSizeBytes: number;
  tags: string[];
  score: number;
  wallpaperType: WallpaperType;
  /** Workshop 列表通常只有公开预览；详情/本地记录可提供更精确来源。 */
  resourceSource?: WallpaperResourceSource;
}

/** 壁纸详情 (含描述和时间戳) */
export interface WallpaperItemDetail extends WallpaperItem {
  description: string;
  createdAt: string;
  updatedAt: string;
}

/** 搜索结果 */
export interface SearchResult {
  cachedAt?: number;
  items: WallpaperItem[];
  nextCursor: string;
  total: number;
}

/** 后端能力清单 */
export interface BackendConfig {
  downloadEnabled: boolean;
  /** 下载开关打开后，后端实际配置的 DepotDownloader 是否存在且可执行。 */
  downloaderAvailable: boolean;
  cachedPackageAvailable?: boolean;
  backendVersion: string;
  steamApiKeyConfigured: boolean;
  cacheQuotaBytes: number;
  /** 后端单个原始资源任务允许运行的最长时间 (秒)。 */
  downloadTimeoutSeconds: number;
  reportsAvailable?: boolean;
}

/** 健康检查响应 */
export interface HealthStatus {
  status: string;
  uptimeSeconds: number;
  queue: QueueStats;
  cache: CacheStats;
}

/** 队列统计 */
export interface QueueStats {
  queued: number;
  running: number;
}

/** 缓存统计 */
export interface CacheStats {
  usedBytes: number;
  limitBytes: number;
}

/** 下载任务响应 */
export interface DownloadTask {
  taskId: string;
  workshopId: string;
  status: DownloadTaskStatus;
  progress: number;
  downloadUrl: string;
  error: string;
  cached: boolean;
}

/** 统一错误响应 */
export interface ApiError {
  code: string;
  message: string;
  retryable: boolean;
  requestId: string;
}

/** 校验 Steam Workshop published file ID，避免异常路由参数进入网络或 deeplink。 */
export function isValidWorkshopId(raw: string): boolean {
  const normalized: string = raw.trim();
  if (!/^\d{1,20}$/.test(normalized)) {
    return false;
  }
  const canonical: string = normalized.replace(/^0+/, '');
  if (canonical.length === 0) {
    return false;
  }
  // uint64 最大值为 18446744073709551615；使用字符串比较避免 Number 精度丢失。
  const maxUint64: string = '18446744073709551615';
  return canonical.length < maxUint64.length ||
    (canonical.length === maxUint64.length && canonical <= maxUint64);
}

/** 链接只在本机解析，原始 URL 不进入搜索请求或本地快照。 */
export function isWorkshopLinkInput(text: string): boolean {
  return /^(?:[a-z][a-z0-9+.-]*:\/\/|\/\/|(?:www\.)?steamcommunity\.com(?:[/?#]|$))/i.test(text.trim());
}

/** 只提取官方作品页的唯一 ID，丢弃分享参数和锚点。 */
export function workshopReferenceId(text: string): string {
  const input: string = text.trim();
  if (isValidWorkshopId(input)) {
    return input.replace(/^0+/, '');
  }
  const page: RegExpExecArray | null =
    /^(?:https?:\/\/)?(?:www\.)?steamcommunity\.com\/(?:sharedfiles|workshop)\/filedetails\/?\?([^#\s]*)(?:#[^\s]*)?$/i.exec(input);
  if (page === null) {
    return '';
  }
  const ids: string[] = page[1].split('&').filter((part: string): boolean => part.startsWith('id='));
  if (ids.length !== 1) {
    return '';
  }
  const id: string = ids[0].substring(3);
  return isValidWorkshopId(id) && /^\d+$/.test(id) ? id.replace(/^0+/, '') : '';
}

// ==================== 工具函数 ====================

/**
 * 将后端 JSON 字段映射到 WallpaperItem (camelCase 转换)。
 *
 * 后端字段: workshop_id, preview_url, file_size_bytes, wallpaper_type
 * 前端字段: workshopId, previewUrl, fileSizeBytes, wallpaperType
 */
export function mapToWallpaperItem(raw: Record<string, Object>): WallpaperItem {
  const workshopId: string = typeof raw['workshop_id'] === 'string'
    ? (raw['workshop_id'] as string)
    : (raw['workshop_id'] !== undefined && raw['workshop_id'] !== null ? String(raw['workshop_id']) : '');
  const rawTitle: string = (raw['title'] as string) ?? '';
  const rawFileSize: number = Number(raw['file_size_bytes'] ?? 0);
  const rawScore: number = Number(raw['score'] ?? 0);
  const rawTags: Object | undefined = raw['tags'];
  const tags: string[] = [];
  if (Array.isArray(rawTags)) {
    const tagList: Object[] = rawTags as Object[];
    for (let i: number = 0; i < tagList.length; i++) {
      const tagText: string = typeof tagList[i] === 'string' ? (tagList[i] as string).trim() : '';
      if (tagText.length > 0) {
        tags.push(tagText);
      }
    }
  }
  const rawType: string = typeof raw['wallpaper_type'] === 'string'
    ? (raw['wallpaper_type'] as string)
    : '';
  return {
    workshopId: workshopId,
    title: rawTitle.length > 0 ? rawTitle : `Workshop 壁纸 ${workshopId}`,
    author: typeof raw['author'] === 'string' ? (raw['author'] as string) : '',
    previewUrl: typeof raw['preview_url'] === 'string' ? (raw['preview_url'] as string) : '',
    fileSizeBytes: Number.isFinite(rawFileSize) && rawFileSize >= 0 ? rawFileSize : 0,
    tags: tags,
    score: Number.isFinite(rawScore) ? rawScore : 0.0,
    wallpaperType: rawType.length > 0 ? parseWallpaperType(rawType) : WallpaperType.UNKNOWN,
    resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
  };
}

/** 字符串 → WallpaperType 枚举 */
export function parseWallpaperType(raw: string): WallpaperType {
  const normalized: string = raw.toLowerCase();
  if (normalized === 'video') {
    return WallpaperType.VIDEO;
  }
  if (normalized === 'scene') {
    return WallpaperType.SCENE;
  }
  if (normalized === 'web') {
    return WallpaperType.WEB;
  }
  if (normalized === 'audio') {
    return WallpaperType.AUDIO;
  }
  if (normalized === 'image') {
    return WallpaperType.IMAGE;
  }
  return WallpaperType.UNKNOWN;
}

/** 判断 HTTP 状态码是否为客户端/服务端错误 */
export function isHttpError(statusCode: number): boolean {
  return statusCode >= 400;
}
