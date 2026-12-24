/**
 * DetailPage.ets — 壁纸详情页
 *
 * 展示预览图、元数据、标签, 提供 Steam deeplink 和本地导入入口。
 *
 * 路由参数:
 *   - workshopId: string (必需)
 *   - title: string (可选, 搜索页传递以避免 loading 闪烁)
 *   - previewUrl/author/fileSizeBytes/wallpaperType/resourceSource (可选, 用户库缓存回退)
 *
 * ArkTS strict mode: 禁止 any
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { BackendNeededSheet } from '../components/journey/BackendNeededSheet';
import { isBackendConfigured } from '../model/BackendDeploy';
import { journeySheetHeight, journeySheetWidth, SetupJourney } from '../components/journey/SetupJourney';
import { ActionTile, DownloadButton } from '../components/DownloadButton';
import { router, promptAction } from '@kit.ArkUI';
import { common, Want } from '@kit.AbilityKit';
import { fileUri, picker } from '@kit.CoreFileKit';
import { AppTheme, hexToRgba, Palette, paletteFor } from '../common/Theme';
import {
  WallpaperItemDetail,
  WallpaperItem,
  WallpaperResourceSource,
  WallpaperType,
  isValidWorkshopId,
  parseWallpaperResourceSource,
  parseWallpaperType,
  wallpaperResourceSourceLabel,
} from '../model/WallpaperItem';
import { ApiClient, getBackendBaseUrl, buildSteamCommunityUrl, buildSteamOfficialCommunityUrl } from '../services/ApiClient';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WpButton } from '../components/WpButton';
import { WpStateView } from '../components/WpStateView';
import { ToastSheet } from '../components/ToastSheet';
import {
  WpButtonKind,
  WpStateKind, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { classifyLocalWallpaperFile, importPickedWallpaper } from '../services/LocalWallpaperStore';
import { recordWorkshopView } from '../services/WorkshopHistoryService';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import {
  cancelWorkshopPackage,
  downloadWorkshopPackage,
  downloadWorkshopPreview,
  getCachedWorkshopPreviewPathById,
  getWorkshopPreviewCachePath,
  loadWorkshopDisplayPreview,
  discardWorkshopDisplayPreview,
  importPickedWorkshopPackage,
  queryActiveWorkshopDownloads,
  extractWorkshopPackage,
  queryCachedWorkshopPackages,
  WorkshopDownloadResult,
  WorkshopPackageCancelResult,
  WorkshopPackageDownloadActivity,
  WorkshopPackageExtractResult,
  WorkshopPackageRecord,
  WorkshopPackageDownloadResult,
} from '../services/WorkshopDownloadService';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0004;
/** 部署引导里“填入接口”的步骤序号。 */
const BACKEND_CONNECT_STEP: number = 4;
/** 弹窗停在说明页，尚未进入教程。 */
const BACKEND_GUIDE_INTRO: number = -2;
const BACKEND_INTRO_HEIGHT: number = 520;
const TAG = 'DetailPage';
const PACKAGE_CAPABILITY_TIMEOUT_MS: number = 3000;
/** 手机端底部固定操作栏的内容高度（主按钮 + 一行次要按钮 + 内边距），用于给滚动内容预留空间。 */
const DETAIL_ACTION_BAR_HEIGHT: number = 154;
/** 文件选择器关闭后给 Promise 回调一个短暂的回收窗口，避免取消动作留下永久 loading。 */
const FILE_PICKER_RETURN_GRACE_MS: number = 900;
/** 某些模拟器版本取消选择时不回调 Promise；保留一个较长的最终 watchdog。 */
const FILE_PICKER_WATCHDOG_MS: number = 30000;

interface PackageCapabilityResult {
  enabled: boolean;
  reportsAvailable?: boolean;
  hint: string;
}

/** 加载状态 */
enum DetailState {
  LOADING,
  LOADED,
  ERROR,
}

@Entry
@Component
struct DetailPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  /** 按当前沉浸态同步系统状态栏样式，使用单调序列防止旧异步调用覆盖。 */
  private applyImmersiveChrome(immersive: boolean): void {
    const chromeSequence: number = this.chromeSequence + 1;
    this.chromeSequence = chromeSequence;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    // 宽屏背景已按主题调淡，状态栏文字跟随主题；只有手机顶部大图需要浅色文字。
    const wide: boolean = this.currentBreakpoint === 'lg' || this.currentBreakpoint === 'xl';
    if (immersive && !wide) {
      setImmersivePageChrome(context, true).then((): void => {
        if (chromeSequence !== this.chromeSequence || !this.isActive || this.state !== DetailState.LOADED ||
          this.heroCovered) {
          restoreThemedChrome(context);
        }
      });
    } else {
      restoreThemedChrome(context);
    }
  }

  /** 路由参数: workshop ID */
  @State workshopId: string = '';
  /** 路由参数: 标题 (可选) */
  private fromWorkshopReference: boolean = false;
  @State initialTitle: string = '';
  /** 加载状态 */
  @State state: DetailState = DetailState.LOADING;
  /** 详情数据 */
  @State detail: WallpaperItemDetail = {
    workshopId: '',
    title: '',
    author: '',
    previewUrl: '',
    fileSizeBytes: 0,
    tags: [] as string[],
    score: 0.0,
    wallpaperType: WallpaperType.IMAGE,
    description: '',
    createdAt: '',
    updatedAt: '',
  };
  /** 错误消息 */
  @State errorMessage: string = '';
  /** 描述是否展开 */
  @State descExpanded: boolean = false;
  @State showNoticeSheet: boolean = false;
  @State noticeTitle: string = '提示';
  @State noticeMessage: string = '';
  @State isSavingPreview: boolean = false;
  @State isPreviewCached: boolean = false;
  @State isDownloadingPackage: boolean = false;
  @State isImportingFile: boolean = false;
  @State packageProgress: number = 0;
  @State isPackageCached: boolean = false;
  @State isPackageDownloadEnabled: boolean = false;
  @State reportsAvailable: boolean = false;
  @State submittingReport: boolean = false;
  @State packageCapabilityHint: string = '';
  @State private isImportingPackage: boolean = false;
  @State private showBackendNeeded: boolean = false;
  @State private backendGuideStep: number = -2;
  @State private pageWidth: number = 0;
  @State private pageHeight: number = 0;
  /** 部署引导写入新地址后，返回本页即重新读取下载能力。 */
  @StorageProp('apiBaseUrl') @Watch('onBackendChange') private backendAddress: string = '';
  @State isPackageCapabilityLoading: boolean = false;
  @State activePackageActivity: WorkshopPackageDownloadActivity | null = null;
  @State isCancellingPackage: boolean = false;
  @StorageLink('localWallpaperDataVersion') @Watch('onLocalWallpaperDataVersionChange')
  localWallpaperDataVersion: number = 0;
  @StorageLink('workshopDownloadActivityVersion') @Watch('onWorkshopDownloadActivityVersionChange')
  workshopDownloadActivityVersion: number = 0;
  @StorageLink('workshopPackageCacheVersion') @Watch('onWorkshopPackageCacheVersionChange')
  workshopPackageCacheVersion: number = 0;
  @State previewScale: number = 1;
  @State previewFailed: boolean = false;
  @State cachedPreviewPath: string = '';
  @State displayPreviewPath: string = '';
  @State proxyPreviewRetrying: boolean = false;
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private detailLoadSequence: number = 0;
  private fileOperationSequence: number = 0;
  private chromeSequence: number = 0;
  /** 手机端滚动容器；滚过顶部大图后切换状态栏样式。 */
  private detailScroller: Scroller = new Scroller();
  /** 顶部大图的实际高度（vp），由 onAreaChange 记录。 */
  private heroHeight: number = 0;
  /** 内容是否已经滚过大图：为 true 时顶部显示主题色状态栏背景并恢复主题状态栏图标。 */
  @State heroCovered: boolean = false;
  private packageCapabilitySequence: number = 0;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** 系统文件选择器切出应用时保留导入操作，不能被普通后台失效化。 */
  private filePickerOpen: boolean = false;
  private filePickerRecoveryTimer: number = -1;
  private filePickerWatchdogTimer: number = -1;
  private previewPinchStartScale: number = 1;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  private clearFilePickerTimers(): void {
    if (this.filePickerRecoveryTimer !== -1) {
      clearTimeout(this.filePickerRecoveryTimer);
      this.filePickerRecoveryTimer = -1;
    }
    if (this.filePickerWatchdogTimer !== -1) {
      clearTimeout(this.filePickerWatchdogTimer);
      this.filePickerWatchdogTimer = -1;
    }
  }

  /**
   * 系统选择器关闭后，给 DocumentViewPicker 的 Promise 留出回调时间。
   * 若仍没有回调，说明取消动作没有被当前模拟器版本送回应用，释放 UI 锁。
   */
  private scheduleFilePickerRecovery(operationSequence: number): void {
    if (!this.isActive || !this.filePickerOpen || this.appInBackground ||
      operationSequence !== this.fileOperationSequence) {
      return;
    }
    if (this.filePickerRecoveryTimer !== -1) {
      clearTimeout(this.filePickerRecoveryTimer);
    }
    this.filePickerRecoveryTimer = setTimeout((): void => {
      this.filePickerRecoveryTimer = -1;
      if (!this.isActive || this.appInBackground || !this.filePickerOpen ||
        operationSequence !== this.fileOperationSequence) {
        return;
      }
      this.filePickerOpen = false;
      this.isImportingFile = false;
      this.fileOperationSequence += 1;
    }, FILE_PICKER_RETURN_GRACE_MS);
  }

  /** 最终兜底只在应用已回到前台时释放状态，不在选择器仍可见时打断用户。 */
  private scheduleFilePickerWatchdog(operationSequence: number): void {
    if (this.filePickerWatchdogTimer !== -1) {
      clearTimeout(this.filePickerWatchdogTimer);
    }
    this.filePickerWatchdogTimer = setTimeout((): void => {
      this.filePickerWatchdogTimer = -1;
      if (!this.isActive || !this.filePickerOpen || operationSequence !== this.fileOperationSequence) {
        return;
      }
      if (this.appInBackground) {
        this.scheduleFilePickerWatchdog(operationSequence);
        return;
      }
      this.filePickerOpen = false;
      this.isImportingFile = false;
      this.fileOperationSequence += 1;
    }, FILE_PICKER_WATCHDOG_MS);
  }

  /**
   * 切到后台只记录暂停状态：提示框、进行中的下载/导入/保存和详情内容都保持原样，
   * 操作在后台完成后结果直接写回；回到前台时只同步下载状态，不重新加载页面。
   */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      this.backgroundPaused = true;
      return;
    }
    if (!this.backgroundPaused || this.workshopId.length === 0) {
      if (this.filePickerOpen) {
        this.scheduleFilePickerRecovery(this.fileOperationSequence);
      }
      return;
    }
    this.backgroundPaused = false;
    this.refreshPackageActivity();
    if (this.filePickerOpen) {
      this.scheduleFilePickerRecovery(this.fileOperationSequence);
      return;
    }
    // 只有上次加载失败时才重新加载；已经显示的详情保持不动。
    if (this.state === DetailState.ERROR) {
      this.state = DetailState.LOADING;
      this.loadDetail();
    }
  }

  /** 详情页与下载页共享原始 Workshop 包的活动状态。 */
  private onWorkshopDownloadActivityVersionChange(): void {
    if (this.isActive && !this.appInBackground) {
      this.refreshPackageActivity();
    }
  }

  /** 下载页删除/导入本地壁纸后，详情页必须重新确认预览副本是否仍存在。 */
  private onLocalWallpaperDataVersionChange(): void {
    if (this.isActive && !this.appInBackground && this.detail.workshopId.length > 0) {
      this.refreshPreviewCacheState(this.detail, this.detailLoadSequence);
    }
  }

  /** 原始包在其它页面被删除或清理后，详情页不能继续显示旧的已保存状态。 */
  private onWorkshopPackageCacheVersionChange(): void {
    if (this.isActive && !this.appInBackground && this.workshopId.length > 0) {
      this.loadPackageCapability();
    }
  }

  /**
   * 详情页可能被路由复用；进入新 Workshop 前必须清空上一条内容的所有可见状态。
   * 同时推进异步序列，阻止旧详情、预览缓存和原始包能力查询回写到新页面。
   */
  private resetRouteState(): void {
    this.detailLoadSequence += 1;
    this.fileOperationSequence += 1;
    this.packageCapabilitySequence += 1;
    this.workshopId = '';
    this.fromWorkshopReference = false;
    this.initialTitle = '';
    this.state = DetailState.LOADING;
    this.detail = {
      workshopId: '',
      title: '',
      author: '',
      previewUrl: '',
      fileSizeBytes: 0,
      tags: [] as string[],
      score: 0.0,
      wallpaperType: WallpaperType.IMAGE,
      resourceSource: WallpaperResourceSource.PUBLIC_PREVIEW,
      description: '',
      createdAt: '',
      updatedAt: '',
    };
    this.errorMessage = '';
    this.descExpanded = false;
    this.showNoticeSheet = false;
    this.reportsAvailable = false;
    this.submittingReport = false;
    this.noticeTitle = '提示';
    this.noticeMessage = '';
    this.isSavingPreview = false;
    this.isPreviewCached = false;
    this.isDownloadingPackage = false;
    this.isImportingFile = false;
    this.filePickerOpen = false;
    this.packageProgress = 0;
    this.isPackageCached = false;
    this.isPackageDownloadEnabled = false;
    this.packageCapabilityHint = '';
    this.isPackageCapabilityLoading = false;
    this.activePackageActivity = null;
    this.isCancellingPackage = false;
    this.clearFilePickerTimers();
    this.previewScale = 1;
    this.previewFailed = false;
    this.cachedPreviewPath = '';
    this.displayPreviewPath = '';
    this.proxyPreviewRetrying = false;
    this.heroHeight = 0;
    this.heroCovered = false;
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.backgroundPaused = this.appInBackground;
    this.resetRouteState();
    // 加载态与错误态使用主题底色，保持主题状态栏；进入 LOADED 沉浸大图后再切换浅色图标。
    this.applyImmersiveChrome(false);
    // 读取路由参数
    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    if (params !== null) {
      this.workshopId = (params['workshopId'] as string) ?? '';
      this.fromWorkshopReference = params['fromWorkshopReference'] === true;
      const passedTitle: string = (params['title'] as string) ?? '';
      const passedAuthor: string = typeof params['author'] === 'string' ? params['author'] as string : '';
      const passedPreviewUrl: string = typeof params['previewUrl'] === 'string' ? params['previewUrl'] as string : '';
      const passedFileSize: number = Number(params['fileSizeBytes'] ?? 0);
      const passedScore: number = Number(params['score'] ?? 0);
      const hasPassedWallpaperType: boolean = typeof params['wallpaperType'] === 'string';
      const passedWallpaperType: WallpaperType = hasPassedWallpaperType
        ? parseWallpaperType(params['wallpaperType'] as string)
        : WallpaperType.IMAGE;
      const passedResourceSource: WallpaperResourceSource = typeof params['resourceSource'] === 'string'
        ? parseWallpaperResourceSource(params['resourceSource'] as string)
        : WallpaperResourceSource.PUBLIC_PREVIEW;
      if (passedTitle.length > 0) {
        this.initialTitle = passedTitle;
      }
      this.detail = {
        workshopId: this.workshopId,
        title: passedTitle,
        author: passedAuthor,
        previewUrl: passedPreviewUrl,
        fileSizeBytes: Number.isFinite(passedFileSize) && passedFileSize >= 0 ? passedFileSize : 0,
        tags: [] as string[],
        score: Number.isFinite(passedScore) ? passedScore : 0,
        wallpaperType: passedWallpaperType,
        resourceSource: passedResourceSource,
        description: '',
        createdAt: '',
        updatedAt: '',
      };
    }

    hilog.info(DOMAIN, TAG, 'DetailPage opened');

    if (this.workshopId.length > 0) {
      this.loadDetail();
    } else {
      this.state = DetailState.ERROR;
      this.errorMessage = '缺少 workshop_id 参数';
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.backgroundPaused = false;
    this.previewScale = 1;
    this.previewFailed = false;
    this.cachedPreviewPath = '';
    this.heroCovered = false;
    this.chromeSequence += 1;
    this.packageCapabilitySequence += 1;
    this.isPackageCapabilityLoading = false;
    this.isPackageDownloadEnabled = false;
    this.activePackageActivity = null;
    this.isCancellingPackage = false;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    restoreThemedChrome(context);
    this.detailLoadSequence += 1;
    this.fileOperationSequence += 1;
    this.isSavingPreview = false;
    this.isDownloadingPackage = false;
    this.isImportingFile = false;
    this.clearFilePickerTimers();
    this.filePickerOpen = false;
  }

  build() {
    Stack() {
      // 同一节点只能绑定一个半模态，页面节点已用于提示，这里单独挂载。
      Column().width(0).height(0)
        .bindSheet($$this.showBackendNeeded, this.backendNeededContent(), {
          // 说明页用小窗，进入教程后展开。
          height: this.backendGuideStep === BACKEND_GUIDE_INTRO ? BACKEND_INTRO_HEIGHT : journeySheetHeight(this.currentBreakpoint, this.pageHeight),
          width: this.backendGuideStep === BACKEND_GUIDE_INTRO && this.currentBreakpoint !== 'sm' ? 560 : journeySheetWidth(this.currentBreakpoint, this.pageWidth),
          dragBar: this.currentBreakpoint === 'sm', showClose: false, backgroundColor: this.pal().bg,
          preferType: this.currentBreakpoint === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
        })
      if (this.state === DetailState.LOADING) {
        this.loadingView()
      } else if (this.state === DetailState.ERROR) {
        this.errorView()
      } else {
        if (this.currentBreakpoint === 'lg' || this.currentBreakpoint === 'xl') {
          this.wideLoadedView()
        } else {
          this.immersiveLoadedView()
        }
      }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_old: Area, next: Area): void => { this.pageWidth = Number(next.width); this.pageHeight = Number(next.height); })
    .backgroundColor(this.pal().bg)
    .bindSheet($$this.showNoticeSheet, this.noticeSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.4)',
      onDisappear: () => {
        this.showNoticeSheet = false;
      },
    })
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

  // ==================== 沉浸式详情布局 ====================

  @Builder
  previewBackdrop(): void {
    if (this.previewSource().length > 0 && !this.previewFailed) {
      Image(this.previewSource())
        .width('100%')
        .height('100%')
        // 完整显示画面；很多 Workshop 预览只有 160px，开启高质量插值减轻放大后的马赛克。
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
        .alt('Workshop 详情预览图')
        .onError(() => {
          if (!this.isActive) {
            return;
          }
          if (this.displayPreviewPath.length > 0 && this.cachedPreviewPath.length === 0) {
            discardWorkshopDisplayPreview(this.displayPreviewPath);
            this.displayPreviewPath = '';
            this.previewFailed = true;
            return;
          }
          if (this.cachedPreviewPath.length > 0) {
            this.cachedPreviewPath = '';
            this.isPreviewCached = false;
          }
          this.previewFailed = true;
          this.retryPreviewThroughAppProxy(this.detail, this.detailLoadSequence);
        })
        .scale({ x: this.previewScale, y: this.previewScale })
        .gesture(
          GestureGroup(
            GestureMode.Parallel,
            PinchGesture({ fingers: 2, distance: 5 })
              .onActionStart(() => {
                this.previewPinchStartScale = this.previewScale;
              })
              .onActionUpdate((event: GestureEvent) => {
                if (this.isActive) {
                  this.previewScale = this.clampPreviewScale(
                    this.previewPinchStartScale * event.scale,
                  );
                }
              })
              .onActionEnd(() => {
                if (this.previewScale < 1.05) {
                  this.previewScale = 1;
                }
              }),
            TapGesture({ count: 2 })
              .onAction(() => {
                if (this.isActive) {
                  this.previewScale = this.previewScale > 1.1 ? 1 : 2;
                }
              }),
          )
        )
    } else {
      Column() {
        if (this.previewFailed) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
            .fontSize(46)
            .fontColor([this.pal().text3])
        } else {
          Image($r('app.media.icon_image'))
            .width(64)
            .height(64)
            .fillColor(this.pal().text3)
        }
        if (this.proxyPreviewRetrying) {
          Text(this.tr('正在通过应用内加速获取预览'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: AppTheme.spacing.sm })
        } else if (this.previewFailed) {
          Text(this.tr('预览图暂不可用'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: AppTheme.spacing.sm })
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.pal().surface)
      .accessibilityText(this.tr(this.proxyPreviewRetrying
        ? '正在通过应用内加速获取 Workshop 详情预览图'
        : (this.previewFailed ? 'Workshop 详情预览图暂不可用' : '暂无 Workshop 详情预览图')))
    }
  }

  @Builder
  backButton(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.chevron_left'))
        .fontSize(22)
        .fontColor([this.pal().overlayText])
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.28)')
    .border({ width: 1, color: 'rgba(255,255,255,0.22)', style: BorderStyle.Solid })
    .margin({ top: this.topRectHeight + AppTheme.spacing.md, left: AppTheme.spacing.md })
    .accessibilityText(this.tr('返回'))
    .onClick(() => router.back())
  }

  /** 加载态和错误态使用主题底色，返回按钮随主题切换对比色。 */
  @Builder
  themedBackButton(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.chevron_left'))
        .fontSize(22)
        .fontColor([this.pal().text])
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.pal().surfaceSolid)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ top: this.topRectHeight + AppTheme.spacing.md, left: AppTheme.spacing.md })
    .accessibilityText(this.tr('返回'))
    .onClick(() => router.back())
  }

  @Builder
  immersiveLoadedView(): void {
    // 手机端：顶部 1:1 预览大图 + 主题底色上的信息区 + 底部固定操作栏。
    // 文字不再直接压在预览图上，低分辨率预览也不会被拉伸铺满整屏。
    Stack({ alignContent: Alignment.TopStart }) {
      Stack({ alignContent: Alignment.Bottom }) {
        Scroll(this.detailScroller) {
          Column() {
            this.heroPreview()
            this.metadataSection(false)
            this.descriptionSection(false)
            // 卡片放进左右留白的容器：ArkUI 中“宽度 100% + 外边距”会溢出屏幕右侧。
            Column() {
              this.capabilityHintCard()
            }
            .width('100%')
            .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md })
            // 为底部固定操作栏和系统导航条预留滚动空间。
            Column().height(DETAIL_ACTION_BAR_HEIGHT + this.bottomRectHeight + AppTheme.spacing.lg)
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onDidScroll((): void => {
          this.onDetailScroll();
        })

        this.bottomActionBar()
      }
      .width('100%')
      .height('100%')

      // 滚过大图后淡入的主题色状态栏背景，保证状态栏图标始终可读。
      Column()
        .width('100%')
        .height(this.topRectHeight)
        .backgroundColor(hexToRgba(this.pal().bg, 0.92))
        .backdropBlur(24)
        .opacity(this.heroCovered ? 1 : 0)
        .animation({ duration: 180, curve: Curve.EaseOut })
        .hitTestBehavior(HitTestMode.None)

      this.backButton()
    }
    .width('100%')
    .height('100%')
  }

  /** 滚动越过大图底部（减去状态栏高度）时切换状态栏背景和图标颜色。 */
  private onDetailScroll(): void {
    if (!this.isActive || this.state !== DetailState.LOADED || this.heroHeight <= 0) {
      return;
    }
    const offset: number = this.detailScroller.currentOffset().yOffset;
    const covered: boolean = offset > this.heroHeight - this.topRectHeight - 24;
    if (covered === this.heroCovered) {
      return;
    }
    this.heroCovered = covered;
    const chromeSequence: number = this.chromeSequence + 1;
    this.chromeSequence = chromeSequence;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    if (covered) {
      restoreThemedChrome(context);
    } else {
      setImmersivePageChrome(context, true).then((): void => {
        if (chromeSequence !== this.chromeSequence || !this.isActive || this.heroCovered) {
          restoreThemedChrome(context);
        }
      });
    }
  }

  @Builder
  heroPreview(): void {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.previewSource().length > 0 && !this.previewFailed) {
        // 背景层：同一张图铺满后模糊，填充完整画面周围的空白，不拦截缩放手势。
        Image(this.previewSource())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(40)
          .scale({ x: 1.2, y: 1.2 })
          .opacity(0.85)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      this.previewBackdrop()
      // 底部渐变过渡到页面底色，让大图和信息区自然衔接。
      Column()
        .width('100%')
        .height(88)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[this.clearPageBgColor(), 0], [this.pal().bg, 1]],
        })
        .hitTestBehavior(HitTestMode.None)
      // 顶部遮罩：保证状态栏白色图标和返回按钮在浅色预览上也清楚可见。
      Column()
        .width('100%')
        .height(this.topRectHeight + 96)
        .position({ x: 0, y: 0 })
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['rgba(0,0,0,0.55)', 0], ['rgba(0,0,0,0.22)', 0.55], ['rgba(0,0,0,0)', 1]],
        })
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .aspectRatio(1)
    .clip(true)
    // 图片到达前显示柔和的深色渐变，状态栏与返回按钮仍然清楚。
    .linearGradient({ angle: 160, colors: [['#46536B', 0], ['#2B3346', 1]] })
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      this.heroHeight = Number(newArea.height);
    })
  }

  /** 与页面底色相同但完全透明，避免渐变中间出现灰带。 */
  private clearPageBgColor(): string {
    return hexToRgba(this.pal().bg, 0);
  }

  @Builder
  capabilityHintCard(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.info_circle'))
        .fontSize(16)
        .fontColor([this.pal().text3])
        .margin({ top: 1 })
      Text(this.tr(this.typeCapabilityHint()))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .lineHeight(18)
        .layoutWeight(1)
        .margin({ left: AppTheme.spacing.sm })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding(AppTheme.spacing.md)
    .backgroundColor(this.pal().surface)
    .borderRadius(AppTheme.radius.lg)
    .margin({ top: AppTheme.spacing.md })
    .accessibilityGroup(true)
  }

  /** 手机端固定在底部的操作区，与宽屏右栏共用同一组操作。 */
  @Builder
  bottomActionBar(): void {
    Column() {
      this.actionDeck()
    }
    .width('100%')
    .padding({
      left: AppTheme.spacing.md,
      right: AppTheme.spacing.md,
      top: 12,
      bottom: this.bottomRectHeight + 12,
    })
    .backgroundColor(hexToRgba(this.pal().bg, 0.86))
    .backdropBlur(28)
    .border({ width: { top: 0.5 }, color: this.pal().divider, style: BorderStyle.Solid })
  }

  /** 主操作是获取原件（按钮自身显示进度），保存预览、导入文件和官方页面为次要操作。 */
  @Builder
  actionDeck(): void {
    Column({ space: 10 }) {
      if (this.errorMessage.length > 0) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.info_circle_fill')).fontSize(16).fontColor([this.pal().danger])
          Text(this.tr(this.errorMessage)).fontSize(AppTheme.fontSize.caption).fontColor(this.pal().text2).layoutWeight(1)
        }
        .width('100%').padding(10).borderRadius(14).backgroundColor(this.pal().surface)
        .accessibilityGroup(true)
        .accessibilityText(this.tr(this.errorMessage))
      }
      Row({ space: 10 }) {
        Column() {
          DownloadButton({
            label: this.packageButtonLabel(),
            detail: this.packageDetail(),
            progress: this.packageFraction(),
            busy: this.isDownloadingPackage || this.isImportingPackage || this.activePackageActivity !== null,
            isEnabled: this.packageButtonEnabled(),
            onPress: (): void => { this.onPackageButtonPress(); },
          })
        }.layoutWeight(1)
        if (this.activePackageActivity !== null && this.activePackageActivity.phase !== 'saving' &&
          this.activePackageActivity.phase !== 'cancelling') {
          Button() { SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([this.pal().danger]) }
            .type(ButtonType.Circle).width(56).height(56).backgroundColor(hexToRgba(this.pal().danger, 0.12))
            .enabled(!this.isCancellingPackage && !this.isPackageCapabilityLoading)
            .accessibilityText(this.tr(this.isCancellingPackage ? '正在提交原始资源下载取消请求' : '取消原始资源下载'))
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.6, y: 0.6 })).animation({ duration: 220 }))
            .onClick((): void => { this.cancelActivePackage(); })
        }
      }.width('100%')
      Row({ space: 10 }) {
        Column() {
          ActionTile({ icon: $r('sys.symbol.picture_fill'), label: this.isPreviewCached ? '查看已存预览' : this.isSavingPreview ? '保存中…' : '保存预览',
            spoken: this.previewButtonLabel(), isEnabled: this.previewButtonEnabled(), onPress: (): void => { this.onPreviewButtonPress(); } })
        }.layoutWeight(1)
        Column() {
          ActionTile({ icon: $r('sys.symbol.folder_fill'), label: this.isImportingFile ? '导入中…' : '导入文件', spoken: '导入本地文件',
            isEnabled: !this.isImportingFile && !this.isSavingPreview && !this.isDownloadingPackage, onPress: (): void => { this.openFilePicker(); } })
        }.layoutWeight(1)
        Column() {
          ActionTile({ icon: $r('sys.symbol.gamecontroller_fill'), label: 'Steam 页面', spoken: '打开 Steam 官方页面', onPress: (): void => { this.openSteamLink(); } })
        }.layoutWeight(1)
      }.width('100%')
    }.width('100%')
  }

  private packageFraction(): number {
    const value: number = this.isImportingPackage ? 100 : this.activePackageActivity !== null ? this.activePackageActivity.progress : this.isDownloadingPackage ? this.packageProgress : 0;
    return Math.max(0, Math.min(1, value / 100));
  }

  private packageDetail(): string {
    if (this.isDownloadingPackage || this.isImportingPackage || this.activePackageActivity !== null || this.isPackageCapabilityLoading) { return ''; }
    if (this.isPackageCached) { return '已在本地库'; }
    if (!isBackendConfigured(this.backendAddress)) { return '需要自己的后端'; }
    return this.isPackageDownloadEnabled && this.detail.fileSizeBytes > 0 ? this.formatFileSize() : '';
  }

  /** 宽屏：预览图放大模糊铺满整页，左侧是浮起的完整画面，右侧为信息与操作卡片。 */
  @Builder
  wideLoadedView(): void {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.previewSource().length > 0 && !this.previewFailed) {
        Image(this.previewSource()).width('100%').height('100%').objectFit(ImageFit.Cover).blur(70)
          .scale({ x: 1.2, y: 1.2 }).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
      }
      Column().width('100%').height('100%').backgroundColor(hexToRgba(this.pal().bg, this.currentTheme === 'dark' ? 0.55 : 0.62)).hitTestBehavior(HitTestMode.None)
      Row({ space: 36 }) {
        Column() {
          Stack() {
            // 非方形画面的空余部分用同一张图模糊填充。
            if (this.previewSource().length > 0 && !this.previewFailed) {
              Image(this.previewSource()).width('100%').height('100%').objectFit(ImageFit.Cover).blur(40).scale({ x: 1.2, y: 1.2 })
                .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
            }
            this.previewBackdrop()
          }
            .width('100%').constraintSize({ maxHeight: '100%' }).aspectRatio(1).borderRadius(28).clip(true)
            .shadow({ radius: 48, color: 'rgba(0,0,0,0.35)', offsetY: 18 })
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.94, y: 0.94 })).animation({ duration: 420, curve: Curve.FastOutSlowIn }))
        }.layoutWeight(1.15).height('100%').justifyContent(FlexAlign.Center)
        Column() {
          Scroll() {
            Column() {
              this.metadataSection(false)
              this.descriptionSection(false)
              Column() { this.capabilityHintCard() }.width('100%').padding({ left: AppTheme.spacing.lg, right: AppTheme.spacing.lg })
            }
            .width('100%').padding({ top: 12, bottom: 16 })
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .align(Alignment.Top)

          Column() { this.actionDeck() }.width('100%').padding({ left: 20, right: 20, top: 14, bottom: 20 })
        }
        .layoutWeight(1)
        .height('100%')
        .borderRadius(28)
        .clip(true)
        .backgroundColor(hexToRgba(this.pal().bg, 0.78))
        .backdropBlur(40)
        .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 84, right: 32, top: this.topRectHeight + 20, bottom: this.bottomRectHeight + 28 })
      this.themedBackButton()
    }
    .width('100%')
    .height('100%')
  }

  // ==================== 元数据 ====================

  @Builder
  metadataSection(immersive: boolean): void {
    Column() {
      // 标题（用户原创内容不经界面词典翻译）
      Text(this.detail.title)
        .fontSize(22)
        .lineHeight(30)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.overlayAwareTextColor(immersive, 1))
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: AppTheme.spacing.sm, bottom: AppTheme.spacing.xs })

      // 作者 + 评分
      Row() {
        if (this.detail.author.length > 0) {
          Text(`${this.tr('作者 · ')}${this.detail.author}`)
            .fontSize(AppTheme.fontSize.body)
            .fontColor(this.overlayAwareTextColor(immersive, 2))
        }

        if (this.detail.score > 0) {
          Row() {
            Image($r('app.media.icon_favorite'))
              .width(14)
              .height(14)
              .fillColor(this.pal().score)
              .margin({ left: AppTheme.spacing.md })
            Text(this.detail.score.toFixed(2))
              .fontSize(AppTheme.fontSize.body)
              .fontColor(this.pal().score)
              .fontWeight(FontWeight.Medium)
              .margin({ left: 4 })
          }
        }
      }
      .width('100%')

      // 类型 + 文件大小
      Row() {
        Text(this.tr(this.getTypeLabel()))
          .fontSize(AppTheme.fontSize.caption)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onPrimary)
          .padding({ left: 10, right: 10, top: 3, bottom: 3 })
          .backgroundColor(this.getTypeColor())
          .borderRadius(AppTheme.radius.full)

        if (this.detail.fileSizeBytes > 0) {
          Text(this.formatFileSize())
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.overlayAwareTextColor(immersive, 3))
            .margin({ left: AppTheme.spacing.sm })
        }

        Text(this.tr(wallpaperResourceSourceLabel(this.detail.resourceSource ?? WallpaperResourceSource.PUBLIC_PREVIEW)))
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.overlayAwareTextColor(immersive, 3))
          .margin({ left: AppTheme.spacing.sm })
      }
      .width('100%')
      .margin({ top: AppTheme.spacing.sm })

      if (this.reportsAvailable) {
        Button(this.tr('举报此作品'), { type: ButtonType.Normal })
          .padding(0)
          .alignSelf(ItemAlign.Start)
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.pal().primary)
          .backgroundColor(Color.Transparent)
          .constraintSize({ minHeight: 44 })
          .enabled(!this.submittingReport)
          .onClick((): void => { this.reportWorkshopItem(); })
      }

      // 标签
      if (this.detail.tags.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.detail.tags.slice(0, 8), (tag: string) => {
            Text(tag)
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.tagTextColor(immersive))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .backgroundColor(this.tagBackgroundColor(immersive))
              .borderRadius(AppTheme.radius.full)
              .margin({ right: AppTheme.spacing.xs, top: AppTheme.spacing.xs })
          }, (tag: string, index: number): string => `${index}_${tag}`)
        }
        .width('100%')
        .margin({ top: AppTheme.spacing.sm })
      }

      if (buildSteamCommunityUrl('/') !== buildSteamOfficialCommunityUrl('/')) {
        WpButton({
          label: '在当前浏览源查看',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: () => { this.openSteamLink(true); },
        })
        .margin({ top: AppTheme.spacing.sm })
      }

      // 发布时间
      if (this.detail.createdAt.length > 0) {
        Text(`${this.tr('发布: ')}${this.detail.createdAt.split('T')[0]}`)
          .width('100%')
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.overlayAwareTextColor(immersive, 3))
          .margin({ top: AppTheme.spacing.sm })
      }
    }
    .width('100%')
    .padding({ left: AppTheme.spacing.lg, right: AppTheme.spacing.lg })
  }

  // ==================== 描述 ====================

  @Builder
  descriptionSection(immersive: boolean): void {
    if (this.detail.description.length > 0) {
      Column() {
        Row() {
          Text(this.tr('描述'))
            .fontSize(AppTheme.fontSize.bodyLarge)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.overlayAwareTextColor(immersive, 1))
          Blank()
          Row() {
            Text(this.tr(this.descExpanded ? '收起' : '展开'))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.tagTextColor(immersive))
          }
            .height(44)
            .padding({ left: 12, right: 12 })
            .justifyContent(FlexAlign.Center)
            .accessibilityText(this.tr(this.descExpanded ? '收起详情描述' : '展开详情描述'))
            .onClick(() => {
              this.descExpanded = !this.descExpanded;
            })
        }
        .width('100%')
        .margin({ bottom: AppTheme.spacing.sm })

        Text(this.detail.description)
          .fontSize(AppTheme.fontSize.body)
          .fontColor(this.overlayAwareTextColor(immersive, 2))
          .maxLines(this.descExpanded ? 100 : 4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
      .padding({
        left: AppTheme.spacing.lg,
        right: AppTheme.spacing.lg,
        top: AppTheme.spacing.md,
      })
    }
  }

  // ==================== 操作按钮 ====================

  /**
   * 手机端说明卡片：原始资源状态已经在“原始资源”卡片里展示，这里只说明该类型的系统壁纸边界，
   * 避免同一句后端提示出现两次。
   */
  /** 下载后能做什么；后端已填写却不能用时，改为说明后端的问题。 */
  private typeCapabilityHint(): string {
    if (this.packageCapabilityHint.length > 0 && !this.isPackageCached && !this.isPackageDownloadEnabled && isBackendConfigured(this.backendAddress)) {
      return this.packageCapabilityHint;
    }
    switch (this.detail.wallpaperType) {
      case WallpaperType.VIDEO:
        return '下载后可在应用内播放，并制作成动态照片设为壁纸。公开预览图可直接保存。';
      case WallpaperType.WEB:
        return '下载后可在应用内互动，并转为视频或动态照片设为壁纸。公开预览图可直接保存。';
      case WallpaperType.SCENE:
        return '下载后可在应用内播放，并转为视频或动态照片设为壁纸。公开预览图可直接保存。';
      case WallpaperType.AUDIO:
        return '下载后可播放和转换。应用听不到其他应用的声音，律动用模拟节奏代替。';
      case WallpaperType.IMAGE:
        return '公开预览图可直接保存；下载原件后可设为静态壁纸。';
      default:
        return '公开预览图可直接保存；下载原件后会自动识别类型。';
    }
  }

  /** 原始资源按钮文案：手机端状态卡片与宽屏操作区共用。 */
  private packageButtonLabel(): string {
    return this.isDownloadingPackage
      ? `获取原始资源 ${this.packageProgress}%`
      : this.isImportingPackage
        ? '正在加入本地库…'
      : this.isPackageCached
        ? '已保存 · 查看下载'
        : this.activePackageActivity !== null
          ? (this.activePackageActivity.phase === 'cancelling'
            ? '正在取消 · 查看下载'
            : `原始资源下载中 ${this.activePackageActivity.progress}%`)
          : this.isPackageCapabilityLoading
            ? '检查原始资源能力…'
            : this.isPackageDownloadEnabled || !isBackendConfigured(getBackendBaseUrl())
              ? '获取原始资源'
              : '重新检查原始资源能力';
  }

  private packageButtonEnabled(): boolean {
    return !this.isDownloadingPackage && !this.isImportingPackage && !this.isSavingPreview && !this.isImportingFile &&
      !this.isPackageCapabilityLoading &&
      (this.activePackageActivity === null || this.activePackageActivity.phase !== 'cancelling');
  }

  private onPackageButtonPress(): void {
    if (this.isPackageCached) {
      this.openCachedPackage();
    } else if (this.activePackageActivity !== null) {
      this.openDownloadsTab();
    } else if (this.isPackageDownloadEnabled) {
      this.downloadOriginalPackage();
    } else if (!isBackendConfigured(getBackendBaseUrl())) {
      this.backendGuideStep = BACKEND_GUIDE_INTRO;
      this.showBackendNeeded = true;
    } else {
      this.loadPackageCapability();
    }
  }

  private onBackendChange(): void {
    if (this.isActive) { this.loadPackageCapability(); }
  }

  /** 先说明为什么需要后端，确认后在同一个弹窗里进入教程，不离开当前作品。 */
  @Builder
  private backendNeededContent(): void {
    if (this.backendGuideStep === BACKEND_GUIDE_INTRO) {
      Column() {
        BackendNeededSheet({
          onStart: (): void => { this.openBackendGuide(-1); },
          onHaveOne: (): void => { this.openBackendGuide(BACKEND_CONNECT_STEP); },
          onLater: (): void => { this.showBackendNeeded = false; },
        })
      }.width('100%').height('100%').justifyContent(FlexAlign.Center)
      .transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
    } else {
      SetupJourney({ flow: 'backend', startStep: this.backendGuideStep, onClose: (_done: boolean): void => { this.showBackendNeeded = false; } })
        .transition(TransitionEffect.OPACITY.animation({ duration: 260 }))
    }
  }

  /** step 小于 0 时从上次的进度继续。 */
  private openBackendGuide(step: number): void {
    this.getUIContext().animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, (): void => { this.backendGuideStep = step; });
  }

  /** 原始资源卡片标题旁的状态短语，让用户一眼看出当前能否获取。 */
  /** 保存预览按钮文案：手机端底部操作栏与宽屏操作区共用。 */
  private previewButtonLabel(): string {
    return this.isSavingPreview
      ? '保存预览中...'
      : this.isPreviewCached
        ? '已保存 · 查看下载'
        : '保存预览到本地库';
  }

  private previewButtonEnabled(): boolean {
    return !this.isSavingPreview && !this.isDownloadingPackage && !this.isImportingFile &&
      (this.isPreviewCached || this.detail.previewUrl.length > 0);
  }

  private onPreviewButtonPress(): void {
    if (this.isPreviewCached) {
      this.openDownloadsTab();
    } else {
      this.saveWorkshopPreview();
    }
  }

  // ==================== 加载/错误状态 ====================

  @Builder
  loadingView(): void {
    Stack({ alignContent: Alignment.TopStart }) {
      WpStateView({
        kind: WpStateKind.Loading,
        title: '正在加载详情',
        message: '正在获取壁纸元数据和预览信息',
      })
        .width('100%')
        .height('100%')

      this.themedBackButton()
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  errorView(): void {
    Stack({ alignContent: Alignment.TopStart }) {
      WpStateView({
        kind: WpStateKind.Error,
        title: '加载失败',
        message: this.errorMessage,
        actionLabel: '重试',
        onAction: () => {
          if (!this.isActive) {
            return;
          }
          this.state = DetailState.LOADING;
          this.loadDetail();
        },
      })
        .width('100%')
        .height('100%')

      this.themedBackButton()
    }
    .width('100%')
    .height('100%')
  }

  // ==================== 业务逻辑 ====================

  /** 加载详情 */
  private async loadDetail(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    // 重试前清理上一轮错误提示，避免新详情已经成功后仍显示旧网络错误。
    this.errorMessage = '';
    const requestSequence: number = this.detailLoadSequence + 1;
    this.detailLoadSequence = requestSequence;
    try {
      let result: WallpaperItemDetail;
      try {
        // 公共 Workshop 详情遵循 direct-first：后端不可用时不应先等待两次
        // 后端超时；用户配置的 Steam 镜像/应用内代理也在此路径生效。
        result = await ApiClient.detailDirect(this.workshopId, this.fromWorkshopReference);
      } catch (directError) {
        if (!this.isCurrentDetailLoad(requestSequence)) {
          return;
        }
        hilog.warn(DOMAIN, TAG, 'Direct Steam detail failed, falling back to backend');
        // 后端仅作为可选兜底，不能阻断公共详情页的首屏访问。
        result = await ApiClient.detail(this.workshopId, this.fromWorkshopReference);
      }
      if (!this.isCurrentDetailLoad(requestSequence)) {
        return;
      }
      // 直连详情若缺失作者、评分或预览地址，合并路由传入的缓存字段避免信息回退为空。
      const fallbackDetail: WallpaperItemDetail = this.detail;
      const mergedDetail: WallpaperItemDetail = {
        workshopId: result.workshopId.length > 0 ? result.workshopId : this.workshopId,
        title: result.title.length > 0
          ? result.title
          : (fallbackDetail.title.length > 0 ? fallbackDetail.title : this.initialTitle),
        author: result.author.length > 0 ? result.author : fallbackDetail.author,
        previewUrl: result.previewUrl.length > 0 ? result.previewUrl : fallbackDetail.previewUrl,
        fileSizeBytes: result.fileSizeBytes > 0 ? result.fileSizeBytes : fallbackDetail.fileSizeBytes,
        tags: result.tags,
        score: result.score > 0 ? result.score : fallbackDetail.score,
        wallpaperType: result.wallpaperType,
        resourceSource: result.resourceSource ?? fallbackDetail.resourceSource,
        description: result.description,
        createdAt: result.createdAt,
        updatedAt: result.updatedAt,
      };
      this.detail = mergedDetail;
      this.errorMessage = '';
      this.previewFailed = false;
      this.cachedPreviewPath = '';
      this.state = DetailState.LOADED;
      this.applyImmersiveChrome(!this.heroCovered);
      this.refreshPreviewCacheState(mergedDetail, requestSequence);
      this.loadPackageCapability();
      recordWorkshopView(mergedDetail);
      hilog.info(DOMAIN, TAG, '详情加载成功');
    } catch (error) {
      if (!this.isCurrentDetailLoad(requestSequence)) {
        return;
      }
      if (this.fromWorkshopReference) {
        this.errorMessage = error instanceof Error ? error.message : '无法读取所选作品';
        this.state = DetailState.ERROR;
        this.applyImmersiveChrome(false);
        return;
      }
      const cachedPath: string = await getCachedWorkshopPreviewPathById(this.workshopId);
      if (!this.isCurrentDetailLoad(requestSequence)) {
        return;
      }
      if (cachedPath.length > 0) {
        const fallbackTitle: string = this.detail.title.length > 0
          ? this.detail.title
          : (this.initialTitle.length > 0
            ? this.initialTitle
            : `Workshop 壁纸 ${this.workshopId}`);
        // 以新对象替换 @State detail，确保 ArkUI 响应式刷新标题与元数据。
        this.detail = {
          workshopId: this.workshopId,
          title: fallbackTitle,
          author: this.detail.author,
          previewUrl: this.detail.previewUrl,
          fileSizeBytes: this.detail.fileSizeBytes,
          tags: this.detail.tags,
          score: this.detail.score,
          wallpaperType: this.detail.wallpaperType,
          resourceSource: this.detail.resourceSource ?? WallpaperResourceSource.PUBLIC_PREVIEW,
          description: this.detail.description,
          createdAt: this.detail.createdAt,
          updatedAt: this.detail.updatedAt,
        };
        this.cachedPreviewPath = cachedPath;
        this.isPreviewCached = true;
        this.previewFailed = false;
        this.errorMessage = '网络暂时不可用，当前显示已保存的本地预览';
        this.state = DetailState.LOADED;
        this.applyImmersiveChrome(!this.heroCovered);
        hilog.info(DOMAIN, TAG, '详情请求失败，回退到本地预览缓存');
        return;
      }
      const detailError: Error = error as Error;
      this.errorMessage = detailError.message ?? '网络错误';
      this.state = DetailState.ERROR;
      this.applyImmersiveChrome(false);
      hilog.warn(DOMAIN, TAG, '详情加载失败');
    }
  }

  private async refreshPreviewCacheState(
    detail: WallpaperItemDetail,
    requestSequence: number,
  ): Promise<void> {
    try {
      let cachedPath: string = await getWorkshopPreviewCachePath(detail);
      // 详情接口可能只返回元数据而暂时没有新的 CDN 预览 URL；仍应复用
      // 按 Workshop ID 保存的本地副本，避免用户已经保存的预览突然消失。
      if (cachedPath.length === 0 && detail.previewUrl.length === 0) {
        cachedPath = await getCachedWorkshopPreviewPathById(detail.workshopId);
      }
      if (this.isCurrentDetailLoad(requestSequence)) {
        this.cachedPreviewPath = cachedPath;
        this.isPreviewCached = cachedPath.length > 0;
        if (cachedPath.length > 0) {
          this.previewFailed = false;
        }
        if (cachedPath.length > 0 && detail.previewUrl.length === 0) {
          this.errorMessage = '当前显示已保存的本地预览';
        }
      }
    } catch (_error) {
      if (this.isCurrentDetailLoad(requestSequence)) {
        this.cachedPreviewPath = '';
        this.isPreviewCached = false;
      }
    }
  }

  /** 代理重试只生成可回收的预览文件。 */
  private retryPreviewThroughAppProxy(
    detail: WallpaperItemDetail,
    requestSequence: number,
  ): void {
    if (!this.isActive || this.appInBackground || this.proxyPreviewRetrying ||
      AppStorage.get<boolean>('proxyEnabled') !== true || detail.previewUrl.length === 0) {
      return;
    }
    this.proxyPreviewRetrying = true;
    this.errorMessage = '正在通过应用内加速重试公开预览图';
    loadWorkshopDisplayPreview(detail).then((result: WorkshopDownloadResult): void => {
      if (!this.isCurrentDetailLoad(requestSequence)) {
        return;
      }
      this.proxyPreviewRetrying = false;
      if (result.ok) {
        this.displayPreviewPath = result.filePath;
        this.previewFailed = false;
        this.errorMessage = '已通过应用内加速加载公开预览图';
      } else {
        this.errorMessage = result.errorMessage.length > 0
          ? result.errorMessage
          : '公开预览图暂时无法加载，请稍后重试或保存本地文件';
      }
    }).catch((): void => {
      if (!this.isCurrentDetailLoad(requestSequence)) {
        return;
      }
      this.proxyPreviewRetrying = false;
      this.errorMessage = '公开预览图暂时无法加载，请稍后重试或保存本地文件';
    });
  }

  /** 查询原始 Workshop 包能力，避免把必然失败的下载操作伪装成可用。 */
  private async loadPackageCapability(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.workshopId.length === 0) {
      return;
    }
    // 每次调用递增单调序列，确保缓存版本变更触发的新查询能覆盖在途查询而不被丢弃。
    const capabilitySequence: number = this.packageCapabilitySequence + 1;
    this.packageCapabilitySequence = capabilitySequence;
    this.isPackageCapabilityLoading = true;
    try {
      const cachedPackages: WorkshopPackageRecord[] = await queryCachedWorkshopPackages();
      if (!this.isActive || capabilitySequence !== this.packageCapabilitySequence) {
        return;
      }
      this.isPackageCached = cachedPackages.some((item: WorkshopPackageRecord): boolean =>
        item.workshopId === this.workshopId.trim());
      this.refreshPackageActivity();
      const capability: PackageCapabilityResult = await this.readPackageCapability();
      if (!this.isActive || capabilitySequence !== this.packageCapabilitySequence) {
        return;
      }
      this.isPackageDownloadEnabled = capability.enabled;
      this.reportsAvailable = capability.reportsAvailable === true;
      this.packageCapabilityHint = capability.hint;
    } catch (_error) {
      if (!this.isActive || capabilitySequence !== this.packageCapabilitySequence) {
        return;
      }
      this.isPackageDownloadEnabled = false;
      this.packageCapabilityHint = '暂时无法读取原始资源下载能力，请检查后端地址后重试。';
    } finally {
      if (this.isActive && capabilitySequence === this.packageCapabilitySequence) {
        this.isPackageCapabilityLoading = false;
      }
    }
  }

  /** 能力探测是可选控制面，不能让详情页等待后端的长请求超时。 */
  private readPackageCapability(): Promise<PackageCapabilityResult> {
    if (!isBackendConfigured(this.backendAddress)) {
      const needed: PackageCapabilityResult = { enabled: false,
        hint: '下载原件需要一台境外服务器和你自己的后端，点按钮查看教程；公开预览图可直接保存。' };
      return Promise.resolve(needed);
    }
    return new Promise<PackageCapabilityResult>((resolve: (value: PackageCapabilityResult) => void) => {
      let settled: boolean = false;
      const finish = (result: PackageCapabilityResult): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timeout);
        resolve(result);
      };
      const timeout: number = setTimeout((): void => {
        finish({
          enabled: false,
          hint: '暂时无法读取原始资源下载能力，请检查后端地址后重试。',
        });
      }, PACKAGE_CAPABILITY_TIMEOUT_MS);
      try {
        ApiClient.config(this.workshopId)
          .then((config): void => {
            const downloadEnabled: boolean = config.downloadEnabled;
            const originalAvailable: boolean = config.downloaderAvailable || config.cachedPackageAvailable === true;
            finish({
              enabled: downloadEnabled && originalAvailable,
              reportsAvailable: config.reportsAvailable === true,
              hint: !downloadEnabled
                ? '原始资源下载后端未启用；当前仍可保存公开预览图。'
                : (originalAvailable
                  ? ''
                  : '原始资源下载器未配置或不可执行，请先在后端配置 DepotDownloader。'),
            });
          })
          .catch((): void => {
            finish({
              enabled: false,
              hint: '暂时无法读取原始资源下载能力，请检查后端地址后重试。',
            });
          });
      } catch (_error) {
        finish({
          enabled: false,
          hint: '暂时无法读取原始资源下载能力，请检查后端地址后重试。',
        });
      }
    });
  }

  private async reportWorkshopItem(): Promise<void> {
    const id: string = this.workshopId;
    const sequence: number = this.detailLoadSequence;
    if (!this.isCurrentDetailLoad(sequence) || this.submittingReport || !isValidWorkshopId(id)) { return; }
    this.submittingReport = true;
    let reason: string = '';
    try {
      const selection: promptAction.ActionMenuSuccessResponse = await this.getUIContext().getPromptAction().showActionMenu({
        title: this.tr('选择举报原因'),
        buttons: [
          { text: this.tr('版权或署名问题'), color: this.pal().text },
          { text: this.tr('不适宜内容'), color: this.pal().text },
          { text: this.tr('其他内容规范问题'), color: this.pal().text },
        ],
      });
      reason = ['copyright', 'unsafe_content', 'other_policy'][selection.index] ?? '';
      if (reason.length === 0 || !this.isCurrentDetailLoad(sequence)) { return; }
      await ApiClient.reportWorkshopItem(id, reason);
      if (this.isCurrentDetailLoad(sequence)) { this.openNotice('举报已提交', '我们会核查这件作品的分发状态'); }
    } catch (_error) {
      if (reason.length > 0 && this.isCurrentDetailLoad(sequence)) { this.openNotice('举报提交失败', '请稍后重试'); }
    } finally {
      if (this.workshopId === id) { this.submittingReport = false; }
    }
  }

  /** 读取当前进程内同一 Workshop ID 的原始包任务。 */
  private refreshPackageActivity(): void {
    const normalizedWorkshopId: string = this.workshopId.trim();
    if (normalizedWorkshopId.length === 0) {
      this.activePackageActivity = null;
      return;
    }
    const activeDownloads: WorkshopPackageDownloadActivity[] = queryActiveWorkshopDownloads();
    let currentActivity: WorkshopPackageDownloadActivity | null = null;
    for (let i: number = 0; i < activeDownloads.length; i++) {
      if (activeDownloads[i].workshopId === normalizedWorkshopId) {
        currentActivity = activeDownloads[i];
        break;
      }
    }
    this.activePackageActivity = currentActivity;
  }

  /** 打开 Steam 链接, 失败时降级到系统浏览器。 */
  private async openSteamLink(publicSource: boolean = false): Promise<void> {
    const normalizedWorkshopId: string = this.workshopId.trim();
    if (!isValidWorkshopId(normalizedWorkshopId)) {
      this.openNotice('无法打开 Steam 页面', normalizedWorkshopId.length === 0
        ? '缺少 Workshop ID，请返回重新打开。'
        : 'Workshop ID 无效，请返回重新打开。');
      return;
    }
    const path: string = '/sharedfiles/filedetails/?id=' + encodeURIComponent(normalizedWorkshopId);
    const officialUrl: string = buildSteamOfficialCommunityUrl(path);
    const webUrl: string = publicSource ? buildSteamCommunityUrl(path) : officialUrl;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    if (!publicSource) {
      try {
        const wantInfo: Want = {
          action: 'ohos.want.action.viewData',
          uri: 'steam://openurl/' + officialUrl,
        };
        await context.startAbility(wantInfo);
        return;
      } catch (_e) {
        hilog.info(DOMAIN, TAG, 'Steam app unavailable, falling back to browser');
      }
    }

    // Steam 未安装或 deeplink 不可用时交给系统浏览器。
    try {
      const browserWant: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: webUrl,
      };
      await context.startAbility(browserWant);
      return;
    } catch (_e) {
      hilog.warn(DOMAIN, TAG, 'Unable to open Steam page in browser');
    }

    this.openNotice(publicSource ? '无法打开浏览源' : '无法打开 Steam 页面', '请检查系统浏览器或 Steam 应用是否可用');
  }

  /** 打开系统文档选择器并导入图片、GIF、WebP、视频、单文件 HTML 或 Scene project.json。 */
  private openFilePicker(): void {
    if (!this.isActive || this.appInBackground || this.isImportingFile || this.isSavingPreview || this.isDownloadingPackage) {
      return;
    }
    const operationSequence: number = this.fileOperationSequence + 1;
    this.fileOperationSequence = operationSequence;
    this.isImportingFile = true;
    this.filePickerOpen = true;
    this.scheduleFilePickerWatchdog(operationSequence);
    try {
      const options: picker.DocumentSelectOptions = {
        maxSelectNumber: 1,
        defaultFilePathUri: '',
        fileSuffixFilters: ['.jpg', '.jpeg', '.png', '.apng', '.gif', '.webp', '.avif', '.avis', '.heic', '.heif',
          '.heifs', '.bmp', '.tif', '.tiff', '.jxl', '.mng', '.mp4', '.mov', '.m4v', '.mkv', '.ts', '.webm', '.html', '.htm', '.json', '.zip', '.mpkg', '.pkg'],
      };
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(
        getContext(this) as common.UIAbilityContext
      );
      documentPicker.select(options)
        .then((uris: string[]) => {
          this.clearFilePickerTimers();
          this.filePickerOpen = false;
          if (!this.isCurrentFileOperation(operationSequence)) {
            return;
          }
          if (uris.length === 0) {
            this.isImportingFile = false;
            return;
          }
          this.importLocalFile(uris[0], operationSequence);
        })
        .catch(() => {
          this.clearFilePickerTimers();
          this.filePickerOpen = false;
          // 用户取消选择时不提示错误。
          if (this.isCurrentFileOperation(operationSequence)) {
            this.isImportingFile = false;
          }
        });
    } catch (error) {
      this.clearFilePickerTimers();
      this.filePickerOpen = false;
      if (this.isCurrentFileOperation(operationSequence)) {
        this.isImportingFile = false;
      }
      hilog.warn(DOMAIN, TAG, 'filePicker failed');
      this.openNotice('无法打开文件选择器', '请稍后重试');
    }
  }

  /** 将选中的本地文件写入本地壁纸索引。 */
  private async importLocalFile(uri: string, operationSequence: number): Promise<void> {
    if (!this.isCurrentFileOperation(operationSequence)) {
      return;
    }
    try {
      const fileName: string = this.extractFileName(uri);
      if (fileName.toLowerCase().endsWith('.zip')) {
        const packageResult: WorkshopPackageExtractResult = await importPickedWorkshopPackage(uri, fileName);
        if (!packageResult.ok) {
          throw new Error(packageResult.errorMessage);
        }
      } else {
        const wallpaperType: WallpaperType | null = classifyLocalWallpaperFile(fileName);
        if (wallpaperType === null) {
          throw new Error('unsupported local wallpaper extension');
        }
        await importPickedWallpaper(uri, fileName, wallpaperType);
      }
      if (!this.isCurrentFileOperation(operationSequence)) {
        return;
      }
      this.openNotice('导入完成', fileName.toLowerCase().endsWith('.zip')
        ? 'Workshop zip 已解包并加入本地库，可从“下载”页打开预览'
        : `${fileName} 已加入本地库`);
    } catch (error) {
      if (!this.isCurrentFileOperation(operationSequence)) {
        return;
      }
      hilog.warn(DOMAIN, TAG, 'Import local wallpaper failed');
      this.openNotice('导入失败', '文件无法读取或解包，请选择图片、GIF、WebP、MP4、MOV、M4V、MKV、TS、WebM、HTML、.scene.json、.mpkg 或 Workshop zip 文件');
    } finally {
      if (this.isCurrentFileOperation(operationSequence)) {
        this.isImportingFile = false;
      }
    }
  }

  private saveWorkshopPreview(): void {
    if (!this.isActive || this.appInBackground || this.isSavingPreview || this.isDownloadingPackage || this.isImportingFile ||
      this.detail.previewUrl.length === 0) {
      return;
    }
    const operationSequence: number = this.fileOperationSequence + 1;
    this.fileOperationSequence = operationSequence;
    this.isSavingPreview = true;
    downloadWorkshopPreview(this.detail)
      .then((result: WorkshopDownloadResult): void => {
        if (!this.isCurrentFileOperation(operationSequence)) {
          return;
        }
        this.isSavingPreview = false;
        if (!result.ok) {
          this.openNotice('保存失败', result.errorMessage);
          return;
        }
        this.cachedPreviewPath = result.filePath;
        this.isPreviewCached = true;
        this.previewFailed = false;
        this.openNotice('已保存到本地库', `${result.fileName} 已加入本地库`);
      })
      .catch((error: Error): void => {
        if (!this.isCurrentFileOperation(operationSequence)) {
          return;
        }
        this.isSavingPreview = false;
        this.openNotice('保存失败', error.message);
      });
  }

  private downloadOriginalPackage(): void {
    if (!this.isActive || this.appInBackground || this.isDownloadingPackage || this.isSavingPreview || this.isImportingFile ||
      this.workshopId.length === 0) {
      return;
    }
    const operationSequence: number = this.fileOperationSequence + 1;
    this.fileOperationSequence = operationSequence;
    this.isDownloadingPackage = true;
    this.packageProgress = 0;
    downloadWorkshopPackage(
      this.workshopId,
      this.detail.title,
      (progress: number): void => {
        if (this.isCurrentFileOperation(operationSequence)) {
          this.packageProgress = progress;
        }
      },
    ).then((result: WorkshopPackageDownloadResult): void => {
      if (!this.isCurrentFileOperation(operationSequence)) {
        return;
      }
      this.isDownloadingPackage = false;
      if (!result.ok) {
        this.openNotice('获取原始资源失败', result.errorMessage);
        return;
      }
      this.packageProgress = 100;
      this.isPackageCached = true;
      this.importDownloadedPackage(operationSequence, result.fileName);
    }).catch((error: Error): void => {
      if (!this.isCurrentFileOperation(operationSequence)) {
        return;
      }
      this.isDownloadingPackage = false;
      this.openNotice('获取原始资源失败', error.message);
    });
  }

  /** 原包已在本机：还没入库（旧版本下载或作品被删过）就先补上，再去下载页，避免点进去找不到。 */
  private async openCachedPackage(): Promise<void> {
    const operationSequence: number = this.fileOperationSequence + 1;
    this.fileOperationSequence = operationSequence;
    const reason: string = await this.importCachedPackage();
    if (!this.isCurrentFileOperation(operationSequence)) { return; }
    if (reason.length === 0) { this.openDownloadsTab(); } else { this.openNotice('导入本地库失败', reason); }
  }

  /** 下载完成后直接解包进本地库；失败时原包仍保留，可在下载页重试。 */
  private async importDownloadedPackage(operationSequence: number, fileName: string): Promise<void> {
    const reason: string = await this.importCachedPackage();
    if (!this.isCurrentFileOperation(operationSequence)) { return; }
    if (reason.length === 0) {
      this.openNotice('已加入本地库', '可在下载页打开播放、转换或设为壁纸。');
    } else {
      this.openNotice('原始资源已保存', `${fileName} 已下载，但还不能播放：${reason}`);
    }
  }

  /** 返回空字符串表示已在本地库；重复调用会直接复用已解包的内容。 */
  private async importCachedPackage(): Promise<string> {
    const workshopId: string = this.workshopId;
    this.isImportingPackage = true;
    try {
      const records: WorkshopPackageRecord[] = await queryCachedWorkshopPackages();
      const record: WorkshopPackageRecord | undefined = records.find((item: WorkshopPackageRecord): boolean => item.workshopId === workshopId);
      if (record === undefined) { return '原始资源包不存在，请重新下载'; }
      const extracted: WorkshopPackageExtractResult = await extractWorkshopPackage(record);
      return extracted.ok ? '' : extracted.errorMessage;
    } catch (_error) {
      return '原始资源包无法导入本地库';
    } finally {
      this.isImportingPackage = false;
    }
  }

  /** 详情页直接提交取消；实际活动收敛仍由下载服务和下载页共同观察。 */
  private async cancelActivePackage(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.isCancellingPackage || this.activePackageActivity === null ||
      this.activePackageActivity.phase === 'saving' || this.activePackageActivity.phase === 'cancelling') {
      return;
    }
    const workshopId: string = this.activePackageActivity.workshopId;
    this.isCancellingPackage = true;
    try {
      const result: WorkshopPackageCancelResult = await cancelWorkshopPackage(workshopId);
      if (!this.isActive) {
        return;
      }
      if (result.ok) {
        this.openNotice('已提交取消', `Workshop 壁纸 ${workshopId} 的原始资源正在停止。`);
      } else {
        this.openNotice('取消下载', result.errorMessage);
      }
      this.refreshPackageActivity();
    } catch (_error) {
      if (this.isActive) {
        this.openNotice('取消下载失败', '下载状态暂时无法更新，请前往“下载”页查看。');
      }
    } finally {
      // 后台期间完成也要复位，否则回到前台后取消按钮会一直处于“取消中”。
      if (this.isActive) {
        this.isCancellingPackage = false;
      }
    }
  }

  private openDownloadsTab(): void {
    // 下载页是当前详情操作的后续目的地；替换当前详情路由，避免用户返回时
    // 再次回到已经完成操作的详情页，造成主壳重复入栈。
    router.replaceUrl({ url: 'pages/Index', params: { initialTab: 1 } }).catch((_error: Error) => {
      this.openNotice('无法打开下载页', '请返回主页面后从“下载”进入缓存管理');
    });
  }

  private extractFileName(filePath: string): string {
    const index: number = filePath.lastIndexOf('/');
    return index >= 0 ? filePath.substring(index + 1) : filePath;
  }

  /** 后台期间完成的加载照常写回；只有页面销毁或被新请求替换时才丢弃。 */
  private isCurrentDetailLoad(sequence: number): boolean {
    return this.isActive && sequence === this.detailLoadSequence;
  }

  private isCurrentFileOperation(sequence: number): boolean {
    return this.isActive && sequence === this.fileOperationSequence;
  }

  /** 类型标签 */
  private getTypeLabel(): string {
    switch (this.detail.wallpaperType) {
      case WallpaperType.VIDEO:
        return '视频';
      case WallpaperType.SCENE:
        return '场景';
      case WallpaperType.WEB:
        return 'Web';
      case WallpaperType.AUDIO:
        return '音频';
      case WallpaperType.UNKNOWN:
        return '类型未知';
      default:
        return '图片';
    }
  }

  /** 类型颜色 */
  private getTypeColor(): string {
    const palette: Palette = this.pal();
    switch (this.detail.wallpaperType) {
      case WallpaperType.VIDEO:
        return palette.typeVideo;
      case WallpaperType.SCENE:
        return palette.typeScene;
      case WallpaperType.WEB:
        return palette.typeWeb;
      case WallpaperType.AUDIO:
        return palette.typeAudio;
      default:
        return palette.primary;
    }
  }

  /** 已保存的预览优先使用应用沙箱副本，网络不可用时仍可查看。 */
  private previewSource(): string {
    const localPreview: string = this.cachedPreviewPath || this.displayPreviewPath;
    if (localPreview.length > 0) {
      try {
        return fileUri.getUriFromPath(localPreview);
      } catch (_error) {
        return localPreview;
      }
    }
    return this.detail.previewUrl;
  }

  private clampPreviewScale(value: number): number {
    return Math.max(1, Math.min(4, value));
  }

  /** 格式化文件大小 */
  private formatFileSize(): string {
    const bytes: number = this.detail.fileSizeBytes;
    if (bytes >= 1073741824) {
      return (bytes / 1073741824).toFixed(1) + ' GB';
    }
    if (bytes >= 1048576) {
      return (bytes / 1048576).toFixed(1) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    return bytes.toString() + ' B';
  }

  private openNotice(title: string, message: string): void {
    if (!this.isActive) {
      return;
    }
    this.noticeTitle = title;
    this.noticeMessage = message;
    this.showNoticeSheet = true;
  }

  /** 沉浸详情中的文字固定使用亮色，避免壁纸亮度变化时失去对比度。 */
  private overlayAwareTextColor(immersive: boolean, level: number): string {
    const palette: Palette = this.pal();
    if (immersive) {
      return level === 1 ? palette.overlayText : palette.overlayText2;
    }
    return level === 1 ? palette.text : level === 2 ? palette.text2 : palette.text3;
  }

  private tagBackgroundColor(immersive: boolean): string {
    return immersive ? this.pal().overlayTagBg : this.pal().tagBg;
  }

  private tagTextColor(immersive: boolean): string {
    return immersive ? this.pal().overlayTagText : this.pal().tagText;
  }

  @Builder
  noticeSheet(): void {
    ToastSheet({
      title: this.noticeTitle,
      message: this.noticeMessage,
      actionLabel: '关闭',
      onClosePress: () => {
        this.showNoticeSheet = false;
      },
    })
  }
}
