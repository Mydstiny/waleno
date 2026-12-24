/**
 * SteamLibraryCache.ets — 用户 Workshop 列表的有限本地缓存。
 *
 * 只保存已经从 Steam 页面提取出的公开 Workshop ID，不保存 Cookie、Token
 * 或原始页面。缓存按已验签的 SteamID 隔离，并限制条目数量，网络暂时不可用
 * 时让用户继续看到上次同步的内容。
 */
import { preferences } from '@kit.ArkData';
import { WallpaperItem, parseWallpaperType } from '../model/WallpaperItem';

export type SteamLibraryKind = 'subscriptions' | 'favorites';

export interface SteamLibraryCacheResult {
  ids: string[];
  updatedAt: number;
  /** 已解析的公开卡片元数据；旧版本缓存没有该字段时为空。 */
  items: WallpaperItem[];
}

interface SteamLibraryCacheEntry {
  ids: string[];
  updatedAt: number;
  items?: WallpaperItem[];
}

const STORE_NAME: string = 'steam_library_cache';
const MAX_CACHED_IDS: number = 200;
const STEAM_ID_PATTERN: RegExp = /^\d{17}$/;

let cachedContext: Context | null = null;

/** 与 SteamAuthService 共用 UIAbility 应用 Context，避免组件上下文产生多份偏好文件。 */
export function initializeSteamLibraryCacheContext(context: Context): void {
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

function getStoreSync(): preferences.Preferences {
  return preferences.getPreferencesSync(getContextInternal(), { name: STORE_NAME });
}

function cacheKey(steamId: string, kind: SteamLibraryKind): string {
  return `${kind}_${steamId}`;
}

function normalizeIds(ids: string[]): string[] {
  const normalized: string[] = [];
  for (let i: number = 0; i < ids.length && normalized.length < MAX_CACHED_IDS; i++) {
    const id: string = ids[i].trim();
    if (!/^\d+$/.test(id) || normalized.indexOf(id) >= 0) {
      continue;
    }
    normalized.push(id);
  }
  return normalized;
}

function boundedText(value: Object, maxLength: number): string {
  const text: string = String(value ?? '').trim();
  return text.substring(0, maxLength);
}

/** 只恢复卡片所需的公开元数据，兼容旧缓存并限制异常数据体积。 */
function normalizeItems(rawItems: Object): WallpaperItem[] {
  if (!Array.isArray(rawItems)) {
    return [];
  }
  const normalized: WallpaperItem[] = [];
  for (let i: number = 0; i < rawItems.length && normalized.length < MAX_CACHED_IDS; i++) {
    const raw: Record<string, Object> = rawItems[i] as Record<string, Object>;
    const workshopId: string = boundedText(raw['workshopId'], 32);
    if (!/^\d+$/.test(workshopId) || normalized.some((item: WallpaperItem): boolean => item.workshopId === workshopId)) {
      continue;
    }
    const rawTags: Object = raw['tags'] ?? [];
    const tags: string[] = Array.isArray(rawTags)
      ? (rawTags as Object[]).slice(0, 12).map((tag: Object): string => boundedText(tag, 64))
      : [];
    const rawSize: number = Number(raw['fileSizeBytes'] ?? 0);
    const rawScore: number = Number(raw['score'] ?? 0);
    normalized.push({
      workshopId: workshopId,
      title: boundedText(raw['title'], 240),
      author: boundedText(raw['author'], 160),
      previewUrl: boundedText(raw['previewUrl'], 1024),
      fileSizeBytes: Number.isFinite(rawSize) && rawSize >= 0 ? rawSize : 0,
      tags: tags,
      score: Number.isFinite(rawScore) ? rawScore : 0,
      wallpaperType: parseWallpaperType(boundedText(raw['wallpaperType'], 32)),
    });
  }
  return normalized;
}

/** 同步保存，确保页面离开或进程回收前数据已经落盘。 */
export function saveSteamLibraryCacheSync(
  steamId: string,
  kind: SteamLibraryKind,
  ids: string[],
  items: WallpaperItem[] = [],
): void {
  const normalizedSteamId: string = steamId.trim();
  if (!STEAM_ID_PATTERN.test(normalizedSteamId)) {
    return;
  }
  const entry: SteamLibraryCacheEntry = {
    ids: normalizeIds(ids),
    updatedAt: Date.now(),
    items: normalizeItems(items as Object),
  };
  const store: preferences.Preferences = getStoreSync();
  store.putSync(cacheKey(normalizedSteamId, kind), JSON.stringify(entry));
  store.flushSync();
}

/** 读取某个已验签账号的缓存列表。 */
export async function readSteamLibraryCache(
  steamId: string,
  kind: SteamLibraryKind,
): Promise<SteamLibraryCacheResult | null> {
  const normalizedSteamId: string = steamId.trim();
  if (!STEAM_ID_PATTERN.test(normalizedSteamId)) {
    return null;
  }
  const store: preferences.Preferences = await preferences.getPreferences(getContextInternal(), STORE_NAME);
  const raw: string = (await store.get(cacheKey(normalizedSteamId, kind), '')) as string;
  if (raw.length === 0) {
    return null;
  }
  try {
    const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const rawIds: Object = parsed['ids'] ?? [];
    const ids: string[] = Array.isArray(rawIds) ? (rawIds as string[]) : [];
    const updatedAt: number = (parsed['updatedAt'] as number) ?? 0;
    const rawItems: Object = parsed['items'] ?? [];
    return {
      ids: normalizeIds(ids),
      updatedAt: Number.isFinite(updatedAt) ? updatedAt : 0,
      items: normalizeItems(rawItems),
    };
  } catch (_error) {
    return null;
  }
}

/** 主动退出时清理当前账号的用户库缓存，避免账号间数据串用。 */
export async function clearSteamLibraryCache(steamId: string): Promise<void> {
  const normalizedSteamId: string = steamId.trim();
  if (!STEAM_ID_PATTERN.test(normalizedSteamId)) {
    return;
  }
  const store: preferences.Preferences = await preferences.getPreferences(getContextInternal(), STORE_NAME);
  await store.delete(cacheKey(normalizedSteamId, 'subscriptions'));
  await store.delete(cacheKey(normalizedSteamId, 'favorites'));
  await store.flush();
}
