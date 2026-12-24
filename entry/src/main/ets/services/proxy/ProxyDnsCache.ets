/**
 * ProxyDnsCache.ets — 节点服务器域名解析结果的本地缓存。
 *
 * 启动加速前需要把节点域名解析成 IP；同一订阅每次启动解析结果基本不变，
 * 其中长期解析不了的域名每次都要等到超时。缓存成功与失败结果（6 小时），
 * 冷启动可直接复用，省去固定的等待。只保存公开的节点域名与 IP，不含订阅链接或密钥。
 */
import { preferences } from '@kit.ArkData';
import { getProxyContext } from './ProxyAppContext';
import { isFakeIpAddress } from './ProxyDnsPolicy';

const PREFS_NAME = 'proxy_dns_cache';
/** v2：旧版缓存混入了公共 DNS 的过期结果与路由器假 IP，改用新键，启动时直接丢弃旧数据重新解析。 */
const KEY_ENTRIES = 'entries_v2';
/** 缓存所属的域名策略（策略文本，无策略为空串）；与当前策略不同的旧缓存整体作废。 */
const KEY_SCOPE = 'scope';
const DNS_CACHE_TTL_MS = 6 * 60 * 60 * 1000;
/** 解析失败只短暂缓存：域名可能暂时解析不到，过久不重试会让可用节点一直被标成 DNS 失败。 */
const DNS_FAILED_CACHE_TTL_MS = 10 * 60 * 1000;
const MAX_ENTRIES = 200;

interface DnsCacheEntry {
  host: string;
  /** 解析出的 IP；空串表示解析失败。 */
  ip: string;
  at: number;
}

class ProxyDnsCache {
  private entries: Map<string, DnsCacheEntry> | null = null;
  private scope: string = '';

  /** 切换到当前域名策略的缓存分区；策略变化时丢弃内存中的旧数据，下次读取时按新分区加载。 */
  useScope(scope: string): void {
    if (this.scope !== scope) {
      this.scope = scope;
      this.entries = null;
    }
  }

  private load(): Map<string, DnsCacheEntry> {
    if (this.entries !== null) {
      return this.entries;
    }
    const loaded: Map<string, DnsCacheEntry> = new Map<string, DnsCacheEntry>();
    try {
      const store = preferences.getPreferencesSync(getProxyContext(), { name: PREFS_NAME });
      // 只有保存时的策略与当前策略一致，缓存结果才可复用。
      const storedScope: string = store.getSync(KEY_SCOPE, '') as string;
      const raw: string = storedScope === this.scope ? store.getSync(KEY_ENTRIES, '') as string : '';
      if (raw.length > 0) {
        const parsed = JSON.parse(raw) as Object[];
        for (let i = 0; i < parsed.length; i++) {
          const record = parsed[i] as Record<string, Object>;
          const host = typeof record['host'] === 'string' ? record['host'] as string : '';
          const ip = typeof record['ip'] === 'string' ? record['ip'] as string : '';
          const at = typeof record['at'] === 'number' ? record['at'] as number : 0;
          if (host.length > 0) {
            loaded.set(host, { host: host, ip: ip, at: at });
          }
        }
      }
    } catch (_e) {
      // 缓存损坏时当作空缓存，重新解析即可。
    }
    this.entries = loaded;
    return loaded;
  }

  /** 读取未过期的缓存：返回 IP、''（已知解析失败）或 undefined（无缓存）。 */
  lookup(host: string, now: number = Date.now()): string | undefined {
    const entry: DnsCacheEntry | undefined = this.load().get(host);
    if (entry === undefined) {
      return undefined;
    }
    if (entry.ip.length > 0 && isFakeIpAddress(entry.ip)) {
      // 假 IP 不是节点地址，忽略后重新解析。
      return undefined;
    }
    const ttl: number = entry.ip.length > 0 ? DNS_CACHE_TTL_MS : DNS_FAILED_CACHE_TTL_MS;
    if (now - entry.at > ttl) {
      return undefined;
    }
    return entry.ip;
  }

  save(results: Map<string, string>, now: number = Date.now()): void {
    const entries = this.load();
    results.forEach((ip: string, host: string): void => {
      if (ip.length > 0 && isFakeIpAddress(ip)) {
        // 假 IP 不写入缓存；同时清掉该域名此前的假 IP 记录。
        entries.delete(host);
        return;
      }
      entries.set(host, { host: host, ip: ip, at: now });
    });
    const all: DnsCacheEntry[] = Array.from(entries.values())
      .filter((entry: DnsCacheEntry): boolean => entry.ip.length === 0 || !isFakeIpAddress(entry.ip))
      .sort((a: DnsCacheEntry, b: DnsCacheEntry): number => b.at - a.at)
      .slice(0, MAX_ENTRIES);
    this.entries = new Map<string, DnsCacheEntry>();
    for (let i = 0; i < all.length; i++) {
      this.entries.set(all[i].host, all[i]);
    }
    try {
      const store = preferences.getPreferencesSync(getProxyContext(), { name: PREFS_NAME });
      store.putSync(KEY_SCOPE, this.scope);
      store.putSync(KEY_ENTRIES, JSON.stringify(all));
      store.flushSync();
    } catch (_e) {
      // 写缓存失败不影响本次启动。
    }
  }
}

export const proxyDnsCache = new ProxyDnsCache();
