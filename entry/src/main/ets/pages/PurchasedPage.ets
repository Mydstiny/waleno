/** PurchasedPage.ets — Steam 官方购买记录入口。 */
import { MistStage } from '../common/MistTransition';
import { webview } from '@kit.ArkWeb';
import { Palette, paletteFor } from '../common/Theme';
import { WpStateKind, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { WpStateView } from '../components/WpStateView';
import { WpTopBar } from '../components/WpTopBar';
import { WpImmersiveScaffold } from '../components/WpImmersiveScaffold';
import { SteamLoginSheet } from '../components/SteamLoginSheet';
import { SteamStoreLoginSheet } from '../components/SteamStoreLoginSheet';
import { isSteamLoginPageUrl } from '../components/SteamLibraryBridge';
import { isLoggedIn, SteamUserInfo } from '../services/SteamAuthService';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0013;
const TAG = 'PurchasedPage';
const PURCHASE_HISTORY_URL: string = 'https://store.steampowered.com/account/licenses/';
const PURCHASE_LOAD_TIMEOUT_MS: number = 20000;
/**
 * 诊断购买页内容：只返回节点数量和布尔值，不返回页面文字、账号名或 Cookie。
 * 用于区分“商店要求登录”“页面未渲染”和“确实没有购买记录”。
 */
const STORE_STATUS_SCRIPT: string = `
(function() {
  try {
    var body = document.body;
    return JSON.stringify({
      readyState: document.readyState || '',
      titleLen: (document.title || '').length,
      bodyLen: body ? (body.innerText || '').length : 0,
      anchors: document.querySelectorAll('a').length,
      passwordInputs: document.querySelectorAll('input[type="password"]').length,
      accountMenu: document.querySelectorAll('#account_pulldown, a[href*="/logout/"]').length,
      licenseRows: document.querySelectorAll('.license_row, table tr').length
    });
  } catch (e) {
    return JSON.stringify({ err: 1 });
  }
})()
`;

@Entry
@Component
struct PurchasedPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private controller: webview.WebviewController = new webview.WebviewController();
  @State accessChecked: boolean = false;
  @State needsLogin: boolean = false;
  @State showLoginSheet: boolean = false;
  @State showStoreLoginSheet: boolean = false;
  @State pageReady: boolean = false;
  @State hasError: boolean = false;
  @State isRetrying: boolean = false;
  @State errorMessage: string = 'Steam 页面加载失败，请检查网络后重试。';
  @State loginTitle: string = '需要登录 Steam';
  @State loginMessage: string = '登录 Steam 后才能查看账号购买记录。';
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private accessSequence: number = 0;
  private loadTimer: number = -1;
  private postLoginReloadTimer: number = -1;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** Web 刚挂载时已通过 src 发起加载，避免登录后的兜底定时器重复 loadUrl。 */
  private webLoadStarted: boolean = false;
  /** 商店会话失效时为 true：登录按钮应打开商店登录页，而不是社区 OpenID 登录。 */
  private storeSessionExpired: boolean = false;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  /** 购买记录是受保护的远程页面；后台停止 WebView，前台重新校验并加载。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      if (!this.needsLogin && !this.backgroundPaused) {
        this.backgroundPaused = true;
        this.clearLoadTimeout();
        this.clearPostLoginReloadTimer();
        try {
          this.controller.stop();
        } catch (_error) {
          // WebView 尚未挂载或正在释放时无需重复处理。
        }
      }
      return;
    }
    if (!this.backgroundPaused || !this.accessChecked || this.needsLogin) {
      return;
    }
    this.backgroundPaused = false;
    this.pageReady = false;
    this.hasError = false;
    this.isRetrying = false;
    this.reloadPurchaseHistory();
  }

  /** 购买记录页可被路由复用；先卸载旧 WebView 状态，再重新检查会话。 */
  private resetRouteState(): void {
    this.accessSequence += 1;
    this.clearLoadTimeout();
    this.clearPostLoginReloadTimer();
    this.accessChecked = false;
    this.needsLogin = false;
    this.showLoginSheet = false;
    this.showStoreLoginSheet = false;
    this.storeSessionExpired = false;
    this.pageReady = false;
    this.hasError = false;
    this.isRetrying = false;
    this.errorMessage = 'Steam 页面加载失败，请检查网络后重试。';
    this.loginTitle = '需要登录 Steam';
    this.loginMessage = '登录 Steam 后才能查看账号购买记录。';
    this.backgroundPaused = false;
    this.webLoadStarted = false;
    try {
      this.controller.stop();
    } catch (_error) {
      // 首次进入时控制器可能尚未关联 Web 组件。
    }
  }

  onBackPress(): boolean { return MistStage.backPressed(); }

  aboutToAppear(): void {
    this.isActive = true;
    this.resetRouteState();
    const accessSequence: number = this.accessSequence + 1;
    this.accessSequence = accessSequence;
    this.checkAccess(accessSequence);
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.accessSequence += 1;
    this.backgroundPaused = false;
    this.clearLoadTimeout();
    this.clearPostLoginReloadTimer();
    try {
      this.controller.stop();
    } catch (_error) {
      // 页面离开时控制器可能尚未关联 Web 组件。
    }
  }

  build() {
    Stack() {
      WpImmersiveScaffold() {
      Column() {
      WpTopBar({
        title: '已购买',
        showBack: true,
        backLabel: '返回',
        onBack: () => MistStage.back(),
      })
      if (!this.accessChecked) {
        WpStateView({
          kind: WpStateKind.Loading,
          title: '正在检查 Steam 登录状态',
          message: '确认登录后再加载购买记录',
        })
          .width('100%')
          .layoutWeight(1)
      } else if (this.needsLogin) {
        this.loginPrompt()
      } else {
        this.purchaseHistoryContent()
      }
    }
    .width('100%')
    .height('100%')
      .bindSheet($$this.showLoginSheet, this.steamLoginPanel(), {
      height: SheetSize.LARGE,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.45)',
      onDisappear: () => {
        this.showLoginSheet = false;
      },
      })
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.showStoreLoginSheet, this.storeLoginPanel(), {
      height: SheetSize.LARGE,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.45)',
      onDisappear: () => {
        this.showStoreLoginSheet = false;
      },
    })
  }

  @Builder
  purchaseHistoryContent(): void {
    Stack() {
      Web({ src: PURCHASE_HISTORY_URL, controller: this.controller })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        // 购买记录只需要页面会话，不使用 Web SQL 持久化。
        .databaseAccess(false)
        .fileAccess(false)
        .width('100%')
        .height('100%')
        .onPageBegin(() => {
          if (!this.isActive || this.appInBackground) {
            return;
          }
          this.webLoadStarted = true;
          this.clearPostLoginReloadTimer();
          this.armLoadTimeout();
          this.pageReady = false;
          this.isRetrying = false;
          this.hasError = false;
          if (this.isSteamLoginRedirect()) {
            this.handleSessionExpired();
          }
        })
        .onPageEnd(() => {
          if (!this.isActive || this.appInBackground) {
            return;
          }
          if (this.hasError) {
            // 主框架加载失败后 ArkWeb 仍会触发错误页的 onPageEnd，不覆盖错误态。
            return;
          }
          this.logStorePageStatus();
          if (this.isSteamLoginRedirect()) {
            this.handleSessionExpired();
            return;
          }
          this.clearLoadTimeout();
          this.pageReady = true;
          this.isRetrying = false;
        })
        .onErrorReceive((event) => {
          if (!this.isActive || this.appInBackground) {
            return;
          }
          let isMainFrame: boolean = true;
          let errorCode: number = 0;
          try {
            isMainFrame = event.request.isMainFrame();
            errorCode = event.error.getErrorCode();
          } catch (_error) {
            // 旧版 ArkWeb 不提供框架信息时按主框架处理。
          }
          if (!isMainFrame || errorCode === -3) {
            return;
          }
          this.clearLoadTimeout();
          this.pageReady = true;
          this.isRetrying = false;
          this.hasError = true;
          this.errorMessage = 'Steam 页面加载失败，请检查网络后重试。';
        })

      if (!this.pageReady && !this.hasError) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color(this.pal().primary)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.pal().bg)
      }

      if (this.hasError) {
        WpStateView({
          kind: WpStateKind.Error,
          title: '购买记录暂时不可用',
          message: this.errorMessage,
          actionLabel: '重试',
          onAction: () => this.retryPage(),
        })
          .width('100%')
          .height('100%')
          .backgroundColor(this.pal().bg)
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  loginPrompt(): void {
    WpStateView({
        kind: WpStateKind.LoginRequired,
        title: this.loginTitle,
        message: this.loginMessage,
      actionLabel: '登录 Steam',
      onAction: () => {
        if (this.storeSessionExpired) {
          this.showStoreLoginSheet = true;
        } else {
          this.showLoginSheet = true;
        }
      },
    })
      .width('100%')
      .layoutWeight(1)
  }

  @Builder
  storeLoginPanel(): void {
    SteamStoreLoginSheet({
      onSessionReady: () => {
        if (!this.isActive) {
          return;
        }
        this.storeSessionExpired = false;
        this.showStoreLoginSheet = false;
        this.restorePurchaseHistoryAfterLogin();
      },
      onLoginCancel: () => {
        this.showStoreLoginSheet = false;
      },
    })
  }

  @Builder
  steamLoginPanel(): void {
    SteamLoginSheet({
      onLoginSuccess: (_user: SteamUserInfo) => {
        if (!this.isActive) {
          return;
        }
        this.accessSequence += 1;
        this.needsLogin = false;
        this.accessChecked = true;
        this.loginTitle = '需要登录 Steam';
        this.loginMessage = '登录 Steam 后才能查看账号购买记录。';
        this.pageReady = false;
        this.hasError = false;
        this.isRetrying = false;
        this.webLoadStarted = false;
        this.showLoginSheet = false;
        // 登录弹窗关闭后 Web 组件才会重新挂载；仅当 Web 未自动开始加载时再由兜底定时器补发，避免双加载。
        this.clearPostLoginReloadTimer();
        this.postLoginReloadTimer = setTimeout((): void => {
          this.postLoginReloadTimer = -1;
          if (this.isActive && !this.appInBackground && !this.webLoadStarted) {
            this.reloadPurchaseHistory();
          }
        }, 0);
      },
      onLoginCancel: () => {
        this.showLoginSheet = false;
      },
    })
  }

  /** 商店登录完成后回到购买记录加载流程；与社区登录共用同一时序保护。 */
  private restorePurchaseHistoryAfterLogin(): void {
    this.accessSequence += 1;
    this.needsLogin = false;
    this.accessChecked = true;
    this.loginTitle = '需要登录 Steam';
    this.loginMessage = '登录 Steam 后才能查看账号购买记录。';
    this.pageReady = false;
    this.hasError = false;
    this.isRetrying = false;
    this.webLoadStarted = false;
    this.clearPostLoginReloadTimer();
    this.postLoginReloadTimer = setTimeout((): void => {
      this.postLoginReloadTimer = -1;
      if (this.isActive && !this.appInBackground && !this.webLoadStarted) {
        this.reloadPurchaseHistory();
      }
    }, 0);
  }

  private async checkAccess(accessSequence: number): Promise<void> {
    try {
      const loggedIn: boolean = await isLoggedIn();
      if (!this.isActive || accessSequence !== this.accessSequence) {
        return;
      }
      this.needsLogin = !loggedIn;
      if (!loggedIn) {
        this.loginMessage = '登录 Steam 后才能查看账号购买记录。';
      }
    } catch (_error) {
      if (!this.isActive || accessSequence !== this.accessSequence) {
        return;
      }
      this.needsLogin = true;
    }
    if (!this.isActive || accessSequence !== this.accessSequence) {
      return;
    }
    if (this.appInBackground && !this.needsLogin) {
      this.backgroundPaused = true;
    }
    this.accessChecked = true;
  }

  private retryPage(): void {
    if (!this.isActive || this.isRetrying) {
      return;
    }
    this.reloadPurchaseHistory();
  }

  /** 重新加载购买记录，登录成功和错误重试共用同一状态机。 */
  private reloadPurchaseHistory(): void {
    if (!this.isActive || this.appInBackground || this.isRetrying) {
      return;
    }
    this.pageReady = false;
    this.hasError = false;
    this.isRetrying = true;
    this.armLoadTimeout();
    try {
      this.controller.loadUrl(PURCHASE_HISTORY_URL);
    } catch (_error) {
      this.clearLoadTimeout();
      this.isRetrying = false;
      this.pageReady = true;
      this.hasError = true;
      this.errorMessage = 'Steam 页面暂时无法打开，请稍后重试。';
    }
  }

  private armLoadTimeout(): void {
    this.clearLoadTimeout();
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (!this.isActive || this.pageReady || this.hasError) {
        return;
      }
      if (this.appInBackground) {
        this.backgroundPaused = true;
        return;
      }
      this.isRetrying = false;
      this.pageReady = true;
      this.hasError = true;
      this.errorMessage = 'Steam 购买记录加载超时，请检查网络后重试。';
      try {
        this.controller.stop();
      } catch (_error) {
        // 超时停止失败不影响错误态展示。
      }
    }, PURCHASE_LOAD_TIMEOUT_MS);
  }

  private clearLoadTimeout(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
      this.loadTimer = -1;
    }
  }

  private clearPostLoginReloadTimer(): void {
    if (this.postLoginReloadTimer !== -1) {
      clearTimeout(this.postLoginReloadTimer);
      this.postLoginReloadTimer = -1;
    }
  }

  /**
   * Store 会话可能在进入页面后才失效。购买记录使用独立的商店页面会话；
   * 这里仅退出本页 WebView 并请求重新授权，不能清理仍可能有效的 Workshop 会话。
   */
  private handleSessionExpired(): void {
    if (!this.isActive || this.needsLogin) {
      return;
    }
    this.accessSequence += 1;
    this.clearLoadTimeout();
    this.pageReady = false;
    this.isRetrying = false;
    this.hasError = false;
    this.needsLogin = false;
    this.accessChecked = false;
    this.storeSessionExpired = true;
    this.loginTitle = '需要重新授权 Steam 商店';
    this.loginMessage = 'Steam 商店没有返回当前会话，请重新授权后查看购买记录。订阅和收藏登录状态不会因此被清除。';
    try {
      this.controller.stop();
    } catch (_error) {
      // 页面即将卸载时控制器可能已经脱离 Web 组件。
    }
    if (!this.isActive) {
      return;
    }
    this.needsLogin = true;
    this.accessChecked = true;
  }

  /** 诊断购买页：路由只记录 login/licenses/other 类别，页面内容只记录数量和布尔值。 */
  private logStorePageStatus(): void {
    let route: string = 'unknown';
    try {
      const url: string = this.controller.getUrl();
      if (isSteamLoginPageUrl(url)) {
        route = 'login';
      } else if (url.indexOf('/account/licenses') >= 0) {
        route = 'licenses';
      } else {
        route = 'other';
      }
    } catch (_error) {
      route = 'unknown';
    }
    this.controller.runJavaScript(STORE_STATUS_SCRIPT)
      .then((result: string) => {
        hilog.info(DOMAIN, TAG, `Store page route=${route} status=${result}`);
      })
      .catch((_error: Error) => {
        hilog.warn(DOMAIN, TAG, 'Store page route=%{public}s status unavailable', route);
      });
  }

  private isSteamLoginRedirect(): boolean {
    try {
      return isSteamLoginPageUrl(this.controller.getUrl());
    } catch (_error) {
      return false;
    }
  }
}
