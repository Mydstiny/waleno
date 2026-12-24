/**
 * ProxyRuntimeService.ets — clash-rs 应用内代理运行态编排。
 *
 * 只负责启动/停止本应用内 HTTP 代理配置。是否实际走代理由请求侧
 * `usingProxy: true` 决定，不能把这里描述成系统代理或 VPN。
 */
import { connection, http } from '@kit.NetworkKit';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { buffer } from '@kit.ArkTS';
import {
  defaultProxyRuntimeSnapshot,
  ProxyErrorCode,
  ProxyRuntimeSnapshot,
  ProxyRuntimeStatus,
} from '../../model/ProxyModels';
import {
  ClashRsNativeResult,
  getClashRsStatus,
  startClashRs,
  stopClashRs,
  testClashRsConfig,
} from '../../napi/ClashRsBridge';
import { buildRuntimeConfig } from './ProxyRuntimeConfigBuilder';
import { proxyConfigStore } from './ProxyConfigStore';
import { proxyConnectivityProbe } from './ProxyConnectivityProbe';
import { getProxyContext } from './ProxyAppContext';
import { ProxyHttpPolicy } from './ProxyHttpPolicy';
import { proxyDnsCache } from './ProxyDnsCache';
import {
  base64UrlEncode,
  buildDnsQueryMessage,
  isFakeIpAddress,
  matchNameserverRule,
  nameserverPolicyLine,
  parseDnsAnswerAddresses,
  parseNameserverPolicy,
  ProxyNameserverRule,
} from './ProxyDnsPolicy';

/** DNS 预解析总预算：并行解析全部节点域名，超时即交给 clash-rs 自行解析。 */
const DNS_PREFLIGHT_BUDGET_MS = 6000;
const DOH_TIMEOUT_MS = 2500;
const DOMAIN = 0x0010;
const TAG = 'ProxyRuntime';
const RUNTIME_DIR_NAME = 'proxy';
const CONFIG_FILE_NAME = 'config.yaml';
const LOG_FILE_NAME = 'clash-rs.log';
const WEB_PROXY_CALLBACK_TIMEOUT_MS = 5000;
const MANAGED_RUNTIME_KEYS: string[] = [
  'mixed-port',
  'bind-address',
  'external-controller',
  'secret',
  'allow-lan',
  'mode',
  'unified-delay',
  'log-level',
  'dns',
  'proxy-groups',
  'rules',
];

interface ProxyRuntimePaths {
  workDir: string;
  configPath: string;
  logPath: string;
}

interface ProxyRuntimeConfigDiagnostic {
  lineCount: number;
  publicNodes: number;
  hasProxiesSection: boolean;
  proxyEntries: number;
  vlessEntries: number;
  realityEntries: number;
  clientFingerprintEntries: number;
  serverNameEntries: number;
  tlsEntries: number;
  hasProxyGroups: boolean;
  hasRules: boolean;
  dnsMode: string;
  selectedPresent: boolean;
  duplicateManagedKeys: number;
}

interface ProxyRuntimeDnsPreflightStats {
  serverEntries: number;
  domainEntries: number;
  resolvedEntries: number;
  failedEntries: number;
  hostWithPortEntries: number;
  httpDnsAttempts: number;
  httpDnsHttpOk: number;
  httpDnsCnameFollow: number;
  httpDnsResolved: number;
  policyResolved: number;
  policyFailed: number;
  fakeIpRejected: number;
  parameterError: number;
  permissionDenied: number;
  internalError: number;
  otherError: number;
}

interface ProxyRuntimeDnsPreflightResult {
  text: string;
  stats: ProxyRuntimeDnsPreflightStats;
}

interface ProxyRuntimeRestoreOriginalServerResult {
  text: string;
  restoredCount: number;
}

class ProxyRuntimeService {
  private static instance: ProxyRuntimeService;
  private snapshot: ProxyRuntimeSnapshot = defaultProxyRuntimeSnapshot();
  /** 当前运行配置里订阅自带的域名策略；节点域名先按它解析（见 resolveHostForRuntime）。 */
  private nameserverRules: ProxyNameserverRule[] = [];
  /** 所有启停与重启操作串行执行并带单调代数，避免快速切换节点（A→B）时并发踩踏或漏切节点 B。 */
  private operationQueue: Promise<void> = Promise.resolve(undefined);
  private operationGeneration: number = 0;
  private restartInProgress: boolean = false;
  private atomicWriteSeq: number = 0;

  static getInstance(): ProxyRuntimeService {
    if (ProxyRuntimeService.instance === undefined) {
      ProxyRuntimeService.instance = new ProxyRuntimeService();
    }
    return ProxyRuntimeService.instance;
  }

  getSnapshot(): ProxyRuntimeSnapshot {
    return this.snapshot;
  }

  async loadSnapshot(): Promise<ProxyRuntimeSnapshot> {
    try {
      const statusResult = getClashRsStatus();
      const selectedNode = await proxyConfigStore.getSelectedNode();
      const status = statusResult.ok && statusResult.code === 'RUNNING'
        ? ProxyRuntimeStatus.Running
        : ProxyRuntimeStatus.Disabled;
      this.snapshot = {
        status: status,
        listenHost: proxyConfigStore.getListenHost(),
        listenPort: proxyConfigStore.getListenPort(),
        selectedNodeName: selectedNode?.name ?? '',
        lastErrorCode: ProxyErrorCode.None,
        lastErrorMessage: '',
      };
      AppStorage.setOrCreate<boolean>('proxyEnabled', status === ProxyRuntimeStatus.Running);
      return this.snapshot;
    } catch (_e) {
      this.snapshot = this.withError(ProxyRuntimeStatus.Failed, ProxyErrorCode.StateReadFailed, '代理状态无法读取，请稍后重试');
      AppStorage.setOrCreate<boolean>('proxyEnabled', false);
      hilog.warn(DOMAIN, TAG, 'proxy status load failed');
      return this.snapshot;
    }
  }

  /**
   * measurementOnly：仅为测速启动 clash-rs 内核与本地控制器，不设置应用 HTTP/ArkWeb 代理，
   * 也不做 Workshop 连通性探测——否则当前选中节点不可用时内核被回滚，所有节点都测不了。
   */
  /**
   * deferFailurePhase：调用方会在失败后自动重试时传 true，失败不对外发布 failed，
   * 避免发现页胶囊先闪一下“加速未开启”再变回“启动中”。
   */
  async startSelectedNode(measurementOnly: boolean = false, deferFailurePhase: boolean = false): Promise<ProxyRuntimeSnapshot> {
    return this.enqueueRuntimeOperation((gen: number): Promise<ProxyRuntimeSnapshot> => {
      return this.startSelectedNodeQueued(gen, measurementOnly, deferFailurePhase);
    });
  }

  private async startSelectedNodeQueued(gen: number, measurementOnly: boolean, deferFailurePhase: boolean): Promise<ProxyRuntimeSnapshot> {
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }
    if (measurementOnly) {
      return this.startSelectedNodeInner(gen, true);
    }
    this.restartInProgress = true;
    // 启动阶段写入 AppStorage，发现页据此显示“加速器启动中 / 已就绪”胶囊。
    AppStorage.setOrCreate<string>('proxyStartPhase', 'starting');
    try {
      return await this.startSelectedNodeInner(gen, false);
    } finally {
      if (gen === this.operationGeneration) {
        this.restartInProgress = false;
        // 读取当前快照：即使启动中途抛异常，也能得到真实结果（Starting/Failed），而不是启动前的旧状态。
        if (this.snapshot.status === ProxyRuntimeStatus.Running) {
          AppStorage.setOrCreate<string>('proxyStartPhase', 'ready');
        } else if (!deferFailurePhase) {
          AppStorage.setOrCreate<string>('proxyStartPhase', 'failed');
        }
      }
    }
  }

  private async startSelectedNodeInner(gen: number, measurementOnly: boolean): Promise<ProxyRuntimeSnapshot> {
    const selectedNode = await proxyConfigStore.getSelectedNode();
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }
    if (selectedNode === null) {
      this.snapshot = this.withError(ProxyRuntimeStatus.Failed, ProxyErrorCode.NotConfigured, '请先选择代理节点');
      AppStorage.setOrCreate<boolean>('proxyEnabled', false);
      return this.snapshot;
    }

    this.snapshot = {
      status: ProxyRuntimeStatus.Starting,
      listenHost: proxyConfigStore.getListenHost(),
      listenPort: proxyConfigStore.getListenPort(),
      selectedNodeName: selectedNode.name,
      lastErrorCode: ProxyErrorCode.None,
      lastErrorMessage: '',
    };
    AppStorage.setOrCreate<boolean>('proxyEnabled', false);

    const paths = this.buildRuntimePaths();
    this.ensureRuntimeDir(paths.workDir);

    this.normalizeRuntimeConfig(paths.configPath, selectedNode.runtimeName ?? selectedNode.name);
    let kernelConfigPath: string = await this.preResolveRuntimeServerDomains(paths.configPath);
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }
    let configResult = testClashRsConfig(kernelConfigPath);
    if (!configResult.ok && kernelConfigPath !== paths.configPath) {
      hilog.warn(DOMAIN, TAG, 'resolved proxy config validation failed, falling back to base config');
      kernelConfigPath = paths.configPath;
      configResult = testClashRsConfig(kernelConfigPath);
    }
    if (!configResult.ok) {
      this.snapshot = this.withError(ProxyRuntimeStatus.Failed, ProxyErrorCode.InvalidConfig, '代理配置不可用，请重新导入订阅');
      hilog.warn(DOMAIN, TAG, 'proxy config validation failed');
      return this.snapshot;
    }
    const runtimeDiag = await this.logRuntimeConfigDiagnostic(kernelConfigPath, selectedNode.runtimeName ?? selectedNode.name);
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }

    const startResult = startClashRs({
      configPath: kernelConfigPath,
      workDir: paths.workDir,
      logPath: paths.logPath,
      listenHost: proxyConfigStore.getListenHost(),
      listenPort: proxyConfigStore.getListenPort(),
    });
    if (!startResult.ok) {
      const errorCode = this.mapNativeError(startResult);
      this.snapshot = this.withError(ProxyRuntimeStatus.Failed, errorCode, this.messageForError(errorCode));
      hilog.warn(DOMAIN, TAG, `proxy native start failed: ${startResult.code}`);
      return this.snapshot;
    }

    if (measurementOnly) {
      this.snapshot = {
        status: ProxyRuntimeStatus.Running,
        listenHost: proxyConfigStore.getListenHost(),
        listenPort: proxyConfigStore.getListenPort(),
        selectedNodeName: selectedNode.name,
        lastErrorCode: ProxyErrorCode.None,
        lastErrorMessage: '',
      };
      hilog.info(DOMAIN, TAG, 'proxy runtime started for latency measurement only');
      return this.snapshot;
    }

    try {
      await connection.setAppHttpProxy({
        host: proxyConfigStore.getListenHost(),
        port: proxyConfigStore.getListenPort(),
        exclusionList: [],
      } as connection.HttpProxy);
    } catch (_e) {
      stopClashRs();
      this.snapshot = this.withError(ProxyRuntimeStatus.Failed, ProxyErrorCode.HttpProxyUnsupported, '系统不支持应用内 HTTP 代理配置');
      AppStorage.setOrCreate<boolean>('proxyEnabled', false);
      hilog.warn(DOMAIN, TAG, 'app http proxy apply failed');
      return this.snapshot;
    }

    if (gen !== this.operationGeneration) {
      await this.stopInner();
      return this.snapshot;
    }

    // ArkWeb 不会读取 connection.setAppHttpProxy 的配置，必须单独给本应用的 Web 组件
    // 设置代理：本应用页面全部走代理，本机/局域网直连；不影响系统或其它应用。
    const webProxyApplied = await this.applyWebProxyOverride();
    if (gen !== this.operationGeneration) {
      await this.stopInner();
      return this.snapshot;
    }
    if (!webProxyApplied) {
      const cleanupSnapshot = await this.stopInner();
      const cleanupFailed = cleanupSnapshot.status === ProxyRuntimeStatus.Failed;
      this.snapshot = {
        status: ProxyRuntimeStatus.Failed,
        listenHost: proxyConfigStore.getListenHost(),
        listenPort: proxyConfigStore.getListenPort(),
        selectedNodeName: selectedNode.name,
        lastErrorCode: cleanupFailed ? ProxyErrorCode.StopFailed : ProxyErrorCode.WebProxyUnsupported,
        lastErrorMessage: cleanupFailed
          ? `ArkWeb 代理配置失败；${cleanupSnapshot.lastErrorMessage}`
          : '系统不支持 ArkWeb 应用内代理配置',
      };
      AppStorage.setOrCreate<boolean>('proxyEnabled', false);
      hilog.warn(DOMAIN, TAG, 'ArkWeb app proxy override was not applied');
      return this.snapshot;
    }

    const probe = await proxyConnectivityProbe.probeWorkshopBrowse();
    if (gen !== this.operationGeneration) {
      await this.stopInner();
      return this.snapshot;
    }
    if (!probe.ok) {
      const probeMessage = this.messageForFailedProbe(probe.message, runtimeDiag);
      const cleanupSnapshot = await this.stopInner();
      const cleanupFailed = cleanupSnapshot.status === ProxyRuntimeStatus.Failed;
      this.snapshot = {
        status: ProxyRuntimeStatus.Failed,
        listenHost: proxyConfigStore.getListenHost(),
        listenPort: proxyConfigStore.getListenPort(),
        selectedNodeName: selectedNode.name,
        lastErrorCode: cleanupFailed ? ProxyErrorCode.StopFailed : ProxyErrorCode.StartFailed,
        lastErrorMessage: cleanupFailed
          ? `${probeMessage}；${cleanupSnapshot.lastErrorMessage}`
          : probeMessage,
      };
      AppStorage.setOrCreate<boolean>('proxyEnabled', false);
      hilog.warn(DOMAIN, TAG, 'proxy runtime probe failed and runtime was rolled back');
      return this.snapshot;
    }

    this.snapshot = {
      status: ProxyRuntimeStatus.Running,
      listenHost: proxyConfigStore.getListenHost(),
      listenPort: proxyConfigStore.getListenPort(),
      selectedNodeName: selectedNode.name,
      lastErrorCode: ProxyErrorCode.None,
      lastErrorMessage: '',
    };
    AppStorage.setOrCreate<boolean>('proxyEnabled', true);
    hilog.info(DOMAIN, TAG, 'proxy runtime started and workshop probe passed');
    return this.snapshot;
  }

  private normalizeRuntimeConfig(configPath: string, selectedName: string): void {
    try {
      const runtimeText = fileIo.readTextSync(configPath);
      const restored = this.restoreOriginalServerHosts(runtimeText);
      if (restored.restoredCount > 0) {
        hilog.info(DOMAIN, TAG, `proxy runtime restored original server hosts count=${restored.restoredCount}`);
      }
      const normalized = buildRuntimeConfig(
        restored.text,
        selectedName,
        proxyConfigStore.getListenHost(),
        proxyConfigStore.getListenPort(),
        proxyConfigStore.getControllerHost(),
        proxyConfigStore.getControllerPort(),
      );
      this.writeRuntimeText(configPath, normalized);
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'proxy runtime config normalize failed');
    }
  }

  /**
   * 预解析节点域名。结果写入同目录的 config.resolved.yaml，由内核启动时读取；原始 config.yaml 始终保留域名，
   * 否则 IP 会被永久写死、域名与 SNI 无法再还原（这正是之前启动失败的原因）。
   * 返回内核应使用的配置路径。
   */
  private async preResolveRuntimeServerDomains(configPath: string): Promise<string> {
    try {
      const runtimeText = fileIo.readTextSync(configPath);
      this.nameserverRules = this.readDnsPolicyRules(configPath);
      // 缓存按策略分区：策略变化后，旧策略下解析出的地址不再复用。
      proxyDnsCache.useScope(nameserverPolicyLine(this.nameserverRules));
      const result = await this.resolveRuntimeServerDomains(runtimeText);
      hilog.info(DOMAIN, TAG,
        `proxy runtime dns preflight serverEntries=${result.stats.serverEntries}, domainEntries=${result.stats.domainEntries}, resolvedEntries=${result.stats.resolvedEntries}, failedEntries=${result.stats.failedEntries}, hostWithPort=${result.stats.hostWithPortEntries}, httpDns=attempt:${result.stats.httpDnsAttempts}|httpOk:${result.stats.httpDnsHttpOk}|cname:${result.stats.httpDnsCnameFollow}|resolved:${result.stats.httpDnsResolved}, dnsPolicy=rules:${this.nameserverRules.length}|resolved:${result.stats.policyResolved}|failed:${result.stats.policyFailed}|fakeIpRejected:${result.stats.fakeIpRejected}, errorCodes=permission:${result.stats.permissionDenied}|parameter:${result.stats.parameterError}|internal:${result.stats.internalError}|other:${result.stats.otherError}`);
      if (result.text === runtimeText) {
        return configPath;
      }
      const resolvedPath: string = configPath.replace(/\.yaml$/, '.resolved.yaml');
      this.writeRuntimeText(resolvedPath, result.text);
      return resolvedPath;
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'proxy runtime dns preflight unavailable');
      return configPath;
    }
  }

  /** 读取订阅域名策略（与 config.yaml 同目录的 dns-policy.yaml）。文件缺失或无法解析时按无策略处理。 */
  private readDnsPolicyRules(configPath: string): ProxyNameserverRule[] {
    const policyPath: string = configPath.replace(/config\.yaml$/, 'dns-policy.yaml');
    try {
      return parseNameserverPolicy(fileIo.readTextSync(policyPath));
    } catch (_e) {
      return [];
    }
  }

  private restoreOriginalServerHosts(runtimeText: string): ProxyRuntimeRestoreOriginalServerResult {
    const lines = runtimeText.replace(/^\uFEFF/, '').split('\n');
    const output: string[] = [];
    let pendingOriginal = '';
    let restoredCount = 0;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const originalMatch = line.match(/^(\s*)#\s*wpe-original-server:\s*(\S+)\s*$/);
      if (originalMatch !== null) {
        pendingOriginal = originalMatch[2];
        continue;
      }

      const serverMatch = line.match(/^(\s*server:\s*)(['"]?)([^'"\s#]+)(['"]?)(.*)$/);
      if (serverMatch !== null && pendingOriginal.length > 0) {
        output.push(`${serverMatch[1]}${serverMatch[2]}${pendingOriginal}${serverMatch[4]}${serverMatch[5]}`);
        pendingOriginal = '';
        restoredCount++;
        continue;
      }

      if (pendingOriginal.length > 0) {
        output.push(`${this.indentOf(line)}# wpe-original-server: ${pendingOriginal}`);
        pendingOriginal = '';
      }
      output.push(line);
    }

    if (pendingOriginal.length > 0) {
      output.push(`# wpe-original-server: ${pendingOriginal}`);
    }

    return {
      text: output.join('\n'),
      restoredCount: restoredCount,
    };
  }

  private async resolveRuntimeServerDomains(runtimeText: string): Promise<ProxyRuntimeDnsPreflightResult> {
    const lines = runtimeText.replace(/^\uFEFF/, '').split('\n');
    const output: string[] = [];
    const resolvedCache: Record<string, string> = {};
    const failedCache: Record<string, boolean> = {};
    let inProxies = false;
    let pendingOriginal = '';
    const stats: ProxyRuntimeDnsPreflightStats = {
      serverEntries: 0,
      domainEntries: 0,
      resolvedEntries: 0,
      failedEntries: 0,
      hostWithPortEntries: 0,
      httpDnsAttempts: 0,
      httpDnsHttpOk: 0,
      httpDnsCnameFollow: 0,
      httpDnsResolved: 0,
      policyResolved: 0,
      policyFailed: 0,
      fakeIpRejected: 0,
      parameterError: 0,
      permissionDenied: 0,
      internalError: 0,
      otherError: 0,
    };

    // 先并行解析全部节点域名并设总时限；原逐个串行解析时，每个失败域名会依次尝试
    // 多个 HTTP DNS（每个 2–3s），23 个节点里 11 个失败就要数分钟，测速/启用一直卡住。
    // 超时未解析的域名保留原样，交给 clash-rs 自己的 DNS 处理。
    await this.prefetchRuntimeHosts(this.collectRuntimeHosts(lines), resolvedCache, failedCache, stats);

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const topKey = this.topLevelKey(line);
      if (topKey.length > 0) {
        inProxies = topKey === 'proxies';
        pendingOriginal = '';
      }

      if (!inProxies) {
        output.push(line);
        continue;
      }

      const originalMatch = line.match(/^(\s*)#\s*wpe-original-server:\s*(\S+)\s*$/);
      if (originalMatch !== null) {
        pendingOriginal = originalMatch[2];
        output.push(line);
        continue;
      }

      const serverMatch = line.match(/^(\s*server:\s*)(['"]?)([^'"\s#]+)(['"]?)(.*)$/);
      if (serverMatch !== null) {
        stats.serverEntries++;
        const lineHost = serverMatch[3];
        const resolveHost = pendingOriginal.length > 0 ? pendingOriginal : lineHost;
        const shouldResolve = this.isDomainHost(resolveHost);
        if (shouldResolve) {
          stats.domainEntries++;
          if (this.hostLooksLikeDomainWithPort(resolveHost)) {
            stats.hostWithPortEntries++;
          }
          const resolved = await this.resolveHostForRuntime(resolveHost, resolvedCache, failedCache, stats);
          if (resolved.length > 0) {
            if (pendingOriginal.length === 0) {
              output.push(`${this.indentOf(line)}# wpe-original-server: ${resolveHost}`);
            }
            output.push(`${serverMatch[1]}${serverMatch[2]}${resolved}${serverMatch[4]}${serverMatch[5]}`);
            // 与行内写法一致：需要 TLS 的节点补回原域名作为 SNI 字段，避免握手时把 IP 当成服务器名。
            const sniLine: string = this.tlsServerNameLine(this.entryTextAround(lines, i), resolveHost, this.indentOf(line));
            if (sniLine.length > 0) {
              output.push(sniLine);
            }
            stats.resolvedEntries++;
          } else {
            output.push(line);
            stats.failedEntries++;
          }
        } else {
          output.push(line);
        }
        pendingOriginal = '';
        continue;
      }

      const inlinePatched = await this.patchInlineServerLine(line, resolvedCache, failedCache, stats);
      output.push(inlinePatched);
      pendingOriginal = '';
    }

    const result: ProxyRuntimeDnsPreflightResult = {
      text: output.join('\n'),
      stats: stats,
    };
    return result;
  }

  /** 收集 proxies 段内所有需要解析的域名（含已改写行记录的原始域名）。 */
  private collectRuntimeHosts(lines: string[]): string[] {
    const hosts: string[] = [];
    let inProxies = false;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const topKey = this.topLevelKey(line);
      if (topKey.length > 0) {
        inProxies = topKey === 'proxies';
      }
      if (!inProxies) {
        continue;
      }
      const original = line.match(/^\s*#\s*wpe-original-server:\s*(\S+)\s*$/);
      const server = line.match(/^\s*server:\s*['"]?([^'"\s#]+)/) ?? line.match(/\bserver:\s*['"]?([^,'"}\s]+)/);
      const host = original !== null ? original[1] : (server !== null ? server[1] : '');
      if (host.length > 0 && this.isDomainHost(host) && hosts.indexOf(host) < 0) {
        hosts.push(host);
      }
    }
    return hosts;
  }

  private async prefetchRuntimeHosts(
    hosts: string[],
    resolvedCache: Record<string, string>,
    failedCache: Record<string, boolean>,
    stats: ProxyRuntimeDnsPreflightStats,
  ): Promise<void> {
    if (hosts.length === 0) {
      return;
    }
    const startedAt = Date.now();
    // 先用 6 小时内的缓存（含“解析失败”），只解析没有缓存的域名。
    const pendingHosts: string[] = [];
    let cachedCount = 0;
    for (let i = 0; i < hosts.length; i++) {
      const cached: string | undefined = proxyDnsCache.lookup(hosts[i]);
      if (cached === undefined) {
        pendingHosts.push(hosts[i]);
      } else if (cached.length > 0) {
        resolvedCache[hosts[i]] = cached;
        cachedCount++;
      } else {
        failedCache[hosts[i]] = true;
        cachedCount++;
      }
    }
    if (pendingHosts.length === 0) {
      hilog.info(DOMAIN, TAG, `proxy runtime dns prefetch hosts=${hosts.length}, cached=${cachedCount}, costMs=${Date.now() - startedAt}`);
      return;
    }
    const work = Promise.all(pendingHosts.map((host: string): Promise<string> =>
      this.resolveHostForRuntime(host, resolvedCache, failedCache, stats)));
    let timer = -1;
    const deadline = new Promise<void>((resolve: () => void): void => {
      timer = setTimeout((): void => resolve(), DNS_PREFLIGHT_BUDGET_MS);
    });
    await Promise.race([work.then((): void => {}), deadline]);
    if (timer !== -1) {
      clearTimeout(timer);
    }
    let pending = 0;
    const toCache: Map<string, string> = new Map<string, string>();
    for (let i = 0; i < pendingHosts.length; i++) {
      const host: string = pendingHosts[i];
      if (resolvedCache[host] !== undefined) {
        toCache.set(host, resolvedCache[host]);
      } else if (failedCache[host] === true) {
        toCache.set(host, '');
      } else {
        // 未在时限内完成的域名不再等待，后续改写阶段直接保留原域名；只在本次启动内记为失败，
        // 不写入缓存：超时不等于解析失败，下次启动会重新解析。
        failedCache[host] = true;
        pending++;
      }
    }
    proxyDnsCache.save(toCache);
    hilog.info(DOMAIN, TAG, `proxy runtime dns prefetch hosts=${hosts.length}, cached=${cachedCount}, pendingAtDeadline=${pending}, costMs=${Date.now() - startedAt}`);
  }

  private async patchInlineServerLine(
    line: string,
    resolvedCache: Record<string, string>,
    failedCache: Record<string, boolean>,
    stats: ProxyRuntimeDnsPreflightStats,
  ): Promise<string> {
    const match = line.match(/(\bserver:\s*)(['"]?)([^,'"}\s]+)(['"]?)/);
    if (match === null) {
      return line;
    }
    stats.serverEntries++;
    const host = match[3];
    if (!this.isDomainHost(host)) {
      return line;
    }
    stats.domainEntries++;
    if (this.hostLooksLikeDomainWithPort(host)) {
      stats.hostWithPortEntries++;
    }
    const resolved = await this.resolveHostForRuntime(host, resolvedCache, failedCache, stats);
    if (resolved.length === 0) {
      stats.failedEntries++;
      return line;
    }
    stats.resolvedEntries++;
    const replacement: string = `${match[1]}${match[2]}${resolved}${match[4]}`;
    // 用 IP 替换域名后 TLS 的 SNI 会变成 IP，握手被拒绝；需要 TLS 的节点补回原域名作为 SNI。
    const sni: string = this.tlsServerNameLine(line, host, '');
    return sni.length === 0 ? line.replace(match[0], replacement) : line.replace(match[0], `${replacement}, ${sni}`);
  }

  /** 同一节点（YAML 列表项）的完整文本：按缩进识别条目边界，避免嵌套 alpn 列表项截断节点内容。 */
  private entryTextAround(lines: string[], index: number): string {
    const serverIndent: number = this.indentOf(lines[index]).length;
    let start: number = index;
    while (start > 0) {
      const line: string = lines[start].replace(/\r$/, '');
      const trimmed: string = line.trim();
      const indent: number = this.indentOf(line).length;
      if (indent < serverIndent && trimmed.startsWith('- ')) {
        break;
      }
      if (indent === 0 && trimmed.length > 0 && !trimmed.startsWith('#')) {
        break;
      }
      start--;
    }
    const entryIndent: number = this.indentOf(lines[start]).length;
    let end: number = index + 1;
    while (end < lines.length) {
      const line: string = lines[end].replace(/\r$/, '');
      const trimmed: string = line.trim();
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        end++;
        continue;
      }
      const indent: number = this.indentOf(line).length;
      if (indent === 0 || (indent <= entryIndent && trimmed.startsWith('- '))) {
        break;
      }
      end++;
    }
    return lines.slice(start, end).join('\n');
  }

  /**
   * 节点服务器地址改为 IP 后需要补回的 TLS 服务器名字段：trojan/anytls/hysteria2/hysteria/tuic 用 sni，
   * vless 与开启 tls 的 vmess 用 servername。支持带引号的 type 字段；节点已自带 sni/servername 时不补。
   */
  private tlsServerNameLine(entryText: string, host: string, indent: string): string {
    const typeMatch: RegExpMatchArray | null =
      entryText.match(/\btype:\s*['"]?(trojan|vless|vmess|anytls|hysteria2|hysteria|tuic)['"]?(?=[\s,}\r\n]|$)/i);
    if (typeMatch === null) {
      return '';
    }
    const kind: string = typeMatch[1].toLowerCase();
    if (kind === 'vmess' && !/\btls:\s*['"]?true['"]?\b/i.test(entryText)) {
      return '';
    }
    if (/(\bservername|\bsni|\bserver-name):/i.test(entryText)) {
      return '';
    }
    const key: string = (kind === 'trojan' || kind === 'anytls' || kind === 'hysteria2' || kind === 'hysteria' || kind === 'tuic')
      ? 'sni'
      : 'servername';
    return `${indent}${key}: ${host}`;
  }

  private async resolveHostForRuntime(
    host: string,
    resolvedCache: Record<string, string>,
    failedCache: Record<string, boolean>,
    stats: ProxyRuntimeDnsPreflightStats,
  ): Promise<string> {
    if (resolvedCache[host] !== undefined) {
      return resolvedCache[host];
    }
    if (failedCache[host] === true) {
      return '';
    }
    // 订阅自带的域名策略优先：服务商节点域名的正确地址只在其 DoH 上。公共 DNS 会给出过期 IP、NXDOMAIN 或假 IP，
    // 所以策略命中时不再回退公共 DNS；策略解析失败记为失败，由内核按同一策略再解析一次。
    const rule: ProxyNameserverRule | null = matchNameserverRule(host, this.nameserverRules);
    if (rule !== null) {
      const viaPolicy: string = await this.resolveHostWithPolicyDoh(host, rule.servers);
      if (viaPolicy.length > 0) {
        resolvedCache[host] = viaPolicy;
        stats.policyResolved++;
        return viaPolicy;
      }
      stats.policyFailed++;
      failedCache[host] = true;
      return '';
    }
    try {
      const addresses = await connection.getAddressesByName(host);
      for (let i = 0; i < addresses.length; i++) {
        const address = addresses[i].address;
        if (!this.isIpLiteral(address)) {
          continue;
        }
        if (isFakeIpAddress(address)) {
          // 路由器或代理的 fake-ip 结果不是节点地址：忽略，继续走 HTTP DNS。
          stats.fakeIpRejected++;
          continue;
        }
        resolvedCache[host] = address;
        return address;
      }
    } catch (e) {
      this.recordDnsPreflightError(e, stats);
    }
    const fallbackAddress = await this.resolveHostWithHttpDns(host, stats);
    if (fallbackAddress.length > 0) {
      resolvedCache[host] = fallbackAddress;
      stats.httpDnsResolved++;
      return fallbackAddress;
    }
    failedCache[host] = true;
    return '';
  }

  /** 按订阅策略向服务商 DoH 查询 A 记录：各地址并行发起，先拿到有效结果者胜出，全部失败才返回空串。 */
  private async resolveHostWithPolicyDoh(host: string, servers: string[]): Promise<string> {
    return this.firstValidAddress(servers.map((server: string): Promise<string> =>
      this.requestDohAddress(server, host)));
  }

  /** 并行竞速多个解析请求：首个返回非空有效 IP 的立即胜出，全部失败或为空才返回空串。 */
  private async firstValidAddress(promises: Promise<string>[]): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void): void => {
      let pending: number = promises.length;
      let settled: boolean = false;
      if (pending === 0) {
        resolve('');
        return;
      }
      for (let i: number = 0; i < promises.length; i++) {
        promises[i].then((address: string): void => {
          if (!settled && address.length > 0) {
            settled = true;
            resolve(address);
            return;
          }
          pending--;
          if (!settled && pending === 0) {
            settled = true;
            resolve('');
          }
        }).catch((): void => {
          pending--;
          if (!settled && pending === 0) {
            settled = true;
            resolve('');
          }
        });
      }
    });
  }

  /** RFC 8484 GET 查询（dns 参数为 base64url 报文）；DoH 地址是 IP 字面量，直连，不依赖系统 DNS，也不经过本应用代理。 */
  private async requestDohAddress(serverUrl: string, host: string): Promise<string> {
    const query: Uint8Array = buildDnsQueryMessage(host);
    if (query.length === 0) {
      return '';
    }
    const requestUrl: string = serverUrl.indexOf('?') >= 0
      ? `${serverUrl}&dns=${base64UrlEncode(query)}`
      : `${serverUrl}?dns=${base64UrlEncode(query)}`;
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await httpRequest.request(requestUrl, {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'application/dns-message' },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: DOH_TIMEOUT_MS,
        readTimeout: DOH_TIMEOUT_MS,
        usingProxy: false,
      });
      if (response.responseCode !== 200) {
        return '';
      }
      const answer = parseDnsAnswerAddresses(new Uint8Array(response.result as ArrayBuffer));
      return answer.rcode === 0 && answer.addresses.length > 0 ? answer.addresses[0] : '';
    } catch (_e) {
      return '';
    } finally {
      httpRequest.destroy();
    }
  }

  private async resolveHostWithHttpDns(host: string, stats: ProxyRuntimeDnsPreflightStats): Promise<string> {
    const clean = this.cleanHost(host);
    // 阿里与 DNSPod 并行竞速、首个有效结果立即返回，不必等待较慢一方的 2.2s 超时。
    const aliPromise: Promise<string> = this.resolveWithAliDnsRecursive(clean, stats, 0);
    const dnspodPromise: Promise<string> =
      this.requestHttpDns(`http://119.29.29.29/d?dn=${encodeURIComponent(clean)}`, 'dnspod', stats);
    const fastIpv4: string = await this.firstValidAddress([aliPromise, dnspodPromise]);
    if (fastIpv4.length > 0) {
      return fastIpv4;
    }
    const aliIpv6 = await this.requestHttpDns(`http://223.5.5.5/resolve?name=${encodeURIComponent(clean)}&type=AAAA`, 'alidns', stats);
    if (aliIpv6.length > 0) {
      return aliIpv6;
    }
    const cloudflare = await this.resolveWithJsonDnsRecursive('https://cloudflare-dns.com/dns-query', clean, stats, 0);
    if (cloudflare.length > 0) {
      return cloudflare;
    }
    const google = await this.resolveWithJsonDnsRecursive('https://dns.google/resolve', clean, stats, 0);
    if (google.length > 0) {
      return google;
    }
    return this.resolveWithJsonDnsRecursive('https://dns.quad9.net/dns-query', clean, stats, 0);
  }

  private async resolveWithAliDnsRecursive(host: string, stats: ProxyRuntimeDnsPreflightStats, depth: number): Promise<string> {
    if (depth > 2) {
      return '';
    }
    const body = await this.requestHttpDnsBody(`http://223.5.5.5/resolve?name=${encodeURIComponent(host)}&type=A`, stats);
    if (body.length === 0) {
      return '';
    }
    const address = this.parseAliDnsAddress(body);
    if (address.length > 0) {
      return address;
    }
    const cname = this.parseAliDnsCname(body);
    if (cname.length === 0 || cname === host) {
      return '';
    }
    stats.httpDnsCnameFollow++;
    return this.resolveWithAliDnsRecursive(cname, stats, depth + 1);
  }

  private async resolveWithJsonDnsRecursive(baseUrl: string, host: string, stats: ProxyRuntimeDnsPreflightStats, depth: number): Promise<string> {
    if (depth > 2) {
      return '';
    }
    const body = await this.requestJsonDnsBody(`${baseUrl}?name=${encodeURIComponent(host)}&type=A`, stats);
    if (body.length === 0) {
      return '';
    }
    const address = this.parseAliDnsAddress(body);
    if (address.length > 0) {
      return address;
    }
    const cname = this.parseAliDnsCname(body);
    if (cname.length > 0 && cname !== host) {
      stats.httpDnsCnameFollow++;
      const cnameAddress = await this.resolveWithJsonDnsRecursive(baseUrl, cname, stats, depth + 1);
      if (cnameAddress.length > 0) {
        return cnameAddress;
      }
    }
    const ipv6Body = await this.requestJsonDnsBody(`${baseUrl}?name=${encodeURIComponent(host)}&type=AAAA`, stats);
    return ipv6Body.length > 0 ? this.parseAliDnsAddress(ipv6Body) : '';
  }

  private async requestHttpDns(url: string, kind: string, stats: ProxyRuntimeDnsPreflightStats): Promise<string> {
    const body = await this.requestHttpDnsBody(url, stats);
    if (body.length === 0) {
      return '';
    }
    return kind === 'alidns' ? this.parseAliDnsAddress(body) : this.parseDnsPodAddress(body);
  }

  private async requestHttpDnsBody(url: string, stats: ProxyRuntimeDnsPreflightStats): Promise<string> {
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      stats.httpDnsAttempts++;
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 2200,
        readTimeout: 2200,
        usingProxy: false,
        expectDataType: http.HttpDataType.STRING,
      });
      const code = Number(response.responseCode ?? 0);
      if (code < 200 || code >= 300) {
        return '';
      }
      stats.httpDnsHttpOk++;
      return String(response.result ?? '');
    } catch (_e) {
      return '';
    } finally {
      httpRequest.destroy();
    }
  }

  private async requestJsonDnsBody(url: string, stats: ProxyRuntimeDnsPreflightStats): Promise<string> {
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      stats.httpDnsAttempts++;
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 2600,
        readTimeout: 2600,
        usingProxy: false,
        expectDataType: http.HttpDataType.STRING,
        header: {
          'Accept': 'application/dns-json',
          'User-Agent': 'WallpaperEngine/0.1',
        },
      });
      const code = Number(response.responseCode ?? 0);
      if (code < 200 || code >= 300) {
        return '';
      }
      stats.httpDnsHttpOk++;
      return String(response.result ?? '');
    } catch (_e) {
      return '';
    } finally {
      httpRequest.destroy();
    }
  }

  private parseAliDnsAddress(body: string): string {
    const matches = body.match(/"data"\s*:\s*"([^"]+)"/g);
    if (matches === null) {
      return '';
    }
    for (let i = 0; i < matches.length; i++) {
      const valueMatch = matches[i].match(/"data"\s*:\s*"([^"]+)"/);
      if (valueMatch !== null && this.isIpLiteral(valueMatch[1]) && !isFakeIpAddress(valueMatch[1])) {
        return valueMatch[1];
      }
    }
    return '';
  }

  private parseAliDnsCname(body: string): string {
    const matches = body.match(/"data"\s*:\s*"([^"]+)"/g);
    if (matches === null) {
      return '';
    }
    for (let i = 0; i < matches.length; i++) {
      const valueMatch = matches[i].match(/"data"\s*:\s*"([^"]+)"/);
      if (valueMatch === null) {
        continue;
      }
      const value = valueMatch[1].replace(/\.$/, '');
      if (!this.isIpLiteral(value) && value.indexOf('.') > 0 && value.indexOf(' ') < 0) {
        return value;
      }
    }
    return '';
  }

  private parseDnsPodAddress(body: string): string {
    const parts = body.split(/[;\n\r, ]/);
    for (let i = 0; i < parts.length; i++) {
      const value = parts[i].trim();
      if (this.isIpLiteral(value) && !isFakeIpAddress(value)) {
        return value;
      }
    }
    return '';
  }

  private recordDnsPreflightError(e: Object, stats: ProxyRuntimeDnsPreflightStats): void {
    const maybeError = e as Record<string, Object>;
    const codeValue = maybeError['code'];
    const code = typeof codeValue === 'number' ? codeValue : 0;
    if (code === 201) {
      stats.permissionDenied++;
    } else if (code === 401) {
      stats.parameterError++;
    } else if (code === 2100003) {
      stats.internalError++;
    } else {
      stats.otherError++;
    }
  }

  private isDomainHost(host: string): boolean {
    const clean = this.cleanHost(host);
    return clean.length > 0 && !this.isIpLiteral(clean);
  }

  private isIpLiteral(host: string): boolean {
    const clean = this.cleanHost(host);
    if (/^\d{1,3}(\.\d{1,3}){3}$/.test(clean)) {
      return true;
    }
    return clean.indexOf(':') >= 0 && /^[0-9a-fA-F:]+$/.test(clean);
  }

  private cleanHost(host: string): string {
    const clean = host.trim().replace(/^\[/, '').replace(/\]$/, '');
    if (this.hostLooksLikeDomainWithPort(clean)) {
      const idx = clean.lastIndexOf(':');
      if (idx > 0) {
        return clean.substring(0, idx);
      }
    }
    return clean;
  }

  private hostLooksLikeDomainWithPort(host: string): boolean {
    const clean = host.trim().replace(/^\[/, '').replace(/\]$/, '');
    return clean.indexOf(':') > 0 && !/^[0-9a-fA-F:]+$/.test(clean);
  }

  private indentOf(line: string): string {
    const match = line.match(/^(\s*)/);
    return match === null ? '' : match[1];
  }

  private writeRuntimeText(configPath: string, text: string): void {
    this.atomicWriteSeq += 1;
    const tempPath = `${configPath}.${this.atomicWriteSeq}.part`;
    const file = fileIo.openSync(tempPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    try {
      fileIo.writeSync(file.fd, buffer.from(text, 'utf-8').buffer);
    } finally {
      fileIo.closeSync(file);
    }
    try {
      fileIo.moveFileSync(tempPath, configPath, 0);
    } catch (_error) {
      try {
        fileIo.unlinkSync(tempPath);
      } catch (_cleanupError) {
        // 保留原始移动错误。
      }
      throw new Error('proxy runtime config atomic move failed');
    }
  }

  private async logRuntimeConfigDiagnostic(configPath: string, selectedName: string): Promise<ProxyRuntimeConfigDiagnostic | null> {
    try {
      const runtimeText = fileIo.readTextSync(configPath);
      const nodes = await proxyConfigStore.getNodes();
      const diag = this.diagnoseRuntimeConfig(runtimeText, selectedName, nodes.length);
      hilog.info(DOMAIN, TAG,
        `proxy runtime config diag lines=${diag.lineCount}, publicNodes=${diag.publicNodes}, hasProxies=${diag.hasProxiesSection}, proxyEntries=${diag.proxyEntries}, vlessEntries=${diag.vlessEntries}, realityEntries=${diag.realityEntries}, clientFingerprintEntries=${diag.clientFingerprintEntries}, serverNameEntries=${diag.serverNameEntries}, tlsEntries=${diag.tlsEntries}, hasGroups=${diag.hasProxyGroups}, hasRules=${diag.hasRules}, dnsMode=${diag.dnsMode}, selectedPresent=${diag.selectedPresent}, duplicateManagedKeys=${diag.duplicateManagedKeys}`);
      return diag;
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'proxy runtime config diag unavailable');
      return null;
    }
  }

  private messageForFailedProbe(fallbackMessage: string, diag: ProxyRuntimeConfigDiagnostic | null): string {
    if (diag !== null && diag.proxyEntries > 0 && diag.realityEntries === diag.proxyEntries &&
      diag.clientFingerprintEntries === diag.proxyEntries) {
      return '当前 clash-rs 内核暂不支持 Reality 指纹节点，请更换兼容节点或升级内核';
    }
    return fallbackMessage;
  }

  private diagnoseRuntimeConfig(runtimeText: string, selectedName: string, publicNodeCount: number): ProxyRuntimeConfigDiagnostic {
    const lines = runtimeText.replace(/^\uFEFF/, '').split('\n');
    const seenManaged: Record<string, boolean> = {};
    let duplicateManagedKeys = 0;
    let inProxies = false;
    let entryIndent = -1;
    let hasProxiesSection = false;
    let proxyEntries = 0;
    let vlessEntries = 0;
    let realityEntries = 0;
    let clientFingerprintEntries = 0;
    let serverNameEntries = 0;
    let tlsEntries = 0;
    let hasProxyGroups = false;
    let hasRules = false;
    let hasDns = false;
    let selectedPresent = selectedName.trim().length === 0;
    let currentEntry = '';

    const flushEntry = (): void => {
      if (currentEntry.length === 0) {
        return;
      }
      if (!selectedPresent && currentEntry.indexOf(selectedName) >= 0) {
        selectedPresent = true;
      }
      if (/(^|\n)\s*type:\s*['"]?vless['"]?(\n|$)/.test(currentEntry)) {
        vlessEntries++;
      }
      if (/(^|\n)\s*reality-opts:\s*(\n|$)/.test(currentEntry)) {
        realityEntries++;
      }
      if (/(^|\n)\s*client-fingerprint:\s*/.test(currentEntry)) {
        clientFingerprintEntries++;
      }
      if (/(^|\n)\s*(server-name|servername|sni):\s*/.test(currentEntry)) {
        serverNameEntries++;
      }
      if (/(^|\n)\s*tls:\s*true\s*(\n|$)/.test(currentEntry)) {
        tlsEntries++;
      }
      currentEntry = '';
    };

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const trimmed = line.trim();
      const topKey = this.topLevelKey(line);
      if (topKey.length > 0) {
        if (MANAGED_RUNTIME_KEYS.includes(topKey)) {
          if (seenManaged[topKey] === true) {
            duplicateManagedKeys++;
          }
          seenManaged[topKey] = true;
        }
        if (topKey === 'proxies') {
          flushEntry();
          inProxies = true;
          entryIndent = -1;
          hasProxiesSection = true;
          continue;
        }
        if (topKey === 'proxy-groups') {
          flushEntry();
          hasProxyGroups = true;
        }
        if (topKey === 'rules') {
          flushEntry();
          hasRules = true;
        }
        if (topKey === 'dns') {
          flushEntry();
          hasDns = true;
        }
        if (topKey !== 'proxies') {
          inProxies = false;
          entryIndent = -1;
        }
      }

      const lineIndent = this.indentOf(line).length;
      if (inProxies && trimmed.startsWith('- ')) {
        if (entryIndent < 0) {
          entryIndent = lineIndent;
        }
        if (lineIndent === entryIndent) {
          flushEntry();
          proxyEntries++;
          currentEntry = `${trimmed}\n`;
          continue;
        }
      }
      if (inProxies && currentEntry.length > 0) {
        currentEntry += `${trimmed}\n`;
      }
    }
    flushEntry();

    return {
      lineCount: lines.length,
      publicNodes: publicNodeCount,
      hasProxiesSection: hasProxiesSection,
      proxyEntries: proxyEntries,
      vlessEntries: vlessEntries,
      realityEntries: realityEntries,
      clientFingerprintEntries: clientFingerprintEntries,
      serverNameEntries: serverNameEntries,
      tlsEntries: tlsEntries,
      hasProxyGroups: hasProxyGroups,
      hasRules: hasRules,
      dnsMode: hasDns ? 'enhanced' : 'system',
      selectedPresent: selectedPresent,
      duplicateManagedKeys: duplicateManagedKeys,
    };
  }

  private topLevelKey(line: string): string {
    if (line.length === 0 || line.startsWith(' ') || line.startsWith('\t') || line.trim().startsWith('#')) {
      return '';
    }
    const idx = line.indexOf(':');
    if (idx <= 0) {
      return '';
    }
    return line.substring(0, idx).trim();
  }

  async stop(): Promise<ProxyRuntimeSnapshot> {
    return this.enqueueRuntimeOperation((_gen: number): Promise<ProxyRuntimeSnapshot> => {
      this.restartInProgress = false;
      return this.stopInner();
    });
  }

  private async stopInner(): Promise<ProxyRuntimeSnapshot> {
    AppStorage.setOrCreate<boolean>('proxyEnabled', false);
    this.snapshot = {
      status: ProxyRuntimeStatus.Stopping,
      listenHost: proxyConfigStore.getListenHost(),
      listenPort: proxyConfigStore.getListenPort(),
      selectedNodeName: this.snapshot.selectedNodeName,
      lastErrorCode: ProxyErrorCode.None,
      lastErrorMessage: '',
    };

    const webProxyRemoved = await this.removeWebProxyOverride();

    let httpProxyCleared: boolean = true;
    try {
      await connection.setAppHttpProxy({
        host: '',
        port: 0,
        exclusionList: [],
      } as connection.HttpProxy);
    } catch (_e) {
      httpProxyCleared = false;
      hilog.warn(DOMAIN, TAG, 'app http proxy clear failed');
    }

    const stopResult = stopClashRs();
    if (!webProxyRemoved || !httpProxyCleared || !stopResult.ok) {
      const cleanupParts: string[] = [];
      if (!webProxyRemoved) {
        cleanupParts.push('ArkWeb 代理清理失败');
      }
      if (!httpProxyCleared) {
        cleanupParts.push('HTTP 代理清理失败');
      }
      if (!stopResult.ok) {
        cleanupParts.push('代理核心停止失败');
      }
      this.snapshot = this.withError(
        ProxyRuntimeStatus.Failed,
        ProxyErrorCode.StopFailed,
        cleanupParts.join('；'),
      );
      hilog.warn(DOMAIN, TAG, `proxy runtime cleanup failed: web=${webProxyRemoved} http=${httpProxyCleared} native=${stopResult.ok}`);
      return this.snapshot;
    }

    this.snapshot = defaultProxyRuntimeSnapshot();
    hilog.info(DOMAIN, TAG, 'proxy runtime stopped');
    return this.snapshot;
  }

  /**
   * 选择节点后重启当前应用内代理。
   *
   * 只有代理当前确实在运行时才重启；未启用时仅保留新选择，避免用户
   * 在节点弹窗中点选一次就意外启动代理。串行排队确保快速 A→B 切换不会跳过 B。
   */
  async restartSelectedNode(): Promise<ProxyRuntimeSnapshot> {
    return this.enqueueRuntimeOperation((gen: number): Promise<ProxyRuntimeSnapshot> => {
      return this.restartSelectedNodeInner(gen);
    });
  }

  private async restartSelectedNodeInner(gen: number): Promise<ProxyRuntimeSnapshot> {
    const shouldRestart: boolean = this.restartInProgress ||
      AppStorage.get<boolean>('proxyEnabled') === true ||
      this.snapshot.status === ProxyRuntimeStatus.Running;
    if (!shouldRestart) {
      return this.snapshot;
    }
    this.restartInProgress = true;
    // 若已有更新的切换/停止排队等待，跳过本次中间态，交由最新一代直接执行。
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }
    const stopped = await this.stopInner();
    if (stopped.status === ProxyRuntimeStatus.Failed) {
      if (gen === this.operationGeneration) {
        this.restartInProgress = false;
      }
      return stopped;
    }
    if (gen !== this.operationGeneration) {
      return this.snapshot;
    }
    return await this.startSelectedNodeQueued(gen, false, false);
  }

  private enqueueRuntimeOperation(
    operation: (gen: number) => Promise<ProxyRuntimeSnapshot>,
  ): Promise<ProxyRuntimeSnapshot> {
    this.operationGeneration += 1;
    const gen: number = this.operationGeneration;
    const next: Promise<ProxyRuntimeSnapshot> = this.operationQueue.then(
      (): Promise<ProxyRuntimeSnapshot> => operation(gen),
      (): Promise<ProxyRuntimeSnapshot> => operation(gen),
    );
    this.operationQueue = next.then(
      (): void => undefined,
      (_error: Object): void => undefined,
    );
    return next;
  }

  private async applyWebProxyOverride(): Promise<boolean> {
    try {
      const config = new webview.ProxyConfig();
      // 整个应用的 Web 页面都走应用内代理，仅本机与局域网地址直连。
      config.clearImplicitRules();
      const bypass = ProxyHttpPolicy.webBypassRules();
      for (let i = 0; i < bypass.length; i++) {
        config.insertBypassRule(bypass[i]);
      }
      config.insertProxyRule(
        `http://${proxyConfigStore.getListenHost()}:${proxyConfigStore.getListenPort()}`,
        webview.ProxySchemeFilter.MATCH_ALL_SCHEMES,
      );
      return await this.waitForWebProxyApply(config);
    } catch (_e) {
      return false;
    }
  }

  private async waitForWebProxyApply(config: webview.ProxyConfig): Promise<boolean> {
    return await new Promise<boolean>((resolve: (value: boolean) => void): void => {
      let settled = false;
      const finish = (value: boolean): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(value);
      };
      const timer: number = setTimeout((): void => {
        finish(false);
      }, WEB_PROXY_CALLBACK_TIMEOUT_MS);
      try {
        webview.ProxyController.applyProxyOverride(config, (): void => {
          finish(true);
        });
      } catch (_e) {
        finish(false);
      }
    });
  }

  private async removeWebProxyOverride(): Promise<boolean> {
    return await new Promise<boolean>((resolve: (value: boolean) => void): void => {
      let settled = false;
      const finish = (value: boolean): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(value);
      };
      const timer: number = setTimeout((): void => {
        finish(false);
      }, WEB_PROXY_CALLBACK_TIMEOUT_MS);
      try {
        webview.ProxyController.removeProxyOverride((): void => {
          finish(true);
        });
      } catch (_e) {
        finish(false);
      }
    });
  }

  private buildRuntimePaths(): ProxyRuntimePaths {
    const cacheDir = getProxyContext().cacheDir;
    const workDir = `${cacheDir}/${RUNTIME_DIR_NAME}`;
    return {
      workDir: workDir,
      configPath: `${workDir}/${CONFIG_FILE_NAME}`,
      logPath: `${workDir}/${LOG_FILE_NAME}`,
    };
  }

  private ensureRuntimeDir(workDir: string): void {
    try {
      fileIo.mkdirSync(workDir);
    } catch (_e) {
      // 目录已存在或稍后由配置校验暴露为不可用；不记录本地路径。
    }
  }

  private mapNativeError(result: ClashRsNativeResult): ProxyErrorCode {
    if (result.code === 'PORT_IN_USE') {
      return ProxyErrorCode.PortInUse;
    }
    if (result.code === 'INVALID_CONFIG') {
      return ProxyErrorCode.InvalidConfig;
    }
    if (result.code === 'NATIVE_UNAVAILABLE') {
      return ProxyErrorCode.NativeUnavailable;
    }
    return ProxyErrorCode.StartFailed;
  }

  private messageForError(code: ProxyErrorCode): string {
    if (code === ProxyErrorCode.PortInUse) {
      return '代理端口被占用，请稍后重试';
    }
    if (code === ProxyErrorCode.InvalidConfig) {
      return '代理配置不可用，请重新导入订阅';
    }
    if (code === ProxyErrorCode.NativeUnavailable) {
      return '代理核心不可用';
    }
    return '代理启动失败';
  }

  private withError(status: ProxyRuntimeStatus, code: ProxyErrorCode, message: string): ProxyRuntimeSnapshot {
    return {
      status: status,
      listenHost: proxyConfigStore.getListenHost(),
      listenPort: proxyConfigStore.getListenPort(),
      selectedNodeName: this.snapshot.selectedNodeName,
      lastErrorCode: code,
      lastErrorMessage: message,
    };
  }
}

export const proxyRuntimeService = ProxyRuntimeService.getInstance();
