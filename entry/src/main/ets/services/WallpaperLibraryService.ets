/**
 * WallpaperLibraryService.ets — Steam 用户库数据服务。
 *
 * 用户库 ID 由 SteamLibraryBridge 在本地 WebView 中提取；本服务只负责
 * 通过公开详情接口补全卡片数据，不接触 Cookie、Token 或原始页面内容。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ApiClient, PUBLIC_WORKSHOP_BATCH_SIZE } from './ApiClient';
import { WallpaperItem, WallpaperType } from '../model/WallpaperItem';

const DOMAIN = 0x0010;
const TAG = 'WallpaperLibraryService';
// 与 SteamLibraryBridge/SteamLibraryCache 的 200 条有界上限保持一致，避免
// WebView 已提取的后半段订阅/收藏在详情补全前被静默丢弃。
const MAX_LIBRARY_ITEMS: number = 200;
const RESOLVE_CONCURRENCY: number = 4;

export type WallpaperLibraryProgress = (
  batch: WallpaperItem[],
  completedCount: number,
  totalCount: number,
) => void;

function findFallbackItem(id: string, fallbackItems: WallpaperItem[]): WallpaperItem | null {
  for (let i: number = 0; i < fallbackItems.length; i++) {
    if (fallbackItems[i].workshopId === id) {
      return fallbackItems[i];
    }
  }
  return null;
}

async function resolveOne(id: string, fallbackItems: WallpaperItem[]): Promise<WallpaperItem> {
  try {
    // 用户库优先走 Steam 公开详情页，避免后端不可用时每项先等待长超时。
    return await ApiClient.detailDirect(id);
  } catch (_directError) {
    try {
      return await ApiClient.detail(id);
    } catch (_backendError) {
      hilog.warn(DOMAIN, TAG, 'Detail fallback used for a library item');
      const cachedItem: WallpaperItem | null = findFallbackItem(id, fallbackItems);
      if (cachedItem !== null) {
        return cachedItem;
      }
      return {
        workshopId: id,
        title: `Workshop 壁纸 ${id}`,
        // 详情不可用时只保留 ID，不伪造作者或壁纸类型。
        author: '',
        previewUrl: '',
        fileSizeBytes: 0,
        tags: [],
        score: 0,
        wallpaperType: WallpaperType.UNKNOWN,
      };
    }
  }
}

/**
 * 用公开详情接口补全 WebView 提取的 ID。
 * 详情接口失败时保留 ID 记录，避免一个坏条目让整个用户库消失。
 */
export async function resolveLibraryItems(
  ids: string[],
  onBatch?: WallpaperLibraryProgress,
  shouldCancel?: () => boolean,
  fallbackItems: WallpaperItem[] = [],
): Promise<WallpaperItem[]> {
  const uniqueIds: string[] = [];
  for (let i: number = 0; i < ids.length && uniqueIds.length < MAX_LIBRARY_ITEMS; i++) {
    if (ids[i].length > 0 && uniqueIds.indexOf(ids[i]) < 0) {
      uniqueIds.push(ids[i]);
    }
  }

  const items: WallpaperItem[] = [];
  let fallbackCount: number = 0;
  let publicCards: WallpaperItem[] = [];
  let publicBatchEnd: number = 0;
  for (let start: number = 0; start < uniqueIds.length; start += RESOLVE_CONCURRENCY) {
    if (shouldCancel !== undefined && shouldCancel()) {
      hilog.info(DOMAIN, TAG, `Library resolution cancelled at ${items.length}/${uniqueIds.length}`);
      return items;
    }
    if (start >= publicBatchEnd) {
      publicBatchEnd = Math.min(start + PUBLIC_WORKSHOP_BATCH_SIZE, uniqueIds.length);
      try {
        publicCards = await ApiClient.publishedWorkshopDetails(uniqueIds.slice(start, publicBatchEnd));
        hilog.info(DOMAIN, TAG, 'Verified public Workshop metadata count=%{public}d', publicCards.length);
      } catch (_error) {
        publicCards = [];
      }
      if (shouldCancel !== undefined && shouldCancel()) { return items; }
    }
    const batch: Promise<WallpaperItem>[] = [];
    const end: number = Math.min(start + RESOLVE_CONCURRENCY, uniqueIds.length);
    for (let i: number = start; i < end; i++) {
      const current: WallpaperItem | null = findFallbackItem(uniqueIds[i], publicCards);
      batch.push(current !== null ? Promise.resolve(current) : resolveOne(uniqueIds[i], fallbackItems));
    }
    const resolved: WallpaperItem[] = await Promise.all(batch);
    if (shouldCancel !== undefined && shouldCancel()) {
      hilog.info(DOMAIN, TAG, `Library resolution discarded stale batch at ${items.length}/${uniqueIds.length}`);
      return items;
    }
    for (let i: number = 0; i < resolved.length; i++) {
      if (resolved[i].previewUrl.length === 0) {
        fallbackCount += 1;
      }
      items.push(resolved[i]);
    }
    if (onBatch !== undefined) {
      try {
        onBatch(resolved, items.length, uniqueIds.length);
      } catch (_error) {
        // 页面进度回调失败不应中断剩余详情补全。
        hilog.warn(DOMAIN, TAG, 'Library progress callback failed');
      }
    }
  }
  if (fallbackCount > 0) {
    hilog.info(DOMAIN, TAG, `Library resolution finished total=${items.length} fallbackCount=${fallbackCount}`);
  }
  return items;
}
