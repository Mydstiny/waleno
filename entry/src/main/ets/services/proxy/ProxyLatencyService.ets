/**
 * ProxyLatencyService.ets — 节点统一延迟测试。
 *
 * 优先走 clash-rs 本地 external-controller:
 *   GET /proxies/{name}/delay?url=...&timeout=...
 * 这样不需要逐节点重启 runtime，速度和 Clash 类客户端一致。controller 固定绑定
 * 127.0.0.1，仅供本应用内诊断/测速使用，不开放 LAN，不保存节点密钥。
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ProxyNodePublic, ProxyRuntimeSnapshot, ProxyRuntimeStatus } from '../../model/ProxyModels';
import { proxyConfigStore } from './ProxyConfigStore';
import { proxyRuntimeService } from './ProxyRuntimeService';

const DOMAIN = 0x0010;
const TAG = 'ProxyLatency';
const LATENCY_TEST_URL = 'http://www.gstatic.com/generate_204';
/** 单节点测速超时：只需判断节点是否可用，过长等待会让整轮测速拖到二十多秒。 */
const LATENCY_TIMEOUT_MS = 3000;
/** 并发数：23 个节点分两批完成，最慢约 8 秒。 */
const LATENCY_CONCURRENCY = 12;
const DELAY_FAILED = -1;
const DELAY_TIMEOUT = -2;
/** 节点服务器域名无法解析，单独标出便于区分“节点失效”与“超时”。 */
const DELAY_DNS_FAILED = -3;

export interface ProxyNodeDelayResult {
  nodeId: string;
  delayMs: number;
  statusCode: number;
  failureKind: string;
}

interface ProxyControllerProbeResult {
  ok: boolean;
  statusCode: number;
  failureKind: string;
}

interface ProxyLatencyBatchStats {
  ok: number;
  timeout: number;
  unauthorized: number;
  notFound: number;
  badRequest: number;
  badRequestTimeout: number;
  badRequestDns: number;
  badRequestConnect: number;
  badRequestHandshake: number;
  badRequestProtocol: number;
  badRequestOther: number;
  controllerError: number;
  networkError: number;
  other: number;
}

class ProxyLatencyService {
  private static instance: ProxyLatencyService;
  private measuring: boolean = false;
  private cancelRequested: boolean = false;

  static getInstance(): ProxyLatencyService {
    if (ProxyLatencyService.instance === undefined) {
      ProxyLatencyService.instance = new ProxyLatencyService();
    }
    return ProxyLatencyService.instance;
  }

  isMeasuring(): boolean {
    return this.measuring;
  }

  /** 请求取消当前正在进行的测速，避免在面板关闭或用户切换代理开关时继续探测。 */
  cancelMeasurement(): void {
    if (this.measuring) {
      this.cancelRequested = true;
    }
  }

  async measureAllNodes(onBatchProgress?: (delayByNodeId: Record<string, number>) => void): Promise<ProxyNodePublic[]> {
    if (this.measuring) {
      return proxyConfigStore.getNodes();
    }

    this.measuring = true;
    this.cancelRequested = false;
    const wasRunning = AppStorage.get<boolean>('proxyEnabled') === true;
    // 加速已在运行时直接复用内核：测速不停止、不重启，也不重跑 DNS 预解析。
    const reuseRunning: boolean = wasRunning && proxyRuntimeService.getSnapshot().status === ProxyRuntimeStatus.Running;
    // 记录本次测速是否独占启动了临时内核；若测速期间用户主动开启了代理，归属权交给用户态，finally 不得停止内核。
    let ownsMeasurementRuntime: boolean = false;
    const delayByNodeId: Record<string, number> = {};

    try {
      const nodes = await proxyConfigStore.getNodes();
      if (nodes.length === 0) {
        return nodes;
      }

      const runtime: ProxyRuntimeSnapshot = reuseRunning
        ? proxyRuntimeService.getSnapshot()
        : await this.startMeasurementRuntime(wasRunning);
      if (!reuseRunning && runtime.status === ProxyRuntimeStatus.Running) {
        ownsMeasurementRuntime = true;
      }
      hilog.info(DOMAIN, TAG, `proxy latency runtime status=${runtime.status}, nodes=${nodes.length}`);
      if (runtime.status !== ProxyRuntimeStatus.Running) {
        for (let i = 0; i < nodes.length; i++) {
          delayByNodeId[nodes[i].id] = DELAY_FAILED;
        }
        await proxyConfigStore.updateNodeDelays(delayByNodeId);
        return proxyConfigStore.getNodes();
      }

      const controllerReady = await this.waitControllerReady(reuseRunning);
      if (this.cancelRequested) {
        return proxyConfigStore.getNodes();
      }
      if (!controllerReady) {
        hilog.warn(DOMAIN, TAG, 'proxy latency controller unavailable');
        for (let i = 0; i < nodes.length; i++) {
          delayByNodeId[nodes[i].id] = DELAY_FAILED;
        }
        await proxyConfigStore.updateNodeDelays(delayByNodeId);
        return proxyConfigStore.getNodes();
      }

      await this.measureInBatches(nodes, delayByNodeId, reuseRunning, onBatchProgress);
      await proxyConfigStore.updateNodeDelays(delayByNodeId);
      return proxyConfigStore.getNodes();
    } finally {
      const userEnabledNow: boolean = AppStorage.get<boolean>('proxyEnabled') === true ||
        AppStorage.get<boolean>('proxyUserEnabledIntent') === true;
      // 若测速中途用户主动开启了代理，不再停止内核；仅当临时内核仍归测速独占且用户未开启代理时才停止。
      if (ownsMeasurementRuntime && !userEnabledNow) {
        await proxyRuntimeService.stop();
      } else if (!reuseRunning && wasRunning && userEnabledNow &&
        proxyRuntimeService.getSnapshot().status !== ProxyRuntimeStatus.Running) {
        await proxyRuntimeService.startSelectedNode();
      }
      this.measuring = false;
      this.cancelRequested = false;
    }
  }

  private shouldStopMeasurement(reuseRunning: boolean): boolean {
    if (this.cancelRequested) {
      return true;
    }
    // 复用运行态测速时，若用户中途关闭了代理，则立即结束后续批次。
    if (reuseRunning && AppStorage.get<boolean>('proxyEnabled') !== true) {
      return true;
    }
    return false;
  }

  private async measureInBatches(
    nodes: ProxyNodePublic[],
    delayByNodeId: Record<string, number>,
    reuseRunning: boolean,
    onBatchProgress?: (delayByNodeId: Record<string, number>) => void,
  ): Promise<void> {
    const stats: ProxyLatencyBatchStats = this.emptyStats();
    for (let start = 0; start < nodes.length; start += LATENCY_CONCURRENCY) {
      if (this.shouldStopMeasurement(reuseRunning)) {
        break;
      }
      const batch = nodes.slice(start, Math.min(start + LATENCY_CONCURRENCY, nodes.length));
      const results = await Promise.all(batch.map((node: ProxyNodePublic): Promise<ProxyNodeDelayResult> => {
        return this.measureOneNodeByController(node);
      }));
      for (let i = 0; i < results.length; i++) {
        delayByNodeId[results[i].nodeId] = results[i].delayMs;
        this.recordStats(stats, results[i]);
      }
      await proxyConfigStore.updateNodeDelays(delayByNodeId);
      if (onBatchProgress !== undefined) {
        onBatchProgress(delayByNodeId);
      }
    }
    hilog.info(DOMAIN, TAG, `proxy latency result ok=${stats.ok}, timeout=${stats.timeout}, badRequest=${stats.badRequest}, badRequestDetail=timeout:${stats.badRequestTimeout}|dns:${stats.badRequestDns}|connect:${stats.badRequestConnect}|handshake:${stats.badRequestHandshake}|protocol:${stats.badRequestProtocol}|other:${stats.badRequestOther}, unauthorized=${stats.unauthorized}, notFound=${stats.notFound}, controllerError=${stats.controllerError}, networkError=${stats.networkError}, other=${stats.other}`);
  }

  /** 启动测速内核（仅控制器，不设置应用代理）；加速状态异常时先停再启。 */
  private async startMeasurementRuntime(wasRunning: boolean): Promise<ProxyRuntimeSnapshot> {
    if (wasRunning) {
      await proxyRuntimeService.stop();
    }
    return proxyRuntimeService.startSelectedNode(true);
  }

  private async waitControllerReady(reuseRunning: boolean): Promise<boolean> {
    let last: ProxyControllerProbeResult = { ok: false, statusCode: 0, failureKind: 'not_started' };
    for (let i = 0; i < 30; i++) {
      if (this.shouldStopMeasurement(reuseRunning)) {
        return false;
      }
      last = await this.controllerRequest('/version', 900);
      if (last.ok) {
        return true;
      }
      await this.sleep(150);
    }
    hilog.warn(DOMAIN, TAG, `controller ready failed code=${last.statusCode}, kind=${last.failureKind}`);
    return false;
  }

  private async controllerRequest(path: string, timeoutMs: number): Promise<ProxyControllerProbeResult> {
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      const response = await httpRequest.request(this.controllerUrl(path), {
        method: http.RequestMethod.GET,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingProxy: false,
        expectDataType: http.HttpDataType.STRING,
      });
      const code = Number(response.responseCode ?? 0);
      return {
        ok: code >= 200 && code < 300,
        statusCode: code,
        failureKind: this.failureKindForCode(code),
      };
    } catch (_e) {
      return {
        ok: false,
        statusCode: 0,
        failureKind: 'network',
      };
    } finally {
      httpRequest.destroy();
    }
  }

  private async measureOneNodeByController(node: ProxyNodePublic): Promise<ProxyNodeDelayResult> {
    const runtimeName = node.runtimeName ?? node.name;
    const path = `/proxies/${encodeURIComponent(runtimeName)}/delay?url=${encodeURIComponent(LATENCY_TEST_URL)}&timeout=${LATENCY_TIMEOUT_MS}`;
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      const response = await httpRequest.request(this.controllerUrl(path), {
        method: http.RequestMethod.GET,
        connectTimeout: LATENCY_TIMEOUT_MS + 800,
        readTimeout: LATENCY_TIMEOUT_MS + 800,
        usingProxy: false,
        expectDataType: http.HttpDataType.STRING,
      });
      const code = Number(response.responseCode ?? 0);
      if (code === 408 || code === 504) {
        return { nodeId: node.id, delayMs: DELAY_TIMEOUT, statusCode: code, failureKind: 'timeout' };
      }
      if (code < 200 || code >= 300) {
        const failureKind = code === 400 ? `bad_request_${this.delayErrorKindFromBody(String(response.result ?? ''))}` : this.failureKindForCode(code);
        const failedDelay: number = failureKind === 'bad_request_dns'
          ? DELAY_DNS_FAILED : (code === 400 ? DELAY_TIMEOUT : DELAY_FAILED);
        return { nodeId: node.id, delayMs: failedDelay, statusCode: code, failureKind: failureKind };
      }
      const result = String(response.result ?? '');
      const parsed = JSON.parse(result) as Record<string, number>;
      const delay = Number(parsed['delay'] ?? 0);
      return { nodeId: node.id, delayMs: delay > 0 ? Math.round(delay) : DELAY_TIMEOUT, statusCode: code, failureKind: delay > 0 ? 'ok' : 'timeout' };
    } catch (_e) {
      return { nodeId: node.id, delayMs: DELAY_TIMEOUT, statusCode: 0, failureKind: 'network' };
    } finally {
      httpRequest.destroy();
    }
  }

  private controllerUrl(path: string): string {
    return `http://${proxyConfigStore.getControllerHost()}:${proxyConfigStore.getControllerPort()}${path}`;
  }

  private delayErrorKindFromBody(body: string): string {
    const lower = body.toLowerCase();
    if (lower.indexOf('timeout') >= 0 || lower.indexOf('timed out') >= 0) {
      return 'timeout';
    }
    if (lower.indexOf('dns') >= 0 || lower.indexOf('resolve') >= 0 || lower.indexOf('no such host') >= 0) {
      return 'dns';
    }
    if (lower.indexOf('connect') >= 0 || lower.indexOf('connection') >= 0 || lower.indexOf('refused') >= 0 || lower.indexOf('unreachable') >= 0) {
      return 'connect';
    }
    if (lower.indexOf('handshake') >= 0 || lower.indexOf('tls') >= 0 || lower.indexOf('certificate') >= 0) {
      return 'handshake';
    }
    if (lower.indexOf('invalid') >= 0 || lower.indexOf('unsupported') >= 0 || lower.indexOf('protocol') >= 0) {
      return 'protocol';
    }
    return 'other';
  }

  private failureKindForCode(code: number): string {
    if (code >= 200 && code < 300) {
      return 'ok';
    }
    if (code === 400) {
      return 'bad_request';
    }
    if (code === 401 || code === 403) {
      return 'unauthorized';
    }
    if (code === 404) {
      return 'not_found';
    }
    if (code === 408 || code === 504) {
      return 'timeout';
    }
    if (code >= 500) {
      return 'controller_error';
    }
    if (code <= 0) {
      return 'network';
    }
    return 'other';
  }

  private emptyStats(): ProxyLatencyBatchStats {
    return {
      ok: 0,
      timeout: 0,
      unauthorized: 0,
      notFound: 0,
      badRequest: 0,
      badRequestTimeout: 0,
      badRequestDns: 0,
      badRequestConnect: 0,
      badRequestHandshake: 0,
      badRequestProtocol: 0,
      badRequestOther: 0,
      controllerError: 0,
      networkError: 0,
      other: 0,
    };
  }

  private recordStats(stats: ProxyLatencyBatchStats, result: ProxyNodeDelayResult): void {
    if (result.delayMs > 0) {
      stats.ok++;
      return;
    }
    if (result.failureKind === 'timeout') {
      stats.timeout++;
      return;
    }
    if (result.failureKind === 'unauthorized') {
      stats.unauthorized++;
      return;
    }
    if (result.failureKind === 'not_found') {
      stats.notFound++;
      return;
    }
    if (result.failureKind.indexOf('bad_request') === 0) {
      stats.badRequest++;
      if (result.failureKind === 'bad_request_timeout') {
        stats.badRequestTimeout++;
      } else if (result.failureKind === 'bad_request_dns') {
        stats.badRequestDns++;
      } else if (result.failureKind === 'bad_request_connect') {
        stats.badRequestConnect++;
      } else if (result.failureKind === 'bad_request_handshake') {
        stats.badRequestHandshake++;
      } else if (result.failureKind === 'bad_request_protocol') {
        stats.badRequestProtocol++;
      } else {
        stats.badRequestOther++;
      }
      return;
    }
    if (result.failureKind === 'controller_error') {
      stats.controllerError++;
      return;
    }
    if (result.failureKind === 'network') {
      stats.networkError++;
      return;
    }
    stats.other++;
  }

  private async sleep(ms: number): Promise<void> {
    await new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, ms);
    });
  }
}

export const proxyLatencyService = ProxyLatencyService.getInstance();
