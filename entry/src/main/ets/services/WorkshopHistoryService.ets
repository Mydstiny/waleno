/**
 * WorkshopHistoryService.ets — 本地 Workshop 浏览历史。
 *
 * 只保存公开壁纸元数据和访问时间，不保存 Steam Cookie、Token 或账号凭据。
 */
import { preferences } from '@kit.ArkData';
import {
  WallpaperItem,
  WallpaperResourceSource,
  WallpaperType,
  parseWallpaperResourceSource,
  parseWallpaperType,
} from '../model/WallpaperItem';

const STORE_NAME: string = 'workshop_history';
const KEY_ITEMS: string = 'items';
const MAX_ITEMS: number = 40;
const HISTORY_DATA_VERSION: string = 'workshopHistoryVersion';

let cachedContext: Context | null = null;

/** 与身份和用户库缓存一样固定到 UIAbility 应用 Context，避免页面间存储分叉。 */
export function initializeWorkshopHistoryContext(context: Context): void {
  try {
    cachedContext = context.getApplicationContext();
  } catch (_error) {
    cachedContext = context;
  }
}

function getContextInternal(): Context {
  if (cachedContext === null) {
    cachedContext = getContext();
  }
  return cachedContext;
}

interface StoredWorkshopView {
  workshopId: string;
  title: string;
  author: string;
  previewUrl: string;
  fileSizeBytes: number;
  tags: string[];
  score: number;
  wallpaperType: string;
  resourceSource: string;
  visitedAt: number;
}

/** 通知仍驻留返回栈中的最近浏览页重新读取历史。 */
function notifyWorkshopHistoryChanged(): void {
  const current: number = AppStorage.get<number>(HISTORY_DATA_VERSION) ?? 0;
  AppStorage.setOrCreate<number>(HISTORY_DATA_VERSION, current + 1);
}

function readViews(): StoredWorkshopView[] {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(getContextInternal(), { name: STORE_NAME });
    const raw: string = prefs.getSync(KEY_ITEMS, '[]') as string;
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const views: StoredWorkshopView[] = [];
    for (let i: number = 0; i < parsed.length; i++) {
      const value: Record<string, Object> = parsed[i] as Record<string, Object>;
      const workshopId: string = (value['workshopId'] as string) ?? '';
      if (workshopId.length === 0) {
        continue;
      }
      const tagsValue: Object = value['tags'] as Object;
      const tags: string[] = Array.isArray(tagsValue) ? tagsValue as string[] : [];
      const rawFileSize: number = Number(value['fileSizeBytes'] ?? 0);
      const rawScore: number = Number(value['score'] ?? 0);
      const rawVisitedAt: number = Number(value['visitedAt'] ?? 0);
      const rawType: string = typeof value['wallpaperType'] === 'string'
        ? (value['wallpaperType'] as string)
        : WallpaperType.UNKNOWN;
      const rawSource: string = typeof value['resourceSource'] === 'string'
        ? (value['resourceSource'] as string)
        : WallpaperResourceSource.PUBLIC_PREVIEW;
      views.push({
        workshopId: workshopId,
        title: (value['title'] as string) ?? 'Workshop 壁纸',
        author: (value['author'] as string) ?? '',
        previewUrl: (value['previewUrl'] as string) ?? '',
        fileSizeBytes: Number.isFinite(rawFileSize) && rawFileSize >= 0 ? rawFileSize : 0,
        tags: tags,
        score: Number.isFinite(rawScore) ? rawScore : 0,
        wallpaperType: rawType.length > 0 ? rawType : WallpaperType.UNKNOWN,
        resourceSource: rawSource.length > 0 ? rawSource : WallpaperResourceSource.PUBLIC_PREVIEW,
        visitedAt: Number.isFinite(rawVisitedAt) && rawVisitedAt >= 0 ? rawVisitedAt : 0,
      });
    }
    return views;
  } catch (_e) {
    return [];
  }
}

/** 记录一次详情页访问，重复项目会移动到列表最前面。 */
export function recordWorkshopView(item: WallpaperItem): void {
  if (item.workshopId.length === 0) {
    return;
  }
  try {
    const views: StoredWorkshopView[] = readViews()
      .filter((view: StoredWorkshopView): boolean => view.workshopId !== item.workshopId);
    views.unshift({
      workshopId: item.workshopId,
      title: item.title,
      author: item.author,
      previewUrl: item.previewUrl,
      fileSizeBytes: item.fileSizeBytes,
      tags: item.tags.slice(0, 12),
      score: item.score,
      wallpaperType: item.wallpaperType,
      resourceSource: item.resourceSource ?? WallpaperResourceSource.PUBLIC_PREVIEW,
      visitedAt: Date.now(),
    });
    const prefs: preferences.Preferences = preferences.getPreferencesSync(getContextInternal(), { name: STORE_NAME });
    prefs.putSync(KEY_ITEMS, JSON.stringify(views.slice(0, MAX_ITEMS)));
    prefs.flushSync();
    notifyWorkshopHistoryChanged();
  } catch (_e) {
    // 浏览历史是辅助功能，写入失败不影响详情页。
  }
}

/** 返回最近浏览的公开 Workshop 元数据。 */
export function queryRecentWorkshopViews(): WallpaperItem[] {
  return readViews().map((view: StoredWorkshopView): WallpaperItem => ({
    workshopId: view.workshopId,
    title: view.title,
    author: view.author,
    previewUrl: view.previewUrl,
    fileSizeBytes: view.fileSizeBytes,
    tags: view.tags,
    score: view.score,
    wallpaperType: parseWallpaperType(view.wallpaperType),
    resourceSource: parseWallpaperResourceSource(view.resourceSource),
  }));
}

/** 清空本机浏览历史。 */
export function clearRecentWorkshopViews(): boolean {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(getContextInternal(), { name: STORE_NAME });
    prefs.putSync(KEY_ITEMS, '[]');
    prefs.flushSync();
    notifyWorkshopHistoryChanged();
    return true;
  } catch (_e) {
    // 清理失败时保留现有数据，调用方可稍后重试。
    return false;
  }
}
