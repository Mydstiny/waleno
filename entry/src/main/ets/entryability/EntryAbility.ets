/**
 * EntryAbility.ets — 应用入口 (移植自 RemoteDesktop)
 *
 * HarmonyOS 6 沉浸式窗口 + 响应式断点 + 跟随系统主题。
 */
import { DEBUG } from 'BuildProfile';
import { MistStage } from '../common/MistTransition';
import { setTwinMotionScale } from '../common/TwinClock';
import { loadBackendToken } from '../services/BackendAccess';
import { AbilityConstant, ConfigurationConstant, UIAbility, Want, Configuration } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { readWorkshopEndpointPreference } from '../services/WorkshopEndpointPreferences';
import { BreakpointUtil } from '../utils/BreakpointUtil';
import { proxyLifecycleService } from '../services/proxy/ProxyLifecycleService';
import { initializeSteamAuthContext } from '../services/SteamAuthService';
import { initializeSteamLibraryCacheContext } from '../services/SteamLibraryCache';
import { initializeWorkshopHistoryContext } from '../services/WorkshopHistoryService';
import { initializeProxyContext } from '../services/proxy/ProxyAppContext';
import { initializeAppContext } from '../services/AppContext';
import { setAbilityForeground } from '../services/AbilityForegroundState';
import { defaultHalo, haloPrefKey } from '../common/Theme';
import { loadLocalWallpaperLimit } from '../services/LocalWallpaperStore';
import { resumePendingImageExportTasks } from '../services/ImageExportTaskManager';
import { hasPendingWallpaperShare } from '../services/WallpaperShareInbox';
import { loadMotionCapability } from '../services/MotionCapabilityService';
import { loadStartupGuide } from '../services/StartupGuideService';
import { SystemMotionPreference } from '../services/SystemMotionPreference';

const DOMAIN = 0x0000;
const TAG = 'EntryAbility';
const PREFS_NAME = 'WallpaperEnginePrefs';
const ENV_COLOR_MODE_UNKNOWN = -1;
const ENV_COLOR_MODE_LIGHT = 0;
const ENV_COLOR_MODE_DARK = 1;

export default class EntryAbility extends UIAbility {
  private windowStage: window.WindowStage | null = null;
  private avoidAreaCallback: ((data: window.AvoidAreaOptions) => void) | null = null;
  private foregroundThemeTimer: number = -1;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    SystemMotionPreference.start();
    this.takeTwinScale(want);
    // 先确定设备能力，页面据此决定开放哪些功能。
    loadMotionCapability(this.context.getApplicationContext());
    loadStartupGuide(this.context.getApplicationContext());
    initializeAppContext(this.context.getApplicationContext());
    initializeSteamAuthContext(this.context.getApplicationContext());
    initializeSteamLibraryCacheContext(this.context.getApplicationContext());
    initializeWorkshopHistoryContext(this.context.getApplicationContext());
    initializeProxyContext(this.context.getApplicationContext());
    resumePendingImageExportTasks(this.context.getApplicationContext());
    loadLocalWallpaperLimit(this.context);
    try {
      const sysColorMode: number = this.resolveSystemColorMode();
      const sysDark: boolean = sysColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      let followSystem: boolean = true;
      let savedTheme: string = sysDark ? 'dark' : 'light';
      let savedAccent: string = '#007DFF';
      let savedHalo: string = sysDark ? '#1A1A2E' : '#FFFFFF';
      let savedWallpaper: string = sysDark ? '#1A1A2E' : '#FFFFFF';
      let savedApiBaseUrl: string = 'http://10.0.2.2:8000';
      let savedSteamBaseUrl: string = 'https://steamcommunity.com';
      let savedAmbientLight: boolean = false;
      let savedLanguage: string = 'zh';
      let wallpaperExplicit: boolean = false;
      let prefs: preferences.Preferences | null = null;

      try {
        prefs = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
        followSystem = prefs.getSync('followSystem', true) as boolean;
        const prefTheme: string = prefs.getSync('currentTheme', savedTheme) as string;
        const prefAccent: string = prefs.getSync('accentColor', savedAccent) as string;
        const prefWallpaper: string = prefs.getSync('wallpaperColor', '') as string;
        const prefApiBaseUrl: string = readWorkshopEndpointPreference(prefs, 'apiBaseUrl', savedApiBaseUrl);
        const prefSteamBaseUrl: string = readWorkshopEndpointPreference(prefs, 'steamCommunityBaseUrl', savedSteamBaseUrl);
        const prefLanguage: string = prefs.getSync('appLanguage', 'zh') as string;
        savedAmbientLight = prefs.getSync('ambientLightEffectEnabled', false) as boolean;
        if (prefTheme === 'dark' || prefTheme === 'light') { savedTheme = prefTheme; }
        if (prefAccent.length > 0) { savedAccent = prefAccent; }
        if (prefWallpaper.length > 0) {
          savedWallpaper = prefWallpaper;
          wallpaperExplicit = true;
        }
        if (prefApiBaseUrl.length > 0) { savedApiBaseUrl = prefApiBaseUrl; }
        if (prefSteamBaseUrl.length > 0) { savedSteamBaseUrl = prefSteamBaseUrl; }
        if (prefLanguage === 'en') { savedLanguage = 'en'; }
      } catch (_e) { /* 首次启动 */ }

      const effectiveDark: boolean = followSystem ? sysDark : savedTheme === 'dark';
      savedHalo = defaultHalo(effectiveDark);
      if (prefs !== null) {
        try {
          const prefHalo: string = prefs.getSync(haloPrefKey(effectiveDark), '') as string;
          if (prefHalo.length > 0) { savedHalo = prefHalo; }
        } catch (_e) { /* 使用当前模式默认光晕 */ }
      }
      if (!wallpaperExplicit) {
        savedWallpaper = effectiveDark ? '#1A1A2E' : '#FFFFFF';
      }
      AppStorage.setOrCreate<number>('systemColorMode', sysColorMode);
      AppStorage.setOrCreate<boolean>('followSystem', followSystem);
      AppStorage.setOrCreate<string>('accentColor', savedAccent);
      AppStorage.setOrCreate<string>('haloColor', savedHalo);
      AppStorage.setOrCreate<string>('wallpaperColor', savedWallpaper);
      AppStorage.setOrCreate<string>('currentTheme', effectiveDark ? 'dark' : 'light');
      AppStorage.setOrCreate<string>('apiBaseUrl', savedApiBaseUrl);
      loadBackendToken().catch((): void => {});
      AppStorage.setOrCreate<string>('steamCommunityBaseUrl', savedSteamBaseUrl);
      AppStorage.setOrCreate<string>('appLanguage', savedLanguage);
      AppStorage.setOrCreate<boolean>('ambientLightEffectEnabled', savedAmbientLight);
      AppStorage.setOrCreate<boolean>('appInBackground', false);
      AppStorage.setOrCreate<number>('localWallpaperDataVersion', 0);
      AppStorage.setOrCreate<number>('workshopPackageCacheVersion', 0);
      this.context.getApplicationContext().setColorMode(
        followSystem ? ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
          : (effectiveDark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
            : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT)
      );
    } catch (_error) {
      hilog.error(DOMAIN, TAG, '初始化失败');
    }
    hilog.info(DOMAIN, TAG, 'Ability onCreate');
  }

  onDestroy(): void {
    setAbilityForeground(this, false);
    this.clearForegroundThemeTimer();
    this.stopProxyForExit('destroy');
    hilog.info(DOMAIN, TAG, 'Ability onDestroy');
  }

  /** 数字孪生平台放慢动画，只在调试包生效。 */
  private takeTwinScale(want: Want): void {
    const scale: Object | undefined = want.parameters?.['twinMotionScale'];
    if (DEBUG && scale !== undefined) { hilog.info(DOMAIN, 'WLTwin', '[TWIN_CLOCK] scale=%{public}s', String(setTwinMotionScale(Number(String(scale))))); }
  }

  onNewWant(want: Want, _launch: AbilityConstant.LaunchParam): void {
    this.takeTwinScale(want);
    if (want.parameters?.['wallpaperShareReceive'] !== true || !hasPendingWallpaperShare()) { return; }
    AppStorage.setOrCreate<number>('requestedMainTab', 1);
    try {
      // 已在预览等二级路由时回到已有主页面，保留原窗口和下载库状态。
      this.windowStage?.getMainWindowSync().getUIContext().getRouter().back({ url: 'pages/Index' });
    } catch (_error) { /* 主页面冷启动时由Index接续内存请求。 */ }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, '加载页面失败: code=%{public}d', err.code);
        return;
      }
      try { MistStage.install(windowStage.getMainWindowSync()); } catch (_e) { /* 无法叠加时使用普通过渡。 */ }
      this.initImmersiveWindow();
    });
  }

  onWindowStageDestroy(): void {
    this.clearForegroundThemeTimer();
    BreakpointUtil.dispose();
    try {
      const win = this.windowStage?.getMainWindowSync();
      if (win && this.avoidAreaCallback) { win.off('avoidAreaChange', this.avoidAreaCallback); }
    } catch (_e) { /* ignore */ }
    this.avoidAreaCallback = null;
    this.windowStage = null;
    this.stopProxyForExit('windowStageDestroy');
    hilog.info(DOMAIN, TAG, 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    setAbilityForeground(this, true);
    this.refreshWindowLayout();
    this.syncEffectiveTheme('foreground');
    // 后台期间的系统配置可能在回前台后才送达，稍后再按跟随系统复核一次。
    this.clearForegroundThemeTimer();
    this.foregroundThemeTimer = setTimeout((): void => {
      this.foregroundThemeTimer = -1;
      this.syncFollowSystemTheme('foreground-recheck');
    }, 600);
    this.restoreProxyForForeground();
    hilog.info(DOMAIN, TAG, 'Ability onForeground');
  }

  onBackground(): void {
    setAbilityForeground(this, false);
    this.clearForegroundThemeTimer();
    // 短暂离开（如去 Steam 手机令牌确认）不立即停代理，宽限期后仍在后台才停止。
    proxyLifecycleService.scheduleBackgroundStop();
    hilog.info(DOMAIN, TAG, 'Ability onBackground');
  }

  private clearForegroundThemeTimer(): void {
    if (this.foregroundThemeTimer !== -1) {
      clearTimeout(this.foregroundThemeTimer);
      this.foregroundThemeTimer = -1;
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.refreshWindowLayout();
    const sysMode: number = this.resolveSystemColorMode(newConfig);
    const isDark: boolean = sysMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const follow: boolean = AppStorage.get<boolean>('followSystem') ?? true;
    if (follow) {
      AppStorage.setOrCreate('systemColorMode', sysMode);
      AppStorage.setOrCreate('currentTheme', isDark ? 'dark' : 'light');
      this.syncDefaultWallpaperColor(isDark);
    }
    const barDark: boolean = follow ? isDark
      : (AppStorage.get<string>('currentTheme') ?? 'light') === 'dark';
    this.updateStatusBar(barDark);
  }

  private syncFollowSystemTheme(source: string): void {
    const follow: boolean = AppStorage.get<boolean>('followSystem') ?? true;
    if (!follow) { return; }
    const sysMode: number = this.resolveSystemColorMode();
    const isDark: boolean = sysMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('systemColorMode', sysMode);
    AppStorage.setOrCreate('currentTheme', isDark ? 'dark' : 'light');
    this.syncDefaultWallpaperColor(isDark);
    this.updateStatusBar(isDark);
    hilog.info(DOMAIN, TAG, '跟随系统主题: source=%{public}s dark=%{public}s', source, isDark.toString());
  }

  private syncEffectiveTheme(source: string): void {
    const follow: boolean = AppStorage.get<boolean>('followSystem') ?? true;
    if (follow) {
      this.syncFollowSystemTheme(source);
      return;
    }
    const theme: string = AppStorage.get<string>('currentTheme') ?? 'light';
    const isDark: boolean = theme === 'dark';
    try {
      this.context.getApplicationContext().setColorMode(
        isDark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
      );
    } catch (_e) {
      // 前台恢复失败时仍保持 AppStorage 状态。
    }
    this.updateStatusBar(isDark);
    hilog.info(DOMAIN, TAG, '手动主题前台恢复: source=%{public}s theme=%{public}s', source, theme);
  }

  private syncDefaultWallpaperColor(isDark: boolean): void {
    const current: string = AppStorage.get<string>('wallpaperColor') ?? '';
    if (current === '' || current === '#1A1A2E' || current === '#FFFFFF') {
      AppStorage.setOrCreate<string>('wallpaperColor', isDark ? '#1A1A2E' : '#FFFFFF');
    }
  }

  private async updateStatusBar(isDark: boolean): Promise<void> {
    try {
      if (!this.windowStage) { return; }
      const win = await this.windowStage.getMainWindow();
      if (!win) { return; }
      await win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: isDark ? '#E6E6E6' : '#1C1C1C',
        navigationBarContentColor: isDark ? '#E6E6E6' : '#1C1C1C'
      });
    } catch (err) { /* ignore */ }
  }

  private async initImmersiveWindow(): Promise<void> {
    try {
      if (!this.windowStage) { return; }
      const mainWindow = await this.windowStage.getMainWindow();
      if (!mainWindow) { return; }
      BreakpointUtil.init(mainWindow, () => this.updateAvoidAreaValues(mainWindow));
      this.initArkUIEnvironment(mainWindow);
      // Phone/tablet windows follow the system. Desktop windows only need a
      // usable minimum in vp; pixel maxima incorrectly cap high-density screens.
      if (BreakpointUtil.getDeviceType() === 'pc' || BreakpointUtil.getDeviceType() === '2in1') {
        try {
          await mainWindow.setWindowLimits({ minWidth: 360, minHeight: 480, pixelUnit: window.PixelUnit.VP });
        } catch (_e) {
          hilog.warn(DOMAIN, TAG, '桌面最小窗口约束不可用，继续初始化布局');
        }
      }
      const isDark: boolean = (AppStorage.get<string>('currentTheme') ?? 'light') === 'dark';
      const contentColor: string = isDark ? '#E6E6E6' : '#1C1C1C';
      await mainWindow.setWindowLayoutFullScreen(true);
      await mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: contentColor,
        navigationBarContentColor: contentColor
      });
      this.syncAvoidAreas(mainWindow);
      hilog.info(DOMAIN, TAG, '沉浸式窗口初始化完成');
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, '沉浸式窗口初始化失败');
    }
  }

  private syncAvoidAreas(mainWindow: window.Window): void {
    this.updateAvoidAreaValues(mainWindow);
    try {
      this.avoidAreaCallback = (data: window.AvoidAreaOptions): void => {
        if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
          this.storeSafeAreaHeight(mainWindow, 'topRectHeight', data.area.topRect.height);
        } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          this.storeSafeAreaHeight(mainWindow, 'bottomRectHeight', data.area.bottomRect.height);
        }
      };
      mainWindow.on('avoidAreaChange', this.avoidAreaCallback);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '同步避让区域失败');
    }
  }

  private updateAvoidAreaValues(mainWindow: window.Window): void {
    try {
      const systemArea: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const bottomArea: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.storeSafeAreaHeight(mainWindow, 'topRectHeight', systemArea.topRect.height);
      this.storeSafeAreaHeight(mainWindow, 'bottomRectHeight', bottomArea.bottomRect.height);
    } catch (_e) { /* Retain the last known safe areas during window transitions. */ }
  }

  private storeSafeAreaHeight(mainWindow: window.Window, key: string, pixels: number): void {
    if (!Number.isFinite(pixels) || pixels < 0) { return; }
    const vp: number = BreakpointUtil.pxToVp(mainWindow, pixels);
    // A real zero clears an inset. A failed conversion of a positive inset must
    // retain its previous value until the window's density becomes available.
    if (pixels === 0 || (Number.isFinite(vp) && vp > 0)) {
      AppStorage.setOrCreate<number>(key, vp);
    }
  }

  private refreshWindowLayout(): void {
    try {
      const mainWindow: window.Window | undefined = this.windowStage?.getMainWindowSync();
      if (mainWindow === undefined) { return; }
      BreakpointUtil.refresh(mainWindow);
    } catch (_e) { /* Window content may not exist yet. */ }
  }

  private resolveSystemColorMode(config?: Configuration): number {
    const mode: number | undefined = config?.colorMode;
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    // 跟随系统时应用未覆盖颜色模式，Ability 配置即系统值。系统定时自动切换深浅色多发生在后台/熄屏期间，
    // 此时 ArkUI 环境变量 colorMode 不会刷新；回前台若先读它，会用旧的浅色覆盖 onConfigurationUpdate
    // 已写入的深色，导致界面调色板与系统资源色不一致。所以无参数时先读 Ability 配置。
    if (AppStorage.get<boolean>('followSystem') ?? true) {
      const ctxConfigMode: number | undefined = this.context.config.colorMode;
      if (ctxConfigMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
        return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      }
      if (ctxConfigMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
        return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
      }
    }
    const envMode: number | null = this.resolveEnvironmentColorMode();
    if (envMode !== null) {
      return envMode;
    }
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    if (config !== undefined) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    const ctxMode: number | undefined = this.context.config.colorMode;
    if (ctxMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  }

  private resolveEnvironmentColorMode(): number | null {
    const envMode: number | undefined = AppStorage.get<number>('colorMode');
    if (envMode === ENV_COLOR_MODE_DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    if (envMode === ENV_COLOR_MODE_LIGHT) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    return null;
  }

  private initArkUIEnvironment(mainWindow: window.Window): void {
    try {
      const uiContext = mainWindow.getUIContext();
      uiContext.runScopedTask((): void => {
        Environment.envProp('colorMode', ENV_COLOR_MODE_UNKNOWN);
      });
      hilog.info(DOMAIN, TAG, 'ArkUI environment colorMode initialized');
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'ArkUI environment colorMode init failed');
    }
  }

  private async restoreProxyForForeground(): Promise<void> {
    try {
      await proxyLifecycleService.restoreOnForeground();
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'app-local proxy foreground restore failed');
    }
  }

  private async stopProxyForExit(source: string): Promise<void> {
    try {
      await proxyLifecycleService.stopForBackground();
      hilog.info(DOMAIN, TAG, 'app-local proxy stopped: source=%{public}s', source);
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'app-local proxy stop failed');
    }
  }
}
