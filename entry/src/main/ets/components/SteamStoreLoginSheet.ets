/**
 * SteamStoreLoginSheet.ets — Steam 商店登录面板（仅用于购买记录）。
 *
 * Steam 社区登录只写 steamcommunity.com 的会话；商店 store.steampowered.com 需要自己的会话。
 * 这里只加载 Steam 官方商店登录页，账号密码由用户在 Steam 页面输入；
 * 应用不读取、不记录、不上传密码或 Cookie，只在商店账户页可见时通知宿主。
 */
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Palette, paletteFor } from '../common/Theme';
import { WpFont, WpRadius, WpSpacing } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0014;
const TAG = 'SteamStoreLoginSheet';
/** 登录完成后 Steam 会跳回购买记录页，因此 redir 指向 account/licenses。 */
export const STEAM_STORE_LOGIN_URL: string = 'https://store.steampowered.com/login/?redir=account%2Flicenses%2F';
const STEAM_STORE_LICENSES_URL: string = 'https://store.steampowered.com/account/licenses/';
const STORE_LOGIN_LOAD_TIMEOUT_MS: number = 20000;

/** 只有商店账户域下的非登录页面，才说明商店会话已经可用。 */
export function isSteamStoreSessionPage(url: string): boolean {
  const normalized: string = url.trim().toLowerCase();
  if (normalized.indexOf('https://store.steampowered.com/account') !== 0) {
    return false;
  }
  return normalized.indexOf('/login') < 0;
}

/** Steam 商店登录偶尔忽略 redir 直接跳转到商店首页，识别后自动补跳一次 licenses 页确认会话。 */
function isSteamStoreHomeRedirect(url: string): boolean {
  const normalized: string = url.trim().toLowerCase().split('#')[0].split('?')[0];
  return normalized === 'https://store.steampowered.com' ||
    normalized === 'https://store.steampowered.com/';
}

/** 只返回商店路由类别，供诊断日志使用，不记录 URL 参数或账号信息。 */
function storeRouteKind(url: string): string {
  const route: string = url.trim().toLowerCase();
  if (route.indexOf('steampowered.com/login') >= 0) {
    return 'login';
  }
  if (route.indexOf('steampowered.com/account') >= 0) {
    return 'account';
  }
  if (route.indexOf('steamcommunity.com') >= 0) {
    return 'community';
  }
  return route.indexOf('steampowered.com') >= 0 ? 'store' : 'other';
}

@Component
export struct SteamStoreLoginSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  /** 商店账户页可见时回调一次；宿主据此重新加载购买记录。 */
  onSessionReady?: () => void;
  /** 用户主动关闭面板。 */
  onLoginCancel?: () => void;
  @State isLoading: boolean = true;
  @State loadFailed: boolean = false;
  private sessionReported: boolean = false;
  private visitedLoginPage: boolean = false;
  private redirectedHomeToLicenses: boolean = false;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  private loadTimer: number = -1;
  private webController: webview.WebviewController = new webview.WebviewController();

  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      if (!this.backgroundPaused) {
        this.backgroundPaused = true;
        this.clearLoadTimeout();
      }
      return;
    }
    if (!this.backgroundPaused) {
      return;
    }
    this.backgroundPaused = false;
    if (this.isLoading && !this.loadFailed) {
      this.armLoadTimeout();
    }
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.isLoading = true;
    this.loadFailed = false;
    this.sessionReported = false;
    this.visitedLoginPage = false;
    this.redirectedHomeToLicenses = false;
    this.backgroundPaused = this.appInBackground;
    if (!this.appInBackground) {
      this.armLoadTimeout();
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.backgroundPaused = false;
    this.clearLoadTimeout();
    try {
      this.webController.stop();
    } catch (_error) {
      // 面板关闭时控制器可能已释放。
    }
  }

  private armLoadTimeout(): void {
    this.clearLoadTimeout();
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (!this.isActive || !this.isLoading) {
        return;
      }
      if (this.appInBackground) {
        this.backgroundPaused = true;
        return;
      }
      this.isLoading = false;
      this.loadFailed = true;
      try {
        this.webController.stop();
      } catch (_error) {
        // 停止失败不影响错误态展示。
      }
    }, STORE_LOGIN_LOAD_TIMEOUT_MS);
  }

  private clearLoadTimeout(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
      this.loadTimer = -1;
    }
  }

  private retryLoad(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.loadFailed = false;
    this.isLoading = true;
    this.redirectedHomeToLicenses = false;
    this.armLoadTimeout();
    try {
      this.webController.loadUrl(STEAM_STORE_LOGIN_URL);
    } catch (_error) {
      this.clearLoadTimeout();
      this.isLoading = false;
      this.loadFailed = true;
    }
  }

  build() {
    Column() {
      this.titleBar()
      Text(this.tr('在 Steam 官方页面登录后即可查看购买记录；账号密码只在 Steam 页面输入，应用不读取或保存。'))
        .fontSize(WpFont.caption)
        .fontColor(this.pal().text3)
        .width('100%')
        .padding({ left: WpSpacing.lg, right: WpSpacing.lg, bottom: WpSpacing.md })
      if (this.loadFailed) {
        Row() {
          Text(this.tr('Steam 商店登录页没有打开，请检查网络加速后重试'))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().danger)
            .layoutWeight(1)
          Button(this.tr('重试'))
            .type(ButtonType.Capsule)
            .fontSize(WpFont.caption)
            .fontColor(this.pal().onPrimary)
            .backgroundColor(this.pal().primary)
            .height(32)
            .padding({ left: WpSpacing.md, right: WpSpacing.md })
            .margin({ left: WpSpacing.sm })
            .accessibilityText(this.tr('重试加载 Steam 商店登录页'))
            .onClick(() => {
              this.retryLoad();
            })
        }
        .width('100%')
        .padding({ left: WpSpacing.lg, right: WpSpacing.lg, bottom: WpSpacing.sm })
        .alignItems(VerticalAlign.Center)
      }
      Stack() {
        Web({ src: STEAM_STORE_LOGIN_URL, controller: this.webController })
          .backgroundColor(this.pal().bg)
          .javaScriptAccess(true)
          .domStorageAccess(true)
          // 登录只需要页面 Cookie，不使用 Web SQL 持久化，也不读取应用本地文件。
          .databaseAccess(false)
          .fileAccess(false)
          .width('100%')
          .height('100%')
          .onPageBegin((event) => {
            if (!this.isActive) {
              return;
            }
            this.loadFailed = false;
            this.isLoading = true;
            this.armLoadTimeout();
            if (event !== undefined && storeRouteKind(event.url) === 'login') {
              this.visitedLoginPage = true;
            }
          })
          .onPageEnd((event) => {
            if (!this.isActive) {
              return;
            }
            this.isLoading = false;
            this.clearLoadTimeout();
            const route: string = storeRouteKind(event.url);
            hilog.info(DOMAIN, TAG, `Store login page end route=${route}`);
            if (route === 'login') {
              this.visitedLoginPage = true;
              return;
            }
            // Steam 登录完成有时跳回商店首页而非 redir 目标；借一次受控跳转到 licenses 页以确认商店会话。
            if (!this.sessionReported && this.visitedLoginPage &&
              !this.redirectedHomeToLicenses && isSteamStoreHomeRedirect(event.url)) {
              this.redirectedHomeToLicenses = true;
              this.isLoading = true;
              this.armLoadTimeout();
              try {
                this.webController.loadUrl(STEAM_STORE_LICENSES_URL);
              } catch (_error) {
                this.clearLoadTimeout();
                this.isLoading = false;
              }
              return;
            }
            if (this.sessionReported || !isSteamStoreSessionPage(event.url)) {
              return;
            }
            this.sessionReported = true;
            hilog.info(DOMAIN, TAG, 'Steam store session page reached');
            if (this.onSessionReady) {
              this.onSessionReady();
            }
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
            this.isLoading = false;
            hilog.warn(DOMAIN, TAG, `Steam store login main-frame load error code=${errorCode}`);
            this.loadFailed = true;
          })

        if (this.isLoading && !this.loadFailed) {
          Column() {
            LoadingProgress()
              .width(36)
              .height(36)
              .color(this.pal().primary)
            Text(this.tr('加载 Steam 商店登录页'))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().text3)
              .margin({ top: WpSpacing.sm })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.pal().bg)
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
    .borderRadius({ topLeft: WpRadius.xxl, topRight: WpRadius.xxl })
  }

  @Builder
  titleBar(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.key_fill'))
        .fontSize(21)
        .fontColor([this.pal().text])

      Text(this.tr('登录 Steam 商店'))
        .fontSize(WpFont.bodyLarge)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .layoutWeight(1)
        .margin({ left: WpSpacing.sm })

      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontColor([this.pal().text2])
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .accessibilityText(this.tr('关闭 Steam 商店登录'))
      .onClick(() => {
        if (this.onLoginCancel) {
          this.onLoginCancel();
        }
      })
    }
    .width('100%')
    .height(60)
    .padding({ left: WpSpacing.lg, right: WpSpacing.md })
  }
}
