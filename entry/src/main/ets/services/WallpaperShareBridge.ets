/** 系统分享/碰一碰只持有前台选择，关闭面板不冒充跨设备接收成功。 */
import { harmonyShare, systemShare } from '@kit.ShareKit';
import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { window } from '@kit.ArkUI';
import { PreparedWallpaperShare, prepareWallpaperShare } from './WallpaperSharePackage';
import { WALLPAPER_SHARE_UTD } from '../model/WallpaperShareManifest';

export interface WallpaperShareCallbacks {
  selectedIds: () => number[];
  active: () => boolean;
  busy: (value: boolean) => void;
  ready: (value: boolean) => void;
  error: (message: string) => void;
}

export class WallpaperShareBridge {
  private readonly context: common.UIAbilityContext;
  private readonly callbacks: WallpaperShareCallbacks;
  private generation: number = 0;
  private windowId: number = -1;
  private registered: boolean = false;
  private working: boolean = false;
  private disposed: boolean = false;
  private controller: systemShare.ShareController | null = null;
  private dismiss: (() => void) | null = null;
  private readonly knock: (target: harmonyShare.SharableTarget) => void;

  constructor(context: common.UIAbilityContext, callbacks: WallpaperShareCallbacks) {
    this.context = context;this.callbacks = callbacks;
    this.knock = (target: harmonyShare.SharableTarget): void => {
      this.sendToTarget(target).catch((): void => {});
    };
  }

  /** 调用方在选择改变、Tab离开、路由隐藏、退后台时调用，取消尚未交给系统的数据。 */
  refresh(): void {
    this.generation += 1;
    this.unregister();
    if (!this.disposed && this.callbacks.active() && this.callbacks.selectedIds().length > 0) {
      this.register().catch((): void => {});
    }
  }

  private unregister(): void {
    if (this.registered) {
      try { harmonyShare.off('knockShare', { windowId: this.windowId, sendOnly: true }, this.knock); } catch (_error) {}
    }
    this.registered = false;this.callbacks.ready(false);
  }

  private async register(): Promise<void> {
    if (!canIUse('SystemCapability.Collaboration.HarmonyShare')) { return; }
    const token: number = this.generation;
    try {
      const main: window.Window = await window.getLastWindow(this.context);
      if (this.disposed || token !== this.generation || !this.callbacks.active() || this.callbacks.selectedIds().length === 0) { return; }
      this.windowId = main.getWindowProperties().id;
      harmonyShare.on('knockShare', { windowId: this.windowId, sendOnly: true }, this.knock);
      this.registered = true;this.callbacks.ready(true);
    } catch (_error) {
      if (token === this.generation) { this.callbacks.ready(false); }
    }
  }

  private current(token: number, ids: number[]): boolean {
    const selected: number[] = this.callbacks.selectedIds();
    return !this.disposed && token === this.generation && this.callbacks.active() &&
      selected.length === ids.length && ids.every((id: number, index: number): boolean => selected[index] === id);
  }

  private data(prepared: PreparedWallpaperShare): systemShare.SharedData {
    return new systemShare.SharedData({
      utd: WALLPAPER_SHARE_UTD,
      uri: fileUri.getUriFromPath(prepared.path),
      title: 'Waleno',
    });
  }

  private releaseController(): void {
    if (this.controller !== null && this.dismiss !== null) {
      try { this.controller.off('dismiss', this.dismiss); } catch (_error) {}
    }
    this.controller = null;this.dismiss = null;
  }

  async showPanel(anchor: string = 'wallpaperShareAction'): Promise<void> {
    if (this.working || this.disposed || !this.callbacks.active()) { return; }
    const ids: number[] = this.callbacks.selectedIds().slice();if (ids.length === 0) { return; }
    const token: number = this.generation;this.working = true;this.callbacks.busy(true);
    try {
      const prepared: PreparedWallpaperShare = await prepareWallpaperShare(ids, this.context.getApplicationContext(),
        (): boolean => !this.current(token, ids));
      if (!this.current(token, ids)) { return; }
      this.releaseController();
      const controller: systemShare.ShareController = new systemShare.ShareController(this.data(prepared));
      this.controller = controller;
      this.dismiss = (): void => { this.releaseController(); };
      controller.on('dismiss', this.dismiss);
      await controller.show(this.context, { selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DETAIL, anchor });
    } catch (error) {
      this.releaseController();
      if (this.current(token, ids)) { this.callbacks.error((error as Error).message || '无法打开系统分享'); }
    } finally { this.working = false;this.callbacks.busy(false); }
  }

  private async sendToTarget(target: harmonyShare.SharableTarget): Promise<void> {
    if (this.working || this.disposed || !this.callbacks.active() || this.callbacks.selectedIds().length === 0) {
      try { await target.reject(harmonyShare.SharableErrorCode.NO_CONTENT_ERROR); } catch (_error) {}return;
    }
    const token: number = this.generation;const ids: number[] = this.callbacks.selectedIds().slice();
    this.working = true;this.callbacks.busy(true);
    try {
      const prepared: PreparedWallpaperShare = await prepareWallpaperShare(ids, this.context.getApplicationContext(),
        (): boolean => !this.current(token, ids));
      if (!this.current(token, ids)) { throw new Error('已取消分享'); }
      await target.share(this.data(prepared));
    } catch (error) {
      try { await target.reject(harmonyShare.SharableErrorCode.DOWNLOAD_ERROR); } catch (_error) {}
      if (this.current(token, ids)) { this.callbacks.error((error as Error).message || '碰一碰分享失败'); }
    } finally { this.working = false;this.callbacks.busy(false); }
  }

  dispose(): void {
    this.disposed = true;this.generation += 1;this.unregister();this.releaseController();
  }
}
