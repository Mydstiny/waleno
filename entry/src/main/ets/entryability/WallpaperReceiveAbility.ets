import { UIAbility, Want, AbilityConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { initializeAppContext } from '../services/AppContext';
import { setAbilityForeground } from '../services/AbilityForegroundState';
import { loadLocalWallpaperLimit } from '../services/LocalWallpaperStore';
import { offerWallpaperShare, discardWallpaperShare } from '../services/WallpaperShareInbox';

const PREFS_NAME: string = 'WallpaperEnginePrefs';

/** 独立收件窗口：Want只在内存中传递，不记录分享URI或用户文件名。 */
export default class WallpaperReceiveAbility extends UIAbility {
  private pageStorage: LocalStorage = new LocalStorage();
  private stage: window.WindowStage | null = null;
  private outstanding: number = 0;
  private forwarded: boolean = false;
  private revision: number = 0;
  onCreate(want: Want, _launch: AbilityConstant.LaunchParam): void {
    initializeAppContext(this.context.getApplicationContext());
    loadLocalWallpaperLimit(this.context);
    this.loadAppLanguage();
    this.pageStorage.setOrCreate<Want>('wallpaperShareWant', want);
    this.enqueue(want);
  }
  /** 冷启动接收窗口时从共享偏好恢复语言设置，避免英文模式下回退中文界面。 */
  private loadAppLanguage(): void {
    let savedLanguage: string = 'zh';
    try {
      const prefs: preferences.Preferences = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
      const prefLanguage: string = prefs.getSync('appLanguage', 'zh') as string;
      if (prefLanguage === 'en') {
        savedLanguage = 'en';
      }
    } catch (_error) {
      // 首次启动或偏好不可读时保留默认语言。
    }
    AppStorage.setOrCreate<string>('appLanguage', savedLanguage);
  }
  onNewWant(want: Want, _launch: AbilityConstant.LaunchParam): void {
    this.pageStorage.setOrCreate<Want>('wallpaperShareWant', want);
    this.enqueue(want);
    if (this.stage !== null) { this.openLibrary(this.stage); }
  }
  onWindowStageCreate(stage: window.WindowStage): void {
    this.stage = stage;this.openLibrary(stage);
  }
  private enqueue(want: Want): void {
    this.outstanding += 1;
    this.revision = offerWallpaperShare(want, (): void => {
      this.outstanding -= 1;
      if (this.forwarded && this.outstanding === 0) { this.context.terminateSelf().catch((): void => {}); }
    });
  }
  private async openLibrary(stage: window.WindowStage): Promise<void> {
    try {
      await this.context.startAbility({ bundleName: this.context.abilityInfo.bundleName, abilityName: 'EntryAbility',
        parameters: { wallpaperShareReceive: true } });
      this.forwarded = true;
      if (this.outstanding === 0) { this.context.terminateSelf().catch((): void => {}); }
    } catch (_error) {
      // 极端主窗口启动失败时保留原确认页，不能静默丢掉分享。
      this.forwarded = false;discardWallpaperShare(this.revision);
      stage.loadContent('pages/WallpaperReceivePage', this.pageStorage);
    }
  }
  onForeground(): void { setAbilityForeground(this, true); }
  onBackground(): void { setAbilityForeground(this, false); }
  onDestroy(): void { setAbilityForeground(this, false); }
}
