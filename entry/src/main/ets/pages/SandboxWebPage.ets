/**
 * SandboxWebPage.ets — Web 壁纸沙箱预览页
 *
 * 在受限 WebView 中加载本地 HTML 壁纸文件。
 *
 * 安全边界 (Phase 2 — T-020):
 *   - 网络访问: 默认关闭 (拦截所有 HTTP/HTTPS 请求)
 *   - JavaScript: 启用 (壁纸交互必需)
 *   - DOM Storage: 启用 (仅本地, 不跨域)
 *   - 文件访问: 仅 file:// (本地壁纸目录)
 *   - 缩放: 禁用
 *   - 弹窗: 禁用
 *
 * 路由参数:
 *   - filePath: string (本地 HTML 文件路径)
 *   - fileName: string (显示名称)
 *
 * ArkTS strict mode: 禁止 any
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { router } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LiveConvertOptions, LiveConvertPanel } from '../components/LiveConvertPanel';
import { LIVE_CLIP_EDGES, LiveClipPlan, planLiveClip } from '../model/LiveClipPlan';
import { webRuntimeScript, webWallpaperProperties } from '../model/WebWallpaperRuntime';
import { packNv12 } from '../services/SceneEngine';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppTheme, hexToRgba, Palette, paletteFor } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { WpButtonKind } from '../common/DesignTokens';
import { WpTopBar } from '../components/WpTopBar';
import { getAppContext } from '../services/AppContext';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import {
  parseWallpaperResourceSource,
  WallpaperResourceSource,
  wallpaperResourceSourceLabel,
} from '../model/WallpaperItem';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0007;
const TAG = 'SandboxWebPage';
const LOAD_TIMEOUT_MS = 20000;
const SNAPSHOT_TIMEOUT_MS = 8000;
const WEB_VIEW_ID = 'sandboxWebWallpaper';
const FRAME_PAINT_TIMEOUT_MS = 4000;
const PROJECT_MANIFEST_MAX_BYTES = 1024 * 1024;
const LOCAL_WALLPAPER_DIRECTORY = 'wallpapers';

@Entry
@Component
struct SandboxWebPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** Web 组件控制器 */
  private webController: webview.WebviewController = new webview.WebviewController();
  /** 本地文件路径 */
  @State filePath: string = '';
  /** 显示名称 */
  @State fileName: string = 'Web 壁纸';
  @State resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT;
  /** 加载状态 */
  @State isLoading: boolean = true;
  @State private previewApproved: boolean = false;
  /** 逐帧转换期间网页时钟由转换推进。 */
  @State private converting: boolean = false;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @State private shown: boolean = true;
  private runtimeScript: string = webRuntimeScript('{}');
  /** 错误消息 */
  @State errorMessage: string = '';
  /** 是否加载出错 */
  @State hasError: boolean = false;
  /** 是否正在发起重试，避免重复调用 WebView 控制器 */
  @State isRetrying: boolean = false;
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private isActive: boolean = false;
  private pageVisible: boolean = true;
  private loadTimer: number = -1;
  private webAreaWidth: number = 0;
  private webAreaHeight: number = 0;
  /** 允许当前 Web 壁纸访问的包根目录（包内多文件壁纸）。 */
  private allowedPackageRoot: string = '';
  /** 允许当前 Web 壁纸访问的精确单文件路径（独立 HTML 壁纸）。 */
  private allowedExactFile: string = '';

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  /**
   * 网页当前画面。组件截图包含 Canvas / WebGL 的 GPU 内容（需要同步渲染模式）；
   * webPageSnapshot 会漏掉这些内容，只在组件截图失败时使用。
   */
  private async captureWebView(): Promise<image.PixelMap | null> {
    try {
      return await this.getUIContext().getComponentSnapshot().get(WEB_VIEW_ID, { scale: 1, waitUntilRenderFinished: true });
    } catch (_error) {
      return await this.snapshotWebPage();
    }
  }

  /** 截取网页当前画面（webPageSnapshot，尺寸为网页区域的 vp 尺寸），带超时兜底防止按钮永久占用。 */
  private snapshotWebPage(): Promise<image.PixelMap | null> {
    return new Promise<image.PixelMap | null>((resolve: (value: image.PixelMap | null) => void): void => {
      let settled: boolean = false;
      const finish = (pixelMap: image.PixelMap | null): void => {
        if (settled) {
          if (pixelMap !== null) {
            pixelMap.release().catch((): void => {});
          }
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(pixelMap);
      };
      const timer: number = setTimeout((): void => {
        finish(null);
      }, SNAPSHOT_TIMEOUT_MS);
      try {
        this.webController.webPageSnapshot({
          id: `wpe_web_${Date.now()}`,
          size: { width: Math.max(1, this.webAreaWidth), height: Math.max(1, this.webAreaHeight) },
        }, (error: BusinessError, result: webview.SnapshotResult): void => {
          if (error || result === undefined || result.status === false || result.imagePixelMap === undefined) {
            finish(null);
            return;
          }
          finish(result.imagePixelMap);
        });
      } catch (_error) {
        finish(null);
      }
    });
  }

  /** 包内 project.json 的作者属性默认值；独立 HTML 没有清单。 */
  private loadRuntimeScript(): void {
    let properties: string = '{}';
    if (this.allowedPackageRoot.length > 0) {
      let folder: string = this.filePath.substring(0, this.filePath.lastIndexOf('/') + 1);
      while (folder.startsWith(this.allowedPackageRoot)) {
        const manifest: string = `${folder}project.json`;
        try {
          if (fileIo.accessSync(manifest) && this.isAllowedLocalPath(manifest) && fileIo.statSync(manifest).size <= PROJECT_MANIFEST_MAX_BYTES) {
            properties = webWallpaperProperties(fileIo.readTextSync(manifest));
            break;
          }
        } catch (_error) {
          // 清单不可读时按没有属性处理。
        }
        folder = folder.substring(0, folder.lastIndexOf('/', folder.length - 2) + 1);
      }
    }
    this.runtimeScript = webRuntimeScript(properties);
  }

  /** 页面脚本的 Promise 可能永不返回，统一加上限；超时按失败处理，转换随即结束。 */
  private runPageScript(script: string): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (reason: Error) => void): void => {
      const timer: number = setTimeout((): void => { reject(new Error('timeout')); }, FRAME_PAINT_TIMEOUT_MS);
      this.webController.runJavaScript(script).then((value: string): void => {
        clearTimeout(timer);
        resolve(value);
      }).catch((_error: Object): void => {
        clearTimeout(timer);
        reject(new Error('script'));
      });
    });
  }

  /** 冻结网页时钟，并以实际截图尺寸决定输出尺寸。 */
  private async beginConvert(options: LiveConvertOptions): Promise<LiveClipPlan | null> {
    const wanted: LiveClipPlan | null = planLiveClip(vp2px(this.webAreaWidth), vp2px(this.webAreaHeight),
      LIVE_CLIP_EDGES[options.high ? 1 : 0], options.fps, options.seconds, false);
    if (wanted === null) { return null; }
    await this.runPageScript('window.__walenoClock.hold()');
    return wanted;
  }

  private async readConvertFrame(index: number, _seconds: number, plan: LiveClipPlan): Promise<ArrayBuffer | null> {
    await this.runPageScript(`window.__walenoClock.advance(${index === 0 ? 0 : 1000 / plan.fps}, ${index})`);
    const deadline: number = Date.now() + FRAME_PAINT_TIMEOUT_MS;
    while (await this.runPageScript('window.__walenoClock.painted') !== `${index}`) {
      if (!this.converting || Date.now() > deadline) { return null; }
    }
    const map: image.PixelMap | null = await this.captureWebView();
    if (map === null) { return null; }
    try {
      let info: image.ImageInfo = map.getImageInfoSync();
      if (info.size.width !== plan.width || info.size.height !== plan.height) {
        map.scaleSync(plan.width / info.size.width, plan.height / info.size.height);
        info = map.getImageInfoSync();
      }
      if (info.size.width < plan.width || info.size.height < plan.height) { return null; }
      const pixels: ArrayBuffer = new ArrayBuffer(map.getPixelBytesNumber());
      map.readPixelsToBufferSync(pixels);
      // 按紧凑行读出；多出的行列直接裁掉。
      return packNv12(pixels, plan.width, plan.height, info.size.width * 4, info.pixelFormat === image.PixelMapFormat.BGRA_8888);
    } finally {
      map.release().catch((): void => {});
    }
  }

  private endConvert(): void {
    try { this.webController.runJavaScript('window.__walenoClock.release()').catch((): void => {}); } catch (_error) {}
  }

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  /** 本地 Web 壁纸进入后台时暂停渲染/脚本，回前台通过 onActive 恢复而不破坏状态。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive || this.filePath.length === 0 || this.hasError) {
      return;
    }
    if (this.appInBackground) {
      this.pauseWebExecution();
      return;
    }
    this.resumeWebExecution();
  }

  onPageShow(): void {
    this.pageVisible = true;
    this.shown = true;
    this.resumeWebExecution();
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.shown = false;
    if (!this.isActive || this.hasError) {
      return;
    }
    this.pauseWebExecution();
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.pageVisible = true;
    this.clearLoadTimeout();
    this.filePath = '';
    this.allowedPackageRoot = '';
    this.allowedExactFile = '';
    this.fileName = 'Web 壁纸';
    this.resourceSource = WallpaperResourceSource.LOCAL_IMPORT;
    this.isLoading = true;
    this.errorMessage = '';
    this.hasError = false;
    this.isRetrying = false;

    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    if (params !== null) {
      const rawFilePath: Object = params['filePath'];
      this.filePath = typeof rawFilePath === 'string'
        ? this.normalizeLocalPath(rawFilePath)
        : '';
      const rawName: Object = params['fileName'];
      const name: string = typeof rawName === 'string' ? rawName.trim() : '';
      if (name.length > 0) {
        this.fileName = name;
      }
      const rawSource: Object = params['resourceSource'];
      this.resourceSource = parseWallpaperResourceSource(typeof rawSource === 'string' ? rawSource : '');
    }

    hilog.info(DOMAIN, TAG, 'SandboxWebPage opened with local file');

    if (this.filePath.length === 0) {
      this.hasError = true;
      this.errorMessage = '缺少文件路径参数';
      this.isLoading = false;
    } else if (!this.isAllowedLocalHtml(this.filePath)) {
      this.hasError = true;
      this.errorMessage = '仅支持应用内已导入的 HTML 壁纸';
      this.isLoading = false;
    } else {
      this.lockAllowedScope(this.filePath);
      this.loadRuntimeScript();
      this.previewApproved = false;
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.isRetrying = false;
    this.clearLoadTimeout();
    this.stopWebView();
    restoreThemedChrome(getContext(this) as common.UIAbilityContext).catch((): void => {});
  }

  build() {
    Column() {
      // 预览开始后网页占满屏幕，与壁纸的实际画幅一致；顶栏改为浮层。
      if (!this.immersive()) {
        WpTopBar({
          title: this.displayName(),
          showBack: true,
          backLabel: '返回',
          onBack: () => this.leavePage(),
        })
        this.securityBanner()
      }

      // 内容区
      if (this.hasError) {
        this.errorView()
      } else if (!this.previewApproved) {
        Column({ space: 18 }) {
          Text(this.tr('本地网页预览')).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
          Text(this.tr('作品会运行本地脚本。远程资源不可用，依赖联网的内容可能无法显示。'))
            .fontSize(15).lineHeight(23).fontColor(this.pal().text2)
          Button(this.tr('开始本次预览')).onClick((): void => {
            if (!this.isActive || this.appInBackground || !this.pageVisible) { return; }
            this.previewApproved = true;
            setImmersivePageChrome(getContext(this) as common.UIAbilityContext, true).catch((): void => {});
            this.armLoadTimeout();
          })
          Button(this.tr('返回')).onClick((): void => { this.leavePage(); })
        }.width('100%').padding(28).layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        Stack() {
          // Web 组件 — 沙箱安全配置
          Web({ src: this.filePath, controller: this.webController, renderMode: RenderMode.SYNC_RENDER })
            .id(WEB_VIEW_ID)
            .javaScriptAccess(true)             // 壁纸需要 JS 交互
            .javaScriptOnDocumentStart([{ script: this.runtimeScript, scriptRules: ['*'] }])
            .onlineImageAccess(true)             // 关闭它会连本地图片一起拦掉；远程图片由 onInterceptRequest 拦截
            .domStorageAccess(false)
            .databaseAccess(false)              // 🔒 禁止 Web SQL 持久化
            .fileAccess(true)                    // 允许 file:// 协议
            .zoomAccess(false)                   // 禁止缩放
            .horizontalScrollBarAccess(false)
            .verticalScrollBarAccess(false)
            .overviewModeAccess(false)
            .geolocationAccess(false)            // 🔒 禁止地理位置
            .mediaPlayGestureAccess(false)
            .multiWindowAccess(false)            // 🔒 禁止新窗口
            .allowWindowOpenMethod(false)        // 🔒 禁止脚本弹窗
            .onControllerAttached((): void => { this.allowPackageModules(); })
            .onInterceptRequest((event) => {
              const requestUrl: string = event.request.getRequestUrl().trim();
              const lowerUrl: string = requestUrl.toLowerCase();
              if (this.isRemoteRequest(lowerUrl)) {
                hilog.info(DOMAIN, TAG, 'Blocked remote wallpaper request');
                return this.blockedResponse();
              }
              if (lowerUrl.indexOf('file://') === 0 && this.isAllowedLocalFileUrl(requestUrl)) {
                return null;
              }
              if (lowerUrl.indexOf('data:') === 0 || lowerUrl.indexOf('blob:') === 0 ||
                lowerUrl === 'about:blank') {
                return null;
              }
              hilog.info(DOMAIN, TAG, 'Blocked non-local wallpaper request');
              return this.blockedResponse();
            })
            .onPageBegin(() => {
              if (!this.isActive || this.appInBackground) {
                return;
              }
              this.armLoadTimeout();
              this.isLoading = true;
              this.isRetrying = false;
              this.hasError = false;
              this.errorMessage = '';
              hilog.info(DOMAIN, TAG, 'Web 页面开始加载');
            })
            .onPageEnd(() => {
              if (!this.isActive || this.appInBackground) {
                return;
              }
              this.clearLoadTimeout();
              this.isLoading = false;
              this.isRetrying = false;
              this.hasError = false;
              hilog.info(DOMAIN, TAG, 'Web 页面加载完成');
            })
            .onErrorReceive((event) => {
              if (!this.isActive || this.appInBackground) {
                return;
              }
              // 远程 CSS/图片等被沙箱主动拦截时会产生资源错误，但不应覆盖已可用的本地文档。
              if (!event.request.isMainFrame()) {
                return;
              }
              this.showLoadError('Web 壁纸加载失败');
              hilog.warn(DOMAIN, TAG, 'Web 主文档加载错误');
            })

          // 截取当前网页画面 → 构图 → 系统静态壁纸（网页交互本身不会进入系统壁纸）。
          if (!this.isLoading) {
            Column() {
              LiveConvertPanel({
                fileName: this.fileName,
                resourceSource: this.resourceSource,
                buttonEnabled: !this.appInBackground,
                suspended: this.appInBackground || !this.shown,
                converting: this.converting,
                capture: (): Promise<image.PixelMap | null> => this.captureWebView(),
                begin: (options: LiveConvertOptions): Promise<LiveClipPlan | null> => this.beginConvert(options),
                read: (index: number, seconds: number, plan: LiveClipPlan): Promise<ArrayBuffer | null> =>
                  this.readConvertFrame(index, seconds, plan),
                end: (): void => { this.endConvert(); },
              })
            }
            .width('100%').height('100%').justifyContent(FlexAlign.End).padding({ bottom: 20 + this.bottomRectHeight })
            .hitTestBehavior(HitTestMode.Transparent)
          }

          this.floatingBar()

          // 加载指示器
          if (this.isLoading) {
            Column() {
              LoadingProgress()
                .width(40)
                .height(40)
                .color(this.pal().tagText)
              Text(this.tr(this.isRetrying ? '正在重新加载 Web 壁纸…' : '正在加载 Web 壁纸…'))
                .fontSize(AppTheme.fontSize.body)
                .fontColor(this.pal().text3)
                .margin({ top: AppTheme.spacing.md })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .backgroundColor(this.pal().lockOverlay)
            .accessibilityText(this.tr(this.isRetrying ? '正在重新加载 Web 壁纸' : '正在加载 Web 壁纸'))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .onAreaChange((_old: Area, next: Area): void => {
          this.webAreaWidth = Number(next.width);
          this.webAreaHeight = Number(next.height);
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.immersive() ? '#000000' : this.pal().bg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .overlay(mistVeilLayer({ amount: this.mist.amount }))
    .attributeModifier(this.mist)
  }

  /** 雾散雾聚：旧页在下方化成雾，新页在上方由雾变清；返回时相反。 */
  pageTransition() {
    PageTransitionEnter({ type: RouteType.Push, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistInCurve() })
      .opacity(0)
      .onEnter((_type?: RouteType, progress?: number): void => { this.mistRoute.enter(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionEnter({ type: RouteType.Pop, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistInCurve() })
      .opacity(1)
      .onEnter((_type?: RouteType, progress?: number): void => { this.mistRoute.enter(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionExit({ type: RouteType.Push, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistOutCurve() })
      .opacity(1)
      .onExit((_type?: RouteType, progress?: number): void => { this.mistRoute.leave(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionExit({ type: RouteType.Pop, duration: LiquidMotion.duration(MIST_OUT_MS), curve: mistOutCurve() })
      .opacity(0)
      .onExit((_type?: RouteType, progress?: number): void => { this.mistRoute.leave(this.getUIContext(), this.mist, progress ?? 1); })
  }

  private immersive(): boolean { return this.previewApproved && !this.hasError; }

  private displayName(): string { return this.fileName.replace(/\.(html|htm|mpkg)$/i, ''); }

  /** 全屏预览的浮层顶栏：返回、标题与沙箱标记；空白处不拦截网页触摸。 */
  @Builder
  private floatingBar(): void {
    Row({ space: 10 }) {
      Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor(['rgba(255,255,255,0.94)']) }
        .type(ButtonType.Circle).width(42).height(42).backgroundColor('rgba(20,20,26,0.55)').backdropBlur(20)
        .accessibilityText(this.tr('返回')).onClick((): void => { this.leavePage(); })
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(12).fontColor(['rgba(255,255,255,0.7)'])
        Text(this.displayName()).fontSize(15).fontWeight(FontWeight.Medium).fontColor('rgba(255,255,255,0.94)').maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 260 })
      }
      .height(42).padding({ left: 14, right: 16 }).borderRadius(21).backgroundColor('rgba(20,20,26,0.55)').backdropBlur(20)
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`沙箱模式，来源：${wallpaperResourceSourceLabel(this.resourceSource)}，仅本地文件，远程请求已拦截`))
    }
    .position({ x: 16, y: this.topRectHeight + 8 })
  }

  // ==================== 安全横幅 ====================

  @Builder
  securityBanner(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.lock_fill'))
        .fontSize(12)
        .fontColor([this.pal().success])
      Text(this.tr(`沙箱模式 · 来源：${wallpaperResourceSourceLabel(this.resourceSource)} · 远程请求已拦截`))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().success)
        .margin({ left: 4 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(24)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(hexToRgba(this.pal().success, 0.08))
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`沙箱模式，来源：${wallpaperResourceSourceLabel(this.resourceSource)}，仅本地文件，远程请求已拦截`))
  }

  // ==================== 错误状态 ====================

  @Builder
  errorView(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(48)
        .fontColor([this.pal().danger])
        .margin({ bottom: AppTheme.spacing.md })
      Text(this.tr('无法加载 Web 壁纸'))
        .fontSize(AppTheme.fontSize.bodyLarge)
        .fontColor(this.pal().text2)
        .margin({ bottom: AppTheme.spacing.xs })
      Text(this.tr(this.errorMessage))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .maxLines(3)
        .textAlign(TextAlign.Center)
        .width('80%')

      if (this.canRetry()) {
        WpButton({
          label: '重试加载',
          kind: WpButtonKind.Primary,
          buttonHeight: AppTheme.btnMd,
          accessibilityLabel: '重试加载 Web 壁纸',
          onPress: () => {
            this.retryLoad();
          },
        })
          .width('78%')
          .margin({ top: AppTheme.spacing.lg })
      }

      WpButton({
        label: '返回',
        kind: WpButtonKind.Secondary,
        buttonHeight: AppTheme.btnMd,
        accessibilityLabel: '返回下载页',
        onPress: () => {
          this.leavePage();
        },
      })
        .width('78%')
        .margin({ top: this.canRetry() ? AppTheme.spacing.sm : AppTheme.spacing.lg })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /**
   * 重试本地 Web 壁纸加载。
   * 错误态下 Web 组件处于卸载状态，将 hasError 置为 false 后会重新挂载并自动加载 this.filePath；
   * 仅当 Web 仍在挂载态时才直接调用 webController.loadUrl。
   */
  private retryLoad(): void {
    if (!this.canRetry()) {
      return;
    }

    const wasError: boolean = this.hasError;
    this.isRetrying = true;
    this.isLoading = true;
    this.hasError = false;
    this.errorMessage = '';
    this.armLoadTimeout();

    if (wasError) {
      return;
    }

    try {
      this.webController.loadUrl(this.filePath);
    } catch (_error) {
      this.showLoadError('重试启动失败，请返回后重新打开壁纸');
      hilog.warn(DOMAIN, TAG, 'Web 重试启动失败');
    }
  }

  private showLoadError(message: string): void {
    if (!this.isActive) {
      return;
    }
    this.clearLoadTimeout();
    this.isRetrying = false;
    this.isLoading = false;
    this.hasError = true;
    this.errorMessage = message;
  }

  private canRetry(): boolean {
    return this.isActive && !this.isRetrying && this.isAllowedLocalHtml(this.filePath);
  }

  private armLoadTimeout(): void {
    this.clearLoadTimeout();
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (!this.isActive || !this.isLoading || this.hasError) {
        return;
      }
      this.showLoadError('加载超时，请检查本地 HTML 文件是否完整');
      hilog.warn(DOMAIN, TAG, 'Web 主文档加载超时');
    }, LOAD_TIMEOUT_MS);
  }

  private clearLoadTimeout(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
      this.loadTimer = -1;
    }
  }

  private leavePage(): void {
    if (!this.isActive) {
      return;
    }
    this.isActive = false;
    this.isRetrying = false;
    this.clearLoadTimeout();
    this.stopWebView();
    router.back();
  }

  private pauseWebExecution(): void {
    this.clearLoadTimeout();
    try {
      this.webController.onInactive();
    } catch (_error) {
      // Web 组件尚未关联控制器或已销毁时无需再次处理。
    }
  }

  private resumeWebExecution(): void {
    if (!this.previewApproved || !this.isActive || this.appInBackground || !this.pageVisible || this.hasError ||
      this.filePath.length === 0) {
      return;
    }
    try {
      this.webController.onActive();
    } catch (_error) {
      // Web 组件尚未关联控制器或已销毁时无需再次处理。
    }
    if (this.isLoading) {
      this.armLoadTimeout();
    }
  }

  private stopWebView(): void {
    try {
      this.webController.stop();
    } catch (_error) {
      // Web 组件尚未关联控制器或已销毁时无需再次处理。
    }
  }

  private isRemoteRequest(lowerUrl: string): boolean {
    return lowerUrl.indexOf('http://') === 0 || lowerUrl.indexOf('https://') === 0 ||
      lowerUrl.indexOf('ws://') === 0 || lowerUrl.indexOf('wss://') === 0;
  }

  private blockedResponse(): WebResourceResponse {
    const blockedResponse: WebResourceResponse = new WebResourceResponse();
    blockedResponse.setResponseCode(403);
    blockedResponse.setReasonMessage('Network disabled by wallpaper sandbox');
    blockedResponse.setResponseMimeType('text/plain');
    blockedResponse.setResponseEncoding('UTF-8');
    blockedResponse.setResponseData('Network access is disabled for local wallpaper preview.');
    blockedResponse.setResponseIsReady(true);
    return blockedResponse;
  }

  private normalizeLocalPath(path: string): string {
    let normalizedPath: string = path.trim();
    if (normalizedPath.toLowerCase().indexOf('file://') === 0) {
      normalizedPath = normalizedPath.substring('file://'.length);
    }
    try {
      return decodeURIComponent(normalizedPath).replace(/\/+/g, '/');
    } catch (_error) {
      return '';
    }
  }

  private resolveFilesDir(): string {
    try {
      const appFilesDir: string = getAppContext().filesDir.replace(/\/+$/, '');
      if (appFilesDir.length > 0) {
        return appFilesDir;
      }
    } catch (_error) {
      // 应用上下文未初始化时回退到组件上下文。
    }
    try {
      const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      return context.filesDir.replace(/\/+$/, '');
    } catch (_error) {
      return '';
    }
  }

  /** 将沙箱访问范围收窄到当前壁纸包根目录（或独立 HTML 的精确路径）。 */
  private lockAllowedScope(htmlPath: string): void {
    const filesDir: string = this.resolveFilesDir();
    if (filesDir.length === 0) {
      return;
    }
    const wallpaperRoot: string = `${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`;
    if (htmlPath.indexOf(wallpaperRoot) !== 0) {
      return;
    }
    const relative: string = htmlPath.substring(wallpaperRoot.length);
    const slashIndex: number = relative.indexOf('/');
    if (slashIndex > 0) {
      this.allowedPackageRoot = `${wallpaperRoot}${relative.substring(0, slashIndex + 1)}`;
      this.allowedExactFile = '';
    } else {
      this.allowedPackageRoot = '';
      this.allowedExactFile = htmlPath;
    }
  }

  /** 逐段检查 wallpapers 目录及目标路径，拒绝任意符号链接跳出沙箱。 */
  private hasNoSymlinkUnderRoot(wallpaperRoot: string, normalizedPath: string): boolean {
    const rootNoSlash: string = wallpaperRoot.replace(/\/+$/, '');
    const relative: string = normalizedPath.substring(wallpaperRoot.length);
    if (relative.length === 0) {
      return false;
    }
    try {
      if (fileIo.lstatSync(rootNoSlash).isSymbolicLink()) {
        return false;
      }
      const segments: string[] = relative.split('/');
      let current: string = rootNoSlash;
      for (let i: number = 0; i < segments.length; i++) {
        const segment: string = segments[i];
        if (segment.length === 0 || segment === '.' || segment === '..') {
          return false;
        }
        current = `${current}/${segment}`;
        if (fileIo.lstatSync(current).isSymbolicLink()) {
          return false;
        }
      }
      return true;
    } catch (_error) {
      return false;
    }
  }

  private isAllowedLocalFileUrl(url: string): boolean {
    let localPath: string = url.substring('file://'.length);
    const queryIndex: number = localPath.indexOf('?');
    if (queryIndex >= 0) {
      localPath = localPath.substring(0, queryIndex);
    }
    const fragmentIndex: number = localPath.indexOf('#');
    if (fragmentIndex >= 0) {
      localPath = localPath.substring(0, fragmentIndex);
    }
    return this.isAllowedLocalPath(localPath);
  }

  /**
   * 让作品自己的目录可以加载模块脚本和跨文件样式（file:// 默认会被跨域规则拦成黑屏）。
   * 范围只到这件作品的目录：其他作品、应用数据都不可读，远程请求仍由 onInterceptRequest 拦截。
   */
  private allowPackageModules(): void {
    const localPath: string = this.normalizeLocalPath(this.filePath);
    const root: string = `${this.resolveFilesDir()}/${LOCAL_WALLPAPER_DIRECTORY}/`;
    const name: string = localPath.indexOf(root) === 0 ? localPath.substring(root.length).split('/')[0] : '';
    // 单个 HTML 直接放在根目录时没有自己的目录，不放行。
    if (name.length === 0 || localPath === `${root}${name}`) { return; }
    try {
      this.webController.setPathAllowingUniversalAccess([`${root}${name}`]);
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, '无法放行作品目录内的模块脚本');
    }
  }

  private isAllowedLocalHtml(path: string): boolean {
    const normalizedPath: string = this.normalizeLocalPath(path);
    if (normalizedPath.length === 0 || normalizedPath.indexOf('?') >= 0 ||
      normalizedPath.indexOf('#') >= 0 || normalizedPath.indexOf('\\') >= 0 ||
      normalizedPath.indexOf('\u0000') >= 0 || !/\.html?$/i.test(normalizedPath)) {
      return false;
    }
    return this.isAllowedLocalPath(normalizedPath);
  }

  private isAllowedLocalPath(path: string): boolean {
    const normalizedPath: string = this.normalizeLocalPath(path);
    if (normalizedPath.length === 0 || normalizedPath.indexOf('..') >= 0 ||
      normalizedPath.indexOf('\\') >= 0 || normalizedPath.indexOf('\u0000') >= 0) {
      return false;
    }
    try {
      const filesDir: string = this.resolveFilesDir();
      if (filesDir.length === 0) {
        return false;
      }
      const wallpaperRoot: string = `${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`;
      if (normalizedPath.indexOf(wallpaperRoot) !== 0) {
        return false;
      }
      if (this.allowedPackageRoot.length > 0) {
        if (normalizedPath.indexOf(this.allowedPackageRoot) !== 0) {
          return false;
        }
      } else if (this.allowedExactFile.length > 0) {
        if (normalizedPath !== this.allowedExactFile) {
          return false;
        }
      }
      return this.hasNoSymlinkUnderRoot(wallpaperRoot, normalizedPath);
    } catch (_error) {
      return false;
    }
  }
}
