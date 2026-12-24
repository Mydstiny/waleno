/**
 * SteamLoginSheet.ets — Steam OpenID login sheet.
 *
 * Credentials stay inside Steam WebView/local Preferences.
 */
import { webview } from '@kit.ArkWeb';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { wpColor, WpFont, WpRadius, WpSpacing } from '../common/DesignTokens';
import {
  getLoginUrl,
  isSteamCallback,
  verifySteamCallback,
  saveLoginStateSync,
  SteamUserInfo,
} from '../services/SteamAuthService';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x000D;
const TAG = 'SteamLoginSheet';

@Component
export struct SteamLoginSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('proxyEnabled') proxyEnabled: boolean = false;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop showSheet: boolean = false;
  onLoginSuccess?: (user: SteamUserInfo) => void;
  onLoginCancel?: () => void;
  @State isLoading: boolean = true;
  /** 加载超过数秒仍未完成时显示网络提示，避免用户面对长时间空白转圈。 */
  @State loadSlow: boolean = false;
  @State hasError: boolean = false;
  @State isRetrying: boolean = false;
  /** bindSheet 动画完成后再挂载 ArkWeb，避免零尺寸 WebView 阻塞模拟器 UI 线程。 */
  @State webMounted: boolean = false;
  @State errorMessage: string = '无法加载 Steam 登录页';
  @State loginUrl: string = '';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  private webController: webview.WebviewController = new webview.WebviewController();
  private loadTimer: number = -1;
  private slowTimer: number = -1;
  private webMountTimer: number = -1;
  private callbackInFlight: boolean = false;
  private callbackSequence: number = 0;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** 每次打开登录页只自动重试一次，避免节点不可用时无限重试。 */
  private autoRetried: boolean = false;

  /**
   * 退到后台时保留 WebView 与 Steam 页面状态：Steam Guard 需要用户切到 Steam 手机应用确认，
   * 回来后页面会继续轮询并完成登录。只暂停加载超时计时；若页面原本出错或未挂载，回前台再重新加载。
   */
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
    if (this.hasError || !this.webMounted) {
      this.hasError = false;
      this.isLoading = true;
      this.isRetrying = false;
      this.scheduleWebMount();
    } else if (this.isLoading) {
      this.armLoadTimeout();
    }
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.callbackSequence += 1;
    this.callbackInFlight = false;
    this.backgroundPaused = this.appInBackground;
    this.clearLoadTimeout();
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
      this.webMountTimer = -1;
    }
    this.isLoading = true;
    this.hasError = false;
    this.isRetrying = false;
    this.webMounted = false;
    this.errorMessage = '无法加载 Steam 登录页';
    this.autoRetried = false;
    this.loginUrl = getLoginUrl();
    this.scheduleWebMount();
    hilog.info(DOMAIN, TAG, 'Steam login URL prepared');
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.callbackSequence += 1;
    this.callbackInFlight = false;
    this.backgroundPaused = false;
    this.clearLoadTimeout();
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
      this.webMountTimer = -1;
    }
    this.webMounted = false;
    try {
      this.webController.stop();
    } catch (_error) {
      // 弹窗尚未挂载 WebView 或控制器已销毁时无需处理。
    }
  }

  private scheduleWebMount(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
    }
    this.webMountTimer = setTimeout((): void => {
      this.webMountTimer = -1;
      if (this.isActive && !this.appInBackground) {
        this.webMounted = true;
        // 先以空 src 完成布局，再通过控制器加载 OpenID，避免 ArkWeb 节点把
        // 原始登录地址作为默认可读文本暴露；异常时仍由生命周期计时器收敛。
        this.webMountTimer = setTimeout((): void => {
          this.webMountTimer = -1;
          if (!this.isActive || this.appInBackground || !this.webMounted) {
            return;
          }
          this.armLoadTimeout();
          try {
            this.webController.loadUrl(this.loginUrl);
          } catch (_error) {
            this.clearLoadTimeout();
            this.isLoading = false;
            this.hasError = true;
            this.errorMessage = 'Steam 登录页暂时无法打开，请稍后重试';
          }
        }, 120);
      }
    }, 500);
  }

  build() {
    Column() {
      this.titleBar();
      this.securityHint();
      this.webLoginArea();
    }
    .width('100%')
    .height('100%')
    // 弹窗宿主背景透明且无模糊，这里必须用不透明底色，否则下层设置页会透出来与标题重叠。
    .backgroundColor(this.pal().bg)
    .borderRadius({ topLeft: WpRadius.xxl, topRight: WpRadius.xxl })
  }

  @Builder
  titleBar(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.key_fill'))
        .fontSize(21)
        .fontColor([this.pal().text])

      Text(this.tr('Steam 登录'))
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
      .accessibilityText(this.tr('关闭 Steam 登录'))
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

  @Builder
  securityHint(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.lock_shield_fill'))
        .fontSize(15)
        .fontColor([this.pal().text3])
      Text(this.tr('通过 Steam 官方页面登录；应用不读取或上传密码、Cookie、Token'))
        .fontSize(WpFont.caption)
        .fontColor(this.pal().text3)
        .margin({ left: WpSpacing.xs })
    }
    .width('100%')
    .padding({ left: WpSpacing.lg, right: WpSpacing.lg, bottom: WpSpacing.md })
    .accessibilityText(this.tr('通过 Steam 官方页面登录；应用不读取或上传密码、Cookie、Token'))
  }

  @Builder
  webLoginArea(): void {
    Stack() {
      if (this.webMounted) {
        Web({ src: '', controller: this.webController })
          // 加载前与失败时不闪白底，与当前主题背景一致。
          .backgroundColor(wpColor().bg)
          .javaScriptAccess(true)
          .domStorageAccess(true)
          // Steam 登录只依赖 DOM 存储维持页面会话，不使用 Web SQL 持久化。
          .databaseAccess(false)
          // 登录只需要 Steam 页面与 DOM 存储，不需要访问应用本地文件。
          .fileAccess(false)
          // 不把 OpenID 原始地址作为 Web 容器的默认读屏文本暴露给用户。
          .accessibilityText(this.tr('Steam 官方登录页面，登录凭据仅在 Steam 页面输入'))
          .width('100%')
          .height('100%')
          .onPageBegin((event) => {
            // 后台期间的页面事件照常记录，登录页状态与离开时保持一致。
            if (!this.isActive) {
              return;
            }
            this.isLoading = true;
            this.isRetrying = false;
            this.hasError = false;
            this.armLoadTimeout();
            if (event !== undefined) {
              this.handleCallbackUrl(event.url);
            }
          })
          .onPageEnd((event) => {
            if (!this.isActive) {
              return;
            }
            this.isLoading = false;
            this.isRetrying = false;
            this.clearLoadTimeout();
            if (event !== undefined) {
              this.handleCallbackUrl(event.url);
            }
          })
          .onLoadIntercept((event) => {
            if (event !== undefined && event.data !== undefined) {
              return this.handleCallbackUrl(event.data.getRequestUrl());
            }
            return false;
          })
          .onUrlLoadIntercept((event) => {
            if (event !== undefined && event.data !== undefined) {
              const requestData = event.data;
              const url: string = typeof requestData === 'string'
                ? requestData
                : requestData.getRequestUrl();
              return this.handleCallbackUrl(url);
            }
            return false;
          })
          .onErrorReceive((event) => {
            if (!this.isActive || this.appInBackground || this.callbackInFlight) {
              return;
            }
            // 只有主文档失败才算登录页打不开；页面里的图片、统计脚本等子资源被拦截
            // 很常见，旧实现对任意子资源错误都整页报错，导致页面其实已打开也显示失败。
            if (event !== undefined && event.request !== undefined && !event.request.isMainFrame()) {
              return;
            }
            const code: number = event !== undefined && event.error !== undefined ? event.error.getErrorCode() : 0;
            // ERR_ABORTED (-3) 会在 OpenID 回调拦截或正常跳转中断旧请求时出现，不能误报为页面失败。
            if (code === -3) {
              return;
            }
            hilog.warn(DOMAIN, TAG, `Steam WebView main frame load error code=${code}`);
            // 加速开启时，节点偶发的 TLS/连接错误（如 -107）重试一次通常即可恢复，先自动重试再报错。
            if (AppStorage.get<boolean>('proxyEnabled') === true && !this.autoRetried) {
              this.autoRetried = true;
              this.retryLogin();
              return;
            }
            this.clearLoadTimeout();
            this.isLoading = false;
            this.isRetrying = false;
            this.hasError = true;
            this.errorMessage = this.proxyEnabled
              ? '已开启应用内加速，但当前节点没能连上 Steam。可换一个节点后重试。'
              : '国内网络通常无法直连 Steam，请先在“设置 → 网络加速”开启加速后重试。';
          })
      }

      if (!this.webMounted || this.isLoading) {
        Column() {
          LoadingProgress()
            .width(36)
            .height(36)
            .color(this.pal().primary)
          Text(this.tr(this.webMounted ? '加载 Steam 登录页' : '准备 Steam 登录页'))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().text3)
            .margin({ top: WpSpacing.sm })
          if (this.loadSlow) {
            Text(this.tr('加载较慢。国内网络可能无法直连 Steam，可在“设置 → 网络加速”开启加速后重试'))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().text3)
              .textAlign(TextAlign.Center)
              .margin({ top: WpSpacing.sm })
              .padding({ left: WpSpacing.xl, right: WpSpacing.xl })
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.pal().bg)
        .accessibilityText(this.tr(this.webMounted ? '正在加载 Steam 登录页' : '正在准备 Steam 登录页'))
      }

      if (this.hasError) {
        Column() {
          Stack() {
            Column()
              .width(96)
              .height(96)
              .borderRadius(48)
              .backgroundColor(hexToRgba(this.pal().danger, 0.12))
            SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
              .fontSize(38)
              .fontColor([this.pal().danger])
          }
          .width(96)
          .height(96)

          Text(this.tr('Steam 登录页没有打开'))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
            .margin({ top: 18 })
          Text(this.tr(this.errorMessage))
            .fontSize(13)
            .lineHeight(20)
            .fontColor(this.pal().text2)
            .textAlign(TextAlign.Center)
            .margin({ top: 8 })
            .padding({ left: 32, right: 32 })

          // 当前加速状态，帮助判断是网络还是节点问题。
          Row() {
            Column()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.proxyEnabled ? this.pal().success : this.pal().text3)
            Text(this.tr(this.proxyEnabled ? '应用内加速：已开启' : '应用内加速：未开启'))
              .fontSize(12)
              .fontColor(this.pal().text2)
              .margin({ left: 6 })
          }
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor(this.pal().surface)
          .margin({ top: 16 })

          Button(this.tr('重试'))
            .type(ButtonType.Capsule)
            .fontSize(WpFont.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().onPrimary)
            .backgroundColor(this.pal().primary)
            .width(200)
            .height(46)
            .accessibilityText(this.tr('重试 Steam 登录页'))
            .margin({ top: 24 })
            .onClick(() => {
              this.retryLogin();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding({ bottom: 80 })
        .backgroundColor(this.pal().bg)
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`Steam 登录页没有打开，${this.errorMessage}，可重试`))
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor(this.pal().bg)
  }

  private armLoadTimeout(): void {
    this.clearLoadTimeout();
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (this.isActive && this.isLoading) {
        if (this.appInBackground) {
          this.backgroundPaused = true;
          return;
        }
        this.isLoading = false;
        this.isRetrying = false;
        this.hasError = true;
        this.errorMessage = AppStorage.get<boolean>('proxyEnabled') === true
          ? 'Steam 登录页 20 秒内没有加载完成，当前节点可能较慢，可换一个节点后重试。'
          : 'Steam 登录页加载超时。国内网络可在“设置 → 网络加速”开启加速后重试。';
      }
    }, 20000);
    this.slowTimer = setTimeout((): void => {
      this.slowTimer = -1;
      if (this.isActive && this.isLoading && !this.appInBackground) {
        this.loadSlow = true;
      }
    }, 6000);
  }

  private clearLoadTimeout(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
      this.loadTimer = -1;
    }
    if (this.slowTimer !== -1) {
      clearTimeout(this.slowTimer);
      this.slowTimer = -1;
    }
    this.loadSlow = false;
  }

  /**
   * Steam 在不同 API 版本上可能通过 onLoadIntercept、旧版
   * onUrlLoadIntercept 或页面生命周期回调报告 OpenID 回调。统一入口保证
   * 回调只验签一次，并且在 bindSheet 关闭前同步写入本地身份。
   */
  private handleCallbackUrl(url: string): boolean {
    // 不因后台而忽略回调：Steam 手机令牌确认完成后，回调可能恰好在切回前到达。
    const normalizedUrl: string = url.trim();
    if (!isSteamCallback(normalizedUrl)) {
      return false;
    }
    if (this.callbackInFlight) {
      return true;
    }
    if (!this.isActive) {
      return true;
    }
    const callbackSequence: number = this.callbackSequence;
    this.callbackInFlight = true;
    this.clearLoadTimeout();
    hilog.info(DOMAIN, TAG, 'Steam login callback received');
    this.isLoading = true;
    verifySteamCallback(normalizedUrl).then((user: SteamUserInfo | null): void => {
      if (!this.isActive || callbackSequence !== this.callbackSequence) {
        return;
      }
      this.isLoading = false;
      this.isRetrying = false;
      if (user === null) {
        this.hasError = true;
        this.errorMessage = 'Steam 登录验证失败，请重试';
        this.callbackInFlight = false;
        return;
      }
      try {
        // 先同步落盘，再通知所有已挂载页面刷新账号卡。
        saveLoginStateSync(user);
        this.hasError = false;
        this.callbackInFlight = false;
        if (this.onLoginSuccess) {
          this.onLoginSuccess(user);
        }
      } catch (_error) {
        this.hasError = true;
        this.errorMessage = '登录状态保存失败，请重试';
        this.callbackInFlight = false;
        hilog.error(DOMAIN, TAG, 'Steam login state persistence failed');
      }
    }).catch((_error: Error): void => {
      if (!this.isActive || callbackSequence !== this.callbackSequence) {
        return;
      }
      this.isLoading = false;
      this.isRetrying = false;
      this.hasError = true;
      this.errorMessage = 'Steam 登录验证失败，请重试';
      this.callbackInFlight = false;
      hilog.error(DOMAIN, TAG, 'Steam login callback handling failed');
    });
    return true;
  }

  /** 重试登录页加载，并把同步 WebView 异常恢复为可操作错误态。 */
  private retryLogin(): void {
    if (!this.isActive || this.appInBackground || this.isRetrying || this.loginUrl.length === 0) {
      return;
    }
    this.callbackSequence += 1;
    this.callbackInFlight = false;
    this.isRetrying = true;
    this.hasError = false;
    this.isLoading = true;
    this.errorMessage = '无法加载 Steam 登录页';
    this.armLoadTimeout();
    try {
      this.webController.loadUrl(this.loginUrl);
    } catch (_error) {
      this.clearLoadTimeout();
      this.isRetrying = false;
      this.isLoading = false;
      this.hasError = true;
      this.errorMessage = 'Steam 登录页暂时无法打开，请稍后重试';
    }
  }
}
