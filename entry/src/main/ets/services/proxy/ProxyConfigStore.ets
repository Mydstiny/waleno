/**
 * ProxyConfigStore.ets — 应用内代理公开配置持久化。
 *
 * 只允许保存 UI 所需的公开节点元数据和选中节点 ID。
 * 运行时配置文件由订阅导入服务写入缓存目录，不能写进 Preferences。
 */
import { preferences } from '@kit.ArkData';
import { ProxyNodePublic } from '../../model/ProxyModels';
import { proxyRealtimeSync } from './ProxyRealtimeSync';
import { getProxyContext } from './ProxyAppContext';

const STORE_NAME = 'proxy_public_config';
const KEY_PUBLIC_NODES = 'public_nodes';
const KEY_SELECTED_NODE_ID = 'selected_node_id';
const LISTEN_HOST = '127.0.0.1';
const LISTEN_PORT = 7897;
const CONTROLLER_HOST = '127.0.0.1';
const CONTROLLER_PORT = 9097;

class ProxyConfigStore {
  private static instance: ProxyConfigStore;

  static getInstance(): ProxyConfigStore {
    if (ProxyConfigStore.instance === undefined) {
      ProxyConfigStore.instance = new ProxyConfigStore();
    }
    return ProxyConfigStore.instance;
  }

  private async getPrefs(): Promise<preferences.Preferences> {
    return preferences.getPreferences(getProxyContext(), { name: STORE_NAME });
  }

  async getNodes(): Promise<ProxyNodePublic[]> {
    try {
      const prefs = await this.getPrefs();
      const raw = await prefs.get(KEY_PUBLIC_NODES, '') as string;
      if (raw.length === 0) {
        return [];
      }
      const parsed = JSON.parse(raw) as ProxyNodePublic[];
      return parsed.map((node: ProxyNodePublic): ProxyNodePublic => {
        return {
          id: String(node.id ?? ''),
          name: String(node.name ?? ''),
          runtimeName: String(node.runtimeName ?? node.name ?? ''),
          type: String(node.type ?? ''),
          serverMasked: String(node.serverMasked ?? ''),
          port: Number(node.port ?? 0),
          delayMs: Number(node.delayMs ?? -1),
          selected: Boolean(node.selected),
          subscriptionId: String(node.subscriptionId ?? ''),
          subscriptionName: String(node.subscriptionName ?? ''),
        };
      });
    } catch (_e) {
      return [];
    }
  }

  async savePublicNodes(nodes: ProxyNodePublic[]): Promise<void> {
    const selectedId = await this.getSelectedNodeId();
    const selectedStillExists = selectedId.length > 0 && nodes.some((node: ProxyNodePublic): boolean => node.id === selectedId);
    const fallbackSelected = selectedStillExists ? selectedId : (nodes.find((node: ProxyNodePublic) => node.selected)?.id ?? (nodes[0]?.id ?? ''));
    const safeNodes = nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: node.delayMs,
        selected: fallbackSelected.length > 0 && node.id === fallbackSelected,
        subscriptionId: node.subscriptionId,
        subscriptionName: node.subscriptionName,
      };
    });
    const prefs = await this.getPrefs();
    await prefs.put(KEY_SELECTED_NODE_ID, fallbackSelected);
    await prefs.put(KEY_PUBLIC_NODES, JSON.stringify(safeNodes));
    await prefs.flush();
    proxyRealtimeSync.notifyChanged();
  }

  async getSelectedNodeId(): Promise<string> {
    try {
      const prefs = await this.getPrefs();
      return await prefs.get(KEY_SELECTED_NODE_ID, '') as string;
    } catch (_e) {
      return '';
    }
  }

  async setSelectedNodeId(id: string): Promise<void> {
    const nodes = await this.getNodes();
    const prefs = await this.getPrefs();
    await prefs.put(KEY_SELECTED_NODE_ID, id);
    await prefs.put(KEY_PUBLIC_NODES, JSON.stringify(nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: node.delayMs,
        selected: node.id === id,
        subscriptionId: node.subscriptionId,
        subscriptionName: node.subscriptionName,
      };
    })));
    await prefs.flush();
    proxyRealtimeSync.notifyChanged();
  }

  async clearPublicNodes(): Promise<void> {
    const prefs = await this.getPrefs();
    await prefs.put(KEY_SELECTED_NODE_ID, '');
    await prefs.put(KEY_PUBLIC_NODES, JSON.stringify([]));
    await prefs.flush();
    proxyRealtimeSync.notifyChanged();
  }

  async updateNodeDelays(delayByNodeId: Record<string, number>): Promise<void> {
    const nodes = await this.getNodes();
    const safeNodes = nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      const nextDelay = delayByNodeId[node.id];
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: typeof nextDelay === 'number' ? nextDelay : node.delayMs,
        selected: node.selected,
        subscriptionId: node.subscriptionId,
        subscriptionName: node.subscriptionName,
      };
    });
    const prefs = await this.getPrefs();
    await prefs.put(KEY_PUBLIC_NODES, JSON.stringify(safeNodes));
    await prefs.flush();
    proxyRealtimeSync.notifyChanged();
  }

  async getSelectedNode(): Promise<ProxyNodePublic | null> {
    const selectedId = await this.getSelectedNodeId();
    if (selectedId.length === 0) {
      return null;
    }
    const nodes = await this.getNodes();
    const selected = nodes.find((node: ProxyNodePublic) => node.id === selectedId);
    return selected ?? null;
  }

  getListenHost(): string {
    return LISTEN_HOST;
  }

  getListenPort(): number {
    return LISTEN_PORT;
  }

  getControllerHost(): string {
    return CONTROLLER_HOST;
  }

  getControllerPort(): number {
    return CONTROLLER_PORT;
  }

  maskServer(server: string): string {
    const trimmed = server.trim();
    if (trimmed.length <= 6) {
      return '***';
    }
    return `${trimmed.substring(0, 3)}***${trimmed.substring(trimmed.length - 3)}`;
  }

  maskUrlHost(url: string): string {
    const trimmed = url.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const withoutProtocol = trimmed.replace(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//, '');
    const hostWithMaybePort = withoutProtocol.split('/')[0].split('?')[0].split('#')[0];
    const host = hostWithMaybePort.split('@').pop()?.split(':')[0] ?? hostWithMaybePort;
    return this.maskServer(host);
  }
}

export const proxyConfigStore = ProxyConfigStore.getInstance();
