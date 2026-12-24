/**
 * ProxySubscriptionSecretStore.ets — 代理订阅敏感 URL 本机安全存储。
 *
 * 完整订阅 URL 可能包含 token/query，只允许进入 Asset Store Kit。
 * 禁止写入 Preferences，禁止日志输出。
 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

const ALIAS_PREFIX = 'wpe_proxy_sub_';

class ProxySubscriptionSecretStore {
  private static instance: ProxySubscriptionSecretStore;

  static getInstance(): ProxySubscriptionSecretStore {
    if (ProxySubscriptionSecretStore.instance === undefined) {
      ProxySubscriptionSecretStore.instance = new ProxySubscriptionSecretStore();
    }
    return ProxySubscriptionSecretStore.instance;
  }

  async saveSubscriptionUrl(id: string, url: string): Promise<boolean> {
    const safeId = this.safeId(id);
    const safeUrl = url.trim();
    if (safeId.length === 0 || safeUrl.length === 0) {
      return false;
    }
    const alias = this.aliasForId(safeId);
    try {
      await this.deleteByAlias(alias);
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.SECRET, this.stringToArray(safeUrl));
      attr.set(asset.Tag.ALIAS, this.stringToArray(alias));
      attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attr.set(asset.Tag.DATA_LABEL_NORMAL_LOCAL_1, this.stringToArray('wallpaper_engine_proxy_subscription'));
      await asset.add(attr);
      return true;
    } catch (_e) {
      return false;
    }
  }

  async getSubscriptionUrl(id: string): Promise<string> {
    const safeId = this.safeId(id);
    if (safeId.length === 0) {
      return '';
    }
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.stringToArray(this.aliasForId(safeId)));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      query.set(asset.Tag.RETURN_LIMIT, 1);
      const result: Array<asset.AssetMap> = await asset.query(query);
      if (result.length === 0) {
        return '';
      }
      const secret = result[0].get(asset.Tag.SECRET) as Uint8Array;
      if (secret === undefined || secret === null) {
        return '';
      }
      return this.arrayToString(secret);
    } catch (_e) {
      return '';
    }
  }

  async hasSubscriptionUrl(id: string): Promise<boolean> {
    const url = await this.getSubscriptionUrl(id);
    return url.length > 0;
  }

  async deleteSubscriptionUrl(id: string): Promise<void> {
    const safeId = this.safeId(id);
    if (safeId.length === 0) {
      return;
    }
    await this.deleteByAlias(this.aliasForId(safeId));
  }

  private async deleteByAlias(alias: string): Promise<void> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.stringToArray(alias));
      await asset.remove(query);
    } catch (_e) {
      // 不存在或 Asset 服务暂不可用时忽略，调用方按保存/查询结果处理。
    }
  }

  private aliasForId(id: string): string {
    return `${ALIAS_PREFIX}${id}`;
  }

  private safeId(id: string): string {
    return id.replace(/[^a-zA-Z0-9_-]/g, '_');
  }

  private stringToArray(value: string): Uint8Array {
    const encoder = new util.TextEncoder();
    return encoder.encodeInto(value);
  }

  private arrayToString(value: Uint8Array): string {
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true });
    return decoder.decode(value, { stream: false });
  }
}

export const proxySubscriptionSecretStore = ProxySubscriptionSecretStore.getInstance();
