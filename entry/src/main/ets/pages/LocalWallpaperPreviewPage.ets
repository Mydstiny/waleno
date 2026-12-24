/**
 * LocalWallpaperPreviewPage.ets — 本地壁纸预览与系统应用入口。
 *
 * 图片使用 Image 预览，MP4/MOV/M4V/MKV/TS/WebM 使用 ArkUI Video 播放；系统应用按钮
 * 先准备裁切图片，再经 SaveButton 保存、交给图库由用户确认设置。
 */
import { buildMotionCard, motionCardPlaced, openMotionCardPicker } from '../services/MotionCardService';
import { MistStage } from '../common/MistTransition';
import { router } from '@kit.ArkUI';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppTheme, currentPalette, hexToRgba, Palette, paletteFor } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { WpSegmented } from '../components/WpSegmented';
import { WpButtonKind, WpStateKind, wpSheetType, wpSheetWidth, wpIsWide, wpBreakpoint } from '../common/DesignTokens';
import { WpStateView } from '../components/WpStateView';
import { ToastSheet } from '../components/ToastSheet';
import { WallpaperApplyTarget } from '../services/WallpaperApplyService';
import { prepareStaticWallpaper, removePreparedWallpaper, StaticWallpaperOptions, StaticWallpaperResult } from '../services/StaticWallpaperExportService';
import { MAX_WALLPAPER_ZOOM } from '../services/WallpaperCropService';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import { getAppContext } from '../services/AppContext';
import { GallerySaveResult, imageGalleryMime, openGallery, openGalleryImage, saveMediaFile } from '../services/MovingPhotoService';
import { motionConversionText } from '../services/MotionConversionCopy';
import {
  parseWallpaperResourceSource,
  WallpaperResourceSource,
  wallpaperResourceSourceLabel,
} from '../model/WallpaperItem';
import { translateAppText } from '../common/AppI18n';
import { isPackagePreviewImage, PACKAGE_PREVIEW_IMAGE_NOTICE } from '../services/WallpaperProjectResolver';
import { VideoInfo, probeVideoInfo } from '../services/VideoThumbnailService';
import { AnimatedInfo, readAnimatedInfo, removeTemporaryFrame } from '../services/FrameCaptureService';

const DOMAIN = 0x0012;
const TAG = 'LocalWallpaperPreviewPage';
const LOCAL_WALLPAPER_DIRECTORY = 'wallpapers';
const WALLPAPER_TARGETS: WallpaperApplyTarget[] = [WallpaperApplyTarget.SYSTEM, WallpaperApplyTarget.LOCKSCREEN,
  WallpaperApplyTarget.BOTH];
const WALLPAPER_SHEET_CLOSE_FALLBACK_MS: number = 360;

@Entry
@Component
struct LocalWallpaperPreviewPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @State filePath: string = '';
  @State displayFilePath: string = '';
  @State fileName: string = '本地壁纸';
  @State resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT;
  @State pathError: string = '';
  @State isVideo: boolean = false;
  @State isStaticSupported: boolean = false;
  @State wallpaperTarget: WallpaperApplyTarget = WallpaperApplyTarget.SYSTEM;
  @State isVideoReady: boolean = false;
  @State isVideoPlaying: boolean = false;
  @State isApplying: boolean = false;
  @State isExportingMedia: boolean = false;
  @State controlsVisible: boolean = true;
  @State mediaError: string = '';
  @State imageScale: number = 1;
  @State private guideMode: number = 0;
  @State cropFocusX: number = 0.5;
  @State cropFocusY: number = 0.5;
  @State sourceWidth: number = 0;
  @State sourceHeight: number = 0;
  @State stageWidth: number = 0;
  @State stageHeight: number = 0;
  @State showNoticeSheet: boolean = false;
  /** 图片化入口格式选择弹窗：关闭后才进入对应编辑器。 */
  @State showImageExportFormatSheet: boolean = false;
  @State noticeTitle: string = '提示';
  @State noticeMessage: string = '';
  /** 只保留本次成功保存的图片回执，供用户明确打开同一资产。 */
  @State noticeGalleryUri: string = '';
  @State noticeGalleryMime: string = '';
  @State @Watch('onWallpaperSheetVisibilityChange') showWallpaperSaveSheet: boolean = false;
  @State wallpaperSaveError: string = '';
  private wallpaperSheetPresented: boolean = false;
  private wallpaperSheetCloseTimer: number = -1;
  private deferredNoticeAfterSaveSheet: boolean = false;
  @State preparedWallpaperPath: string = '';
  private preparedWallpaperTitle: string = '';
  /** 视频封面（包内预览图或生成的封面），用于加载占位与“完整”模式下的模糊底。 */
  @State posterPath: string = '';
  @State fileSizeBytes: number = 0;
  @State typeSource: string = '';
  /** 动态 JPG 的完整原件；预览/转换使用 filePath 中的内嵌 MP4，保存使用原件。 */
  @State originalPhotoPath: string = '';
  /** 视频铺满屏幕（与设为壁纸的裁切一致）或完整显示。 */
  @State videoFill: boolean = true;
  @State videoInfoText: string = '';
  @State isCapturingFrame: boolean = false;
  /** 视频是否有音轨；有声音时默认播放声音，并在顶部显示静音键。 */
  @State videoHasAudio: boolean = false;
  @State videoMuted: boolean = true;
  /** 从截帧工作台进入时为 true：文件是临时帧，离开页面时删除。 */
  @State temporaryFrame: boolean = false;
  /** 互动/场景壁纸等能力受限时的提醒（显示在顶部）。 */
  /** 小于 0 表示没有在制作卡片。 */
  @State private cardProgress: number = -1;
  @State limitedNotice: string = '';
  /** 实际解码的动图帧数（>1 才显示选帧和转换入口）。 */
  @State animatedFrameCount: number = 0;
  private videoTimeSec: number = 0;
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private videoController: VideoController = new VideoController();
  private operationSequence: number = 0;
  private chromeSequence: number = 0;
  private isActive: boolean = false;
  private videoWasPlayingBeforeBackground: boolean = false;

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  onPageShow(): void {
    if (!this.isActive) {
      return;
    }
    this.syncChromeForControls();
  }

  /** 后台取消图片准备并清理未保存缓存，视频维持原有暂停/恢复意图。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      if (this.isApplying) { this.operationSequence += 1; this.isApplying = false; }
      this.showWallpaperSaveSheet = false;
      this.discardPreparedWallpaper();
    }
    if (!this.isVideo || this.mediaError.length > 0) {
      return;
    }
    try {
      if (this.appInBackground) {
        this.videoWasPlayingBeforeBackground =
          this.videoWasPlayingBeforeBackground || this.isVideoPlaying;
        this.videoController.pause();
        this.isVideoPlaying = false;
      } else if (this.isVideoReady && this.videoWasPlayingBeforeBackground) {
        this.videoController.start();
        this.isVideoPlaying = true;
        this.videoWasPlayingBeforeBackground = false;
      }
    } catch (_error) {
      // 播放器尚未挂载或正在释放时，页面退出/前台恢复会由组件自身收敛。
    }
  }

  onBackPress(): boolean { return MistStage.backPressed(); }

  aboutToAppear(): void {
    this.isActive = true;
    this.showWallpaperSaveSheet = false;
    this.wallpaperSheetPresented = false;
    this.deferredNoticeAfterSaveSheet = false;
    if (this.wallpaperSheetCloseTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.wallpaperSheetCloseTimer);
      this.wallpaperSheetCloseTimer = -1;
    }
    this.discardPreparedWallpaper();
    // 横屏平板上竖版壁纸铺满只剩一条横带：默认完整显示，仍可切回“铺满”。
    this.videoFill = !this.isWideScreen();
    this.operationSequence += 1;
    this.chromeSequence += 1;
    this.filePath = '';
    this.originalPhotoPath = '';
    this.displayFilePath = '';
    this.fileName = '本地壁纸';
    this.resourceSource = WallpaperResourceSource.LOCAL_IMPORT;
    this.pathError = '';
    this.isVideo = false;
    this.isStaticSupported = false;
    this.wallpaperTarget = WallpaperApplyTarget.SYSTEM;
    this.isVideoReady = false;
    this.videoInfoText = '';
    this.isVideoPlaying = false;
    this.isApplying = false;
    this.isExportingMedia = false;
    this.videoWasPlayingBeforeBackground = false;
    this.controlsVisible = true;
    this.mediaError = '';
    this.imageScale = 1;
    this.cropFocusX = 0.5;
    this.cropFocusY = 0.5;
    this.sourceWidth = 0;
    this.sourceHeight = 0;
    this.animatedFrameCount = 0;
    this.showNoticeSheet = false;
    this.noticeGalleryUri = '';
    this.noticeGalleryMime = '';
    this.showImageExportFormatSheet = false;
    this.syncChromeForControls();
    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    if (params !== null) {
      const requestedPath: string = (params['filePath'] as string) ?? '';
      if (!this.isAppOwnedWallpaperPath(requestedPath)) {
        this.pathError = '仅支持应用内已导入的壁纸文件，请从“下载”页重新打开';
        this.filePath = '';
        this.displayFilePath = '';
        return;
      }
      this.filePath = requestedPath;
      this.displayFilePath = this.toDisplayUri(this.filePath);
      this.fileName = (params['fileName'] as string) ?? '本地壁纸';
      this.resourceSource = parseWallpaperResourceSource((params['resourceSource'] as string) ?? '');
      const poster: string = (params['previewPath'] as string) ?? '';
      this.posterPath = poster.length > 0 && this.isAppOwnedWallpaperPath(poster) ? poster : '';
      const size: Object | undefined = params['fileSizeBytes'];
      this.fileSizeBytes = typeof size === 'number' ? size : 0;
      this.typeSource = (params['typeSource'] as string) ?? '';
      if (this.typeSource === 'mpkg-scene-video') {
        this.videoFill = false;
      }
      const original: string = (params['originalPhotoPath'] as string) ?? '';
      this.originalPhotoPath = this.typeSource === 'single-file-moving-photo' && this.isAppOwnedWallpaperPath(original)
        ? original : '';
      this.temporaryFrame = params['temporaryFrame'] === true;
      this.limitedNotice = (params['limitedNotice'] as string) ?? '';
      if (this.typeSource === 'legacy-preview' ||
        (this.typeSource === 'legacy-fallback' && isPackagePreviewImage(this.filePath))) {
        this.limitedNotice = PACKAGE_PREVIEW_IMAGE_NOTICE;
      }
      const type: string = ((params['wallpaperType'] as string) ?? '').toLowerCase();
      this.isVideo = type === 'video' || /\.(mp4|mov|m4v|mkv|ts|webm)$/i.test(this.fileName);
      // 截帧等来源的显示名不带扩展名（如“米塔 · 0:05.0”），格式以实际文件路径为准。
      const imagePattern: RegExp = /\.(jpg|jpeg|png|apng|gif|webp|avif|avis|heic|heif|heifs?|bmp|tif|tiff|jxl|mng)$/i;
      this.isStaticSupported = type !== 'video' && (imagePattern.test(this.fileName) || imagePattern.test(this.filePath));
      this.isVideoReady = !this.isVideo;
    }

    if (this.isVideo && this.filePath.length > 0) {
      this.loadVideoInfo();
    }
    if (!this.isVideo && this.isStaticSupported && this.filePath.length > 0) {
      const path: string = this.filePath;
      const operationSequence: number = this.operationSequence;
      readAnimatedInfo(path).then((info: AnimatedInfo): void => {
        if (this.isActive && operationSequence === this.operationSequence && path === this.filePath) {
          this.animatedFrameCount = info.frameCount;
        }
      });
    }
    hilog.info(DOMAIN, TAG, `Preview local wallpaper, video=${this.isVideo}`);
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.showWallpaperSaveSheet = false;
    this.wallpaperSheetPresented = false;
    this.deferredNoticeAfterSaveSheet = false;
    if (this.wallpaperSheetCloseTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.wallpaperSheetCloseTimer);
      this.wallpaperSheetCloseTimer = -1;
    }
    this.discardPreparedWallpaper();
    if (this.temporaryFrame) {
      // 临时帧离开后删除；已准备的构图图片另有独立缓存生命周期。
      removeTemporaryFrame(this.filePath);
    }
    this.operationSequence += 1;
    this.chromeSequence += 1;
    this.isApplying = false;
    this.isExportingMedia = false;
    this.isVideoPlaying = false;
    this.videoWasPlayingBeforeBackground = false;
    this.showNoticeSheet = false;
    this.noticeGalleryUri = '';
    this.noticeGalleryMime = '';
    this.showImageExportFormatSheet = false;
    this.imageScale = 1;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    restoreThemedChrome(context);
    try {
      // 离开三级预览页时主动停止播放器，避免返回下载页后继续占用解码资源。
      this.videoController.stop();
    } catch (_error) {
      // 视频组件尚未完成挂载或已经销毁时无需重复处理。
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 每个半模态使用独立、常驻的宿主，避免另一份 false 状态关闭当前面板。
      Column()
        .width(0)
        .height(0)
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showImageExportFormatSheet, this.imageExportFormatSheet(), {
          height: SheetSize.FIT_CONTENT,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: Color.Transparent,
          blurStyle: BlurStyle.NONE,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.58)',
          onDisappear: () => { this.showImageExportFormatSheet = false; },
        })
      Column()
        .width(0)
        .height(0)
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showWallpaperSaveSheet, this.wallpaperSaveSheet(), {
          height: SheetSize.FIT_CONTENT,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: Color.Transparent,
          showClose: true,
          onDisappear: () => { this.showWallpaperSaveSheet = false; this.finishWallpaperSheet(); },
        })
      if (this.filePath.length === 0) {
        Column() {
          WpStateView({
            kind: WpStateKind.Error,
            title: '无法打开壁纸',
            message: this.pathError.length > 0 ? this.pathError : '缺少本地文件路径',
            actionLabel: '返回',
            onAction: () => MistStage.back(),
          })
            .width('100%')
            .layoutWeight(1)
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.topRectHeight })
        .backgroundColor(this.themeRefreshVersion >= 0 ? currentPalette().bg : currentPalette().bg)
      } else {
        this.previewStage()
        if (this.controlsVisible) {
          this.topChrome()
          if (this.limitedNotice.length > 0) {
            this.limitedBanner()
          }
          Column() {
            Blank().layoutWeight(1)
            // 平板/宽屏：底部操作面板限宽居中，按钮不横跨整屏。
            Column() {
              this.bottomPanel()
            }
            .width('100%')
            .constraintSize({ maxWidth: this.isWideScreen() ? 720 : '100%' })
          }
          .width('100%')
          .height('100%')
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.Transparent)
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .bindSheet($$this.showNoticeSheet, this.noticeSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: this.noticeGalleryUri.length > 0,
      maskColor: 'rgba(0,0,0,0.4)',
      onDisappear: () => { this.showNoticeSheet = false; this.noticeGalleryUri = ''; this.noticeGalleryMime = ''; },
    })
  }

  /** 切换由雾化舞台负责；无法绘制雾时短暂淡入。 */
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: MistStage.pageMs() }).opacity(0)
    PageTransitionExit({ type: RouteType.None, duration: MistStage.pageMs() }).opacity(1)
  }

  /** Wallpaper media limitations shown below the top bar. */
  @Builder
  private limitedBanner(): void {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(14)
        .fontColor(['#FFC24B'])
      Text(this.tr(this.limitedNotice))
        .fontSize(12)
        .lineHeight(17)
        .fontColor('rgba(255,255,255,0.9)')
        .layoutWeight(1)
    }
    .width('92%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor('rgba(30,24,10,0.55)')
    .backdropBlur(24)
    .border({ width: 0.5, color: 'rgba(255,194,75,0.4)', style: BorderStyle.Solid })
    .position({ x: '4%', y: this.topRectHeight + 68 })
    .accessibilityText(this.tr(this.limitedNotice))
  }

  /** 全屏预览舞台：图片按“铺满屏幕”显示，导出保留此构图；图库最终设置仍由用户确认。 */
  @Builder
  private previewStage(): void {
    Stack() {
      if (this.mediaError.length > 0) {
        this.mediaErrorView()
      } else if (this.isVideo) {
        // “完整”模式下四周用封面模糊填充，避免黑边。
        if (this.posterPath.length > 0) {
          Image(this.toDisplayUri(this.posterPath))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .blur(40)
            .opacity(0.75)
            .hitTestBehavior(HitTestMode.None)
        }
        // 默认铺满屏幕：与“设为壁纸”的裁切一致；可切换为完整画面。
        Video({ src: this.displayFilePath, controller: this.videoController })
          .autoPlay(!this.appInBackground)
          .loop(true)
          .muted(this.videoMuted)
          .controls(false)
          .width('100%')
          .height('100%')
          .objectFit(this.videoFill ? ImageFit.Cover : ImageFit.Contain)
          .onUpdate((info: PlaybackInfo) => { this.videoTimeSec = info.time; })
          .onPrepared(() => { this.onVideoPrepared(); })
          .onError(() => {
            if (this.isActive) {
              this.isVideoReady = false;
              this.isVideoPlaying = false;
              this.videoWasPlayingBeforeBackground = false;
              this.mediaError = '视频文件无法播放，请重新导入兼容的 MP4、MOV、M4V、MKV、TS 或 WebM 文件。';
            }
          })
      } else {
        // 模糊底图只在原图尺寸未知时兜底，已知尺寸后主图已铺满舞台，避免重复解码高分图/动图。
        if (this.coverWidth() <= 0) {
          Image(this.displayFilePath)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .blur(40)
            .opacity(0.7)
            .hitTestBehavior(HitTestMode.None)
        }
        Image(this.displayFilePath)
          .width(this.coverWidth() > 0 ? this.coverWidth() : '100%')
          .height(this.coverHeight() > 0 ? this.coverHeight() : '100%')
          .objectFit(this.coverWidth() > 0 ? ImageFit.Fill : ImageFit.Cover)
          .position({ x: this.coverOffsetX(), y: this.coverOffsetY() })
          .interpolation(ImageInterpolation.High)
          .alt($r('app.media.icon_image'))
          .onComplete((event) => {
            if (event !== undefined && event.width > 0 && event.height > 0) {
              this.sourceWidth = event.width;
              this.sourceHeight = event.height;
            }
          })
          .onError(() => {
            if (this.isActive) {
              this.mediaError = '图片文件无法读取，请重新导入有效的 JPEG、PNG、GIF 或 WebP 文件。';
            }
          })
      }

      if (!this.isVideo && this.guideMode > 0) {
        Column() {
          if (this.guideMode === 1) {
            Text('09:41').fontSize(54).fontWeight(FontWeight.Medium).fontColor(Color.White)
              .textShadow({ radius: 6, color: '#66000000', offsetX: 0, offsetY: 2 })
              .margin({ top: '22%' })
          } else {
            ForEach([0, 1, 2], (row: number) => {
              Row() {
                ForEach([0, 1, 2, 3], (column: number) => {
                  Column().width(42).height(42).borderRadius(12).backgroundColor('#88FFFFFF')
                })
              }.width('88%').justifyContent(FlexAlign.SpaceBetween).margin({ top: 24 })
            })
          }
          Text(this.tr('仅作遮挡参考')).fontColor(Color.White).fontSize(12).padding(6)
            .backgroundColor('#66000000').borderRadius(8).margin({ top: 12 })
        }.width('100%').height('78%').hitTestBehavior(HitTestMode.None)
      }

      if (this.isVideo && !this.isVideoReady && this.mediaError.length === 0 && this.posterPath.length > 0) {
        // 准备期间先显示封面，避免黑屏。
        Image(this.toDisplayUri(this.posterPath))
          .width('100%')
          .height('100%')
          .objectFit(this.videoFill ? ImageFit.Cover : ImageFit.Contain)
          .hitTestBehavior(HitTestMode.None)
      }
      if (this.isVideo && !this.isVideoReady && this.mediaError.length === 0) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color('#FFFFFF')
          Text(this.tr(this.posterPath.length > 0 ? '缩略图 · 正在加载源视频' : '正在准备视频预览'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor('#FFFFFF')
            .margin({ top: AppTheme.spacing.sm })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.42)')
        .accessibilityText(this.tr('正在准备视频预览'))
      }

      if (this.showsLockscreenClock()) {
        this.lockscreenClock()
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .backgroundColor('#000000')
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      this.stageWidth = Number(newArea.width);
      this.stageHeight = Number(newArea.height);
    })
    .accessibilityText(this.tr(this.controlsVisible ? '预览画面，点按进入沉浸预览' : '沉浸预览，点按显示操作控件'))
    .gesture(
      GestureGroup(
        GestureMode.Exclusive,
        TapGesture({ count: 2 })
          .onAction(() => {
            if (this.isActive && this.mediaError.length === 0 && !this.isVideo && !this.isApplying && !this.isExportingMedia) {
              this.imageScale = this.imageScale > 1.1 ? 1 : 2;
              this.cropFocusX = 0.5;
              this.cropFocusY = 0.5;
            }
          }),
        TapGesture({ count: 1 })
          .onAction(() => {
            // 拖动结束时系统可能补发单击，刚拖动过就不切换控件显隐。
            if (this.mediaError.length === 0 && !this.isApplying && Date.now() - this.lastPanAt > 350) {
              this.controlsVisible = !this.controlsVisible;
            }
          }),
      )
    )
    .parallelGesture(
      GestureGroup(
        GestureMode.Parallel,
        PinchGesture({ fingers: 2, distance: 5 })
          .onActionStart(() => {
            this.pinchStartScale = this.imageScale;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.isActive && this.mediaError.length === 0 && !this.isVideo && !this.isApplying && !this.isExportingMedia) {
              this.imageScale = this.clampImageScale(this.pinchStartScale * event.scale);
            }
          })
          .onActionEnd(() => {
            if (this.imageScale < 1.05) {
              this.imageScale = 1;
            }
          }),
        PanGesture({ direction: PanDirection.All, distance: 5 })
          .onActionStart(() => {
            this.panStartFocusX = this.cropFocusX;
            this.panStartFocusY = this.cropFocusY;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.isActive && this.mediaError.length === 0 && !this.isVideo && !this.isApplying && !this.isExportingMedia) {
              // 手指向右拖动时画面跟手右移，即裁切焦点向左；无溢出轴不改写焦点，避免零溢出跳变。
              const overflowX: number = this.coverWidth() - this.stageWidth;
              const overflowY: number = this.coverHeight() - this.stageHeight;
              if (overflowX > 0.5) {
                this.cropFocusX = this.clampFocus(this.panStartFocusX - event.offsetX / overflowX);
              }
              if (overflowY > 0.5) {
                this.cropFocusY = this.clampFocus(this.panStartFocusY - event.offsetY / overflowY);
              }
              this.lastPanAt = Date.now();
            }
          })
          .onActionEnd(() => {
            this.lastPanAt = Date.now();
          }),
      )
    )
  }

  /** 顶部：渐变压暗 + 玻璃返回按钮 + 文件名胶囊。 */
  @Builder
  private topChrome(): void {
    Column() {
      Row() {
        Column() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(22)
            .fontColor(['#FFFFFF'])
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.28)')
        .backdropBlur(20)
        .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
        .accessibilityText(this.tr('返回'))
        .onClick(() => MistStage.back())

        Column() {
          Text(this.displayTitle())
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.tr(this.headerSubtitle()))
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.72)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 12, right: 8 })

        if (!this.isVideo && this.isStaticSupported) {
          Button(this.tr(['锁屏参考', '桌面参考', '关闭参考'][this.guideMode])).height(44).fontSize(13)
            .backgroundColor('#66000000').fontColor(Color.White)
            .onClick((): void => { this.guideMode = (this.guideMode + 1) % 3; })
        }
        if (this.isVideo && this.mediaError.length === 0 && this.videoHasAudio) {
          // 静音键：只在视频有音轨时出现。
          Column() {
            SymbolGlyph(this.videoMuted ? $r('sys.symbol.speaker_slash_fill') : $r('sys.symbol.speaker_wave_2_fill'))
              .fontSize(17)
              .fontColor(['#FFFFFF'])
          }
          .width(40)
          .height(40)
          .borderRadius(20)
          .justifyContent(FlexAlign.Center)
          .margin({ right: 8 })
          .backgroundColor('rgba(0,0,0,0.28)')
          .backdropBlur(20)
          .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
          .responseRegion({ x: -2, y: -2, width: 44, height: 44 })
          .accessibilityText(this.tr(this.videoMuted ? '已静音，点击打开声音' : '正在播放声音，点击静音'))
          .onClick(() => {
            this.videoMuted = !this.videoMuted;
          })
        }
        if (this.isVideo && this.mediaError.length === 0) {
          // 铺满 / 完整 切换：铺满即设为壁纸时的裁切效果。
          Row({ space: 4 }) {
            SymbolGlyph(this.videoFill ? $r('sys.symbol.arrow_down_right_and_arrow_up_left')
              : $r('sys.symbol.arrow_up_left_and_arrow_down_right'))
              .fontSize(14)
              .fontColor(['#FFFFFF'])
            Text(this.tr(this.videoFill ? '铺满' : '完整'))
              .fontSize(13)
              .fontColor('#FFFFFF')
          }
          .height(36)
          .padding({ left: 12, right: 12 })
          .borderRadius(18)
          .backgroundColor('rgba(0,0,0,0.28)')
          .backdropBlur(20)
          .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
          .responseRegion({ x: 0, y: -4, width: '100%', height: 44 })
          .accessibilityText(this.tr(this.videoFill ? '当前铺满屏幕，点击切换为完整画面' : '当前完整画面，点击切换为铺满屏幕'))
          .onClick(() => {
            animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, () => {
              this.videoFill = !this.videoFill;
            });
          })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .padding({ top: this.topRectHeight + 6, bottom: 28 })
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [['rgba(0,0,0,0.55)', 0], ['rgba(0,0,0,0.22)', 0.6], ['rgba(0,0,0,0)', 1]],
    })
  }

  private isWideScreen(): boolean {
    return wpIsWide() || wpBreakpoint() === 'md';
  }

  /** 底部玻璃面板：构图参考、主按钮与说明。 */
  @Builder
  private bottomPanel(): void {
    if (this.isVideo) {
      this.videoBottomPanel()
    } else {
      this.imageBottomPanel()
    }
  }

  /**
   * 视频底部面板：选择目标（桌面 / 锁屏 / 两者）→ 播放控制 + “设为壁纸（当前画面）”；
   * 下方是“保存到图库”（系统安全控件）与动态壁纸的真实说明（系统未向第三方开放视频壁纸接口）。
   */
  /**
   * 视频底部操作区（三个动作的层级）：
   * - 主操作（整行、主题色）：转换为实况照片 —— 唯一能让视频成为系统动态壁纸（锁屏）的路径；左侧是播放/暂停。
   * - 次操作（并排两枚）：截取画面设为壁纸（选帧 → 构图 → 静态壁纸）｜保存到图库（系统安全控件）。
   * - 说明：动态壁纸能力的真实边界。
   */
  @Builder
  private videoBottomPanel(): void {
    Column() {
      if (this.mediaError.length === 0) {
        Row({ space: 10 }) {
          Column() {
            SymbolGlyph(this.isVideoPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(20)
              .fontColor(['#FFFFFF'])
          }
          .width(AppTheme.btnLg)
          .height(AppTheme.btnLg)
          .borderRadius(AppTheme.btnLg / 2)
          .justifyContent(FlexAlign.Center)
          .backgroundColor('rgba(255,255,255,0.14)')
          .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
          .opacity(this.isVideoReady && !this.appInBackground ? 1 : 0.5)
          .accessibilityText(this.tr(this.isVideoPlaying ? '暂停视频预览' : '继续视频预览'))
          .onClick(() => this.toggleVideoPlayback())
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.livephoto'))
              .fontSize(20)
              .fontColor([this.pal().onPrimary])
            Column() {
              Text(this.tr('转换为实况照片'))
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.pal().onPrimary)
              Text(this.tr('可设为锁屏和桌面动态壁纸'))
                .fontSize(11)
                .fontColor(this.pal().onPrimary)
                .opacity(0.8)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .layoutWeight(1)
          .height(AppTheme.btnLg)
          .justifyContent(FlexAlign.Center)
          .borderRadius(AppTheme.btnLg / 2)
          .backgroundColor(this.pal().primary)
          .opacity(this.isVideoReady && !this.appInBackground ? 1 : 0.5)
          .accessibilityText(this.tr('转换为实况照片，可设为锁屏和桌面动态壁纸'))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
          .onClick(() => this.openMovingPhotoEditor())
        }
        .width('100%')
        Row({ space: 10 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.picture_fill'))
              .fontSize(16)
              .fontColor(['#FFFFFF'])
            Text(this.tr('截取画面'))
              .fontSize(14)
              .fontColor('#FFFFFF')
              .maxLines(1)
          }
          .layoutWeight(1)
          .height(48)
          .justifyContent(FlexAlign.Center)
          .borderRadius(24)
          .backgroundColor('rgba(255,255,255,0.14)')
          .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
          .opacity(this.isVideoReady && !this.appInBackground ? 1 : 0.5)
          .accessibilityText(this.tr('选择视频中的任意一帧设为壁纸'))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .onClick(() => {
            if (this.isVideoReady) {
              this.openFrameStudio();
            }
          })
          Row() {
            SaveButton({
              icon: SaveIconStyle.FULL_FILLED,
              text: SaveDescription.SAVE_TO_GALLERY,
              buttonType: ButtonType.Capsule,
            })
              .width('100%')
              .height(48)
              .fontSize(14)
              .backgroundColor('rgba(255,255,255,0.14)')
              .fontColor('#FFFFFF')
              .iconColor('#FFFFFF')
              .enabled(!this.isExportingMedia && !this.appInBackground)
              .onClick((_event: ClickEvent, result: SaveButtonOnClickResult, error?: BusinessError<void>) => {
                if (result === SaveButtonOnClickResult.SUCCESS) {
                  this.exportVideoToAlbum();
                  return;
                }
                if (this.isActive && !this.appInBackground) {
                  this.openNotice('未获得相册授权', error?.message ?? '系统未授予本次媒体保存权限，请重试。');
                }
              })
          }
          // 安全控件文字被截断时系统会拒绝点击，给它稍宽的比例。
          .layoutWeight(1.3)
          // 「更多导出」：GIF / WebP / 实验室，与转换为实况照片同属动态内容转格式，合并为一个入口。
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.share'))
              .fontSize(16)
              .fontColor(['#FFFFFF'])
            Text(this.tr('更多导出'))
              .fontSize(14)
              .fontColor('#FFFFFF')
              .maxLines(1)
          }
          .layoutWeight(1)
          .height(48)
          .justifyContent(FlexAlign.Center)
          .borderRadius(24)
          .backgroundColor('rgba(255,255,255,0.14)')
          .border({ width: 0.5, color: 'rgba(255,255,255,0.18)', style: BorderStyle.Solid })
          .opacity(this.isVideoReady && !this.appInBackground ? 1 : 0.5)
          .accessibilityText(this.tr('导出为图片、GIF 或 WebP'))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .onClick(() => {
            if (this.isVideoReady && !this.appInBackground) {
              this.openImageExportFormatSheet();
            }
          })
        }
        .width('100%')
        .margin({ top: 10 })
      }
      // 只保留场景视频的特殊提示；通用说明已在主按钮副标题中。
      if (this.typeSource === 'mpkg-scene-video') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(12)
            .fontColor(['rgba(255,255,255,0.55)'])
          Text(this.tr('这是电脑端导出的场景视频，交互与作者属性不可用。转换为实况照片后，可在图库中设为动态壁纸。'))
            .fontSize(11)
            .lineHeight(16)
            .fontColor('rgba(255,255,255,0.6)')
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 12 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 14 + this.bottomRectHeight })
    .borderRadius({ topLeft: 28, topRight: 28 })
    .backgroundColor('rgba(16,16,20,0.58)')
    .backdropBlur(36)
    .border({ width: { top: 0.5 }, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
  }

  /** 打开实况照片转换页（视频从当前播放位置开始；动图从头开始）。 */
  private openMovingPhotoEditor(): void {
    if (!this.isActive || this.appInBackground || (this.isVideo && !this.isVideoReady)) {
      return;
    }
    if (this.isVideo) {
      try {
        this.videoController.pause();
        this.isVideoPlaying = false;
      } catch (_error) {
        // 播放器未就绪。
      }
    }
    // 视频、动图统一使用有限时间线转换器；声音路线仍在转换页内保留。
    MistStage.push({
      url: 'pages/MotionWallpaperPage',
      params: { filePath: this.filePath, fileName: this.fileName,
        sourceType: this.isVideo ? 'video' : 'animated', startMs: this.isVideo ? Math.round(this.videoTimeSec * 1000) : 0 },
    }).catch((): void => {
      this.openNotice('无法打开实况照片转换', '页面跳转失败，请稍后重试。');
    });
  }

  /** 打开图片化格式选择弹窗；弹窗确认后进入统一的编辑器页面。 */
  private openImageExportFormatSheet(): void {
    if (!this.canOpenImageExport()) {
      return;
    }
    this.showImageExportFormatSheet = true;
  }

  private canOpenImageExport(): boolean {
    return this.isActive && !this.appInBackground && this.filePath.length > 0 && this.mediaError.length === 0 &&
      (this.isVideo ? this.isVideoReady : this.animatedFrameCount > 1);
  }

  /** 打开稳定图片/GIF/WebP 导出编辑器；不改变源文件。 */
  /** 制作桌面动态卡片；已放过卡片时直接更新，否则打开系统卡片页让用户添加。 */
  private async makeMotionCard(): Promise<void> {
    if (this.cardProgress >= 0 || !this.isVideo) { return; }
    this.cardProgress = 0;
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const made: boolean = await buildMotionCard(ctx, this.filePath, this.fileName.replace(/\.[^.]+$/, ''),
      (share: number): void => { this.cardProgress = share; }, (): boolean => !this.isActive);
    this.cardProgress = -1;
    if (!this.isActive) { return; }
    this.showImageExportFormatSheet = false;
    if (!made) { this.openNotice('制作失败', '读不出这段视频的画面，请换一个作品重试。'); return; }
    if (motionCardPlaced(ctx)) { this.openNotice('桌面卡片已更新', '回到桌面即可看到新的画面。'); return; }
    if (!openMotionCardPicker(ctx)) { this.openNotice('卡片已准备好', '在桌面长按 Waleno 图标，选择“卡片”，再点“添加至桌面”。'); }
  }

  private openImageExport(format: string): void {
    if (!this.canOpenImageExport()) {
      return;
    }
    if (this.isVideo) {
      try {
        this.videoController.pause();
        this.isVideoPlaying = false;
      } catch (_error) {
        // 播放器尚未就绪。
      }
    }
    if (format === 'motion') {
      MistStage.push({ url: 'pages/MotionWallpaperPage', params: {
        filePath: this.filePath, fileName: this.fileName, sourceType: this.isVideo ? 'video' : 'animated',
      } }).catch((_error: Error): void => { this.openNotice('无法打开长周期编辑器', '页面跳转失败，请稍后重试。'); });
      return;
    }
    if (format === 'lab') {
      MistStage.push({
        url: 'pages/WallpaperImageExperimentPage',
        params: {
          filePath: this.filePath,
          fileName: this.fileName,
          sourceType: this.isVideo
            ? (this.typeSource === 'mpkg-scene-video' ? 'scene' : 'video')
            : 'animated',
        },
      }).catch((_error: Error): void => {
        this.openNotice('无法打开图片实验室', '页面跳转失败，请稍后重试。');
      });
      return;
    }
    MistStage.push({
      url: 'pages/WallpaperImageExportPage',
      params: {
        filePath: this.filePath,
        fileName: this.fileName,
        sourceType: this.isVideo
          ? (this.typeSource === 'mpkg-scene-video' ? 'scene' : 'video')
          : 'animated',
        format: format,
      },
    }).catch((_error: Error): void => {
      this.openNotice('无法打开图片化编辑器', '页面跳转失败，请稍后重试。');
    });
  }

  @Builder
  private imageBottomPanel(): void {
    Column() {
      if (this.isStaticSupported && this.mediaError.length === 0) {
        Text(this.tr('构图参考'))
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.66)')
          .margin({ bottom: 6 })
        this.wallpaperTargetPicker()
      }
      WpButton({
        label: this.isApplying ? '正在准备图片…'
          : (this.isStaticSupported ? '前往设置壁纸' : this.unsupportedSystemActionLabel()),
        kind: this.isStaticSupported ? WpButtonKind.Primary : WpButtonKind.Secondary,
        isEnabled: this.isStaticSupported && this.mediaError.length === 0 && !this.isApplying &&
          !this.isExportingMedia && !this.appInBackground,
        accessibilityLabel: '按当前构图准备图片，保存到图库后设置壁纸',
        buttonHeight: AppTheme.btnLg,
        onPress: () => this.applyToSystem(),
      })
      if (this.isStaticSupported && this.mediaError.length === 0) {
        Row() {
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule,
          })
            .width('100%')
            .height(AppTheme.btnMd)
            .fontSize(14)
            .backgroundColor('rgba(255,255,255,0.14)')
            .fontColor('#FFFFFF')
            .iconColor('#FFFFFF')
            .enabled(!this.isExportingMedia && !this.isApplying && !this.appInBackground)
            .onClick((_event: ClickEvent, result: SaveButtonOnClickResult, error?: BusinessError<void>) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.exportVideoToAlbum();
                return;
              }
              if (this.isActive && !this.appInBackground) {
                this.openNotice('未获得相册授权', error?.message ?? '系统未授予本次媒体保存权限，请重试。');
              }
            })
        }
        .width('100%')
        .margin({ top: 10 })
      }
      if (this.animatedFrameCount > 1 && this.mediaError.length === 0) {
        WpButton({
          label: '转换为实况照片',
          kind: WpButtonKind.Primary,
          buttonHeight: AppTheme.btnMd,
          isEnabled: this.canOpenImageExport() && !this.isApplying,
          onPress: () => this.openMovingPhotoEditor(),
        })
          .margin({ top: 10 })
        // 选帧与更多导出并排：都是从动图里取内容的次要操作，与视频面板的胶囊行一致。
        Row() {
          WpButton({
            label: '选择其它帧',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            isEnabled: !this.appInBackground && !this.isApplying,
            accessibilityLabel: `选择其它帧（共 ${this.animatedFrameCount} 帧）`,
            onPress: () => this.openFrameStudio(),
          })
            .layoutWeight(1)
            .margin({ right: 10 })
          WpButton({
            label: '更多导出',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            isEnabled: this.canOpenImageExport() && !this.isApplying,
            accessibilityLabel: '导出为图片、GIF 或 WebP',
            onPress: () => this.openImageExportFormatSheet(),
          })
            .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 10 })
      }
      Text(this.tr(this.sourceAwareHint(this.isStaticSupported
        ? (this.isAnimatedImageSource()
          ? '使用首帧准备静态壁纸，也可以先选择其它帧。保存后请在图库中选择“设为壁纸”。'
          : '按当前构图准备图片，保存后在图库中选择“设为壁纸”，再确认桌面或锁屏。')
        : this.unsupportedMediaHint())))
        .fontSize(11)
        .lineHeight(16)
        .fontColor('rgba(255,255,255,0.66)')
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 12 })
      if (!this.isVideo && this.mediaError.length === 0) {
        Row() {
          SymbolGlyph($r('sys.symbol.hand_draw'))
            .fontSize(12)
            .fontColor(['rgba(255,255,255,0.5)'])
            .margin({ right: 4 })
          Text(this.tr('拖动调整构图 · 双指缩放 · 双击还原'))
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.5)')
        }
        .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 14 + this.bottomRectHeight })
    .borderRadius({ topLeft: 28, topRight: 28 })
    .backgroundColor('rgba(16,16,20,0.58)')
    .backdropBlur(36)
    .border({ width: { top: 0.5 }, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
  }

  /** 选择锁屏时叠加系统风格时钟，帮助判断构图是否被时间遮挡。 */
  @Builder
  private lockscreenClock(): void {
    Column() {
      Text(this.tr(this.clockText()))
        .fontSize(76)
        .fontWeight(FontWeight.Medium)
        .fontColor('rgba(255,255,255,0.92)')
        .textShadow({ radius: 12, color: 'rgba(0,0,0,0.28)', offsetX: 0, offsetY: 2 })
      Text(this.tr(this.dateText()))
        .fontSize(16)
        .fontColor('rgba(255,255,255,0.85)')
        .textShadow({ radius: 8, color: 'rgba(0,0,0,0.28)', offsetX: 0, offsetY: 1 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .position({ x: 0, y: this.topRectHeight + 92 })
    .hitTestBehavior(HitTestMode.None)
    .accessibilityText(this.tr('锁屏时间示意'))
  }

  private applyToSystem(): void {
    if (!this.isActive || this.appInBackground || this.filePath.length === 0 || !this.isStaticSupported ||
      this.mediaError.length > 0 || this.isApplying || this.isExportingMedia || this.wallpaperSheetPresented) { return; }
    const sequence: number = ++this.operationSequence;
    const sourcePath: string = this.filePath;
    const title: string = this.displayTitle();
    const context: common.Context = getAppContext();
    const options: StaticWallpaperOptions = { viewportWidth: this.stageWidth, viewportHeight: this.stageHeight,
      focusX: this.cropFocusX, focusY: this.cropFocusY, zoom: this.imageScale };
    this.isApplying = true;
    prepareStaticWallpaper(context, sourcePath, options, (): boolean => !this.isActive || this.appInBackground ||
      sequence !== this.operationSequence || sourcePath !== this.filePath).then((result: StaticWallpaperResult): void => {
      if (!this.isActive || this.appInBackground || sequence !== this.operationSequence) {
        if (result.path.length > 0) { removePreparedWallpaper(context, result.path); }
        return;
      }
      this.isApplying = false;
      if (!result.ok) {
        this.openNotice('无法准备壁纸图片', '图片未能按当前构图导出，请重新打开图片后重试。');
        return;
      }
      if (this.wallpaperSheetCloseTimer !== -1 && typeof clearTimeout === 'function') {
        clearTimeout(this.wallpaperSheetCloseTimer);
        this.wallpaperSheetCloseTimer = -1;
      }
      this.deferredNoticeAfterSaveSheet = false;
      this.discardPreparedWallpaper();
      this.preparedWallpaperPath = result.path;
      this.preparedWallpaperTitle = title;
      this.wallpaperSaveError = '';
      this.wallpaperSheetPresented = true;
      this.showWallpaperSaveSheet = true;
    }).catch((): void => {
      if (this.isActive && sequence === this.operationSequence) {
        this.isApplying = false;
        this.openNotice('无法准备壁纸图片', '图片未能按当前构图导出，请稍后重试。');
      }
    });
  }

  /** 真机上 onDisappear 不一定回调：关闭后再按动画时长兜底，否则按钮一直无响应、缓存通道也一直被占用。 */
  private onWallpaperSheetVisibilityChange(): void {
    if (this.showWallpaperSaveSheet || !this.wallpaperSheetPresented) { return; }
    if (this.wallpaperSheetCloseTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.wallpaperSheetCloseTimer);
      this.wallpaperSheetCloseTimer = -1;
    }
    this.wallpaperSheetCloseTimer = setTimeout((): void => {
      this.wallpaperSheetCloseTimer = -1;
      if (!this.showWallpaperSaveSheet) { this.finishWallpaperSheet(); }
    }, WALLPAPER_SHEET_CLOSE_FALLBACK_MS);
  }

  private finishWallpaperSheet(): void {
    if (this.wallpaperSheetCloseTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.wallpaperSheetCloseTimer);
      this.wallpaperSheetCloseTimer = -1;
    }
    this.wallpaperSheetPresented = false;
    this.discardPreparedWallpaper();
    if (this.deferredNoticeAfterSaveSheet) {
      this.deferredNoticeAfterSaveSheet = false;
      if (this.isActive) {
        this.showNoticeSheet = true;
      }
    }
  }

  private discardPreparedWallpaper(): void {
    const path: string = this.preparedWallpaperPath;
    this.preparedWallpaperPath = '';
    if (path.length > 0) { removePreparedWallpaper(getAppContext(), path); }
  }

  /** 直接在安全控件授权回调中保存已准备的图片，不在临时授权窗口内再裁切或编码。 */
  private savePreparedWallpaper(): void {
    if (!this.isActive || this.appInBackground || !this.showWallpaperSaveSheet ||
      this.preparedWallpaperPath.length === 0 || this.isExportingMedia || this.isApplying) { return; }
    const sequence: number = ++this.operationSequence;
    const path: string = this.preparedWallpaperPath;
    const title: string = this.preparedWallpaperTitle;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.isExportingMedia = true;
    // 异步保存期间由本次闭包持有缓存；关闭面板不能提前删除正在被图库读取的图片。
    this.preparedWallpaperPath = '';
    const saving: Promise<GallerySaveResult> = saveMediaFile(context, path, title, false);
    this.showWallpaperSaveSheet = false;
    saving.then((result: GallerySaveResult): void => {
      if (!this.isActive || sequence !== this.operationSequence) { return; }
      if (!result.ok) {
        if (this.wallpaperSheetPresented) {
          this.noticeTitle = '保存失败';
          this.noticeMessage = '图片未保存，请重新点击“前往设置壁纸”后授权保存。';
          this.noticeGalleryUri = '';
          this.noticeGalleryMime = '';
          this.deferredNoticeAfterSaveSheet = true;
        } else {
          this.openNotice('保存失败', '图片未保存，请重新点击“前往设置壁纸”后授权保存。');
        }
        return;
      }
      if (this.wallpaperSheetPresented) {
        this.noticeTitle = '壁纸图片已保存';
        this.noticeMessage = '请打开刚保存的图片，在图库菜单中选择“设为壁纸”，再确认桌面或锁屏。';
        this.noticeGalleryUri = '';
        this.noticeGalleryMime = '';
        this.deferredNoticeAfterSaveSheet = true;
      } else {
        this.openNotice('壁纸图片已保存', '请打开刚保存的图片，在图库菜单中选择“设为壁纸”，再确认桌面或锁屏。');
      }
      if (/^file:\/\/media\/Photo\/[1-9][0-9]*\/[^?#\s]+$/.test(result.uri ?? '')) {
        this.noticeGalleryUri = result.uri;
        this.noticeGalleryMime = 'image/png';
      }
    }).catch((): void => {
      if (this.isActive && sequence === this.operationSequence) {
        if (this.wallpaperSheetPresented) {
          this.noticeTitle = '保存失败';
          this.noticeMessage = '图片未保存，请稍后重试。';
          this.noticeGalleryUri = '';
          this.noticeGalleryMime = '';
          this.deferredNoticeAfterSaveSheet = true;
        } else {
          this.openNotice('保存失败', '图片未保存，请稍后重试。');
        }
      }
    }).finally((): void => {
      this.isExportingMedia = false;
      removePreparedWallpaper(getAppContext(), path);
    });
  }

  @Builder
  private wallpaperSaveSheet(): void {
    Column({ space: 16 }) {
      Text(this.tr('保存并设置壁纸'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
      Text(this.tr('图片已按当前构图准备好。保存到图库后，打开图片，在菜单中选择“设为壁纸”，再确认桌面或锁屏。'))
        .fontSize(14)
        .fontColor(this.pal().text2)
        .lineHeight(22)
      SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY,
        buttonType: ButtonType.Capsule })
        .width('100%')
        .height(48)
        .fontSize(16)
        .backgroundColor(this.pal().primary)
        .fontColor(this.pal().onPrimary)
        .iconColor(this.pal().onPrimary)
        .enabled(this.preparedWallpaperPath.length > 0 && !this.isExportingMedia && !this.appInBackground)
        .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
          if (result === SaveButtonOnClickResult.SUCCESS) { this.savePreparedWallpaper(); }
          else { this.wallpaperSaveError = '未获得本次保存授权，请重新点击“保存到图库”。'; }
        })
      if (this.wallpaperSaveError.length > 0) {
        Text(this.tr(this.wallpaperSaveError))
          .fontSize(12)
          .fontColor(this.pal().danger)
      }
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 24, bottom: 24 + this.bottomRectHeight })
    .backgroundColor(this.pal().floatBg)
    .borderRadius({ topLeft: 28, topRight: 28 })
  }

  /**
   * 保存到图库：必须在 SaveButton 授权回调中立即调用。使用页面的 UIAbilityContext 与 MediaAssetChangeRequest
   * （旧实现用应用级 Context 调 createAssetWithShortTermPermission，媒体库数据通道创建失败，保存无响应）。
   */
  private exportVideoToAlbum(): void {
    if (!this.isActive || this.appInBackground || this.filePath.length === 0 || this.mediaError.length > 0 ||
      this.isExportingMedia || this.isApplying || this.showWallpaperSaveSheet) {
      return;
    }
    const sequence: number = this.operationSequence + 1;
    this.operationSequence = sequence;
    this.isExportingMedia = true;
    this.noticeGalleryUri = '';
    this.noticeGalleryMime = '';
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const originalPhoto: boolean = this.originalPhotoPath.length > 0;
    const imageMime: string = !originalPhoto && !this.isVideo ? imageGalleryMime(this.filePath) : '';
    saveMediaFile(context, originalPhoto ? this.originalPhotoPath : this.filePath, this.displayTitle(),
      this.isVideo && !originalPhoto).then((result: GallerySaveResult): void => {
      if (!this.isActive || sequence !== this.operationSequence) {
        return;
      }
      this.isExportingMedia = false;
      if (result.ok) {
        this.openNotice(originalPhoto ? '动态 JPG 已保存到图库' : (this.isVideo ? '视频已保存到图库' : '图片已保存到图库'), originalPhoto
          ? '已保留原始图片和内嵌视频，可在图库检查实况识别与壁纸入口。' : this.isVideo
          ? '这是普通视频，系统不会把它当作动态壁纸。想设为动态壁纸，请使用“转换为实况照片”。'
          : '可在图库中打开这张图片并设置为壁纸。');
        if ((originalPhoto || imageMime.length > 0) && /^file:\/\/media\/Photo\/[1-9][0-9]*\/[^?#\s]+$/.test(result.uri ?? '')) {
          this.noticeGalleryUri = result.uri;
          this.noticeGalleryMime = imageMime;
        }
      } else {
        this.openNotice('保存失败', result.errorCode === 201
          ? '系统拒绝访问图库，请重新点击“保存到图库”授权本次保存。'
          : `文件未保存（错误码 ${result.errorCode}），请稍后重试。`);
      }
    }).catch((): void => {
      if (this.isActive && sequence === this.operationSequence) {
        this.isExportingMedia = false;
        this.openNotice('保存失败', '文件未保存，请稍后重试。');
      }
    });
  }



  /** 非静态资源不能复用 JPEG/PNG 文案，操作标签必须说明真实下一步。 */
  private unsupportedSystemActionLabel(): string {
    if (this.isVideo) {
      return '动态壁纸能力未开放';
    }
    if (this.isWebSource()) {
      return 'Web 壁纸仅支持应用内预览';
    }
    if (this.isSceneSource()) {
      return 'Scene 壁纸仅支持应用内预览';
    }
    return '当前资源仅支持应用内预览';
  }

  /** 为视频、Web、Scene 分别给出用户实际可执行的下一步。 */
  private unsupportedMediaHint(): string {
    if (this.isVideo) {
      return '视频仅支持应用内循环预览；可点击“保存到系统相册”，再由系统壁纸设置决定是否支持动态壁纸。';
    }
    if (this.isWebSource()) {
      return '网页壁纸在应用内运行。想放到桌面，请先用“转为动态壁纸”。';
    }
    if (this.isSceneSource()) {
      return 'Scene 壁纸仅在应用内受限预览；复杂 Shader、脚本和音频响应不会进入系统壁纸设置。';
    }
    return '当前资源仅支持应用内预览，不能提交到系统壁纸设置。';
  }

  /** 三级预览继续携带下载页已展示的资源来源，避免把预览副本误读为原始包。 */
  private sourceAwareHint(hint: string): string {
    return `来源：${wallpaperResourceSourceLabel(this.resourceSource)} · ${hint}`;
  }

  /** 视频在后台完成准备时不启动解码，但回到前台仍按自动播放意图恢复。 */
  private onVideoPrepared(): void {
    if (!this.isActive) {
      return;
    }
    this.isVideoReady = true;
    try {
      if (this.appInBackground) {
        this.videoWasPlayingBeforeBackground = true;
        this.videoController.pause();
        this.isVideoPlaying = false;
      } else {
        this.videoController.start();
        this.isVideoPlaying = true;
      }
    } catch (_error) {
      this.isVideoPlaying = false;
    }
  }

  /** 视频预览只控制应用内播放器，不代表系统动态壁纸能力。 */
  private toggleVideoPlayback(): void {
    if (!this.isActive || this.appInBackground || !this.isVideoReady || this.mediaError.length > 0) {
      return;
    }
    try {
      if (this.isVideoPlaying) {
        this.videoController.pause();
        this.isVideoPlaying = false;
      } else {
        this.videoController.start();
        this.isVideoPlaying = true;
      }
    } catch (_error) {
      this.isVideoPlaying = false;
      this.openNotice('视频预览暂不可用', '播放器暂时无法切换状态，请稍后重试。');
    }
  }

  /** 预览页全屏显示画面，状态栏固定为亮色内容；离场时恢复主题系统栏。 */
  private syncChromeForControls(): void {
    const sequence: number = this.chromeSequence + 1;
    this.chromeSequence = sequence;
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    // 预览画面始终延伸到状态栏下方，控件显隐都使用亮色状态栏内容。
    const update: Promise<void> = setImmersivePageChrome(context, true);
    update.then((): void => {
      if (sequence !== this.chromeSequence || !this.isActive) {
        restoreThemedChrome(context);
      }
    });
  }

  @Builder
  noticeSheet(): void {
    ToastSheet({
      title: this.noticeTitle,
      message: this.noticeMessage,
      actionLabel: this.noticeGalleryUri.length > 0
        ? motionConversionText(this.noticeGalleryMime.length > 0 ? '打开已保存的图片' : '打开已保存的动态照片', this.appLanguage)
        : this.tr('知道了'),
      onClosePress: () => {
        if (this.noticeGalleryUri.length > 0) { this.openSavedGallery(); }
        else { this.showNoticeSheet = false; }
      },
    })
      .id(this.noticeGalleryUri.length > 0 ? `preview_saved_photo:${this.noticeGalleryUri}` : 'preview_notice')
  }

  private async openSavedGallery(): Promise<void> {
    if (!this.isActive || this.appInBackground || !this.showNoticeSheet || this.noticeGalleryUri.length === 0) { return; }
    const uri: string = this.noticeGalleryUri;
    const mime: string = this.noticeGalleryMime;
    const sequence: number = this.operationSequence + 1;
    this.operationSequence = sequence;
    this.noticeGalleryUri = '';
    this.noticeGalleryMime = '';
    this.showNoticeSheet = false;
    let opened: boolean = false;
    try {
      const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      opened = mime.length > 0 ? await openGalleryImage(context, uri, mime) : await openGallery(context, uri);
    } catch (_error) { /* 可稍后从图库打开。 */ }
    if (!this.isActive || this.appInBackground || sequence !== this.operationSequence || this.showNoticeSheet) { return; }
    if (!opened) {
      this.openNotice('提示', motionConversionText('已保存，暂时无法打开图库，请稍后重试。', this.appLanguage));
    }
  }

  /**
   * 图片化格式选择：先选择输出路线，再进入与动态照片相同节奏的编辑页。
   * 这里保持选项少而明确，具体时长、帧率、循环和尺寸在下一页统一调整。
   */
  @Builder
  private imageExportFormatSheet(): void {
    Column({ space: 12 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.tr('导出动态图片'))
            .fontSize(20)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.tr('先选择格式，再进入编辑器调整时长、帧率、循环和画面尺寸。'))
            .fontSize(12)
            .lineHeight(17)
            .fontColor('rgba(255,255,255,0.68)')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text('×')
          .fontSize(28)
          .fontColor('rgba(255,255,255,0.72)')
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .accessibilityText(this.tr('取消'))
          .onClick(() => { this.showImageExportFormatSheet = false; })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)


      if (this.isVideo) {
        Row({ space: 12 }) {
          Column() {
            SymbolGlyph($r('sys.symbol.play_circle_fill')).fontSize(22).fontColor(['#7BD88F'])
          }
          .width(46).height(46).borderRadius(23).justifyContent(FlexAlign.Center).backgroundColor('rgba(123,216,143,0.18)')
          Column({ space: 3 }) {
            Text(this.tr('桌面动态卡片')).fontSize(16).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
            Text(this.cardProgress >= 0 ? `${this.tr('正在制作')} ${Math.round(this.cardProgress * 100)}%` : this.tr('在桌面卡片里循环播放前 4 秒，不经过图库'))
              .fontSize(12).fontColor('rgba(255,255,255,0.64)').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text('›').fontSize(26).fontColor('rgba(255,255,255,0.55)')
        }
        .width('100%').padding({ left: 14, right: 12, top: 12, bottom: 12 }).borderRadius(18)
        .backgroundColor('rgba(255,255,255,0.10)').border({ width: 0.5, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
        .enabled(this.cardProgress < 0).accessibilityText(this.tr('桌面动态卡片'))
        .onClick((): void => { this.makeMotionCard(); })
      }

      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.picture_fill'))
            .fontSize(22)
            .fontColor([this.pal().primary])
        }
        .width(46)
        .height(46)
        .borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(hexToRgba(this.pal().primary, 0.18))
        Column({ space: 3 }) {
          Text(this.tr('静态图片'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.tr('JPG / PNG / HEIC，可在编辑器中切换'))
            .fontSize(12)
            .fontColor('rgba(255,255,255,0.64)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        Text('›')
          .fontSize(26)
          .fontColor('rgba(255,255,255,0.55)')
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 0.5, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
      .accessibilityText(this.tr('静态图片，JPG、PNG 或 HEIC，可在编辑器中切换'))
      .onClick(() => {
        this.showImageExportFormatSheet = false;
        this.openImageExport('jpg');
      })

      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.livephoto'))
            .fontSize(22)
            .fontColor(['#FFB84D'])
        }
        .width(46)
        .height(46)
        .borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(255,184,77,0.18)')
        Column({ space: 3 }) {
          Text(this.tr('GIF 动图'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.tr('普通动画图片，不包含声音。'))
            .fontSize(12)
            .fontColor('rgba(255,255,255,0.64)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        Text('›')
          .fontSize(26)
          .fontColor('rgba(255,255,255,0.55)')
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 0.5, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
      .accessibilityText(this.tr('GIF 动图，普通动画图片，不包含声音'))
      .onClick(() => {
        this.showImageExportFormatSheet = false;
        this.openImageExport('gif');
      })

      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.livephoto'))
            .fontSize(22)
            .fontColor(['#A997FF'])
        }
        .width(46)
        .height(46)
        .borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(169,151,255,0.18)')
        Column({ space: 3 }) {
          Text(this.tr('Animated WebP'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.tr('体积更紧凑的普通动画图片，不包含声音。'))
            .fontSize(12)
            .fontColor('rgba(255,255,255,0.64)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        Text('›')
          .fontSize(26)
          .fontColor('rgba(255,255,255,0.55)')
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 0.5, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
      .accessibilityText(this.tr('Animated WebP，体积更紧凑的普通动画图片，不包含声音'))
      .onClick(() => {
        this.showImageExportFormatSheet = false;
        this.openImageExport('webp');
      })

      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(22)
            .fontColor(['#72D6A2'])
        }
        .width(46)
        .height(46)
        .borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(114,214,162,0.18)')
        Column({ space: 3 }) {
          Text(this.tr('实验室'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.tr('APNG、HEIF sequence 和复合图片实验'))
            .fontSize(12)
            .fontColor('rgba(255,255,255,0.64)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        Text('›')
          .fontSize(26)
          .fontColor('rgba(255,255,255,0.55)')
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 0.5, color: 'rgba(255,255,255,0.14)', style: BorderStyle.Solid })
      .accessibilityText(this.tr('实验室，APNG、HEIF sequence 和复合图片实验'))
      .onClick(() => {
        this.showImageExportFormatSheet = false;
        this.openImageExport('lab');
      })

      Text(this.tr('转换不会覆盖源文件。'))
        .fontSize(11)
        .lineHeight(16)
        .fontColor('rgba(255,255,255,0.52)')
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 2 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 18, bottom: 14 + this.bottomRectHeight })
    .borderRadius({ topLeft: 28, topRight: 28 })
    .backgroundColor('rgba(18,18,22,0.98)')
    .backdropBlur(36)
    .border({ width: { top: 0.5 }, color: 'rgba(255,255,255,0.16)', style: BorderStyle.Solid })
  }

  /** 目标分段：正在应用或页面不在前台时不接受切换，胶囊会自动滑回。 */
  @Builder
  private wallpaperTargetPicker(): void {
    Row() {
      WpSegmented({
        labels: ['桌面', '锁屏', '桌面 + 锁屏'],
        selected: Math.max(0, WALLPAPER_TARGETS.indexOf(this.wallpaperTarget)),
        itemHeight: 38,
        labelSize: 14,
        onSelect: (index: number): void => {
          if (this.isActive && !this.appInBackground && !this.isApplying) {
            this.wallpaperTarget = WALLPAPER_TARGETS[index];
          }
        },
      })
    }
    .width('100%')
    .margin({ bottom: 12 })
  }

  // ==================== 铺满预览几何 ====================
  /** 原图按铺满舞台的比例缩放（再乘以手势缩放）后的显示宽度；尺寸未知时返回 0。 */
  private coverWidth(): number {
    if (this.sourceWidth <= 0 || this.sourceHeight <= 0 || this.stageWidth <= 0 || this.stageHeight <= 0) {
      return 0;
    }
    const cover: number = Math.max(this.stageWidth / this.sourceWidth, this.stageHeight / this.sourceHeight);
    return this.sourceWidth * cover * this.imageScale;
  }

  private coverHeight(): number {
    if (this.sourceWidth <= 0 || this.sourceHeight <= 0 || this.stageWidth <= 0 || this.stageHeight <= 0) {
      return 0;
    }
    const cover: number = Math.max(this.stageWidth / this.sourceWidth, this.stageHeight / this.sourceHeight);
    return this.sourceHeight * cover * this.imageScale;
  }

  /** 焦点 0 表示显示原图最左/最上，1 表示最右/最下，与 WallpaperCropService 一致。 */
  private coverOffsetX(): number {
    return -Math.max(0, this.coverWidth() - this.stageWidth) * this.cropFocusX;
  }

  private coverOffsetY(): number {
    return -Math.max(0, this.coverHeight() - this.stageHeight) * this.cropFocusY;
  }

  private showsLockscreenClock(): boolean {
    return this.controlsVisible && this.mediaError.length === 0 &&
      this.wallpaperTarget !== WallpaperApplyTarget.SYSTEM;
  }

  private clockText(): string {
    const now: Date = new Date();
    const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
    return `${pad(now.getHours())}:${pad(now.getMinutes())}`;
  }

  private dateText(): string {
    const now: Date = new Date();
    const weekdays: string[] = ['日', '一', '二', '三', '四', '五', '六'];
    return `${now.getMonth() + 1}月${now.getDate()}日 星期${weekdays[now.getDay()]}`;
  }

  /** 标题去掉扩展名（清单标题或原文件名）。 */
  private displayTitle(): string {
    const name: string = this.fileName.trim();
    const stripped: string = name.replace(/\.(mp4|mov|m4v|mkv|ts|webm|jpg|jpeg|png|apng|gif|webp|avif|avis|heic|heif|heifs?|bmp|tif|tiff|jxl|mng)$/i, '');
    return stripped.length > 0 ? stripped : name;
  }

  /** 副标题：类型 · 分辨率 · 时长 · 大小 · 来源（未知项省略）。 */
  private headerSubtitle(): string {
    const parts: string[] = [this.temporaryFrame ? '截取的画面'
      : (this.typeSource === 'mpkg-scene-video' ? '场景视频' : this.mediaKindLabel().split(' · ')[0])];
    if (this.isVideo && this.videoInfoText.length > 0) {
      parts.push(this.videoInfoText);
    } else if (!this.isVideo && this.sourceWidth > 0 && this.sourceHeight > 0) {
      parts.push(`${this.sourceWidth}×${this.sourceHeight}`);
    }
    if (this.fileSizeBytes > 0) {
      parts.push(this.formatBytes(this.fileSizeBytes));
    }
    parts.push(wallpaperResourceSourceLabel(this.resourceSource));
    return parts.join(' · ');
  }

  private formatBytes(bytes: number): string {
    if (bytes >= 1024 * 1024 * 1024) {
      return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
    }
    if (bytes >= 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    }
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }

  private wallpaperTargetShortLabel(): string {
    if (this.wallpaperTarget === WallpaperApplyTarget.LOCKSCREEN) {
      return '锁屏';
    }
    if (this.wallpaperTarget === WallpaperApplyTarget.BOTH) {
      return '桌面和锁屏';
    }
    return '桌面';
  }

  /** 读取视频分辨率与时长，显示在标题下方。 */
  private loadVideoInfo(): void {
    const path: string = this.filePath;
    probeVideoInfo(path).then((info: VideoInfo): void => {
      if (!this.isActive || path !== this.filePath) {
        return;
      }
      const parts: string[] = [];
      if (info.width > 0 && info.height > 0) {
        parts.push(`${info.width}×${info.height}`);
      }
      if (info.durationMs > 0) {
        const total: number = Math.round(info.durationMs / 1000);
        const minutes: number = Math.floor(total / 60);
        const seconds: number = total % 60;
        parts.push(`${minutes}:${seconds < 10 ? '0' : ''}${seconds}`);
      }
      this.videoInfoText = parts.join(' · ');
      // 有声音的视频默认出声，并显示静音键；没有音轨时保持静音、不显示按钮。
      this.videoHasAudio = info.hasAudio;
      this.videoMuted = !info.hasAudio;
    });
  }

  /** 打开截帧工作台：视频从当前播放位置开始，动图从第一帧开始。 */
  private openFrameStudio(): void {
    if (!this.isActive || this.appInBackground || this.filePath.length === 0) {
      return;
    }
    if (this.isVideo) {
      try {
        this.videoController.pause();
        this.isVideoPlaying = false;
      } catch (_error) {
        // 播放器未就绪。
      }
    }
    MistStage.push({
      url: 'pages/FrameStudioPage',
      params: {
        kind: this.isVideo ? 'video' : 'animated',
        filePath: this.filePath,
        fileName: this.fileName,
        resourceSource: this.resourceSource,
        startMs: Math.round(this.videoTimeSec * 1000),
        limitedNotice: this.limitedNotice,
      },
    }).catch((): void => {
      this.openNotice('无法打开截帧', '页面跳转失败，请稍后重试。');
    });
  }

  private mediaKindLabel(): string {
    if (this.typeSource === 'single-file-moving-photo') { return '实况照片 · 内嵌视频预览'; }
    if (this.isVideo) {
      return '视频 · 应用内预览';
    }
    if (this.isAnimatedImageSource()) {
      return '动图 · 按首帧设为壁纸';
    }
    if (this.isStaticSupported) {
      return '图片 · 预览即裁切效果';
    }
    return '本地资源';
  }

  private wallpaperTargetLabel(target: WallpaperApplyTarget = this.wallpaperTarget): string {
    if (target === WallpaperApplyTarget.LOCKSCREEN) {
      return '锁屏壁纸';
    }
    if (target === WallpaperApplyTarget.BOTH) {
      return '桌面与锁屏壁纸';
    }
    return '桌面壁纸';
  }

  private isAnimatedImageSource(): boolean {
    return this.animatedFrameCount > 1 || /\.(gif|webp|apng|avif|avis|heic|heif|heifs?|jxl|mng)$/i.test(this.fileName);
  }

  private isWebSource(): boolean {
    return /\.(html|htm)$/i.test(this.fileName);
  }

  private isSceneSource(): boolean {
    const normalized: string = this.fileName.trim().toLowerCase();
    return normalized === 'project.json' || normalized.endsWith('.scene.json');
  }

  private openNotice(title: string, message: string): void {
    if (!this.isActive) {
      return;
    }
    this.noticeTitle = title;
    this.noticeMessage = message;
    this.noticeGalleryUri = '';
    this.noticeGalleryMime = '';
    this.showNoticeSheet = true;
  }


  @Builder
  private mediaErrorView(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(44)
        .fontColor([this.pal().danger])
        .margin({ bottom: AppTheme.spacing.md })
      Text(this.tr('无法预览本地文件'))
        .fontSize(AppTheme.fontSize.bodyLarge)
        .fontColor(this.pal().text)
        .margin({ bottom: AppTheme.spacing.xs })
      Text(this.tr(this.mediaError))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .textAlign(TextAlign.Center)
        .width('82%')
      WpButton({
        label: '重新加载',
        kind: WpButtonKind.Secondary,
        buttonHeight: 44,
        onPress: () => {
          if (this.isActive) {
            this.mediaError = '';
            this.isVideoReady = !this.isVideo;
            this.imageScale = 1;
            this.cropFocusX = 0.5;
            this.cropFocusY = 0.5;
          }
        },
      })
        .margin({ top: AppTheme.spacing.lg })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md })
    .backgroundColor(this.pal().bg)
  }

  /** Image/Video 需要 file://<bundleName>/<sandboxPath>，系统壁纸 API 仍使用原始路径。 */
  private toDisplayUri(filePath: string): string {
    if (filePath.length === 0 || filePath.indexOf('file://') === 0) {
      return filePath;
    }
    try {
      return fileUri.getUriFromPath(filePath);
    } catch (_error) {
      return filePath;
    }
  }

  /** 预览层也要限制到应用沙箱，避免伪造路由参数尝试读取外部文件。 */
  private isAppOwnedWallpaperPath(filePath: string): boolean {
    const normalizedPath: string = filePath.trim();
    if (normalizedPath.length === 0 || normalizedPath.indexOf('..') >= 0 ||
      normalizedPath.indexOf('file://') === 0) {
      return false;
    }
    try {
      const context: Context = getAppContext();
      const filesDir: string = context.filesDir.replace(/\/+$/, '');
      const wallpaperRoot: string = `${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`;
      return normalizedPath.indexOf(wallpaperRoot) === 0;
    } catch (_error) {
      return false;
    }
  }

  private pinchStartScale: number = 1;
  private panStartFocusX: number = 0.5;
  private panStartFocusY: number = 0.5;
  private lastPanAt: number = 0;

  private clampImageScale(value: number): number {
    return Math.max(1, Math.min(MAX_WALLPAPER_ZOOM, value));
  }

  private clampFocus(value: number): number {
    return Math.max(0, Math.min(1, value));
  }
}
