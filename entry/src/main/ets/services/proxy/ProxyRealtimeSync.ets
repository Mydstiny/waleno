/**
 * ProxyRealtimeSync.ets — 代理公开状态实时同步信号。
 *
 * 只广播一个递增版本号，不携带订阅 URL、节点密钥或原始 YAML。
 * UI 组件通过 @StorageLink + @Watch 监听后重新读取公开 store。
 */
const KEY_PROXY_DATA_VERSION = 'proxyDataVersion';

class ProxyRealtimeSync {
  private static instance: ProxyRealtimeSync;

  static getInstance(): ProxyRealtimeSync {
    if (ProxyRealtimeSync.instance === undefined) {
      ProxyRealtimeSync.instance = new ProxyRealtimeSync();
    }
    return ProxyRealtimeSync.instance;
  }

  notifyChanged(): void {
    const current = AppStorage.get<number>(KEY_PROXY_DATA_VERSION) ?? 0;
    AppStorage.setOrCreate<number>(KEY_PROXY_DATA_VERSION, current + 1);
  }
}

export const proxyRealtimeSync = ProxyRealtimeSync.getInstance();
