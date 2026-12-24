/**
 * WorkshopBrowseCache.ets — 公开 Workshop 卡片的有界离线缓存。
 *
 * 只保存公开列表中已经展示过的卡片元数据，不保存 Cookie、Token、页面
 * 原文或用户库信息。缓存按搜索词、类型筛选和内容分级隔离，网络短暂不可用
 * 时允许发现页明确展示“本地缓存”，避免把过期结果误报为实时数据。
 */
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { bytesToHex, Sha256Digest } from './content/ContentDigest';
import { SearchResult, WallpaperItem, WallpaperType, parseWallpaperType } from '../model/WallpaperItem';
import { getAppContext } from './AppContext';

const ENABLED_KEY: string = '__browse_enabled__';

export function browseCacheEnabled(): boolean {
  try {
    return preferences.getPreferencesSync(getAppContext(), { name: STORE_NAME }).getSync(ENABLED_KEY, true) === true;
  } catch (_error) { return false; }
}

export function setBrowseCacheEnabled(enabled: boolean): boolean {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(getAppContext(), { name: STORE_NAME });
    if (!enabled) { store.clearSync(); }
    store.putSync(ENABLED_KEY, enabled);
    store.flushSync();
    return true;
  } catch (_error) { return false; }
}

const STORE_NAME: string = 'workshop_browse_cache';
const CACHE_INDEX_KEY: string = '__browse_index__';
const MAX_CACHE_ENTRIES: number = 24;
const CACHE_TTL_MS: number = 24 * 60 * 60 * 1000;
const MAX_CACHED_ITEMS: number = 30;
const MAX_TITLE_LENGTH: number = 240;
const MAX_AUTHOR_LENGTH: number = 160;
const MAX_PREVIEW_URL_LENGTH: number = 1024;
const MAX_TAG_LENGTH: number = 64;
const MAX_TAGS: number = 12;

interface WorkshopBrowseCacheEntry {
  updatedAt: number;
  items: WallpaperItem[];
}

interface WorkshopBrowseCacheIndexEntry {
  key: string;
  updatedAt: number;
}

function boundedText(value: Object, maxLength: number): string {
  return String(value ?? '').trim().substring(0, maxLength);
}

/** 使用完整的请求条件。旧格式截断过查询和来源，无法可靠地迁移这些快照。 */
export function buildWorkshopBrowseCacheKey(
  query: string,
  tags: string[],
  sort: string,
  everyoneOnly: boolean,
  steamBaseUrl: string,
  backendBaseUrl: string,
): string {
  const fields: string[] = [query.trim(), sort, everyoneOnly ? 'everyone' : 'all',
    steamBaseUrl, backendBaseUrl, ...tags];
  const digest: Sha256Digest = new Sha256Digest();
  digest.update(new util.TextEncoder().encodeInto(JSON.stringify(fields)));
  return 'browse_v2_' + bytesToHex(digest.digest());
}

function isCurrentKey(key: string): boolean {
  return /^browse_v2_[0-9a-f]{64}$/.test(key);
}

function normalizeItem(raw: Object): WallpaperItem | null {
  const record: Record<string, Object> = raw as Record<string, Object>;
  const workshopId: string = boundedText(record['workshopId'], 32);
  if (!/^\d+$/.test(workshopId)) {
    return null;
  }
  const rawTags: Object = record['tags'] ?? [];
  const tags: string[] = [];
  if (Array.isArray(rawTags)) {
    const values: Object[] = rawTags as Object[];
    for (let i: number = 0; i < values.length && tags.length < MAX_TAGS; i++) {
      const tag: string = boundedText(values[i], MAX_TAG_LENGTH);
      if (tag.length > 0 && tags.indexOf(tag) < 0) {
        tags.push(tag);
      }
    }
  }
  const size: number = Number(record['fileSizeBytes'] ?? 0);
  const score: number = Number(record['score'] ?? 0);
  return {
    workshopId: workshopId,
    title: boundedText(record['title'], MAX_TITLE_LENGTH),
    author: boundedText(record['author'], MAX_AUTHOR_LENGTH),
    previewUrl: boundedText(record['previewUrl'], MAX_PREVIEW_URL_LENGTH),
    fileSizeBytes: Number.isFinite(size) && size >= 0 ? size : 0,
    tags: tags,
    score: Number.isFinite(score) ? score : 0,
    wallpaperType: parseWallpaperType(boundedText(record['wallpaperType'], 32)),
  };
}

function normalizeItems(rawItems: Object): WallpaperItem[] {
  if (!Array.isArray(rawItems)) {
    return [];
  }
  const values: Object[] = rawItems as Object[];
  const items: WallpaperItem[] = [];
  for (let i: number = 0; i < values.length && items.length < MAX_CACHED_ITEMS; i++) {
    const item: WallpaperItem | null = normalizeItem(values[i]);
    if (item !== null && items.every((existing: WallpaperItem): boolean =>
      existing.workshopId !== item.workshopId)) {
      items.push(item);
    }
  }
  return items;
}

function readCacheIndexSync(store: preferences.Preferences): WorkshopBrowseCacheIndexEntry[] {
  try {
    const raw: string = store.getSync(CACHE_INDEX_KEY, '[]') as string;
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const list: Object[] = parsed as Object[];
    const result: WorkshopBrowseCacheIndexEntry[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const record: Record<string, Object> = list[i] as Record<string, Object>;
      const entryKey: string = boundedText(record['key'], 80);
      const updatedAt: number = Number(record['updatedAt'] ?? 0);
      if ((isCurrentKey(entryKey) || /^browse_[0-9a-f]{1,8}$/.test(entryKey)) && Number.isFinite(updatedAt) && updatedAt > 0) {
        result.push({ key: entryKey, updatedAt: updatedAt });
      }
    }
    return result;
  } catch (_error) {
    return [];
  }
}

/** 同步写入并按 LRU 与 24 小时 TTL 回收旧条，保证离线缓存始终有界。 */
export function saveWorkshopBrowseCacheSync(key: string, result: SearchResult): void {
  const normalizedKey: string = key.trim();
  if (!isCurrentKey(normalizedKey) || !browseCacheEnabled()) {
    return;
  }
  const items: WallpaperItem[] = normalizeItems(result.items as Object);
  if (result.items.length > 0 && items.length === 0) {
    return;
  }
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(
      getAppContext(), { name: STORE_NAME },
    );
    const now: number = Date.now();
    const entry: WorkshopBrowseCacheEntry = { updatedAt: now, items: items };
    let raw: string = JSON.stringify(entry);
    const encoder: util.TextEncoder = new util.TextEncoder();
    while (encoder.encodeInto(raw).byteLength > 60000 && items.length > 0) {
      items.pop();
      raw = JSON.stringify(entry);
    }
    if (result.items.length > 0 && items.length === 0) { return; }
    store.putSync(normalizedKey, raw);

    const existing: WorkshopBrowseCacheIndexEntry[] = readCacheIndexSync(store);
    const active: WorkshopBrowseCacheIndexEntry[] = [];
    for (let i: number = 0; i < existing.length; i++) {
      const item: WorkshopBrowseCacheIndexEntry = existing[i];
      if (item.key === normalizedKey) {
        continue;
      }
      if (!isCurrentKey(item.key) || now - item.updatedAt > CACHE_TTL_MS) {
        store.deleteSync(item.key);
        continue;
      }
      active.push(item);
    }
    active.unshift({ key: normalizedKey, updatedAt: now });
    while (active.length > MAX_CACHE_ENTRIES) {
      const evicted: WorkshopBrowseCacheIndexEntry | undefined = active.pop();
      if (evicted !== undefined) {
        store.deleteSync(evicted.key);
      }
    }
    store.putSync(CACHE_INDEX_KEY, JSON.stringify(active));
    store.flushSync();
  } catch (_error) {
    // 缓存失败不能阻断当前网络结果；下一次成功请求仍会尝试覆盖缓存。
  }
}

/** 读取上一次成功加载的公开结果；超过 24 小时自动失效，分页 cursor 不恢复。 */
export async function readWorkshopBrowseCache(key: string): Promise<SearchResult | null> {
  const normalizedKey: string = key.trim();
  if (!isCurrentKey(normalizedKey) || !browseCacheEnabled()) {
    return null;
  }
  try {
    const store: preferences.Preferences = await preferences.getPreferences(
      getAppContext(), STORE_NAME,
    );
    // 读快照、判定过期和更新索引之间不让出执行，避免删掉刚写入的新结果。
    if (store.getSync(ENABLED_KEY, true) !== true) { return null; }
    const raw: string = store.getSync(normalizedKey, '') as string;
    if (raw.length === 0) {
      return null;
    }
    const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const updatedAt: number = Number(parsed['updatedAt'] ?? 0);
    if (!Number.isFinite(updatedAt) || updatedAt <= 0 || Date.now() - updatedAt > CACHE_TTL_MS) {
      try {
        store.deleteSync(normalizedKey);
        const remaining: WorkshopBrowseCacheIndexEntry[] = readCacheIndexSync(store)
          .filter((item: WorkshopBrowseCacheIndexEntry): boolean => item.key !== normalizedKey);
        store.putSync(CACHE_INDEX_KEY, JSON.stringify(remaining));
        store.flushSync();
      } catch (_cleanupError) {
        // 清理失败不影响返回空缓存。
      }
      return null;
    }
    const rawItems: Object = parsed['items'];
    if (!Array.isArray(rawItems)) {
      return null;
    }
    const items: WallpaperItem[] = normalizeItems(rawItems);
    if (rawItems.length > 0 && items.length === 0) {
      return null;
    }
    return { items: items, nextCursor: '', total: items.length, cachedAt: updatedAt };
  } catch (_error) {
    return null;
  }
}

/** 清空本机公开浏览缓存。 */
export function clearWorkshopBrowseCache(): boolean {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(
      getAppContext(), { name: STORE_NAME },
    );
    const enabled: boolean = store.getSync(ENABLED_KEY, true) === true;
    store.clearSync();
    store.putSync(ENABLED_KEY, enabled);
    store.flushSync();
    return true;
  } catch (_error) {
    return false;
  }
}
