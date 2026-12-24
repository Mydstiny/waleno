/**
 * ApiClient.ets — Workshop 数据客户端
 *
 * 公共浏览默认直连 Steam Workshop, 后端仅用于可选能力和兜底。
 * 统一错误处理: 后端超时 → 重试 1 次, 网络错误 → 分类消息。
 *
 * 全局约束:
 *   - ArkTS strict mode: 禁止 any
 *   - 注释: 中文
 *   - 不记录/传输 Steam 凭证、Cookie、Token
 */
import { withBackendAuth } from './BackendAccess';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { trackBackendResponse } from './DiagnosticsService';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  WallpaperItem,
  WallpaperItemDetail,
  SearchResult,
  BackendConfig,
  HealthStatus,
  ApiError,
  DownloadTask,
  DownloadTaskStatus,
  WallpaperResourceSource,
  WallpaperType,
  isValidWorkshopId,
  mapToWallpaperItem,
  parseWallpaperType,
  isHttpError,
} from '../model/WallpaperItem';
import { ProxyHttpPolicy } from './proxy/ProxyHttpPolicy';

const DOMAIN = 0x0002;
const TAG = 'ApiClient';
export const PUBLIC_WORKSHOP_BATCH_SIZE: number = 20;
const PUBLISHED_FILES_URL: string = 'https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/';

/** 默认后端地址 — 模拟器内 localhost 映射 */
const DEFAULT_BASE_URL: string = 'http://10.0.2.2:8000';

/** 默认 Steam Community 访问源 */
const DEFAULT_STEAM_COMMUNITY_BASE_URL: string = 'https://steamcommunity.com';

/** HTTP 请求超时 (毫秒) */
const REQUEST_TIMEOUT_MS: number = 30000;
/** netstack 超时错误码（等同 curl 的 CURLE_OPERATION_TIMEDOUT）。 */
const NET_TIMEOUT_CODE: number = 2300028;
/** 后端建连超时：后端只是兜底，地址不可达时应尽快失败（默认地址 10.0.2.2 在真机上不可达）。 */
const BACKEND_CONNECT_TIMEOUT_MS: number = 5000;
/** 直连 Steam 建连超时：被阻断时尽快进入兜底/缓存，读取超时仍保持宽松。 */
const DIRECT_CONNECT_TIMEOUT_MS: number = 10000;

/** Steam Workshop 直连请求超时 (毫秒) */
const DIRECT_REQUEST_TIMEOUT_MS: number = 20000;

/** 直连 HTML 抓取重试退避间隔 (1s, 2s, 4s)，仅用于超时/5xx/连接失败。 */
const DIRECT_RETRY_DELAYS_MS: number[] = [1000, 2000, 4000];

/** 直连解析到足够多卡片时, 认为还有下一页 */
const DIRECT_NEXT_PAGE_THRESHOLD: number = 12;

/** 请求头 */
const HEADERS: Record<string, string> = {
  'Content-Type': 'application/json',
  'Accept': 'application/json',
};

function normalizeDirectPage(page: number): number {
  if (!Number.isFinite(page) || page < 1) {
    return 1;
  }
  return Math.floor(page);
}

function mapWorkshopTag(tag: string): string {
  const normalized: string = tag.toLowerCase();
  if (normalized === 'video') {
    return 'Video';
  }
  if (normalized === 'scene') {
    return 'Scene';
  }
  if (normalized === 'image') {
    return 'Image';
  }
  if (normalized === 'web') {
    return 'Web';
  }
  if (normalized === 'audio') {
    return 'Audio Responsive';
  }
  return tag;
}

/** Workshop 的 Everyone 分级标签；公共发现默认不展示更高分级内容。 */
const EVERYONE_RATING_TAG: string = 'Everyone';

function appendContentRatingTag(params: string[]): void {
  const everyoneOnly: boolean = AppStorage.get<boolean>('contentEveryoneOnly') ?? true;
  if (everyoneOnly) {
    params.push('requiredtags[]=' + encodeURIComponent(EVERYONE_RATING_TAG));
  }
}

function appendWorkshopTags(params: string[], tags: string[]): void {
  for (let i: number = 0; i < tags.length; i++) {
    const mapped: string = mapWorkshopTag(tags[i]);
    if (mapped.length > 0) {
      params.push('requiredtags[]=' + encodeURIComponent(mapped));
    }
  }
}

/** 清理 Steam HTML 片段, 不保留页面标签或脚本内容。 */
interface DirectWorkshopCardMetadata {
  title: string;
  previewUrl: string;
}

/** Steam Workshop 公开预览图允许使用两个官方 CDN 主机。 */
const WORKSHOP_PREVIEW_URL_PATTERN: RegExp =
  /https:\/\/(?:[a-z0-9-]+\.)*(?:steamusercontent\.com|steamuserimages-a\.akamaihd\.net)\/ugc\/[^'"\s<>]+/i;

/** 把十进制/十六进制数字实体还原为字符；非法码位保持原样，避免生成无效字符串。 */
function decodeNumericEntities(text: string): string {
  return text.replace(/&#(x[0-9a-f]+|[0-9]+);/gi, (entity: string, code: string): string => {
    const isHex: boolean = code.charAt(0) === 'x' || code.charAt(0) === 'X';
    const codePoint: number = isHex ? parseInt(code.substring(1), 16) : parseInt(code, 10);
    if (isNaN(codePoint) || codePoint <= 0 || codePoint > 0x10FFFF) {
      return entity;
    }
    return String.fromCodePoint(codePoint);
  });
}

function plainTextFromHtml(raw: string): string {
  // 保留段落与换行标签的换行语义，避免详情介绍被压缩成单行。
  let text: string = raw.replace(/<br\s*\/?>/gi, '\n');
  text = text.replace(/<\/(?:p|div|li|h[1-6]|blockquote)>/gi, '\n');
  text = text.replace(/<[^>]*>/g, ' ');
  // Steam 列表的 alt 属性会出现双重转义（&amp;#x27;），先还原 &amp; 再统一解码数字实体。
  text = text.replace(/&amp;/g, '&');
  text = decodeNumericEntities(text);
  text = text.replace(/&quot;/g, '"');
  text = text.replace(/&apos;/g, "'");
  text = text.replace(/&lt;/g, '<');
  text = text.replace(/&gt;/g, '>');
  text = text.replace(/&nbsp;/g, ' ');
  text = text.replace(/\r\n?/g, '\n');
  text = text.replace(/[ \t\f\v]+/g, ' ');
  text = text.replace(/[ \t]*\n[ \t]*/g, '\n');
  return text.replace(/\n{3,}/g, '\n\n').trim();
}

function normalizeDirectAssetUrl(value: string): string {
  let normalized: string = value
    .replace(/\\\//g, '/')
    .replace(/\\u0026/gi, '&')
    .replace(/&amp;/g, '&')
    .trim();
  if (normalized.indexOf('//') === 0) {
    normalized = 'https:' + normalized;
  }
  return normalized;
}

/** 列表缩略图请求参数：最长边缩到 640 以内，保持原比例，不补黑边。 */
const UNPADDED_THUMBNAIL_QUERY: string = 'imw=640&imh=640&ima=fit&impolicy=Letterbox&letterbox=false';
/** 详情大图请求参数：最长边缩到 1280 以内（原图更小时保持原尺寸），保持原比例，不补黑边。 */
const UNPADDED_DETAIL_QUERY: string = 'imw=1280&imh=1280&ima=fit&impolicy=Letterbox&letterbox=false';

/**
 * Steam 列表页给出的缩略图带 `letterbox=true&imw=322&imh=322`，CDN 会把小于 322 的预览
 * 补黑边凑成正方形，卡片按 16:9 裁切后两侧只剩黑边。列表卡片改为请求原比例缩略图。
 */
function toUnpaddedWorkshopThumbnail(url: string): string {
  return withWorkshopImageQuery(url, UNPADDED_THUMBNAIL_QUERY);
}

/**
 * 详情页给出的预览带 `imw=637&imh=358&letterbox=true`，小尺寸原图会被居中放进一整张黑底画布。
 * 详情大图和“保存预览到本地库”都改用原比例图片。
 */
function toUnpaddedWorkshopDetailImage(url: string): string {
  return withWorkshopImageQuery(url, UNPADDED_DETAIL_QUERY);
}

function withWorkshopImageQuery(url: string, query: string): string {
  if (!WORKSHOP_PREVIEW_URL_PATTERN.test(url)) {
    return url;
  }
  const queryIndex: number = url.indexOf('?');
  const base: string = queryIndex >= 0 ? url.substring(0, queryIndex) : url;
  return `${base}?${query}`;
}

function findWorkshopPreviewUrl(html: string): string {
  const attributePattern: RegExp = /(?:src|data-src|data-original|srcset)=(['"])((?:(?!\1)[\s\S])+?)\1/gi;
  let match: RegExpExecArray | null = attributePattern.exec(html);
  while (match !== null) {
    // srcset 可能包含多个分辨率，逐个取候选 URL；普通 src 只有一项。
    const candidates: string[] = match[2].split(',');
    for (let i: number = 0; i < candidates.length; i++) {
      const candidateParts: string[] = candidates[i].trim().split(/\s+/);
      const candidate: string = normalizeDirectAssetUrl(candidateParts[0] ?? '');
      if (WORKSHOP_PREVIEW_URL_PATTERN.test(candidate)) {
        return candidate;
      }
    }
    match = attributePattern.exec(html);
  }
  // 新版卡片可能把预览图放在 style/background-image 中；只接受同一份
  // Steam CDN 白名单，避免从任意 CSS 外链加载内容。
  const backgroundPattern: RegExp = /url\(\s*["']?([^"')\s]+)["']?\s*\)/gi;
  match = backgroundPattern.exec(html);
  while (match !== null) {
    const candidate: string = normalizeDirectAssetUrl(match[1]);
    if (WORKSHOP_PREVIEW_URL_PATTERN.test(candidate)) {
      return candidate;
    }
    match = backgroundPattern.exec(html);
  }
  return '';
}

/**
 * 从单个 Workshop 链接附近解析卡片信息。
 * Steam 新版 SSR 页面把标题放在预览图 alt，而旧版页面可能使用
 * workshopItemTitle 或链接文本；按局部窗口逐个解析，避免全页图片顺序
 * 与 Workshop ID 错位。
 */
function parseDirectWorkshopCardMetadata(
  html: string,
  workshopId: string,
): DirectWorkshopCardMetadata {
  const token: string = `sharedfiles/filedetails/?id=${workshopId}`;
  let occurrence: number = html.indexOf(token);
  while (occurrence >= 0) {
    const afterTokenIndex: number = occurrence + token.length;
    const nextChar: string = afterTokenIndex < html.length ? html.charAt(afterTokenIndex) : '';
    // 校验非数字边界，避免 id=123 误匹配 id=1234。
    if (nextChar >= '0' && nextChar <= '9') {
      occurrence = html.indexOf(token, afterTokenIndex);
      continue;
    }
    let start: number = Math.max(0, occurrence - 600);
    let end: number = Math.min(html.length, occurrence + 2200);
    // 截断到相邻不同条目的边界，防止上一张或下一张卡片的标题与预览图串入。
    const otherIdReg: RegExp = /sharedfiles\/filedetails\/\?id=(\d+)/gi;
    const beforeWindow: string = html.substring(start, occurrence);
    let beforeMatch: RegExpExecArray | null = otherIdReg.exec(beforeWindow);
    let lastOtherBeforeEnd: number = -1;
    while (beforeMatch !== null) {
      if (beforeMatch[1] !== workshopId) {
        lastOtherBeforeEnd = beforeMatch.index + beforeMatch[0].length;
      }
      beforeMatch = otherIdReg.exec(beforeWindow);
    }
    if (lastOtherBeforeEnd >= 0) {
      const gapStart: number = start + lastOtherBeforeEnd;
      const gap: string = html.substring(gapStart, occurrence);
      const cardBoundaryReg: RegExp = /<div[^>]+class=(['"])(?:(?!\1)[\s\S])*?workshopItem(?:\s|\1)/gi;
      let boundaryMatch: RegExpExecArray | null = cardBoundaryReg.exec(gap);
      let lastCardStart: number = -1;
      while (boundaryMatch !== null) {
        lastCardStart = boundaryMatch.index;
        boundaryMatch = cardBoundaryReg.exec(gap);
      }
      if (lastCardStart >= 0) {
        start = gapStart + lastCardStart;
      } else {
        const lastCloseDiv: number = gap.lastIndexOf('</div>');
        const lastCloseAnchor: number = gap.lastIndexOf('</a>');
        const cutOffset: number = Math.max(
          lastCloseDiv >= 0 ? lastCloseDiv + 6 : -1,
          lastCloseAnchor >= 0 ? lastCloseAnchor + 4 : -1,
        );
        start = cutOffset >= 0 ? gapStart + cutOffset : occurrence;
      }
    }
    otherIdReg.lastIndex = 0;
    const afterWindow: string = html.substring(afterTokenIndex, end);
    let afterMatch: RegExpExecArray | null = otherIdReg.exec(afterWindow);
    while (afterMatch !== null) {
      if (afterMatch[1] !== workshopId) {
        end = afterTokenIndex + afterMatch.index;
        break;
      }
      afterMatch = otherIdReg.exec(afterWindow);
    }
    const snippet: string = html.substring(start, end);
    const afterSnippet: string = html.substring(occurrence, end);
    const altReg: RegExp = /<img[^>]+alt=(['"])((?:(?!\1)[\s\S])+?)\1/i;
    const titleReg: RegExp =
      /<[^>]+class=(['"])(?:(?!\1)[\s\S])*?workshopItemTitle(?:(?!\1)[\s\S])*?\1[^>]*>([\s\S]*?)<\//i;
    const imageAltMatch: RegExpExecArray | null = altReg.exec(afterSnippet) ?? altReg.exec(snippet);
    const workshopTitleMatch: RegExpExecArray | null = titleReg.exec(afterSnippet) ?? titleReg.exec(snippet);
    let title: string = imageAltMatch !== null && imageAltMatch.length > 2
      ? plainTextFromHtml(imageAltMatch[2]).replace(/\n+/g, ' ').trim()
      : '';
    if (title.length === 0 && workshopTitleMatch !== null && workshopTitleMatch.length > 2) {
      title = plainTextFromHtml(workshopTitleMatch[2]).replace(/\n+/g, ' ').trim();
    }
    const previewUrl: string = toUnpaddedWorkshopThumbnail(findWorkshopPreviewUrl(snippet));
    if (title.length > 0 || previewUrl.length > 0) {
      return {
        title: title.length > 0 ? title : `Workshop 壁纸 ${workshopId}`,
        previewUrl: previewUrl,
      };
    }
    occurrence = html.indexOf(token, afterTokenIndex);
  }
  return {
    title: `Workshop 壁纸 ${workshopId}`,
    previewUrl: '',
  };
}

/** 从公开标签和标题推断壁纸类型。 */
function inferDirectWallpaperType(tags: string[], title: string): WallpaperType {
  // 先优先按显式公开类型标签判断，避免标题中的泛化关键词覆盖真实类型。
  let hasAudioTag: boolean = false;
  for (let i: number = 0; i < tags.length; i++) {
    const normalized: string = tags[i].trim().toLowerCase();
    if (normalized === 'video') {
      return WallpaperType.VIDEO;
    }
    if (normalized === 'scene') {
      return WallpaperType.SCENE;
    }
    if (normalized === 'web') {
      return WallpaperType.WEB;
    }
    if (normalized === 'image' || normalized === 'picture') {
      return WallpaperType.IMAGE;
    }
    if (normalized === 'audio' || normalized === 'audio responsive') {
      hasAudioTag = true;
    }
  }
  if (hasAudioTag) {
    return WallpaperType.AUDIO;
  }
  const titleLower: string = title.toLowerCase();
  // 4K 只是分辨率，静态图片同样常见；不能据此把内容误判成视频。
  if (titleLower.indexOf('video') >= 0 || titleLower.indexOf('mp4') >= 0) {
    return WallpaperType.VIDEO;
  }
  if (titleLower.indexOf('scene') >= 0 || titleLower.indexOf('3d') >= 0 || titleLower.indexOf('webgl') >= 0) {
    return WallpaperType.SCENE;
  }
  if (/\b(?:web|html)\b/.test(titleLower)) {
    return WallpaperType.WEB;
  }
  if (titleLower.indexOf('audio') >= 0 || titleLower.indexOf('music') >= 0 || titleLower.indexOf('sound') >= 0) {
    return WallpaperType.AUDIO;
  }
  // 未按类型筛选时，公开列表页没有可靠的条目类型字段，不能默认为图片。
  return WallpaperType.UNKNOWN;
}

/** 将 Steam 页面中的文件大小转换为字节。 */
function parseDirectFileSize(html: string): number {
  const sizeReg: RegExp = /File\s+Size\s*<\/div>[\s\S]{0,900}?<div[^>]*class=["']detailsStatRight["'][^>]*>([\d,.]+)\s*(MB|GB|KB|Bytes)?/i;
  const sizeMatch: RegExpExecArray | null = sizeReg.exec(html);
  if (sizeMatch === null || sizeMatch.length < 2) {
    return 0;
  }
  const numberText: string = sizeMatch[1].replace(/,/g, '');
  const parsed: number = Number(numberText);
  if (isNaN(parsed)) {
    return 0;
  }
  const unit: string = sizeMatch.length >= 3 ? (sizeMatch[2] ?? 'MB').toUpperCase() : 'MB';
  if (unit === 'GB') {
    return Math.floor(parsed * 1073741824);
  }
  if (unit === 'KB') {
    return Math.floor(parsed * 1024);
  }
  if (unit === 'BYTES') {
    return Math.floor(parsed);
  }
  return Math.floor(parsed * 1048576);
}

/**
 * 从 Workshop 列表 HTML 提取有界、去重的 Wallpaper Engine 条目 ID。
 *
 * 新版 Steam 卡片通常带有 data-appid；旧版/镜像页面可能只保留链接，因此
 * 无 appid 标注的链接仍兼容接收，但明确属于其它应用的卡片必须被排除。
 */
export function extractDirectWorkshopIds(html: string, maxIds: number = 30): string[] {
  const requestedLimit: number = Number.isFinite(maxIds) ? Math.floor(maxIds) : 30;
  const limit: number = Math.min(30, Math.max(0, requestedLimit));
  const ids: string[] = [];
  const idReg: RegExp = /sharedfiles\/filedetails\/\?id=(\d+)/g;
  let match: RegExpExecArray | null = idReg.exec(html);
  while (match !== null && ids.length < limit) {
    const contextStart: number = Math.max(0, match.index - 1200);
    const contextEnd: number = Math.min(html.length, idReg.lastIndex + 1800);
    const context: string = html.substring(contextStart, contextEnd);
    const appIdReg: RegExp = /(?:data-appid|appid)[^0-9]{0,32}(\d{1,10})/ig;
    const appIdMatch: RegExpExecArray | null = appIdReg.exec(context);
    const explicitlyOtherApp: boolean = appIdMatch !== null && appIdMatch[1] !== '431960';
    if (!explicitlyOtherApp && ids.indexOf(match[1]) < 0) {
      ids.push(match[1]);
    }
    match = idReg.exec(html);
  }
  return ids;
}

/** 仅接受明确的空列表标记，代理错误页和失效布局要走下一来源。 */
export function isExplicitEmptyWorkshopPage(html: string): boolean {
  if (/class\s*=\s*["'][^"']*\bworkshopBrowseNoItems\b[^"']*["']/i.test(html)) {
    return true;
  }
  const fields: string = html.replace(/\\+"/g, '"');
  return /"result"\s*:\s*1\s*,\s*"current_page"\s*:\s*\d+\s*,\s*"total_pages"\s*:\s*\d+\s*,\s*"total_count"\s*:\s*\d+\s*,\s*"results"\s*:\s*\[\s*\]/.test(fields);
}

/** 只接受本次请求内、Valve 确认属于 Wallpaper Engine 的作品。 */
export function parsePublishedWorkshopDetails(body: string, ids: string[]): WallpaperItemDetail[] {
  const root: Record<string, Object> = parseJsonObject(body, 'public Workshop metadata');
  const response: Record<string, Object> = root['response'] as Record<string, Object>;
  if (!response || !Array.isArray(response['publishedfiledetails'])) {
    throw new Error('公开作品元数据格式无效');
  }
  const rows: Object[] = response['publishedfiledetails'] as Object[];
  const items: WallpaperItemDetail[] = [];
  const accepted: Set<string> = new Set<string>();
  for (const value of rows) {
    if (!value || typeof value !== 'object') { continue; }
    const row: Record<string, Object> = value as Record<string, Object>;
    const id: string = typeof row['publishedfileid'] === 'string' ? row['publishedfileid'] as string : '';
    const title: string = typeof row['title'] === 'string' ? (row['title'] as string).trim() : '';
    if (row['result'] !== 1 || Number(row['consumer_app_id']) !== 431960 || ids.indexOf(id) < 0 ||
      accepted.has(id) || title.length === 0) { continue; }
    const tags: string[] = [];
    const rawTags: Object = row['tags'];
    if (Array.isArray(rawTags)) {
      for (const raw of rawTags as Object[]) {
        if (raw && typeof raw === 'object' && tags.length < 20) {
          const name: Object = (raw as Record<string, Object>)['tag'];
          if (typeof name === 'string') { tags.push(name.substring(0, 64)); }
        }
      }
    }
    const preview: string = typeof row['preview_url'] === 'string' ? row['preview_url'] as string : '';
    const cdn: RegExpExecArray | null = WORKSHOP_PREVIEW_URL_PATTERN.exec(preview);
    const size: number = Number(row['file_size'] ?? 0);
    items.push({
      workshopId: id, title: title.substring(0, 240), author: '',
      previewUrl: cdn !== null && cdn[0] === preview ? toUnpaddedWorkshopThumbnail(preview) : '',
      fileSizeBytes: Number.isSafeInteger(size) && size >= 0 ? size : 0, tags: tags, score: 0,
      wallpaperType: inferDirectWallpaperType(tags, title), resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      description: typeof row['description'] === 'string' ? (row['description'] as string).substring(0, 2000) : '',
      createdAt: publicWorkshopDate(row['time_created']), updatedAt: publicWorkshopDate(row['time_updated']),
    });
    accepted.add(id);
  }
  return items;
}

function publicWorkshopDate(value: Object | undefined): string {
  const seconds: number = Number(value);
  return Number.isSafeInteger(seconds) && seconds > 0 && seconds < 253402300800
    ? new Date(seconds * 1000).toISOString() : '';
}

// ==================== 内部工具 ====================

/**
 * 从 AppStorage 读取 baseUrl, 去除首尾空白和尾部斜杠，未设置时使用默认值。
 */
export function getBackendBaseUrl(): string {
  const stored: string | undefined = AppStorage.get<string>('apiBaseUrl');
  const raw: string = stored !== undefined && stored.trim().length > 0
    ? stored.trim()
    : DEFAULT_BASE_URL;
  return raw.replace(/\/+$/, '');
}

/** 解析 JSON 对象响应体，避免把裸 SyntaxError 泄露到调用层。 */
function parseJsonObject(body: string, contextLabel: string): Record<string, Object> {
  try {
    const parsed: Object = JSON.parse(body) as Object;
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new Error('not an object');
    }
    return parsed as Record<string, Object>;
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, `Invalid JSON response for ${contextLabel}`);
    throw new ApiClientException({
      code: 'INVALID_JSON',
      message: '服务返回了无法解析的数据格式',
      retryable: false,
      requestId: '',
    });
  }
}

/** 解析服务端非 2xx 错误响应体。 */
function parseBackendApiError(statusCode: number, body: string): ApiError {
  let apiErr: ApiError = {
    code: `HTTP_${statusCode}`,
    message: body.length > 0 ? body : `请求失败 (${statusCode})`,
    retryable: statusCode >= 500,
    requestId: '',
  };
  try {
    const parsed: Record<string, Object> = JSON.parse(body) as Record<string, Object>;
    apiErr = {
      code: (parsed['code'] as string) ?? apiErr.code,
      message: (parsed['message'] as string) ?? apiErr.message,
      retryable: (parsed['retryable'] as boolean) ?? apiErr.retryable,
      requestId: (parsed['request_id'] as string) ?? '',
    };
  } catch (_e) {
    // body 不是 JSON, 使用默认 apiErr
  }
  return apiErr;
}

function delayMs(milliseconds: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, milliseconds);
  });
}

function mapDownloadTask(raw: Record<string, Object>): DownloadTask {
  const statusRaw: string = (raw['status'] as string) ?? DownloadTaskStatus.FAILED;
  let status: DownloadTaskStatus = DownloadTaskStatus.FAILED;
  switch (statusRaw) {
    case DownloadTaskStatus.QUEUED:
      status = DownloadTaskStatus.QUEUED;
      break;
    case DownloadTaskStatus.DOWNLOADING:
      status = DownloadTaskStatus.DOWNLOADING;
      break;
    case DownloadTaskStatus.PACKAGING:
      status = DownloadTaskStatus.PACKAGING;
      break;
    case DownloadTaskStatus.READY:
      status = DownloadTaskStatus.READY;
      break;
    case DownloadTaskStatus.CANCELLED:
      status = DownloadTaskStatus.CANCELLED;
      break;
    default:
      status = DownloadTaskStatus.FAILED;
      break;
  }
  const progressRaw: number = (raw['progress'] as number) ?? 0;
  return {
    taskId: (raw['task_id'] as string) ?? '',
    workshopId: (raw['workshop_id'] as string) ?? '',
    status: status,
    progress: Math.max(0, Math.min(100, progressRaw)),
    downloadUrl: (raw['download_url'] as string) ?? '',
    error: (raw['error'] as string) ?? '',
    cached: (raw['cached'] as boolean) ?? false,
  };
}

function resolveBackendUrl(pathOrUrl: string): string {
  const trimmed: string = pathOrUrl.trim();
  if (trimmed.indexOf('..') >= 0 || trimmed.indexOf('\\') >= 0 || /%2e%2e/i.test(trimmed)) {
    throw new ApiClientException({
      code: 'DOWNLOAD_URL_REJECTED',
      message: '后端返回了不受信任的下载地址',
      retryable: false,
      requestId: '',
    });
  }
  const base: string = getBackendBaseUrl();
  if (trimmed.indexOf('/api/v1/storage/') === 0) {
    return base + trimmed;
  }
  if (trimmed.indexOf(base + '/') === 0) {
    return trimmed;
  }
  throw new ApiClientException({
    code: 'DOWNLOAD_URL_REJECTED',
    message: '后端返回了不受信任的下载地址',
    retryable: false,
    requestId: '',
  });
}

/**
 * 从 AppStorage 读取 Steam Community 访问源。
 *
 * 国内不可直连时可在设置中填入用户自选镜像/自建反代；仅允许 http:// 或 https:// 协议。
 */
export function getSteamCommunityBaseUrl(): string {
  const stored: string | undefined = AppStorage.get<string>('steamCommunityBaseUrl');
  const trimmed: string = stored !== undefined ? stored.trim() : '';
  const isValidHttp: boolean = /^https?:\/\/[^/\s]+/i.test(trimmed);
  const raw: string = isValidHttp ? trimmed : DEFAULT_STEAM_COMMUNITY_BASE_URL;
  let end: number = raw.length;
  while (end > 0 && raw.charAt(end - 1) === '/') {
    end--;
  }
  return raw.substring(0, end);
}

export function buildSteamCommunityUrl(path: string): string {
  const normalizedPath: string = path.indexOf('/') === 0 ? path : '/' + path;
  return getSteamCommunityBaseUrl() + normalizedPath;
}

/**
 * 构造需要复用官方 Steam 登录态的页面地址。
 * 公开 Workshop/资料可以使用用户配置的访问源；订阅/收藏 WebView 必须
 * 回到官方 origin，避免镜像域名与 Steam 官方 Cookie 隔离导致假性未登录。
 */
export function buildSteamOfficialCommunityUrl(path: string): string {
  const normalizedPath: string = path.indexOf('/') === 0 ? path : '/' + path;
  return DEFAULT_STEAM_COMMUNITY_BASE_URL + normalizedPath;
}

/**
 * 执行 HTTP GET 请求, 带 1 次超时重试。
 *
 * @param path - API 路径 (如 /api/v1/config)
 * @returns 响应体字符串
 * @throws ApiError (带 code, message, retryable, requestId)
 */
async function httpGet(path: string): Promise<string> {
  const url: string = getBackendBaseUrl() + path;
  const logPath: string = safeLogPath(path);
  const browse: boolean = path.startsWith('/api/v1/workshop/search?');
  hilog.info(DOMAIN, TAG, `GET ${logPath}`);

  let lastError: string = '';
  let lastApiError: ApiError | null = null;
  for (let attempt: number = 0; attempt < (browse ? 1 : 2); attempt++) {
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await httpRequest.request(
        url,
        {
          method: http.RequestMethod.GET,
          header: withBackendAuth(getBackendBaseUrl(), HEADERS),
          readTimeout: browse ? 2300 : REQUEST_TIMEOUT_MS,
          connectTimeout: browse ? 1200 : BACKEND_CONNECT_TIMEOUT_MS,
          // 后端控制面不属于 Steam 加速范围，避免应用代理开启后被误送入节点。
          usingProxy: false,
        },
      );

      recordBackendResponse(resp);
      const statusCode: number = resp.responseCode;
      const body: string = (resp.result as string) ?? '';

      if (!isHttpError(statusCode)) {
        return body;
      }

      // 解析服务端错误
      const apiErr: ApiError = parseBackendApiError(statusCode, body);

      // 4xx 不重试
      if (statusCode < 500) {
        throw new ApiClientException(apiErr);
      }

      // 5xx 保留服务端结构化错误并继续重试 (如果还有次数)
      lastApiError = apiErr;
      lastError = apiErr.message;
      hilog.warn(DOMAIN, TAG, `GET ${logPath} status=${statusCode}, attempt=${attempt + 1}`);
      continue;
    } catch (error) {
      if (error instanceof ApiClientException) {
        throw error; // 4xx 不重试
      }

      const bizErr: BusinessError = error as BusinessError;
      lastApiError = null;
      lastError = bizErr.message ?? '未知网络错误';
      hilog.warn(DOMAIN, TAG,
        `GET ${logPath} error: code=${bizErr.code}`);

      // 超时不重试：一次超时已等满建连时限，第二次几乎必然同样超时，只会把等待翻倍
      // （发现页直连失败后兜底，原先要等约 10 秒才显示错误）。其他快速失败仍重试 1 次。
      if (bizErr.code === NET_TIMEOUT_CODE) {
        break;
      }
      if (attempt === 0) {
        continue;
      }
    } finally {
      httpRequest.destroy();
    }
  }

  if (lastApiError !== null) {
    throw new ApiClientException(lastApiError);
  }

  // 2 次尝试均失败
  throw new ApiClientException({
    code: 'NETWORK_ERROR',
    message: `网络请求失败 (已重试): ${lastError}`,
    retryable: true,
    requestId: '',
  });
}

function recordBackendResponse(response: http.HttpResponse): void {
  if (response.header === undefined || response.header === null) {
    trackBackendResponse('', !isHttpError(response.responseCode));
    return;
  }
  const header = response.header as Record<string, Object>;
  const key: string | undefined = Object.keys(header).find((name: string): boolean =>
    name.toLowerCase() === 'x-request-id');
  const value: Object | undefined = key === undefined ? undefined : header[key];
  trackBackendResponse(typeof value === 'string' ? value : '', !isHttpError(response.responseCode));
}

/**
 * 执行 HTTP POST 请求 (JSON body)。
 */
async function httpPost(path: string, body: Record<string, Object>): Promise<string> {
  const url: string = getBackendBaseUrl() + path;
  hilog.info(DOMAIN, TAG, `POST ${safeLogPath(path)}`);

  const httpRequest: http.HttpRequest = http.createHttp();

  try {
    const resp: http.HttpResponse = await httpRequest.request(
      url,
      {
        method: http.RequestMethod.POST,
        header: withBackendAuth(getBackendBaseUrl(), HEADERS),
        readTimeout: REQUEST_TIMEOUT_MS,
        connectTimeout: BACKEND_CONNECT_TIMEOUT_MS,
        usingProxy: false,
        extraData: JSON.stringify(body) as string,
      },
    );

    recordBackendResponse(resp);
    const statusCode: number = resp.responseCode;
    const respBody: string = (resp.result as string) ?? '';

    if (!isHttpError(statusCode)) {
      return respBody;
    }

    throw new ApiClientException(parseBackendApiError(statusCode, respBody));
  } finally {
    httpRequest.destroy();
  }
}

/** 接口日志使用固定白名单，查询参数及动态路径均不进入日志。 */
function safeLogPath(path: string): string {
  const queryIndex: number = path.indexOf('?');
  const pathWithoutQuery: string = queryIndex >= 0 ? path.substring(0, queryIndex) : path;
  const fragmentIndex: number = pathWithoutQuery.indexOf('#');
  const cleanPath: string = fragmentIndex >= 0
    ? pathWithoutQuery.substring(0, fragmentIndex) : pathWithoutQuery;
  if (cleanPath === '/api/v1/config' || cleanPath === '/api/v1/health' ||
    cleanPath === '/api/v1/workshop/search' || cleanPath === '/api/v1/workshop/download') {
    return cleanPath;
  }
  if (cleanPath.startsWith('/api/v1/workshop/items/')) {
    return '/api/v1/workshop/items/:id';
  }
  if (cleanPath.startsWith('/api/v1/workshop/tasks/')) {
    return '/api/v1/workshop/tasks/:id';
  }
  return '[redacted endpoint]';
}

/** 执行 HTTP DELETE 请求。 */
async function httpDelete(path: string): Promise<string> {
  const url: string = getBackendBaseUrl() + path;
  hilog.info(DOMAIN, TAG, `DELETE ${safeLogPath(path)}`);
  const httpRequest: http.HttpRequest = http.createHttp();
  try {
    const resp: http.HttpResponse = await httpRequest.request(url, {
      method: http.RequestMethod.DELETE,
      header: withBackendAuth(getBackendBaseUrl(), HEADERS),
      readTimeout: REQUEST_TIMEOUT_MS,
      connectTimeout: BACKEND_CONNECT_TIMEOUT_MS,
      usingProxy: false,
    });
    recordBackendResponse(resp);
    const statusCode: number = resp.responseCode;
    const respBody: string = (resp.result as string) ?? '';
    if (!isHttpError(statusCode)) {
      return respBody;
    }
    throw new ApiClientException(parseBackendApiError(statusCode, respBody));
  } finally {
    httpRequest.destroy();
  }
}

// ==================== 异常类 ====================

/**
 * ApiClient 统一异常 — 携带结构化错误信息。
 */
export class ApiClientException extends Error {
  readonly apiError: ApiError;

  constructor(err: ApiError) {
    super(err.message);
    this.apiError = err;
  }

  /** 是否可重试 */
  get retryable(): boolean {
    return this.apiError.retryable;
  }

  /** 错误代码 */
  get code(): string {
    return this.apiError.code;
  }
}

// ==================== 公共 API ====================

/**
 * 客户端 API 客户端。
 *
 * 使用前可在 EntryAbility 中设置 baseUrl:
 *   AppStorage.setOrCreate<string>('apiBaseUrl', 'http://192.168.1.100:8000');
 */
export interface ServerPackage {
  workshopId: string;
  title: string;
  sizeBytes: number;
  progress: number;
}

export interface ServerStatus {
  /** ready | unknown | expired | missing */
  steamState: string;
  cacheUsed: number;
  cacheQuota: number;
  diskFree: number;
  tasks: ServerPackage[];
}

export class ApiClient {
  /** 官方公开元数据只发送作品 ID。用户库的身份和会话始终在本地 WebView。 */
  static async publishedWorkshopDetails(ids: string[]): Promise<WallpaperItemDetail[]> {
    if (ids.length === 0 || ids.length > PUBLIC_WORKSHOP_BATCH_SIZE || !ids.every(isValidWorkshopId)) {
      throw new Error('作品编号无效');
    }
    const request: http.HttpRequest = http.createHttp();
    try {
      const form: string[] = ['itemcount=' + ids.length];
      for (let i: number = 0; i < ids.length; i++) {
        form.push('publishedfileids%5B' + i + '%5D=' + encodeURIComponent(ids[i]));
      }
      const response: http.HttpResponse = await request.request(PUBLISHED_FILES_URL, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json' },
        extraData: form.join('&'), expectDataType: http.HttpDataType.STRING,
        usingCache: false, usingProxy: ProxyHttpPolicy.proxyForUrl(PUBLISHED_FILES_URL),
        connectTimeout: DIRECT_CONNECT_TIMEOUT_MS, readTimeout: DIRECT_REQUEST_TIMEOUT_MS, maxLimit: 2 * 1024 * 1024,
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error('公开作品元数据暂时不可用');
      }
      return parsePublishedWorkshopDetails(response.result, ids);
    } finally {
      request.destroy();
    }
  }

  /**
   * 获取后端能力清单 — 客户端启动时调用。
   *
   * GET /api/v1/config
   */
  static async config(workshopId: string = ''): Promise<BackendConfig> {
    const suffix: string = isValidWorkshopId(workshopId) ? '?workshop_id=' + encodeURIComponent(workshopId) : '';
    const body: string = await httpGet('/api/v1/config' + suffix);
    const raw: Record<string, Object> = parseJsonObject(body, 'config');
    const downloadEnabled: boolean = (raw['download_enabled'] as boolean) ?? false;
    return {
      downloadEnabled: downloadEnabled,
      cachedPackageAvailable: raw['cached_package_available'] === true,
      downloaderAvailable: (raw['downloader_available'] as boolean) ?? downloadEnabled,
      backendVersion: (raw['backend_version'] as string) ?? '0.0.0',
      steamApiKeyConfigured: (raw['steam_api_key_configured'] as boolean) ?? false,
      cacheQuotaBytes: (raw['cache_quota_bytes'] as number) ?? 0,
      // 旧版后端没有此字段时，按技术规范的 20 分钟任务上限兼容。
      downloadTimeoutSeconds: (raw['download_timeout_seconds'] as number) ?? 1200,
      reportsAvailable: raw['workshop_reports_available'] === true,
    };
  }

  /**
   * 健康检查。
   *
   * GET /api/v1/health
   */
  static async health(): Promise<HealthStatus> {
    const body: string = await httpGet('/api/v1/health');
    const raw: Record<string, Object> = parseJsonObject(body, 'health');
    const queueRaw: Record<string, Object> = raw['queue'] as Record<string, Object> ?? {};
    const cacheRaw: Record<string, Object> = raw['cache'] as Record<string, Object> ?? {};
    return {
      status: (raw['status'] as string) ?? 'unknown',
      uptimeSeconds: (raw['uptime_seconds'] as number) ?? 0,
      queue: {
        queued: (queueRaw['queued'] as number) ?? 0,
        running: (queueRaw['running'] as number) ?? 0,
      },
      cache: {
        usedBytes: (cacheRaw['used_bytes'] as number) ?? 0,
        limitBytes: (cacheRaw['limit_bytes'] as number) ?? 0,
      },
    };
  }

  /**
   * 搜索 Workshop 壁纸。
   *
   * GET /api/v1/workshop/search?q=...&sort=...&cursor=...&page_size=...&tags=...
   */
  static async search(
    query: string = '',
    sort: string = 'trend',
    cursor: string = '*',
    pageSize: number = 24,
    tags: string[] = [],
  ): Promise<SearchResult> {
    const params: string[] = [];
    if (query.length > 0) {
      params.push(`q=${encodeURIComponent(query)}`);
    }
    params.push(`sort=${encodeURIComponent(sort)}`);
    params.push(`cursor=${encodeURIComponent(cursor)}`);
    params.push(`page_size=${Math.min(pageSize, 50)}`);
    // 后端只是直连发现页的兜底，也必须继承同一内容分级开关；
    // 否则网络源切换时会突然展示直连路径过滤掉的高分级内容。
    const backendTags: string[] = tags.slice();
    const everyoneOnly: boolean = AppStorage.get<boolean>('contentEveryoneOnly') ?? true;
    if (everyoneOnly && backendTags.indexOf(EVERYONE_RATING_TAG) < 0) {
      backendTags.push(EVERYONE_RATING_TAG);
    }
    if (backendTags.length > 0) {
      params.push(`tags=${encodeURIComponent(backendTags.join(','))}`);
    }

    const path: string = `/api/v1/workshop/search?${params.join('&')}`;
    const body: string = await httpGet(path);
    const raw: Record<string, Object> = parseJsonObject(body, 'search');

    const rawItemsValue: Object | undefined = raw['items'];
    if (!Array.isArray(rawItemsValue)) {
      throw new ApiClientException({
        code: 'INVALID_SEARCH_RESPONSE', message: '无法解析 Workshop 列表', retryable: true, requestId: '',
      });
    }
    const rawItems: Object[] = rawItemsValue as Object[];
    const items: WallpaperItem[] = [];
    for (let i: number = 0; i < rawItems.length; i++) {
      items.push(mapToWallpaperItem(rawItems[i] as Record<string, Object>));
    }

    return {
      items: items,
      nextCursor: (raw['next_cursor'] as string) ?? '',
      total: (raw['total'] as number) ?? 0,
    };
  }

  /**
   * 获取单个壁纸详情。
   *
   * GET /api/v1/workshop/items/{workshopId}
   */
  static async detail(workshopId: string, verifyApp: boolean = false): Promise<WallpaperItemDetail> {
    const normalizedWorkshopId: string = workshopId.trim();
    if (!isValidWorkshopId(normalizedWorkshopId)) {
      throw new ApiClientException({
        code: 'WORKSHOP_INVALID_ID',
        message: normalizedWorkshopId.length === 0 ? '缺少 Workshop ID' : 'Workshop ID 无效',
        retryable: false,
        requestId: '',
      });
    }
    const path: string = `/api/v1/workshop/items/${encodeURIComponent(normalizedWorkshopId)}` + (verifyApp ? '?verify_app=true' : '');
    const body: string = await httpGet(path);
    const raw: Record<string, Object> = parseJsonObject(body, 'detail');

    const base: WallpaperItem = mapToWallpaperItem(raw);
    if (base.workshopId !== normalizedWorkshopId ||
      (verifyApp && Number(raw['consumer_app_id']) !== 431960)) {
      throw new ApiClientException({
        code: 'WORKSHOP_DETAIL_MISMATCH', message: '无法确认这是所选的 Wallpaper Engine 作品', retryable: false, requestId: '',
      });
    }
    return {
      workshopId: base.workshopId,
      title: base.title,
      author: base.author,
      previewUrl: base.previewUrl,
      fileSizeBytes: base.fileSizeBytes,
      tags: base.tags,
      score: base.score,
      wallpaperType: base.wallpaperType,
      resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      description: (raw['description'] as string) ?? '',
      createdAt: (raw['created_at'] as string) ?? '',
      updatedAt: (raw['updated_at'] as string) ?? '',
    };
  }

  /**
   * 直连 Steam Workshop 详情页。
   *
   * 公开详情页不需要登录即可读取标题、作者、预览图和描述；登录后的
   * 收藏/订阅内容仍由本地 WebView 会话处理。此路径用于后端不可用时
   * 保证详情页仍能打开，并与搜索页使用同一代理策略。
   */
  static async detailDirect(workshopId: string, verifyApp: boolean = false): Promise<WallpaperItemDetail> {
    const normalizedWorkshopId: string = workshopId.trim();
    if (!isValidWorkshopId(normalizedWorkshopId)) {
      throw new ApiClientException({
        code: 'STEAM_DETAIL_INVALID_ID',
        message: normalizedWorkshopId.length === 0 ? '缺少 Workshop ID' : 'Workshop ID 无效',
        retryable: false,
        requestId: '',
      });
    }
    const url: string = buildSteamCommunityUrl(
      '/sharedfiles/filedetails/?id=' + encodeURIComponent(normalizedWorkshopId));
    const official: boolean = getSteamCommunityBaseUrl() === DEFAULT_STEAM_COMMUNITY_BASE_URL;
    if (official && verifyApp) {
      const exact: WallpaperItemDetail | null = await ApiClient.tryPublishedDetail(normalizedWorkshopId);
      if (exact !== null) { return exact; }
    }
    try {
      return await ApiClient.fetchDetailAndParse(url, normalizedWorkshopId, verifyApp);
    } catch (error) {
      if (official && !verifyApp) {
        const exact: WallpaperItemDetail | null = await ApiClient.tryPublishedDetail(normalizedWorkshopId);
        if (exact !== null) { return exact; }
      }
      throw error as Error;
    }
  }

  private static async tryPublishedDetail(id: string): Promise<WallpaperItemDetail | null> {
    try {
      const items: WallpaperItemDetail[] = await ApiClient.publishedWorkshopDetails([id]);
      return items.length > 0 ? items[0] : null;
    } catch (_error) {
      return null;
    }
  }

  /**
   * 发起下载请求。
   */
  static async download(workshopId: string): Promise<Record<string, Object>> {
    const body: string = await httpPost(
      '/api/v1/workshop/download',
      { 'workshop_id': workshopId },
    );
    return parseJsonObject(body, 'download');
  }

  /** 自建后端的状态与已存作品；需要访问令牌。 */
  static async serverStatus(): Promise<ServerStatus> {
    const raw: Record<string, Object> = parseJsonObject(await httpGet('/api/v1/status'), 'serverStatus');
    const tasks: Record<string, Object>[] = Array.isArray(raw['tasks']) ? raw['tasks'] as Record<string, Object>[] : [];
    return {
      steamState: (raw['steam_state'] as string) ?? 'unknown',
      cacheUsed: (raw['cache_used_bytes'] as number) ?? 0,
      cacheQuota: (raw['cache_quota_bytes'] as number) ?? 0,
      diskFree: (raw['disk_free_bytes'] as number) ?? 0,
      tasks: tasks.map((task: Record<string, Object>): ServerPackage => ({ workshopId: String(task['workshop_id']), title: '', sizeBytes: 0,
        progress: (task['progress'] as number) ?? 0 })),
    };
  }

  static async serverPackages(): Promise<ServerPackage[]> {
    const raw: Record<string, Object> = parseJsonObject(await httpGet('/api/v1/storage'), 'serverPackages');
    const items: Record<string, Object>[] = Array.isArray(raw['items']) ? raw['items'] as Record<string, Object>[] : [];
    return items.map((item: Record<string, Object>): ServerPackage => ({ workshopId: String(item['workshop_id']), title: (item['title'] as string) ?? '',
      sizeBytes: (item['size_bytes'] as number) ?? 0, progress: 100 }));
  }

  static async removeServerPackage(workshopId: string): Promise<void> {
    await httpDelete(`/api/v1/storage/${encodeURIComponent(workshopId)}.zip`);
  }

  static async clearServerPackages(): Promise<void> { await httpDelete('/api/v1/storage'); }

  static async reportWorkshopItem(workshopId: string, reason: string): Promise<void> {
    await httpPost(`/api/v1/workshop/items/${encodeURIComponent(workshopId)}/reports`, { 'reason': reason });
  }

  /** 发起并映射一个原始 Workshop 下载任务。 */
  static async createDownloadTask(workshopId: string): Promise<DownloadTask> {
    const raw: Record<string, Object> = await ApiClient.download(workshopId);
    return mapDownloadTask(raw);
  }

  /** 查询原始 Workshop 下载任务状态。 */
  static async downloadTaskStatus(taskId: string): Promise<DownloadTask> {
    const body: string = await httpGet(
      `/api/v1/workshop/tasks/${encodeURIComponent(taskId)}`
    );
    return mapDownloadTask(parseJsonObject(body, 'downloadTaskStatus'));
  }

  /** 取消仍在排队的原始 Workshop 下载任务。 */
  static async cancelDownloadTask(taskId: string): Promise<DownloadTask> {
    const body: string = await httpDelete(
      `/api/v1/workshop/tasks/${encodeURIComponent(taskId)}`
    );
    return mapDownloadTask(parseJsonObject(body, 'cancelDownloadTask'));
  }

  /** Deliver each response chunk directly to the caller's temporary file. */
  static async streamDownload(
    pathOrUrl: string,
    maxBytes: number,
    timeoutMs: number,
    receive: (chunk: ArrayBuffer, offset: number, total: number) => void,
    validateSize: (total: number) => void,
    setCancel: (cancel: (() => void) | null) => void,
  ): Promise<number> {
    const httpRequest: http.HttpRequest = http.createHttp();
    let timer: number = -1;
    try {
      return await new Promise<number>((resolve: (bytes: number) => void, reject: (error: Object) => void): void => {
        let finished: boolean = false;
        let ended: boolean = false;
        let status: number = 0;
        let bytes: number = 0;
        let expected: number = -1;
        const fail = (error: Object): void => {
          if (finished) { return; }
          finished = true;
          reject(error);
        };
        const complete = (): void => {
          if (finished || !ended || status === 0) { return; }
          if (bytes === 0 || (expected >= 0 && expected !== bytes)) {
            fail(new Error('原始资源传输不完整，请重试'));
            return;
          }
          finished = true;
          resolve(bytes);
        };
        setCancel((): void => fail(new Error('已取消原始资源下载')));
        timer = setTimeout((): void => fail(new Error('原始资源下载超时，请稍后重试')), timeoutMs);
        httpRequest.on('headersReceive', (headers: Object): void => {
          if (finished) { return; }
          const fields = headers as Record<string, Object>;
          const field: string | undefined = Object.keys(fields).find((key: string): boolean =>
            key.toLowerCase() === 'content-length');
          if (field === undefined) { expected = -1; return; }
          const length: number = Number(fields[field]);
          if (!Number.isSafeInteger(length) || length < 0 || length > maxBytes) {
            fail(new Error('原始资源超过缓存上限或长度无效'));
            return;
          }
          try {
            expected = length;
            validateSize(expected);
          } catch (error) { fail(error as Error); }
        });
        httpRequest.on('dataReceive', (chunk: ArrayBuffer): void => {
          if (finished || chunk.byteLength === 0) { return; }
          const next: number = bytes + chunk.byteLength;
          if (next > maxBytes || (expected >= 0 && next > expected)) {
            fail(new Error('原始资源超过缓存上限或长度无效'));
            return;
          }
          try {
            receive(chunk, bytes, Math.max(0, expected));
            bytes = next;
          } catch (error) { fail(error as Error); }
        });
        httpRequest.on('dataEnd', (): void => {
          ended = true;
          complete();
        });
        httpRequest.requestInStream(resolveBackendUrl(pathOrUrl), {
          method: http.RequestMethod.GET,
          header: withBackendAuth(getBackendBaseUrl(), { 'Accept': 'application/zip,application/octet-stream', 'Accept-Encoding': 'identity' }),
          connectTimeout: REQUEST_TIMEOUT_MS, readTimeout: timeoutMs,
          usingCache: false, usingProxy: false,
        }).then((responseCode: number): void => {
          if (responseCode !== 200) {
            fail(new ApiClientException({
              code: `DOWNLOAD_HTTP_${responseCode}`, message: `原始资源下载失败 (${responseCode})`,
              retryable: responseCode === 429 || responseCode >= 500, requestId: '',
            }));
            return;
          }
          status = responseCode;
          complete();
        }).catch((error: Error): void => fail(error));
      });
    } finally {
      if (timer >= 0) { clearTimeout(timer); }
      setCancel(null);
      httpRequest.destroy();
    }
  }

  /**
   * 直连 Steam Workshop 获取热门壁纸 (无需后端)。
   */
  static async trendingDirect(
    page: number = 1,
    tags: string[] = [],
    browseSort: string = 'trend',
  ): Promise<SearchResult> {
    const normalizedPage: number = normalizeDirectPage(page);
    const wallpaperType: WallpaperType = inferDirectWallpaperType(tags, '');
    // 只接受 Steam 支持的排序值，避免路由参数拼进 URL。
    const safeSort: string = ['trend', 'mostrecent', 'totaluniquesubscribers'].indexOf(browseSort) >= 0
      ? browseSort : 'trend';
    const params: string[] = [
      'appid=431960',
      'section=readytouseitems',
      'browsesort=' + safeSort,
      'p=' + normalizedPage.toString(),
    ];
    appendWorkshopTags(params, tags);
    appendContentRatingTag(params);
    const url: string = buildSteamCommunityUrl('/workshop/browse/?' + params.join('&'));
    return await ApiClient.fetchAndParse(url, normalizedPage + 1, wallpaperType);
  }

  /**
   * 直连 Steam Workshop 搜索 (无需后端)。
   */
  static async searchDirect(query: string, page: number = 1, tags: string[] = [],
    browseSort: string = 'trend'): Promise<SearchResult> {
    const normalizedPage: number = normalizeDirectPage(page);
    const wallpaperType: WallpaperType = inferDirectWallpaperType(tags, '');
    const encoded: string = encodeURIComponent(query);
    const params: string[] = [
      'appid=431960',
      'section=readytouseitems',
      'searchtext=' + encoded,
      'browsesort=' + (['trend', 'mostrecent', 'totaluniquesubscribers'].includes(browseSort) ? browseSort : 'trend'),
      'p=' + normalizedPage.toString(),
    ];
    appendWorkshopTags(params, tags);
    appendContentRatingTag(params);
    const url: string = buildSteamCommunityUrl('/workshop/browse/?' + params.join('&'));
    return await ApiClient.fetchAndParse(url, normalizedPage + 1, wallpaperType);
  }

  /**
   * 抓取 Steam Workshop 页面并解析 HTML。
   */
  private static buildDirectRequestOptions(url: string): http.HttpRequestOptions {
    return {
      method: http.RequestMethod.GET,
      // 关闭系统 HTTP 缓存：下拉刷新必须拿到 Steam 当前页面，而不是上一次的缓存响应。
      header: { 'Accept': 'text/html', 'User-Agent': 'Mozilla/5.0', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      readTimeout: DIRECT_REQUEST_TIMEOUT_MS,
      connectTimeout: DIRECT_CONNECT_TIMEOUT_MS,
      usingProxy: ProxyHttpPolicy.proxyForUrl(url),
    };
  }

  /**
   * 带 3 次指数退避（1s, 2s, 4s）的直连 HTML 抓取。
   * 仅对超时、5xx 与连接异常重试；4xx 立即失败不重试（CODEWALK Rule 12）。
   */
  private static async fetchDirectHtmlWithRetry(
    url: string,
    errorCodePrefix: string,
    emptyCode: string,
    emptyMessage: string,
  ): Promise<string> {
    let lastError: ApiClientException | null = null;
    const browse: boolean = errorCodePrefix === 'STEAM_WORKSHOP';
    const retries: number = browse ? 0 : DIRECT_RETRY_DELAYS_MS.length;
    for (let attempt: number = 0; attempt <= retries; attempt++) {
      const httpReq: http.HttpRequest = http.createHttp();
      try {
        const options: http.HttpRequestOptions = ApiClient.buildDirectRequestOptions(url);
        if (browse) { options.connectTimeout = 1500; options.readTimeout = 2500; }
        const resp: http.HttpResponse = await httpReq.request(url, options);
        const responseCode: number = resp.responseCode;
        const html: string = (resp.result as string) ?? '';
        if (responseCode >= 200 && responseCode < 300) {
          if (html.length > 0) {
            return html;
          }
          lastError = new ApiClientException({
            code: emptyCode,
            message: emptyMessage,
            retryable: true,
            requestId: '',
          });
        } else if (responseCode >= 400 && responseCode < 500) {
          throw new ApiClientException({
            code: `${errorCodePrefix}_HTTP_${responseCode}`,
            message: `Steam Workshop 返回错误 (${responseCode})`,
            retryable: responseCode === 429,
            requestId: '',
          });
        } else {
          lastError = new ApiClientException({
            code: `${errorCodePrefix}_HTTP_${responseCode}`,
            message: `Steam Workshop 返回错误 (${responseCode})`,
            retryable: responseCode >= 500,
            requestId: '',
          });
          hilog.warn(DOMAIN, TAG,
            `Direct Steam HTML status=${responseCode}, attempt=${attempt + 1}`);
        }
      } catch (error) {
        if (error instanceof ApiClientException) {
          throw error;
        }
        const bizErr: BusinessError = error as BusinessError;
        hilog.warn(DOMAIN, TAG,
          `Direct Steam HTML error: code=${bizErr.code}, attempt=${attempt + 1}`);
        lastError = new ApiClientException({
          code: emptyCode,
          message: emptyMessage,
          retryable: true,
          requestId: '',
        });
      } finally {
        httpReq.destroy();
      }
      if (attempt < retries) {
        await delayMs(DIRECT_RETRY_DELAYS_MS[attempt]);
      }
    }
    throw lastError ?? new ApiClientException({
      code: emptyCode,
      message: emptyMessage,
      retryable: true,
      requestId: '',
    });
  }

  private static async fetchAndParse(
    url: string,
    nextPage: number,
    wallpaperType: WallpaperType = WallpaperType.UNKNOWN,
  ): Promise<SearchResult> {
    hilog.info(DOMAIN, TAG, 'Direct Steam Workshop request');
    const html: string = await ApiClient.fetchDirectHtmlWithRetry(
      url,
      'STEAM_WORKSHOP',
      'STEAM_UNREACHABLE',
      '无法访问 Steam Workshop',
    );

    const items: WallpaperItem[] = [];
    const ids: string[] = extractDirectWorkshopIds(html, 30);
    if (ids.length === 0 && !isExplicitEmptyWorkshopPage(html)) {
      throw new ApiClientException({
        code: 'STEAM_BROWSE_UNRECOGNIZED', message: '无法解析 Workshop 列表', retryable: true, requestId: '',
      });
    }
    for (let i: number = 0; i < ids.length; i++) {
      const metadata: DirectWorkshopCardMetadata = parseDirectWorkshopCardMetadata(html, ids[i]);
      const item: WallpaperItem = {
        workshopId: ids[i],
        title: metadata.title,
        // 公开列表页没有可靠作者字段，避免把占位文本呈现成真实作者。
        author: '',
        previewUrl: metadata.previewUrl,
        fileSizeBytes: 0,
        tags: [],
        score: 0.0,
        wallpaperType: wallpaperType,
        resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      } as WallpaperItem;
      items.push(item);
    }
    const nextCursor: string =
      items.length >= DIRECT_NEXT_PAGE_THRESHOLD ? nextPage.toString() : '';
    hilog.info(DOMAIN, TAG, `直连解析: ${items.length} 个壁纸`);
    const searchResult: SearchResult = { items: items, nextCursor: nextCursor, total: items.length };
    return searchResult;
  }

  /** 抓取并解析单个 Steam Workshop 详情页。 */
  private static async fetchDetailAndParse(
    url: string,
    workshopId: string,
    verifyApp: boolean,
  ): Promise<WallpaperItemDetail> {
    hilog.info(DOMAIN, TAG, 'Direct Steam Workshop detail request');
    const html: string = await ApiClient.fetchDirectHtmlWithRetry(
      url,
      'STEAM_DETAIL',
      'STEAM_DETAIL_UNAVAILABLE',
      '无法读取 Steam Workshop 详情',
    );

    const titleReg: RegExp = /<div\s+class=["']workshopItemTitle["'][^>]*>([\s\S]*?)<\/div>/i;
    const titleMatch: RegExpExecArray | null = titleReg.exec(html);
    // 归属只从标题之前的 Workshop 导航读取，作品正文可以引用其他游戏。
    const head: string = titleMatch === null ? '' : html.substring(0, titleMatch.index);
    const app: RegExpExecArray | null =
      /href\s*=\s*["'](?:https?:\/\/steamcommunity\.com)?\/app\/(\d+)\/workshop\/?(?:[?#][^"']*)?["']/i.exec(head);
    if ((app !== null && app[1] !== '431960') || (verifyApp && app === null)) {
      throw new ApiClientException({
        code: 'WORKSHOP_DETAIL_MISMATCH', message: '无法确认这是所选的 Wallpaper Engine 作品', retryable: false, requestId: '',
      });
    }
    const title: string = titleMatch === null
      ? ''
      : plainTextFromHtml(titleMatch[1]).replace(/\n+/g, ' ').trim();
    const descReg: RegExp = /<div\s+class=["']workshopItemDescription["'][^>]*>([\s\S]*?)<\/div>/i;
    const descMatch: RegExpExecArray | null = descReg.exec(html);
    const description: string = descMatch === null
      ? ''
      : plainTextFromHtml(descMatch[1]).substring(0, 2000);

    const authorReg: RegExp = /<a[^>]+href=["']https?:\/\/steamcommunity\.com\/(?:profiles\/\d+|id\/[^"']+)\/myworkshopfiles\/\?appid=\d+["'][^>]*>([\s\S]*?)<\/a>/i;
    const authorMatch: RegExpExecArray | null = authorReg.exec(html);
    let author: string = authorMatch === null
      ? ''
      : plainTextFromHtml(authorMatch[1]).replace(/\n+/g, ' ').trim();
    if (author.toLowerCase().indexOf("'s workshop") >= 0) {
      author = author.substring(0, author.toLowerCase().indexOf("'s workshop")).trim();
    }

    const previewUrl: string = toUnpaddedWorkshopDetailImage(findWorkshopPreviewUrl(html));

    const tags: string[] = [];
    const tagReg: RegExp = /<a\s+href=["'][^"']*browsesort=[^"']*&(?:amp;)?requiredtags[^"']*["'][^>]*>([^<]*)<\/a>/gi;
    let tagMatch: RegExpExecArray | null = tagReg.exec(html);
    while (tagMatch !== null && tags.length < 20) {
      const tag: string = plainTextFromHtml(tagMatch[1]).replace(/\n+/g, ' ').trim();
      if (tag.length > 0 && tags.indexOf(tag) < 0) {
        tags.push(tag);
      }
      tagMatch = tagReg.exec(html);
    }

    if (title.length === 0 && previewUrl.length === 0) {
      throw new ApiClientException({
        code: 'STEAM_DETAIL_UNAVAILABLE',
        message: 'Steam Workshop 详情格式不可识别',
        retryable: true,
        requestId: '',
      });
    }

    return {
      workshopId: workshopId,
      title: title.length > 0 ? title : `Workshop 壁纸 ${workshopId}`,
      author: author,
      previewUrl: previewUrl,
      fileSizeBytes: parseDirectFileSize(html),
      tags: tags,
      score: 0.0,
      wallpaperType: inferDirectWallpaperType(tags, title),
      resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      description: description,
      createdAt: '',
      updatedAt: '',
    };
  }
}
