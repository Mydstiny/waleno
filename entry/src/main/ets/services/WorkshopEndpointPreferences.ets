import { preferences } from '@kit.ArkData';

type WorkshopEndpointKey = 'apiBaseUrl' | 'steamCommunityBaseUrl';

/** 旧版允许保存完整链接。只保留可以继续拼接请求路径的根地址。 */
export function readWorkshopEndpointPreference(
  store: preferences.Preferences,
  key: WorkshopEndpointKey,
  fallback: string,
): string {
  const stored = store.getSync(key, fallback);
  if (typeof stored !== 'string') {
    return fallback;
  }
  const root: string = stored.split(/[?#]/, 1)[0].trim();
  const value: string = /^https?:\/\/[^/]*@/i.test(root) ? fallback : root;
  if (value !== stored) {
    try {
      store.putSync(key, value);
      store.flushSync();
    } catch (_error) {
      // 即使本次写入失败，当前进程也仅使用清理后的地址。
    }
  }
  return value;
}
