/**
 * ProxyConnectivityProbe.ets — 应用内代理连通性探测。
 *
 * 只探测公开 Steam Workshop browse HTML；请求显式使用本应用的 127.0.0.1
 * HTTP 代理入口，不影响系统代理，也不携带 Steam Cookie/Token。
 */
import { http } from '@kit.NetworkKit';
import { connection } from '@kit.NetworkKit';
import { proxyConfigStore } from './ProxyConfigStore';
import { ProxyHttpPolicy } from './ProxyHttpPolicy';

const PROBE_TIMEOUT_MS = 6000;

export interface ProxyConnectivityProbeResult {
  ok: boolean;
  code: string;
  message: string;
  responseCode: number;
}

class ProxyConnectivityProbe {
  private static instance: ProxyConnectivityProbe;

  static getInstance(): ProxyConnectivityProbe {
    if (ProxyConnectivityProbe.instance === undefined) {
      ProxyConnectivityProbe.instance = new ProxyConnectivityProbe();
    }
    return ProxyConnectivityProbe.instance;
  }

  async probeWorkshopBrowse(): Promise<ProxyConnectivityProbeResult> {
    const httpRequest = http.createHttp();
    try {
      const response = await httpRequest.request(this.workshopProbeUrl(), {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'text/plain', 'User-Agent': 'Mozilla/5.0' },
        connectTimeout: PROBE_TIMEOUT_MS,
        readTimeout: PROBE_TIMEOUT_MS,
        usingProxy: this.localProxy(),
        expectDataType: http.HttpDataType.STRING,
      });
      const code = Number(response.responseCode ?? 0);
      // 探测只需证明经代理能拿到 Steam 的 HTTP 响应：任何 2xx–4xx 都说明线路已通。
      if (code >= 200 && code < 500) {
        return { ok: true, code: '', message: '', responseCode: code };
      }
      return {
        ok: false,
        code: 'WORKSHOP_HTTP_FAILED',
        message: code > 0 ? `Workshop 探测返回 ${code}，请测速或更换节点` : 'Workshop 探测无响应，请更换节点',
        responseCode: code,
      };
    } catch (_e) {
      return {
        ok: false,
        code: 'WORKSHOP_PROXY_FAILED',
        message: 'Workshop 代理探测失败，请测速或更换节点',
        responseCode: 0,
      };
    } finally {
      httpRequest.destroy();
    }
  }

  private localProxy(): connection.HttpProxy {
    return {
      host: proxyConfigStore.getListenHost(),
      port: proxyConfigStore.getListenPort(),
      exclusionList: [],
    } as connection.HttpProxy;
  }

  /**
   * 代理探测必须与实际 Workshop 访问源一致，镜像/自建反代也要能被验证。
   * 用体积很小的 robots.txt 代替整页 Workshop 列表，启动检测从数秒降到一次往返。
   */
  private workshopProbeUrl(): string {
    return `${ProxyHttpPolicy.getConfiguredBaseUrl()}/robots.txt`;
  }
}

export const proxyConnectivityProbe = ProxyConnectivityProbe.getInstance();
