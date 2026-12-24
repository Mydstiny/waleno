/**
 * NetworkStatus.ets — 设备联网状态查询与变化监听。
 *
 * 只用于界面决策（离线时立即显示离线态、恢复后自动刷新），
 * 不代表 Steam 一定可达：有网但 Steam 被阻断仍由请求失败路径处理。
 */
import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'NetworkStatus';

/** 当前是否存在可上网的默认网络；查询异常时按“有网”处理，避免误报离线。 */
export function isNetworkAvailable(): boolean {
  try {
    if (!connection.hasDefaultNetSync()) {
      return false;
    }
    const net: connection.NetHandle = connection.getDefaultNetSync();
    const caps: connection.NetCapabilities = connection.getNetCapabilitiesSync(net);
    const netCaps: connection.NetCap[] = caps.networkCap ?? [];
    return netCaps.length === 0 || netCaps.indexOf(connection.NetCap.NET_CAPABILITY_INTERNET) >= 0;
  } catch (_error) {
    return true;
  }
}

/** 监听默认网络的可用/丢失；页面离场时必须 stop()。 */
export class NetworkWatcher {
  private netConnection: connection.NetConnection | null = null;
  private generation: number = 0;

  start(onAvailable: () => void, onLost: () => void): void {
    this.stop();
    const currentGen: number = this.generation;
    try {
      const netConnection: connection.NetConnection = connection.createNetConnection();
      netConnection.on('netAvailable', (): void => {
        if (currentGen !== this.generation) { return; }
        onAvailable();
      });
      netConnection.on('netLost', (): void => {
        if (currentGen !== this.generation) { return; }
        onLost();
      });
      netConnection.on('netUnavailable', (): void => {
        if (currentGen !== this.generation) { return; }
        onLost();
      });
      this.netConnection = netConnection;
      netConnection.register((error): void => {
        if (error) {
          hilog.warn(DOMAIN, TAG, `Register network watcher failed: ${error.code}`);
        }
        // stop() 或新的 start() 可能在 register 异步回调前发生，此时须立即注销旧连接防泄漏。
        if (currentGen !== this.generation) {
          try {
            netConnection.unregister((): void => {});
          } catch (_unregisterError) {
            // 已注销时忽略。
          }
        }
      });
    } catch (_error) {
      if (currentGen === this.generation) {
        this.netConnection = null;
      }
    }
  }

  stop(): void {
    this.generation += 1;
    if (this.netConnection === null) {
      return;
    }
    const netConnection: connection.NetConnection = this.netConnection;
    this.netConnection = null;
    try {
      netConnection.unregister((): void => {});
    } catch (_error) {
      // 已注销或注册未完成时无需处理。
    }
  }
}
