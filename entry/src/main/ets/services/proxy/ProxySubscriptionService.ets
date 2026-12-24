/**
 * ProxySubscriptionService.ets — 代理订阅导入服务。
 *
 * 持久化边界：Preferences 仅保存公开订阅摘要和脱敏节点；运行时配置写入缓存文件。
 */
import { BusinessError } from '@kit.BasicServicesKit';
import { connection, http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { buffer } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ProxyErrorCode, ProxyNodePublic, ProxyRuntimeSnapshot, ProxySubscriptionPublic } from '../../model/ProxyModels';
import { proxyConfigStore } from './ProxyConfigStore';
import { proxyRealtimeSync } from './ProxyRealtimeSync';
import { proxyRuntimeService } from './ProxyRuntimeService';
import { buildRuntimeConfig } from './ProxyRuntimeConfigBuilder';
import { mergeNameserverRules, nameserverPolicyLine, parseNameserverPolicy, ProxyNameserverRule } from './ProxyDnsPolicy';
import { proxySubscriptionSecretStore } from './ProxySubscriptionSecretStore';
import { getProxyContext } from './ProxyAppContext';

const DOMAIN = 0x0010;
const TAG = 'ProxySubNew';
const STORE_NAME = 'proxy_public_subscriptions';
const KEY_PUBLIC_SUBS = 'public_subscriptions';
const LIFECYCLE_STORE_NAME = 'proxy_lifecycle';
const KEY_PROXY_USER_ENABLED_INTENT = 'proxyUserEnabledIntent';
const RUNTIME_DIR_NAME = 'proxy';
const CONFIG_FILE_NAME = 'config.yaml';
const SUBSCRIPTION_CONFIG_DIR_NAME = 'subscriptions';
/** 订阅域名策略文件名（与 config.yaml 同目录），仅应用预解析使用，不进入内核配置。 */
const DNS_POLICY_FILE_NAME = 'dns-policy.yaml';
const RESOLVED_CONFIG_FILE_NAME = 'config.resolved.yaml';
const LOG_FILE_NAME = 'clash-rs.log';
const DEFAULT_REFRESH_INTERVAL_MINUTES = 720;
/** 订阅响应体最大允许字节数（8 MiB），防止恶意超大响应耗尽内存。 */
const MAX_SUBSCRIPTION_BYTES = 8 * 1024 * 1024;

export interface ProxySubscriptionImportResult {
  ok: boolean;
  code: ProxyErrorCode;
  message: string;
  nodes: ProxyNodePublic[];
}

export interface ProxySubscriptionRefreshAllResult {
  total: number;
  succeeded: number;
  failed: number;
  message: string;
}

interface RawNodeMetadata {
  name: string;
  type: string;
  server: string;
  port: number;
  yamlEntry: string;
}

interface ParsedSubscriptionContent {
  nodes: RawNodeMetadata[];
  runtimeYaml: string;
}

interface UriBodyParts {
  main: string;
  query: string;
  name: string;
}

interface HostPortParts {
  server: string;
  port: number;
}

interface UserHostUriParts {
  name: string;
  server: string;
  port: number;
  userInfo: string;
  query: string;
}

class ProxySubscriptionService {
  /** 最近一次订阅下载失败的可读原因，只含状态码与类别，不含链接。 */
  private lastFetchFailure: string = '';
  private atomicWriteSeq: number = 0;
  private static instance: ProxySubscriptionService;

  static getInstance(): ProxySubscriptionService {
    if (ProxySubscriptionService.instance === undefined) {
      ProxySubscriptionService.instance = new ProxySubscriptionService();
    }
    return ProxySubscriptionService.instance;
  }

  private async getPrefs(): Promise<preferences.Preferences> {
    return preferences.getPreferences(getProxyContext(), { name: STORE_NAME });
  }

  async getSubscriptions(): Promise<ProxySubscriptionPublic[]> {
    try {
      const prefs = await this.getPrefs();
      const raw = await prefs.get(KEY_PUBLIC_SUBS, '') as string;
      if (raw.length === 0) {
        return [];
      }
      const parsed = JSON.parse(raw) as ProxySubscriptionPublic[];
      return parsed.map((sub: ProxySubscriptionPublic): ProxySubscriptionPublic => {
        return {
          id: String(sub.id ?? ''),
          name: String(sub.name ?? '我的订阅'),
          urlHostMasked: String(sub.urlHostMasked ?? ''),
          lastUpdatedAt: Number(sub.lastUpdatedAt ?? 0),
          nodeCount: Number(sub.nodeCount ?? 0),
          refreshIntervalMinutes: Number(sub.refreshIntervalMinutes ?? DEFAULT_REFRESH_INTERVAL_MINUTES),
          lastStatus: String(sub.lastStatus ?? ''),
          lastMessage: String(sub.lastMessage ?? ''),
        };
      }).filter((sub: ProxySubscriptionPublic): boolean => sub.id.length > 0);
    } catch (_e) {
      return [];
    }
  }

  async importSubscription(name: string, url: string, refreshIntervalMinutes: number = DEFAULT_REFRESH_INTERVAL_MINUTES): Promise<ProxySubscriptionImportResult> {
    const safeName = name.trim().length > 0 ? name.trim() : '我的订阅';
    const subscriptionId = this.subscriptionId(safeName);
    return this.importOrRefreshSubscription(subscriptionId, safeName, url, true, refreshIntervalMinutes);
  }

  async refreshSubscription(id: string, name: string, url: string, refreshIntervalMinutes: number = DEFAULT_REFRESH_INTERVAL_MINUTES): Promise<ProxySubscriptionImportResult> {
    const safeName = name.trim().length > 0 ? name.trim() : '我的订阅';
    return this.importOrRefreshSubscription(id, safeName, url, false, refreshIntervalMinutes);
  }

  async refreshSubscriptionById(id: string): Promise<ProxySubscriptionImportResult> {
    const sub = await this.findSubscription(id);
    if (sub === null) {
      return {
        ok: false,
        code: ProxyErrorCode.NotConfigured,
        message: '订阅不存在',
        nodes: [],
      };
    }
    const url = await proxySubscriptionSecretStore.getSubscriptionUrl(id);
    if (url.length === 0) {
      await this.markSubscriptionStatus(id, '需要链接', '未找到安全保存的订阅链接，请重新粘贴链接刷新');
      return {
        ok: false,
        code: ProxyErrorCode.SubscriptionFetchFailed,
        message: '未找到安全保存的订阅链接，请重新粘贴链接刷新',
        nodes: [],
      };
    }
    return this.importOrRefreshSubscription(id, sub.name, url, false, sub.refreshIntervalMinutes);
  }

  async refreshAllSubscriptions(): Promise<ProxySubscriptionRefreshAllResult> {
    const subs = await this.getSubscriptions();
    let succeeded = 0;
    let failed = 0;
    for (let i = 0; i < subs.length; i++) {
      const result = await this.refreshSubscriptionById(subs[i].id);
      if (result.ok) {
        succeeded++;
      } else {
        failed++;
      }
    }
    return {
      total: subs.length,
      succeeded: succeeded,
      failed: failed,
      message: subs.length === 0 ? '暂无订阅可刷新' : `刷新完成：${succeeded} 成功，${failed} 失败`,
    };
  }

  async refreshDueSubscriptions(nowMs: number = Date.now()): Promise<ProxySubscriptionRefreshAllResult> {
    const subs = await this.getSubscriptions();
    let succeeded = 0;
    let failed = 0;
    let skipped = 0;
    for (let i = 0; i < subs.length; i++) {
      if (!this.shouldRefreshSubscription(subs[i], nowMs)) {
        skipped++;
        continue;
      }
      const result = await this.refreshSubscriptionById(subs[i].id);
      if (result.ok) {
        succeeded++;
      } else {
        failed++;
      }
    }
    return {
      total: subs.length,
      succeeded: succeeded,
      failed: failed,
      message: subs.length === 0 ? '暂无订阅可刷新' : `到期刷新：${succeeded} 成功，${failed} 失败，${skipped} 跳过`,
    };
  }

  async hasSecureSubscriptionUrl(id: string): Promise<boolean> {
    return proxySubscriptionSecretStore.hasSubscriptionUrl(id);
  }

  async renameSubscription(id: string, name: string): Promise<boolean> {
    const safeName = name.trim();
    if (id.length === 0 || safeName.length === 0) {
      return false;
    }
    const subs = await this.getSubscriptions();
    let changed = false;
    const next = subs.map((sub: ProxySubscriptionPublic): ProxySubscriptionPublic => {
      if (sub.id !== id) {
        return sub;
      }
      changed = true;
      return {
        id: sub.id,
        name: safeName,
        urlHostMasked: sub.urlHostMasked,
        lastUpdatedAt: sub.lastUpdatedAt,
        nodeCount: sub.nodeCount,
        refreshIntervalMinutes: sub.refreshIntervalMinutes,
        lastStatus: '已重命名',
        lastMessage: '订阅名称已更新',
      };
    });
    if (!changed) {
      return false;
    }
    await this.saveSubscriptions(next);
    await this.renameSubscriptionNodes(id, safeName);
    await this.rebuildRuntimeConfig();
    proxyRealtimeSync.notifyChanged();
    return true;
  }

  async deleteSubscriptions(ids: string[]): Promise<void> {
    const targets = this.uniqueIds(ids);
    if (targets.length === 0) {
      return;
    }
    const subs = await this.getSubscriptions();
    const nextSubs = subs.filter((sub: ProxySubscriptionPublic): boolean => !targets.includes(sub.id));
    await this.saveSubscriptions(nextSubs);
    const nodes = await proxyConfigStore.getNodes();
    const nextNodes = nodes.filter((node: ProxyNodePublic): boolean => !targets.includes(node.subscriptionId));
    if (nextNodes.length === 0) {
      await proxyConfigStore.clearPublicNodes();
    } else {
      await proxyConfigStore.savePublicNodes(nextNodes);
    }
    for (let i = 0; i < targets.length; i++) {
      this.deleteSubscriptionConfig(targets[i]);
      await proxySubscriptionSecretStore.deleteSubscriptionUrl(targets[i]);
    }
    await this.clearProxyStateAfterDelete(nextNodes.length);
    await this.rebuildRuntimeConfig();
    await this.restartRuntimeIfRunning();
    proxyRealtimeSync.notifyChanged();
  }

  private async importOrRefreshSubscription(id: string, name: string, url: string, createIfMissing: boolean, refreshIntervalMinutes: number): Promise<ProxySubscriptionImportResult> {
    let content = '';
    try {
      content = await this.fetchSubscription(url);
    } catch (_e) {
      if (!createIfMissing) {
        await this.markSubscriptionStatus(id, '刷新失败', '订阅下载失败，请检查链接或网络');
      }
      return {
        ok: false,
        code: ProxyErrorCode.SubscriptionFetchFailed,
        message: this.lastFetchFailure.length > 0 ? this.lastFetchFailure : '订阅下载失败，请检查链接或网络',
        nodes: [],
      };
    }

    // 分步记录导入流程：日志只含步骤名、数量和错误码，不含链接与节点内容。
    let step: string = 'parse';
    try {
      hilog.info(DOMAIN, TAG, `proxy subscription content length=${content.length}`);
      const parsed = this.parseSubscriptionContent(content);
      const usableNodes = this.usableRuntimeNodes(parsed.nodes);
      hilog.info(DOMAIN, TAG, `proxy subscription parsed nodes=${parsed.nodes.length}, usable=${usableNodes.length}, yaml=${parsed.runtimeYaml.length > 0}`);
      if (usableNodes.length === 0) {
        if (!createIfMissing) {
          await this.markSubscriptionStatus(id, '解析失败', '未识别到可用节点');
        }
        return {
          ok: false,
          code: ProxyErrorCode.SubscriptionParseFailed,
          message: '未识别到可用节点，请确认订阅为 Clash YAML 或常见 base64 订阅',
          nodes: [],
        };
      }

      step = 'build';
      const proxyEntries = this.countProxyEntriesInYaml(parsed.runtimeYaml);
      if (parsed.runtimeYaml.length > 0 && (usableNodes.length === 0 || usableNodes.length !== proxyEntries)) {
        hilog.warn(DOMAIN, TAG, `proxy subscription runtime mismatch nodes=${usableNodes.length}, proxyEntries=${proxyEntries}`);
      }
      const nodes = this.publicNodesFromRaw(usableNodes, id, name);
      const runtimeYamlSource = parsed.runtimeYaml.length > 0 && usableNodes.length === proxyEntries
        ? parsed.runtimeYaml
        : this.buildYamlFromUriNodes(usableNodes);
      const runtimeYaml = this.rewriteRuntimeNodeNames(runtimeYamlSource, nodes);
      step = 'saveNodes';
      const existingNodes = await proxyConfigStore.getNodes();
      const activeIds = await this.activeSubscriptionIdsForMerge(id);
      const mergedNodes = existingNodes.filter((node: ProxyNodePublic): boolean =>
        node.subscriptionId !== id && activeIds.includes(node.subscriptionId)).concat(nodes);
      await proxyConfigStore.savePublicNodes(mergedNodes);
      step = 'saveRuntimeConfig';
      await this.saveSubscriptionRuntimeConfig(id, this.withDnsPolicy(runtimeYaml, content));
      step = 'saveSecret';
      const savedSecret = await proxySubscriptionSecretStore.saveSubscriptionUrl(id, url);
      step = 'saveSubscription';
      await this.upsertPublicSubscription(id, name, url, nodes.length, createIfMissing, savedSecret, refreshIntervalMinutes);
      step = 'rebuildRuntime';
      await this.rebuildRuntimeConfig(nodes[0].runtimeName ?? nodes[0].name);
      step = 'restartRuntime';
      await this.restartRuntimeIfRunning();
      proxyRealtimeSync.notifyChanged();
      hilog.info(DOMAIN, TAG, `proxy subscription import ok nodes=${nodes.length}, secret=${savedSecret}`);
      return {
        ok: true,
        code: ProxyErrorCode.None,
        message: savedSecret ? `已${createIfMissing ? '导入' : '刷新'} ${nodes.length} 个节点` : `已${createIfMissing ? '导入' : '刷新'} ${nodes.length} 个节点，但订阅链接未能安全保存`,
        nodes: nodes,
      };
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      const rawCode: Object | undefined = err?.code;
      const code: string = typeof rawCode === 'number' ? `${rawCode}` : 'none';
      // 只记录步骤名与数字错误码，绝不记录或展示原始异常文本，避免泄露订阅链接或敏感路径。
      hilog.error(DOMAIN, TAG, `proxy subscription import step failed step=${step}, code=${code}`);
      if (createIfMissing) {
        // 首次导入失败要整体回滚：不能留下“列表里有订阅/节点，但导入报失败”的半成品。
        try {
          await this.deleteSubscriptions([id]);
        } catch (_rollbackError) {
          hilog.warn(DOMAIN, TAG, `proxy subscription rollback failed step=${step}`);
        }
      } else {
        await this.markSubscriptionStatus(id, '刷新失败', `导入在 ${step} 步骤失败`);
      }
      return {
        ok: false,
        code: ProxyErrorCode.SubscriptionParseFailed,
        message: `导入失败（步骤 ${step}，错误 ${code}）`,
        nodes: [],
      };
    }
  }

  private async activeSubscriptionIdsForMerge(currentId: string): Promise<string[]> {
    const subs = await this.getSubscriptions();
    const ids: string[] = [];
    for (let i = 0; i < subs.length; i++) {
      if (!ids.includes(subs[i].id)) {
        ids.push(subs[i].id);
      }
    }
    if (currentId.length > 0 && !ids.includes(currentId)) {
      ids.push(currentId);
    }
    return ids;
  }

  async applySelectedNode(runtimeNodeName: string): Promise<ProxyRuntimeSnapshot> {
    const currentConfig = this.readRuntimeConfig();
    if (currentConfig.length === 0 || runtimeNodeName.trim().length === 0) {
      return proxyRuntimeService.getSnapshot();
    }
    await this.saveRuntimeConfig(buildRuntimeConfig(
      currentConfig,
      runtimeNodeName,
      proxyConfigStore.getListenHost(),
      proxyConfigStore.getListenPort(),
      proxyConfigStore.getControllerHost(),
      proxyConfigStore.getControllerPort(),
    ));
    // 节点选择发生在代理运行中时，必须让 clash-rs 读取新配置；未运行时
    // 只保存选择，不因点选节点而意外启动应用内代理。
    return await proxyRuntimeService.restartSelectedNode();
  }

  private async fetchSubscription(url: string): Promise<string> {
    this.lastFetchFailure = '';
    if (this.isDisallowedSubscriptionUrl(url)) {
      this.lastFetchFailure = '不支持从本机回环地址导入订阅';
      hilog.warn(DOMAIN, TAG, 'proxy subscription fetch rejected loopback url');
      throw new Error('disallowed url');
    }
    const proxyMode = this.subscriptionFetchProxy();
    if (proxyMode !== false) {
      const proxied = await this.fetchSubscriptionAttempt(url, proxyMode, 'appLocal');
      if (proxied.length > 0) {
        return proxied;
      }
    }
    const direct = await this.fetchSubscriptionAttempt(url, false, 'direct');
    if (direct.length > 0) {
      return direct;
    }
    hilog.warn(DOMAIN, TAG, 'proxy subscription fetch failed all modes');
    throw new Error('fetch failed');
  }

  /** 拒绝本机回环与非 http(s) 地址，防止通过订阅链接触发 SSRF 访问本地 clash-rs 控制器。 */
  private isDisallowedSubscriptionUrl(url: string): boolean {
    const trimmed: string = url.trim();
    const match: RegExpMatchArray | null = trimmed.match(/^(https?):\/\/([^/?#]+)/i);
    if (match === null) {
      return true;
    }
    let authority: string = match[2];
    const atIdx: number = authority.lastIndexOf('@');
    if (atIdx >= 0) {
      authority = authority.substring(atIdx + 1);
    }
    let host: string = authority;
    if (host.startsWith('[')) {
      const endBracket: number = host.indexOf(']');
      host = endBracket > 0 ? host.substring(1, endBracket) : '';
    } else {
      const colonIdx: number = host.indexOf(':');
      if (colonIdx >= 0) {
        host = host.substring(0, colonIdx);
      }
    }
    const lower: string = host.trim().toLowerCase().replace(/\.$/, '');
    if (lower.length === 0) {
      return true;
    }
    if (lower === 'localhost' || lower.endsWith('.localhost') || lower === '0.0.0.0' ||
      lower === '::1' || lower === '::' || lower === '0:0:0:0:0:0:0:1' ||
      lower.startsWith('::ffff:127.') || lower.startsWith('::ffff:7f')) {
      return true;
    }
    if (/^127(?:\.\d{1,3}){3}$/.test(lower)) {
      return true;
    }
    return false;
  }

  private async fetchSubscriptionAttempt(url: string, usingProxy: boolean | connection.HttpProxy, mode: string): Promise<string> {
    const httpRequest = http.createHttp();
    try {
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 12000,
        readTimeout: 12000,
        maxLimit: MAX_SUBSCRIPTION_BYTES,
        usingProxy: usingProxy,
        expectDataType: http.HttpDataType.STRING,
        // 多数订阅服务按 UA 决定返回格式，非 Clash 类 UA 常被拒绝（403/空内容）。
        header: {
          'User-Agent': 'clash.meta',
          'Accept': '*/*',
        },
      });
      const statusCode = Number(response.responseCode ?? 0);
      if (statusCode !== 200) {
        hilog.warn(DOMAIN, TAG, `proxy subscription fetch attempt non-200 mode=${mode}, status=${statusCode}`);
        this.lastFetchFailure = `订阅服务器返回 ${statusCode}：链接可能不完整、已过期，或需要重新复制`;
        return '';
      }
      if (response.result instanceof ArrayBuffer && response.result.byteLength > MAX_SUBSCRIPTION_BYTES) {
        hilog.warn(DOMAIN, TAG, `proxy subscription fetch oversize mode=${mode}`);
        this.lastFetchFailure = '订阅内容过大（超过 8 MB），请确认链接是否正确';
        return '';
      }
      const content = this.responseResultToString(response.result);
      if (content.length > MAX_SUBSCRIPTION_BYTES) {
        hilog.warn(DOMAIN, TAG, `proxy subscription fetch oversize mode=${mode}`);
        this.lastFetchFailure = '订阅内容过大（超过 8 MB），请确认链接是否正确';
        return '';
      }
      if (content.trim().length === 0) {
        hilog.warn(DOMAIN, TAG, `proxy subscription fetch attempt empty mode=${mode}`);
        this.lastFetchFailure = '订阅服务器返回了空内容，请确认订阅仍然有效';
        return '';
      }
      hilog.info(DOMAIN, TAG, `proxy subscription fetch attempt ok mode=${mode}`);
      return content;
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      const rawCode: Object | undefined = err?.code;
      // 只记录数字错误码（如 2300006 DNS 失败、2300028 超时），不记录链接或原始文本。
      hilog.warn(DOMAIN, TAG, `proxy subscription fetch attempt network failed mode=${mode}, code=${typeof rawCode === 'number' ? rawCode : 'none'}`);
      this.lastFetchFailure = '连不上订阅服务器：请检查网络，或确认手机能直接访问该订阅地址';
      return '';
    } finally {
      httpRequest.destroy();
    }
  }

  private responseResultToString(result: string | ArrayBuffer | Object): string {
    if (typeof result === 'string') {
      return result;
    }
    if (result instanceof ArrayBuffer) {
      return buffer.from(result).toString('utf-8');
    }
    if (result === undefined || result === null) {
      return '';
    }
    return String(result);
  }

  private parseSubscriptionContent(content: string): ParsedSubscriptionContent {
    const candidates = this.subscriptionContentCandidates(content);
    for (let i = 0; i < candidates.length; i++) {
      const candidate = candidates[i];
      const clashNodes = this.parseClashYamlRawNodes(candidate);
      if (clashNodes.length > 0) {
        const proxyYaml = this.extractProxiesSectionYaml(candidate);
        const proxyEntries = this.countProxyEntriesInYaml(proxyYaml);
        const usableNodes = this.usableRuntimeNodes(clashNodes);
        if (proxyYaml.length > 0 && (usableNodes.length === 0 || usableNodes.length !== proxyEntries)) {
          hilog.warn(DOMAIN, TAG, `proxy subscription runtime mismatch nodes=${usableNodes.length}, proxyEntries=${proxyEntries}`);
        }
        return {
          nodes: usableNodes,
          runtimeYaml: proxyYaml.length > 0 && usableNodes.length === proxyEntries ? proxyYaml : this.buildYamlFromUriNodes(usableNodes),
        };
      }
      const uriNodes = this.parseUriRawNodes(candidate);
      if (uriNodes.length > 0) {
        const usableNodes = this.usableRuntimeNodes(uriNodes);
        return {
          nodes: usableNodes,
          runtimeYaml: this.buildYamlFromUriNodes(usableNodes),
        };
      }
    }
    return {
      nodes: [],
      runtimeYaml: '',
    };
  }

  private usableRuntimeNodes(nodes: RawNodeMetadata[]): RawNodeMetadata[] {
    return nodes.filter((node: RawNodeMetadata): boolean => node.yamlEntry.trim().length > 0);
  }

  private countProxyEntriesInYaml(content: string): number {
    const cleaned: string = this.stripBom(content);
    if (cleaned.trim().length === 0) {
      return 0;
    }
    const lines = cleaned.split('\n');
    let inProxies = false;
    let entryIndent = -1;
    let count = 0;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const trimmed = line.trim();
      const indent = this.indentOf(line);
      if (!inProxies) {
        if (indent === 0 && trimmed === 'proxies:') {
          inProxies = true;
          entryIndent = -1;
        }
        continue;
      }
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        continue;
      }
      if (indent === 0) {
        break;
      }
      if (trimmed.startsWith('- ')) {
        if (entryIndent < 0) {
          entryIndent = indent;
        }
        if (indent === entryIndent) {
          count++;
        }
      }
    }
    return count;
  }

  private extractProxiesSectionYaml(content: string): string {
    const lines = this.stripBom(content).split('\n');
    const kept: string[] = [];
    let inProxies = false;
    let entryIndent = -1;
    let sawProxyEntry = false;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const trimmed = line.trim();
      const indent = this.indentOf(line);
      if (!inProxies) {
        if (indent === 0 && trimmed === 'proxies:') {
          inProxies = true;
          entryIndent = -1;
          kept.push('proxies:');
        }
        continue;
      }
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        continue;
      }
      if (indent === 0) {
        break;
      }
      if (trimmed.startsWith('- ')) {
        if (entryIndent < 0) {
          entryIndent = indent;
        }
        if (indent === entryIndent) {
          sawProxyEntry = true;
        }
      }
      kept.push(line);
    }
    if (!sawProxyEntry) {
      return '';
    }
    return `${kept.join('\n')}\n`;
  }

  private subscriptionContentCandidates(content: string): string[] {
    const stripped: string = this.stripBom(content);
    const trimmed = stripped.trim();
    const candidates: string[] = [stripped];
    const compact = trimmed.replace(/\s+/g, '');
    if (compact.length > 16 && /^[a-zA-Z0-9+/_=-]+$/.test(compact)) {
      const decoded = this.stripBom(this.decodeBase64Text(compact));
      if (decoded.length > 0 && decoded !== stripped) {
        candidates.push(decoded);
      }
    }
    return candidates;
  }

  private decodeBase64Text(value: string): string {
    try {
      let normalized = value.replace(/-/g, '+').replace(/_/g, '/');
      const pad = normalized.length % 4;
      if (pad > 0) {
        normalized = normalized + '===='.substring(0, 4 - pad);
      }
      return buffer.from(normalized, 'base64').toString('utf-8');
    } catch (_e) {
      return '';
    }
  }

  private publicNodesFromRaw(rawNodes: RawNodeMetadata[], subscriptionId: string, subscriptionName: string): ProxyNodePublic[] {
    const nodes: ProxyNodePublic[] = [];
    for (let i = 0; i < rawNodes.length; i++) {
      const raw = rawNodes[i];
      nodes.push({
        id: this.nodeId(`${subscriptionId}_${raw.name}`, i),
        name: raw.name,
        runtimeName: this.runtimeNodeName(subscriptionId, i),
        type: raw.type,
        serverMasked: proxyConfigStore.maskServer(raw.server),
        port: raw.port,
        delayMs: -1,
        selected: i === 0,
        subscriptionId: subscriptionId,
        subscriptionName: subscriptionName,
      });
    }
    return nodes;
  }

  private parseClashYamlRawNodes(content: string): RawNodeMetadata[] {
    const lines = this.stripBom(content).split('\n');
    const nodes: RawNodeMetadata[] = [];
    let current: Record<string, string> = {};
    let entryLines: string[] = [];
    let inProxies = false;
    let entryIndent = -1;
    let fieldIndent = -1;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const trimmed = line.trim();
      const indent = this.indentOf(line);
      if (indent === 0 && trimmed === 'proxies:') {
        inProxies = true;
        entryIndent = -1;
        fieldIndent = -1;
        continue;
      }
      if (!inProxies) {
        continue;
      }
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        continue;
      }
      if (indent === 0 && trimmed.indexOf(':') > 0 && trimmed !== 'proxies:') {
        this.pushRawNode(nodes, current, this.normalizeYamlEntry(entryLines));
        current = {};
        entryLines = [];
        inProxies = false;
        entryIndent = -1;
        fieldIndent = -1;
        continue;
      }
      if (trimmed.startsWith('- ')) {
        if (entryIndent < 0) {
          entryIndent = indent;
        }
        if (indent === entryIndent) {
          this.pushRawNode(nodes, current, this.normalizeYamlEntry(entryLines));
          current = {};
          entryLines = [line];
          fieldIndent = -1;
          this.readInlineFields(trimmed.substring(2), current);
          continue;
        }
        // 更深缩进的列表项（如 alpn:\n  - h2）属于当前节点的子字段，不能切分为新节点。
        if (entryLines.length > 0) {
          entryLines.push(line);
        }
        continue;
      }
      if (entryLines.length > 0) {
        entryLines.push(line);
        if (indent > entryIndent) {
          if (fieldIndent < 0) {
            fieldIndent = indent;
          }
          // 仅读取当前节点直接子级缩进的 name/type/server/port，防止嵌套对象字段覆盖顶层属性。
          if (indent === fieldIndent) {
            this.readKeyValue(trimmed, current);
          }
        }
      }
    }
    this.pushRawNode(nodes, current, this.normalizeYamlEntry(entryLines));
    return nodes;
  }

  private parseUriRawNodes(content: string): RawNodeMetadata[] {
    const nodes: RawNodeMetadata[] = [];
    const lines = this.stripBom(content).split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0 || line.startsWith('#')) {
        continue;
      }
      const parsed = this.parseUriNode(line, nodes.length);
      if (parsed !== null) {
        nodes.push(parsed);
      }
    }
    return nodes;
  }

  private parseUriNode(uri: string, index: number): RawNodeMetadata | null {
    if (uri.startsWith('vmess://')) {
      return this.parseVmessUri(uri, index);
    }
    if (uri.startsWith('trojan://')) {
      return this.parseTrojanLikeUri(uri, 'trojan', index);
    }
    if (uri.startsWith('vless://')) {
      return this.parseTrojanLikeUri(uri, 'vless', index);
    }
    if (uri.startsWith('ss://')) {
      return this.parseSsUri(uri, index);
    }
    if (uri.startsWith('hysteria2://') || uri.startsWith('hy2://')) {
      return this.parseHysteria2Uri(uri, index);
    }
    if (uri.startsWith('anytls://')) {
      return this.parseAnyTlsUri(uri, index);
    }
    return null;
  }

  private parseVmessUri(uri: string, index: number): RawNodeMetadata | null {
    const payload = this.decodeBase64Text(uri.substring('vmess://'.length));
    if (payload.length === 0) {
      return null;
    }
    try {
      const raw = JSON.parse(payload) as Record<string, Object>;
      const server = String(raw['add'] ?? '').trim();
      const port = this.parseValidPort(String(raw['port'] ?? ''));
      const name = this.safeNodeName(String(raw['ps'] ?? ''), server, index);
      const uuid = String(raw['id'] ?? '');
      if (server.length === 0 || port <= 0 || uuid.length === 0) {
        return null;
      }
      const rawAlterId = Number(raw['aid'] ?? '0');
      const alterId = Number.isInteger(rawAlterId) && rawAlterId >= 0 ? rawAlterId : 0;
      const net = String(raw['net'] ?? '');
      const tls = String(raw['tls'] ?? '');
      const path = String(raw['path'] ?? '');
      const host = String(raw['host'] ?? '');
      const sni = String(raw['sni'] ?? '');
      const fp = String(raw['fp'] ?? '');
      const alpn = String(raw['alpn'] ?? '');
      const skipCert = this.truthy(String(raw['allowInsecure'] ?? raw['skip-cert-verify'] ?? ''));
      const cipher = String(raw['scy'] ?? 'auto').length > 0 ? String(raw['scy'] ?? 'auto') : 'auto';
      const yaml: string[] = [
        `  - name: ${this.quoteYamlScalar(name)}`,
        '    type: vmess',
        `    server: ${this.quoteYamlScalar(server)}`,
        `    port: ${port}`,
        `    uuid: ${this.quoteYamlScalar(uuid)}`,
        `    alterId: ${alterId}`,
        `    cipher: ${this.quoteYamlScalar(cipher)}`,
      ];
      if (net.length > 0) {
        yaml.push(`    network: ${this.quoteYamlScalar(net)}`);
      }
      if (tls === 'tls') {
        yaml.push('    tls: true');
      }
      this.appendCommonTransportOptions(yaml, net, path, host, '', '');
      this.appendTlsLikeOptions(yaml, sni, fp, alpn, skipCert, 'servername');
      return { name: name, type: 'vmess', server: server, port: port, yamlEntry: yaml.join('\n') };
    } catch (_e) {
      return null;
    }
  }

  private parseTrojanLikeUri(uri: string, type: string, index: number): RawNodeMetadata | null {
    const prefix = `${type}://`;
    const parsed = this.parseUserHostUri(uri.substring(prefix.length), index);
    if (parsed === null) {
      return null;
    }
    const keyName = type === 'vless' ? 'uuid' : 'password';
    const network = this.queryValue(parsed.query, 'type');
    const security = this.queryValue(parsed.query, 'security');
    const sni = this.queryValue(parsed.query, 'sni');
    const fp = this.queryValue(parsed.query, 'fp');
    const alpn = this.queryValue(parsed.query, 'alpn');
    const flow = this.queryValue(parsed.query, 'flow');
    const path = this.queryValue(parsed.query, 'path');
    const host = this.queryValue(parsed.query, 'host');
    const serviceName = this.queryValue(parsed.query, 'serviceName');
    const mode = this.queryValue(parsed.query, 'mode');
    const skipCert = this.truthy(this.queryValue(parsed.query, 'allowInsecure')) ||
      this.truthy(this.queryValue(parsed.query, 'skip-cert-verify'));
    const yaml: string[] = [
      `  - name: ${this.quoteYamlScalar(parsed.name)}`,
      `    type: ${type}`,
      `    server: ${this.quoteYamlScalar(parsed.server)}`,
      `    port: ${parsed.port}`,
      `    ${keyName}: ${this.quoteYamlScalar(parsed.userInfo)}`,
    ];
    if (type === 'vless') {
      yaml.push(`    encryption: ${this.quoteYamlScalar(this.queryValue(parsed.query, 'encryption') || 'none')}`);
    }
    if (flow.length > 0) {
      yaml.push(`    flow: ${this.quoteYamlScalar(flow)}`);
    }
    if (network.length > 0) {
      yaml.push(`    network: ${this.quoteYamlScalar(network)}`);
    }
    if (security === 'tls' || security === 'reality') {
      yaml.push('    tls: true');
    }
    this.appendCommonTransportOptions(yaml, network, path, host, serviceName, mode);
    // trojan 使用 sni，vless 使用 servername，避免两者同时输出造成字段冲突。
    this.appendTlsLikeOptions(yaml, sni, fp, alpn, skipCert, type === 'trojan' ? 'sni' : 'servername');
    if (security === 'reality') {
      this.appendRealityOptions(yaml, parsed.query);
    }
    return { name: parsed.name, type: type, server: parsed.server, port: parsed.port, yamlEntry: yaml.join('\n') };
  }

  private parseHysteria2Uri(uri: string, index: number): RawNodeMetadata | null {
    const prefix: string = uri.startsWith('hysteria2://') ? 'hysteria2://' : 'hy2://';
    const parsed = this.parseUserHostUri(uri.substring(prefix.length), index);
    if (parsed === null) {
      return null;
    }
    const sni = this.queryValue(parsed.query, 'sni') || this.queryValue(parsed.query, 'peer');
    const obfs = this.queryValue(parsed.query, 'obfs');
    const obfsPassword = this.queryValue(parsed.query, 'obfs-password');
    const fp = this.queryValue(parsed.query, 'fp') || this.queryValue(parsed.query, 'pinSHA256');
    const alpn = this.queryValue(parsed.query, 'alpn');
    const ports = this.queryValue(parsed.query, 'mport') || this.queryValue(parsed.query, 'ports');
    const skipCert = this.truthy(this.queryValue(parsed.query, 'insecure')) ||
      this.truthy(this.queryValue(parsed.query, 'allowInsecure')) ||
      this.truthy(this.queryValue(parsed.query, 'skip-cert-verify'));
    const yaml: string[] = [
      `  - name: ${this.quoteYamlScalar(parsed.name)}`,
      '    type: hysteria2',
      `    server: ${this.quoteYamlScalar(parsed.server)}`,
      `    port: ${parsed.port}`,
      `    password: ${this.quoteYamlScalar(parsed.userInfo)}`,
    ];
    if (ports.length > 0) {
      yaml.push(`    ports: ${this.quoteYamlScalar(ports)}`);
    }
    if (obfs.length > 0) {
      yaml.push(`    obfs: ${this.quoteYamlScalar(obfs)}`);
    }
    if (obfsPassword.length > 0) {
      yaml.push(`    obfs-password: ${this.quoteYamlScalar(obfsPassword)}`);
    }
    this.appendTlsLikeOptions(yaml, sni, fp, alpn, skipCert, 'sni');
    return { name: parsed.name, type: 'hysteria2', server: parsed.server, port: parsed.port, yamlEntry: yaml.join('\n') };
  }

  private parseAnyTlsUri(uri: string, index: number): RawNodeMetadata | null {
    const parsed = this.parseUserHostUri(uri.substring('anytls://'.length), index);
    if (parsed === null) {
      return null;
    }
    const sni = this.queryValue(parsed.query, 'sni');
    const fp = this.queryValue(parsed.query, 'fp');
    const alpn = this.queryValue(parsed.query, 'alpn');
    const skipCert = this.truthy(this.queryValue(parsed.query, 'insecure')) ||
      this.truthy(this.queryValue(parsed.query, 'allowInsecure')) ||
      this.truthy(this.queryValue(parsed.query, 'skip-cert-verify'));
    const yaml: string[] = [
      `  - name: ${this.quoteYamlScalar(parsed.name)}`,
      '    type: anytls',
      `    server: ${this.quoteYamlScalar(parsed.server)}`,
      `    port: ${parsed.port}`,
      `    password: ${this.quoteYamlScalar(parsed.userInfo)}`,
    ];
    this.appendTlsLikeOptions(yaml, sni, fp, alpn, skipCert, 'sni');
    return { name: parsed.name, type: 'anytls', server: parsed.server, port: parsed.port, yamlEntry: yaml.join('\n') };
  }

  private parseSsUri(uri: string, index: number): RawNodeMetadata | null {
    const body = uri.substring('ss://'.length);
    const split = this.splitUriBody(body, index);
    let main = split.main;
    const at = main.lastIndexOf('@');
    let userInfo = '';
    let hostPort = '';
    if (at > 0) {
      userInfo = main.substring(0, at);
      hostPort = main.substring(at + 1);
      if (userInfo.indexOf(':') < 0) {
        const decodedUser = this.decodeBase64Text(userInfo);
        if (decodedUser.length > 0) {
          userInfo = decodedUser;
        }
      }
    } else {
      const decoded = this.decodeBase64Text(main);
      const decodedAt = decoded.lastIndexOf('@');
      if (decodedAt <= 0) {
        return null;
      }
      userInfo = decoded.substring(0, decodedAt);
      hostPort = decoded.substring(decodedAt + 1);
    }
    const colon = userInfo.indexOf(':');
    if (colon <= 0) {
      return null;
    }
    const method = this.safeDecode(userInfo.substring(0, colon));
    const password = this.safeDecode(userInfo.substring(colon + 1));
    const host = this.parseHostPort(hostPort);
    if (host === null || method.length === 0 || password.length === 0) {
      return null;
    }
    const name = this.safeNodeName(split.name, host.server, index);
    const plugin = this.queryValue(split.query, 'plugin');
    const yaml: string[] = [
      `  - name: ${this.quoteYamlScalar(name)}`,
      '    type: ss',
      `    server: ${this.quoteYamlScalar(host.server)}`,
      `    port: ${host.port}`,
      `    cipher: ${this.quoteYamlScalar(method)}`,
      `    password: ${this.quoteYamlScalar(password)}`,
    ];
    this.appendShadowsocksPluginOptions(yaml, plugin);
    return { name: name, type: 'ss', server: host.server, port: host.port, yamlEntry: yaml.join('\n') };
  }

  private splitUriBody(body: string, index: number): UriBodyParts {
    const hashIdx = body.indexOf('#');
    const withoutFragment = hashIdx >= 0 ? body.substring(0, hashIdx) : body;
    const name = hashIdx >= 0 ? this.safeDecode(body.substring(hashIdx + 1)) : `节点 ${index + 1}`;
    const queryIdx = withoutFragment.indexOf('?');
    const main = queryIdx >= 0 ? withoutFragment.substring(0, queryIdx) : withoutFragment;
    const query = queryIdx >= 0 ? withoutFragment.substring(queryIdx + 1) : '';
    return { main: main, query: query, name: name };
  }

  private parseUserHostUri(body: string, index: number): UserHostUriParts | null {
    const split = this.splitUriBody(body, index);
    const at = split.main.lastIndexOf('@');
    if (at <= 0) {
      return null;
    }
    const userInfo = this.safeDecode(split.main.substring(0, at));
    const host = this.parseHostPort(split.main.substring(at + 1));
    if (host === null || userInfo.length === 0) {
      return null;
    }
    return {
      name: this.safeNodeName(split.name, host.server, index),
      server: host.server,
      port: host.port,
      userInfo: userInfo,
      query: split.query,
    };
  }

  private parseHostPort(value: string): HostPortParts | null {
    const clean = value.split('/')[0];
    const idx = clean.lastIndexOf(':');
    if (idx <= 0) {
      return null;
    }
    const server = clean.substring(0, idx).replace(/^\[/, '').replace(/\]$/, '').trim();
    const port = this.parseValidPort(clean.substring(idx + 1));
    if (server.length === 0 || port <= 0) {
      return null;
    }
    return { server: server, port: port };
  }

  private queryValue(query: string, key: string): string {
    const text = String(query ?? '');
    if (text.length === 0) {
      return '';
    }
    const parts = text.split('&');
    for (let i = 0; i < parts.length; i++) {
      const idx = parts[i].indexOf('=');
      if (idx <= 0) {
        continue;
      }
      if (parts[i].substring(0, idx) === key) {
        return this.safeDecode(parts[i].substring(idx + 1));
      }
    }
    return '';
  }

  private appendCommonTransportOptions(yaml: string[], network: string, path: string, host: string, serviceName: string, mode: string): void {
    if (network === 'ws') {
      yaml.push('    ws-opts:');
      yaml.push(`      path: ${this.quoteYamlScalar(path.length > 0 ? path : '/')}`);
      if (host.length > 0) {
        yaml.push('      headers:');
        yaml.push(`        Host: ${this.quoteYamlScalar(host)}`);
      }
      return;
    }
    if (network === 'grpc') {
      yaml.push('    grpc-opts:');
      yaml.push(`      grpc-service-name: ${this.quoteYamlScalar(serviceName.length > 0 ? serviceName : path)}`);
      if (mode.length > 0) {
        yaml.push(`      grpc-mode: ${this.quoteYamlScalar(mode)}`);
      }
      return;
    }
    if (network === 'h2' || network === 'http') {
      yaml.push('    h2-opts:');
      if (host.length > 0) {
        yaml.push('      host:');
        yaml.push(`        - ${this.quoteYamlScalar(host)}`);
      }
      if (path.length > 0) {
        yaml.push(`      path: ${this.quoteYamlScalar(path)}`);
      }
    }
  }

  private subscriptionFetchProxy(): boolean | connection.HttpProxy {
    if (AppStorage.get<boolean>('proxyEnabled') !== true) {
      return false;
    }
    return {
      host: proxyConfigStore.getListenHost(),
      port: proxyConfigStore.getListenPort(),
      exclusionList: [],
    } as connection.HttpProxy;
  }

  private appendTlsLikeOptions(yaml: string[], sni: string, fp: string, alpn: string, skipCert: boolean,
    sniKey: string = 'servername'): void {
    if (sni.length > 0) {
      yaml.push(`    ${sniKey}: ${this.quoteYamlScalar(sni)}`);
    }
    if (fp.length > 0) {
      yaml.push(`    client-fingerprint: ${this.quoteYamlScalar(fp)}`);
    }
    if (alpn.length > 0) {
      const values = alpn.split(',').map((item: string): string => item.trim()).filter((item: string): boolean => item.length > 0);
      if (values.length > 0) {
        yaml.push('    alpn:');
        for (let i = 0; i < values.length; i++) {
          yaml.push(`      - ${this.quoteYamlScalar(values[i])}`);
        }
      }
    }
    if (skipCert) {
      yaml.push('    skip-cert-verify: true');
    }
  }

  private appendRealityOptions(yaml: string[], query: string): void {
    const publicKey = this.queryValue(query, 'pbk');
    const shortId = this.queryValue(query, 'sid');
    const spiderX = this.queryValue(query, 'spx');
    if (publicKey.length === 0 && shortId.length === 0 && spiderX.length === 0) {
      return;
    }
    yaml.push('    reality-opts:');
    if (publicKey.length > 0) {
      yaml.push(`      public-key: ${this.quoteYamlScalar(publicKey)}`);
    }
    if (shortId.length > 0) {
      yaml.push(`      short-id: ${this.quoteYamlScalar(shortId)}`);
    }
    if (spiderX.length > 0) {
      yaml.push(`      spider-x: ${this.quoteYamlScalar(spiderX)}`);
    }
  }

  private appendShadowsocksPluginOptions(yaml: string[], pluginText: string): void {
    if (pluginText.length === 0) {
      return;
    }
    const parts = pluginText.split(';').map((item: string): string => item.trim()).filter((item: string): boolean => item.length > 0);
    if (parts.length === 0) {
      return;
    }
    const pluginName = parts[0] === 'obfs-local' ? 'obfs' : parts[0];
    yaml.push(`    plugin: ${this.quoteYamlScalar(pluginName)}`);
    if (parts.length <= 1) {
      return;
    }
    yaml.push('    plugin-opts:');
    for (let i = 1; i < parts.length; i++) {
      const idx = parts[i].indexOf('=');
      if (idx <= 0) {
        continue;
      }
      const key = parts[i].substring(0, idx).trim();
      const value = parts[i].substring(idx + 1).trim();
      if (key.length === 0 || value.length === 0) {
        continue;
      }
      if (key === 'obfs') {
        yaml.push(`      mode: ${this.quoteYamlScalar(value)}`);
      } else if (key === 'obfs-host') {
        yaml.push(`      host: ${this.quoteYamlScalar(value)}`);
      } else {
        yaml.push(`      ${key}: ${this.quoteYamlScalar(value)}`);
      }
    }
  }

  private truthy(value: string): boolean {
    const normalized = value.trim().toLowerCase();
    return normalized === '1' || normalized === 'true' || normalized === 'yes';
  }

  private buildYamlFromUriNodes(nodes: RawNodeMetadata[]): string {
    const lines: string[] = ['proxies:'];
    for (let i = 0; i < nodes.length; i++) {
      if (nodes[i].yamlEntry.length > 0) {
        lines.push(nodes[i].yamlEntry);
      }
    }
    return `${lines.join('\n')}\n`;
  }

  /** 为每个订阅生成独立的 clash-rs 名称，避免不同订阅的展示名冲突。 */
  private runtimeNodeName(subscriptionId: string, index: number): string {
    return this.nodeId(`wpe_${subscriptionId}`, index);
  }

  /** 只重写 proxies 条目的 name，不触碰节点密钥、服务器或传输参数；按缩进感知嵌套列表。 */
  private rewriteRuntimeNodeNames(content: string, nodes: ProxyNodePublic[]): string {
    const cleaned: string = this.stripBom(content);
    if (cleaned.trim().length === 0 || nodes.length === 0) {
      return cleaned;
    }
    const lines = cleaned.split('\n');
    let inProxies = false;
    let entryIndent = -1;
    let fieldIndent = -1;
    let nodeIndex = -1;
    let entryNameRewritten = false;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].replace(/\r$/, '');
      const trimmed = line.trim();
      const indent = this.indentOf(line);
      if (!inProxies) {
        if (indent === 0 && trimmed === 'proxies:') {
          inProxies = true;
          entryIndent = -1;
          fieldIndent = -1;
        }
        continue;
      }
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        continue;
      }
      if (indent === 0) {
        break;
      }
      if (trimmed.startsWith('- ')) {
        if (entryIndent < 0) {
          entryIndent = indent;
        }
        if (indent === entryIndent) {
          nodeIndex++;
          fieldIndent = -1;
          entryNameRewritten = false;
          if (nodeIndex < nodes.length) {
            const runtimeName = nodes[nodeIndex].runtimeName ?? nodes[nodeIndex].name;
            if (trimmed.startsWith('- name:')) {
              const prefixSpaces = line.substring(0, line.length - trimmed.length);
              lines[i] = `${prefixSpaces}- name: ${this.quoteYamlScalar(runtimeName)}`;
              entryNameRewritten = true;
            } else if (trimmed.startsWith('- {') && line.indexOf('name:') >= 0) {
              lines[i] = this.replaceInlineRuntimeName(line, runtimeName);
              entryNameRewritten = true;
            }
          }
        }
        continue;
      }
      if (nodeIndex >= 0 && nodeIndex < nodes.length && indent > entryIndent) {
        if (fieldIndent < 0) {
          fieldIndent = indent;
        }
        if (indent === fieldIndent && !entryNameRewritten && trimmed.startsWith('name:')) {
          const prefixSpaces = line.substring(0, line.length - trimmed.length);
          const runtimeName = nodes[nodeIndex].runtimeName ?? nodes[nodeIndex].name;
          lines[i] = `${prefixSpaces}name: ${this.quoteYamlScalar(runtimeName)}`;
          entryNameRewritten = true;
        }
      }
    }
    return lines.join('\n');
  }

  /** 替换行内 YAML 对象中的顶层 name 字段，正确处理带引号、转义引号或逗号的节点名称。 */
  private replaceInlineRuntimeName(line: string, runtimeName: string): string {
    const openBrace: number = line.indexOf('{');
    if (openBrace < 0) {
      return line;
    }
    let pos: number = openBrace + 1;
    let depth: number = 0;
    while (pos < line.length) {
      while (pos < line.length && (line.charAt(pos) === ' ' || line.charAt(pos) === '\t' || line.charAt(pos) === ',')) {
        pos++;
      }
      if (pos >= line.length || line.charAt(pos) === '}') {
        break;
      }
      const keyStart: number = pos;
      let quote: string = '';
      let colonPos: number = -1;
      while (pos < line.length) {
        const ch: string = line.charAt(pos);
        if (quote.length > 0) {
          if (ch === quote) {
            if (quote === "'" && pos + 1 < line.length && line.charAt(pos + 1) === "'") {
              pos += 2;
              continue;
            }
            if (quote === '"' && pos > keyStart && line.charAt(pos - 1) === '\\') {
              pos++;
              continue;
            }
            quote = '';
          }
          pos++;
          continue;
        }
        if (ch === "'" || ch === '"') {
          quote = ch;
          pos++;
          continue;
        }
        if (ch === ':' && depth === 0) {
          colonPos = pos;
          break;
        }
        if (ch === '}' && depth === 0) {
          break;
        }
        pos++;
      }
      if (colonPos < 0) {
        break;
      }
      const key: string = this.unquote(line.substring(keyStart, colonPos).trim());
      let valuePos: number = colonPos + 1;
      while (valuePos < line.length && (line.charAt(valuePos) === ' ' || line.charAt(valuePos) === '\t')) {
        valuePos++;
      }
      const valueEnd: number = this.scanFlowValueEnd(line, valuePos);
      if (key === 'name') {
        return `${line.substring(0, colonPos + 1)} ${this.quoteYamlScalar(runtimeName)}${line.substring(valueEnd)}`;
      }
      pos = valueEnd;
      if (pos < line.length && line.charAt(pos) === ',') {
        pos++;
      }
    }
    return line;
  }

  /** 扫描流式 YAML 映射值的结束下标，忽略引号内逗号及嵌套 {} / []。 */
  private scanFlowValueEnd(line: string, start: number): number {
    if (start >= line.length) {
      return start;
    }
    const first: string = line.charAt(start);
    if (first === "'" || first === '"') {
      let i: number = start + 1;
      while (i < line.length) {
        const ch: string = line.charAt(i);
        if (ch === first) {
          if (first === "'" && i + 1 < line.length && line.charAt(i + 1) === "'") {
            i += 2;
            continue;
          }
          if (first === '"' && line.charAt(i - 1) === '\\') {
            i++;
            continue;
          }
          return i + 1;
        }
        i++;
      }
      return line.length;
    }
    let braceDepth: number = 0;
    let bracketDepth: number = 0;
    let quote: string = '';
    for (let i: number = start; i < line.length; i++) {
      const ch: string = line.charAt(i);
      if (quote.length > 0) {
        if (ch === quote) {
          if (quote === "'" && i + 1 < line.length && line.charAt(i + 1) === "'") {
            i++;
            continue;
          }
          if (quote === '"' && i > start && line.charAt(i - 1) === '\\') {
            continue;
          }
          quote = '';
        }
        continue;
      }
      if (ch === "'" || ch === '"') {
        quote = ch;
      } else if (ch === '{') {
        braceDepth++;
      } else if (ch === '}') {
        if (braceDepth === 0 && bracketDepth === 0) {
          return i;
        }
        if (braceDepth > 0) {
          braceDepth--;
        }
      } else if (ch === '[') {
        bracketDepth++;
      } else if (ch === ']') {
        if (bracketDepth > 0) {
          bracketDepth--;
        }
      } else if (ch === ',' && braceDepth === 0 && bracketDepth === 0) {
        return i;
      }
    }
    return line.length;
  }

  private readInlineFields(value: string, target: Record<string, string>): void {
    const normalized = value.trim();
    if (normalized.startsWith('{') && normalized.endsWith('}')) {
      const inner = normalized.substring(1, normalized.length - 1);
      const parts: string[] = this.splitFlowPairs(inner);
      for (let i = 0; i < parts.length; i++) {
        this.readKeyValue(parts[i].trim(), target);
      }
      return;
    }
    this.readKeyValue(normalized, target);
  }

  /** 按顶层逗号切分流式 YAML 字段列表，不切分引号内或嵌套结构内的逗号。 */
  private splitFlowPairs(inner: string): string[] {
    const parts: string[] = [];
    let start: number = 0;
    let braceDepth: number = 0;
    let bracketDepth: number = 0;
    let quote: string = '';
    for (let i: number = 0; i < inner.length; i++) {
      const ch: string = inner.charAt(i);
      if (quote.length > 0) {
        if (ch === quote) {
          if (quote === "'" && i + 1 < inner.length && inner.charAt(i + 1) === "'") {
            i++;
            continue;
          }
          if (quote === '"' && i > start && inner.charAt(i - 1) === '\\') {
            continue;
          }
          quote = '';
        }
        continue;
      }
      if (ch === "'" || ch === '"') {
        quote = ch;
      } else if (ch === '{') {
        braceDepth++;
      } else if (ch === '}') {
        if (braceDepth > 0) {
          braceDepth--;
        }
      } else if (ch === '[') {
        bracketDepth++;
      } else if (ch === ']') {
        if (bracketDepth > 0) {
          bracketDepth--;
        }
      } else if (ch === ',' && braceDepth === 0 && bracketDepth === 0) {
        parts.push(inner.substring(start, i));
        start = i + 1;
      }
    }
    parts.push(inner.substring(start));
    return parts;
  }

  private readKeyValue(line: string, target: Record<string, string>): void {
    const idx = line.indexOf(':');
    if (idx <= 0) {
      return;
    }
    const key = this.unquote(line.substring(0, idx).trim());
    const value = this.stripInlineYamlComment(line.substring(idx + 1).trim());
    if (key === 'name' || key === 'type' || key === 'server' || key === 'port') {
      target[key] = this.unquote(value);
    }
  }

  private pushRawNode(nodes: RawNodeMetadata[], raw: Record<string, string>, yamlEntry: string): void {
    const name = raw['name'] ?? '';
    const type = raw['type'] ?? '';
    const server = raw['server'] ?? '';
    const port = this.parseValidPort(raw['port'] ?? '');
    if (name.length === 0 || type.length === 0 || server.length === 0 || port <= 0) {
      return;
    }
    nodes.push({ name: name, type: type, server: server, port: port, yamlEntry: yamlEntry });
  }

  private async saveRuntimeConfig(content: string): Promise<void> {
    this.ensureDirectory(this.runtimeWorkDir());
    const configPath = this.runtimeConfigPath();
    this.writeAtomicText(configPath, content);
  }

  private readRuntimeConfig(): string {
    try {
      return fileIo.readTextSync(this.runtimeConfigPath());
    } catch (_e) {
      return '';
    }
  }

  private runtimeWorkDir(): string {
    return `${getProxyContext().cacheDir}/${RUNTIME_DIR_NAME}`;
  }

  private runtimeConfigPath(): string {
    return `${this.runtimeWorkDir()}/${CONFIG_FILE_NAME}`;
  }

  private async upsertPublicSubscription(id: string, name: string, url: string, nodeCount: number, createIfMissing: boolean, savedSecret: boolean, refreshIntervalMinutes: number): Promise<void> {
    const subs = await this.getSubscriptions();
    const safeRefreshInterval = this.normalizeRefreshInterval(refreshIntervalMinutes);
    let found = false;
    const updated: ProxySubscriptionPublic = {
      id: id,
      name: name.length > 0 ? name : '我的订阅',
      urlHostMasked: proxyConfigStore.maskUrlHost(url),
      lastUpdatedAt: Date.now(),
      nodeCount: nodeCount,
      refreshIntervalMinutes: safeRefreshInterval,
      lastStatus: savedSecret ? (createIfMissing ? '已导入' : '已刷新') : '需手动刷新',
      lastMessage: savedSecret ? `已解析 ${nodeCount} 个节点，订阅链接已安全保存` : `已解析 ${nodeCount} 个节点，但订阅链接未能安全保存`,
    };
    const next = subs.map((item: ProxySubscriptionPublic): ProxySubscriptionPublic => {
      if (item.id !== id) {
        return item;
      }
      found = true;
      return updated;
    });
    if (!found) {
      next.push(updated);
    }
    await this.saveSubscriptions(next);
  }

  private async saveSubscriptions(subs: ProxySubscriptionPublic[]): Promise<void> {
    const prefs = await this.getPrefs();
    await prefs.put(KEY_PUBLIC_SUBS, JSON.stringify(subs));
    await prefs.flush();
  }

  private async clearProxyStateAfterDelete(remainingNodeCount: number): Promise<void> {
    if (remainingNodeCount > 0) {
      return;
    }
    await proxyRuntimeService.stop();
    await this.clearUserEnabledIntentAfterDelete();
    this.deleteRuntimeConfig();
  }

  private async clearUserEnabledIntentAfterDelete(): Promise<void> {
    try {
      const prefs = await preferences.getPreferences(getProxyContext(), { name: LIFECYCLE_STORE_NAME });
      await prefs.put(KEY_PROXY_USER_ENABLED_INTENT, false);
      await prefs.flush();
      AppStorage.setOrCreate<boolean>(KEY_PROXY_USER_ENABLED_INTENT, false);
    } catch (_e) {
      AppStorage.setOrCreate<boolean>(KEY_PROXY_USER_ENABLED_INTENT, false);
    }
  }

  private async findSubscription(id: string): Promise<ProxySubscriptionPublic | null> {
    const subs = await this.getSubscriptions();
    const sub = subs.find((item: ProxySubscriptionPublic): boolean => item.id === id);
    return sub ?? null;
  }

  private async markSubscriptionStatus(id: string, status: string, message: string): Promise<void> {
    const subs = await this.getSubscriptions();
    let changed = false;
    const next = subs.map((sub: ProxySubscriptionPublic): ProxySubscriptionPublic => {
      if (sub.id !== id) {
        return sub;
      }
      changed = true;
      return {
        id: sub.id,
        name: sub.name,
        urlHostMasked: sub.urlHostMasked,
        lastUpdatedAt: sub.lastUpdatedAt,
        nodeCount: sub.nodeCount,
        refreshIntervalMinutes: sub.refreshIntervalMinutes,
        lastStatus: status,
        lastMessage: message,
      };
    });
    if (changed) {
      await this.saveSubscriptions(next);
      proxyRealtimeSync.notifyChanged();
    }
  }

  private normalizeRefreshInterval(value: number): number {
    if (value <= 0) {
      return 0;
    }
    // 与 UI 选项 REFRESH_MINUTE_OPTIONS（5–10080 分钟）保持一致。
    if (value < 5) {
      return 5;
    }
    if (value > 10080) {
      return 10080;
    }
    return Math.floor(value);
  }

  private shouldRefreshSubscription(sub: ProxySubscriptionPublic, nowMs: number): boolean {
    const interval = this.normalizeRefreshInterval(sub.refreshIntervalMinutes);
    if (interval <= 0) {
      return false;
    }
    const lastUpdatedAt = Number(sub.lastUpdatedAt ?? 0);
    if (lastUpdatedAt <= 0) {
      return true;
    }
    return nowMs - lastUpdatedAt >= interval * 60 * 1000;
  }

  private async renameSubscriptionNodes(subscriptionId: string, subscriptionName: string): Promise<void> {
    const nodes = await proxyConfigStore.getNodes();
    const next = nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      if (node.subscriptionId !== subscriptionId) {
        return node;
      }
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: node.delayMs,
        selected: node.selected,
        subscriptionId: node.subscriptionId,
        subscriptionName: subscriptionName,
      };
    });
    await proxyConfigStore.savePublicNodes(next);
  }

  private async rebuildRuntimeConfig(preferredRuntimeName: string = ''): Promise<void> {
    const subs = await this.getSubscriptions();
    const yamlParts: string[] = [];
    for (let i = 0; i < subs.length; i++) {
      const content = this.readSubscriptionRuntimeConfig(subs[i].id);
      if (content.length > 0) {
        yamlParts.push(content);
      }
    }
    // 各订阅的域名策略合并（同一模式取并集）后单独保存；内核配置不含它，见 ProxyRuntimeConfigBuilder。
    this.saveDnsPolicyFile(mergeNameserverRules(yamlParts.map((part: string): ProxyNameserverRule[] => parseNameserverPolicy(part))));
    if (yamlParts.length === 0) {
      this.deleteRuntimeConfig();
      return;
    }
    const nodes = await proxyConfigStore.getNodes();
    const selected = nodes.find((node: ProxyNodePublic): boolean => node.selected)?.runtimeName ??
      (nodes[0]?.runtimeName ?? nodes[0]?.name ?? preferredRuntimeName);
    await this.saveRuntimeConfig(buildRuntimeConfig(
      this.combineProxyYaml(yamlParts),
      selected.length > 0 ? selected : preferredRuntimeName,
      proxyConfigStore.getListenHost(),
      proxyConfigStore.getListenPort(),
      proxyConfigStore.getControllerHost(),
      proxyConfigStore.getControllerPort(),
    ));
  }

  private combineProxyYaml(parts: string[]): string {
    const lines: string[] = ['proxies:'];
    for (let i = 0; i < parts.length; i++) {
      const proxyOnly = this.extractProxiesSectionYaml(parts[i]);
      const partLines = (proxyOnly.length > 0 ? proxyOnly : parts[i]).split('\n');
      let inProxies = false;
      for (let j = 0; j < partLines.length; j++) {
        const line = partLines[j];
        const trimmed = line.trim();
        if (trimmed.length === 0) {
          continue;
        }
        if (trimmed === 'proxies:') {
          inProxies = true;
          continue;
        }
        if (!inProxies || (!line.startsWith(' ') && !line.startsWith('\t'))) {
          continue;
        }
        lines.push(line);
      }
    }
    return `${lines.join('\n')}\n`;
  }

  /**
   * 订阅保存文件附带它自带的 dns 域名策略（只保留 nameserver-policy）。服务商节点域名的正确地址
   * 只能由其 DoH 给出，重建运行配置时靠这段还原策略；其余 dns 设置仍由本应用固定。
   * 同时扫描 base64 解码后的候选文本，确保 base64 包装的 Clash YAML 不丢失 nameserver-policy。
   */
  private withDnsPolicy(runtimeYaml: string, rawContent: string): string {
    const candidates: string[] = this.subscriptionContentCandidates(rawContent);
    const groups: ProxyNameserverRule[][] = candidates.map((candidate: string): ProxyNameserverRule[] =>
      parseNameserverPolicy(candidate));
    const policy: string = nameserverPolicyLine(mergeNameserverRules(groups));
    if (policy.length === 0) {
      return runtimeYaml;
    }
    const body: string = runtimeYaml.endsWith('\n') ? runtimeYaml : `${runtimeYaml}\n`;
    return `${body}dns:\n${policy}\n`;
  }

  private async saveSubscriptionRuntimeConfig(subscriptionId: string, content: string): Promise<void> {
    // 订阅目录在 cache/proxy/subscriptions 下；首次导入时父目录 proxy 还不存在，
    // 非递归 mkdir 会静默失败，随后写文件抛错，导致“节点已保存但订阅未添加”。逐级创建。
    this.ensureDirectory(this.runtimeWorkDir());
    this.ensureDirectory(this.subscriptionRuntimeDir());
    this.writeAtomicText(this.subscriptionRuntimeConfigPath(subscriptionId), content);
  }

  private ensureDirectory(dirPath: string): void {
    try {
      if (!fileIo.accessSync(dirPath)) {
        fileIo.mkdirSync(dirPath);
      }
    } catch (_e) {
      // 并发创建或已存在时忽略，写文件失败会由调用方按步骤记录。
    }
  }

  private writeAtomicText(filePath: string, content: string): void {
    this.atomicWriteSeq += 1;
    const tempPath = `${filePath}.${this.atomicWriteSeq}.part`;
    const file = fileIo.openSync(tempPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    try {
      fileIo.writeSync(file.fd, buffer.from(content, 'utf-8').buffer);
    } finally {
      fileIo.closeSync(file);
    }
    try {
      fileIo.moveFileSync(tempPath, filePath, 0);
    } catch (_error) {
      try {
        fileIo.unlinkSync(tempPath);
      } catch (_cleanupError) {
        // 保留原始移动错误。
      }
      throw new Error('proxy subscription config atomic move failed');
    }
  }

  private readSubscriptionRuntimeConfig(subscriptionId: string): string {
    try {
      return fileIo.readTextSync(this.subscriptionRuntimeConfigPath(subscriptionId));
    } catch (_e) {
      return '';
    }
  }

  private deleteSubscriptionConfig(subscriptionId: string): void {
    try {
      fileIo.unlinkSync(this.subscriptionRuntimeConfigPath(subscriptionId));
    } catch (_e) {
      // 文件不存在时忽略。
    }
  }

  /** 域名策略写入 cache/proxy/dns-policy.yaml，只供应用预解析节点域名使用；没有策略时删除该文件。 */
  private saveDnsPolicyFile(rules: ProxyNameserverRule[]): void {
    const policyPath: string = `${this.runtimeWorkDir()}/${DNS_POLICY_FILE_NAME}`;
    if (rules.length === 0) {
      try {
        fileIo.unlinkSync(policyPath);
      } catch (_e) {
        // 文件不存在时忽略。
      }
      return;
    }
    this.ensureDirectory(this.runtimeWorkDir());
    this.writeAtomicText(policyPath, `dns:\n${nameserverPolicyLine(rules)}\n`);
  }

  private deleteRuntimeConfig(): void {
    const workDir: string = this.runtimeWorkDir();
    // 删除所有运行时生成文件，避免节点明文凭证和日志残留在磁盘。
    const targets: string[] = [
      this.runtimeConfigPath(),
      `${workDir}/${RESOLVED_CONFIG_FILE_NAME}`,
      `${workDir}/${LOG_FILE_NAME}`,
      `${workDir}/${DNS_POLICY_FILE_NAME}`,
    ];
    for (let i: number = 0; i < targets.length; i++) {
      try {
        fileIo.unlinkSync(targets[i]);
      } catch (_e) {
        // 文件不存在时忽略。
      }
    }
  }

  private async restartRuntimeIfRunning(): Promise<void> {
    if (AppStorage.get<boolean>('proxyEnabled') !== true) {
      return;
    }
    await proxyRuntimeService.stop();
    const selected = await proxyConfigStore.getSelectedNode();
    if (selected !== null) {
      await proxyRuntimeService.startSelectedNode();
    }
  }

  private subscriptionRuntimeDir(): string {
    return `${this.runtimeWorkDir()}/${SUBSCRIPTION_CONFIG_DIR_NAME}`;
  }

  private subscriptionRuntimeConfigPath(subscriptionId: string): string {
    return `${this.subscriptionRuntimeDir()}/${this.safeFileName(subscriptionId)}.yaml`;
  }

  private uniqueIds(ids: string[]): string[] {
    const result: string[] = [];
    for (let i = 0; i < ids.length; i++) {
      if (ids[i].length > 0 && !result.includes(ids[i])) {
        result.push(ids[i]);
      }
    }
    return result;
  }

  private subscriptionId(name: string): string {
    return this.nodeId(name, Date.now());
  }

  private safeFileName(value: string): string {
    return value.replace(/[^a-zA-Z0-9_-]/g, '_');
  }

  private normalizeYamlEntry(lines: string[]): string {
    if (lines.length === 0) {
      return '';
    }
    const baseIndent: number = this.indentOf(lines[0]);
    const normalized: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      if (trimmed.length === 0) {
        continue;
      }
      if (i === 0) {
        normalized.push(`  ${trimmed}`);
      } else {
        const relIndent: number = Math.max(2, this.indentOf(lines[i]) - baseIndent);
        normalized.push(`${' '.repeat(2 + relIndent)}${trimmed}`);
      }
    }
    return normalized.join('\n');
  }

  private stripBom(text: string): string {
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  private indentOf(line: string): number {
    let indent: number = 0;
    while (indent < line.length && (line.charAt(indent) === ' ' || line.charAt(indent) === '\t')) {
      indent++;
    }
    return indent;
  }

  private stripInlineYamlComment(value: string): string {
    const trimmed: string = value.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const first: string = trimmed.charAt(0);
    if (first === "'" || first === '"') {
      for (let i: number = 1; i < trimmed.length; i++) {
        const ch: string = trimmed.charAt(i);
        if (ch === first) {
          if (first === "'" && i + 1 < trimmed.length && trimmed.charAt(i + 1) === "'") {
            i++;
            continue;
          }
          if (first === '"' && trimmed.charAt(i - 1) === '\\') {
            continue;
          }
          return trimmed.substring(0, i + 1);
        }
      }
      return trimmed;
    }
    const commentAt: number = trimmed.search(/\s+#/);
    return commentAt >= 0 ? trimmed.substring(0, commentAt).trim() : trimmed;
  }

  private parseValidPort(raw: string): number {
    const stripped: string = this.stripInlineYamlComment(raw).trim();
    const unquoted: string = this.unquote(stripped).trim();
    if (!/^\d{1,5}$/.test(unquoted)) {
      return 0;
    }
    const port: number = Number(unquoted);
    return Number.isInteger(port) && port >= 1 && port <= 65535 ? port : 0;
  }

  private nodeId(name: string, salt: number): string {
    return `${name}_${salt}`.replace(/[^a-zA-Z0-9_-]/g, '_');
  }

  private safeNodeName(name: string, server: string, index: number): string {
    const trimmed = name.trim();
    if (trimmed.length > 0) {
      return trimmed;
    }
    if (server.length > 0) {
      return `${server}_${index + 1}`;
    }
    return `节点 ${index + 1}`;
  }

  /** URI 百分号解码：保留 '+' 原样，避免破坏密码、SS userinfo 或 Reality pbk 公钥。 */
  private safeDecode(value: string): string {
    try {
      return decodeURIComponent(value);
    } catch (_e) {
      return value;
    }
  }

  private quoteYamlScalar(value: string): string {
    // 剔除换行与空字符，防止节点参数注入额外 YAML 行。
    const safe: string = value.replace(/[\r\n\u0000]+/g, ' ');
    return `'${safe.replace(/'/g, "''")}'`;
  }

  private unquote(value: string): string {
    let result = value.trim();
    if (result.length >= 2) {
      const first = result.charAt(0);
      const last = result.charAt(result.length - 1);
      if ((first === '"' && last === '"') || (first === "'" && last === "'")) {
        result = result.substring(1, result.length - 1);
      }
    }
    return result;
  }
}

export const proxySubscriptionService = ProxySubscriptionService.getInstance();
