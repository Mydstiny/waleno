/**
 * ProxyLifecycleService.ets — 应用内代理生命周期意图管理。
 *
 * 用户意图会持久化；实际 runtime 随应用前后台启停。
 * 这里不提供 VPN/TUN/系统级代理能力。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ProxyRuntimeSnapshot, ProxyRuntimeStatus } from '../../model/ProxyModels';
import { proxyRuntimeService } from './ProxyRuntimeService';
import { proxySubscriptionService } from './ProxySubscriptionService';
import { getProxyContext } from './ProxyAppContext';

const DOMAIN = 0x0010;
const TAG = 'ProxyLifecycle';
const STORE_NAME = 'proxy_lifecycle';
const KEY_PROXY_USER_ENABLED_INTENT = 'proxyUserEnabledIntent';
/** 退到后台后保留加速的宽限期：切去 Steam 手机令牌确认等短暂离开不应中断代理。 */
const BACKGROUND_STOP_GRACE_MS = 5 * 60 * 1000;
/** 自动恢复首次失败后的重试等待（毫秒）。 */
const AUTO_RESTORE_RETRY_DELAY_MS = 3000;

class ProxyLifecycleService {
  private static instance: ProxyLifecycleService;
  private lifecycleGeneration: number = 0;
  private intentRevision: number = 0;
  private intentWrites: Promise<void> = Promise.resolve(undefined);
  /**
   * EntryAbility 的前后台回调不会等待异步清理完成；所有 runtime 操作必须
   * 串行执行，避免 stop 的 WebView/HTTP 清理与下一次 start 交错。
   */
  private lifecycleQueue: Promise<void> = Promise.resolve(undefined);

  static getInstance(): ProxyLifecycleService {
    if (ProxyLifecycleService.instance === undefined) {
      ProxyLifecycleService.instance = new ProxyLifecycleService();
    }
    return ProxyLifecycleService.instance;
  }

  private async getPrefs(): Promise<preferences.Preferences> {
    return preferences.getPreferences(getProxyContext(), { name: STORE_NAME });
  }

  async getUserEnabledIntent(): Promise<boolean> {
    try {
      const prefs = await this.getPrefs();
      return await prefs.get(KEY_PROXY_USER_ENABLED_INTENT, false) as boolean;
    } catch (_e) {
      return false;
    }
  }

  async setUserEnabledIntent(enabled: boolean): Promise<void> {
    const revision: number = ++this.intentRevision;
    const write: Promise<void> = this.intentWrites.then(async (): Promise<void> => {
      const prefs = await this.getPrefs();
      if (revision !== this.intentRevision) { return; }
      await prefs.put(KEY_PROXY_USER_ENABLED_INTENT, enabled);
      await prefs.flush();
      if (revision === this.intentRevision) {
        AppStorage.setOrCreate<boolean>(KEY_PROXY_USER_ENABLED_INTENT, enabled);
      }
    });
    this.intentWrites = write.catch((): void => {});
    await write;
  }

  private backgroundStopTimer: number = -1;

  /** A timer and its queued stop must both belong to the current background visit. */
  scheduleBackgroundStop(): void {
    this.clearBackgroundStopTimer();
    const generation: number = ++this.lifecycleGeneration;
    this.backgroundStopTimer = setTimeout((): void => {
      if (generation !== this.lifecycleGeneration) { return; }
      this.backgroundStopTimer = -1;
      if (AppStorage.get<boolean>('appInBackground') === true) {
        this.stopForBackground(generation).catch((): void => {});
      }
    }, BACKGROUND_STOP_GRACE_MS);
  }

  private clearBackgroundStopTimer(): void {
    if (this.backgroundStopTimer !== -1) {
      clearTimeout(this.backgroundStopTimer);
      this.backgroundStopTimer = -1;
    }
  }

  async restoreOnForeground(): Promise<ProxyRuntimeSnapshot> {
    this.clearBackgroundStopTimer();
    const generation: number = ++this.lifecycleGeneration;
    const intent: number = this.intentRevision;
    const current = (): boolean =>
      intent === this.intentRevision && generation === this.lifecycleGeneration && AppStorage.get<boolean>('appInBackground') !== true;
    return await this.enqueueLifecycleOperation(async (): Promise<ProxyRuntimeSnapshot> => {
      const previous: ProxyRuntimeSnapshot = proxyRuntimeService.getSnapshot();
      if (!current() || (previous.status === ProxyRuntimeStatus.Running && AppStorage.get<boolean>('proxyEnabled') === true)) {
        return previous;
      }
      await this.intentWrites;
      if (!current()) { return proxyRuntimeService.getSnapshot(); }
      const shouldRestore: boolean = await this.getUserEnabledIntent();
      if (!current()) { return proxyRuntimeService.getSnapshot(); }
      AppStorage.setOrCreate<boolean>(KEY_PROXY_USER_ENABLED_INTENT, shouldRestore);
      if (!shouldRestore) { return await proxyRuntimeService.loadSnapshot(); }
      AppStorage.setOrCreate<string>('proxyStartPhase', 'starting');
      let snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService.startSelectedNode(false, true);
      if (snapshot.status === ProxyRuntimeStatus.Failed && current()) {
        await new Promise<void>((resolve: () => void): void => {
          setTimeout((): void => resolve(), AUTO_RESTORE_RETRY_DELAY_MS);
        });
        const stillEnabled: boolean = current() && await this.getUserEnabledIntent();
        if (stillEnabled && current()) { snapshot = await proxyRuntimeService.startSelectedNode(); }
      }
      if (!current()) { return proxyRuntimeService.getSnapshot(); }
      if (snapshot.status === ProxyRuntimeStatus.Failed) {
        AppStorage.setOrCreate<string>('proxyStartPhase', 'failed');
        hilog.warn(DOMAIN, TAG, `app-local proxy auto restore failed, intent kept: ${snapshot.lastErrorCode}`);
      }
      proxySubscriptionService.refreshDueSubscriptions().catch((): void => {});
      return snapshot;
    });
  }

  async stopForBackground(scheduledGeneration?: number): Promise<ProxyRuntimeSnapshot> {
    const generation: number = scheduledGeneration ?? ++this.lifecycleGeneration;
    if (scheduledGeneration === undefined) { this.clearBackgroundStopTimer(); }
    return await this.enqueueLifecycleOperation(async (): Promise<ProxyRuntimeSnapshot> => {
      if (generation !== this.lifecycleGeneration ||
        (scheduledGeneration !== undefined && AppStorage.get<boolean>('appInBackground') !== true)) {
        return proxyRuntimeService.getSnapshot();
      }
      const snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService.stop();
      hilog.info(DOMAIN, TAG, 'app-local proxy stopped for background');
      return snapshot;
    });
  }

  private enqueueLifecycleOperation(
    operation: () => Promise<ProxyRuntimeSnapshot>,
  ): Promise<ProxyRuntimeSnapshot> {
    const next: Promise<ProxyRuntimeSnapshot> = this.lifecycleQueue.then(operation, operation);
    // A failed operation must not permanently poison the queue; the caller still
    // receives the original rejection for user-visible error handling.
    this.lifecycleQueue = next.then(
      (): void => undefined,
      (_error: Object): void => undefined,
    );
    return next;
  }
}

export const proxyLifecycleService = ProxyLifecycleService.getInstance();
