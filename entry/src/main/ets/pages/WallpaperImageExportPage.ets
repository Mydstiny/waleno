/**
 * WallpaperImageExportPage.ets — 动态壁纸图片化的稳定编辑器。
 *
 * 当前稳定路线：视频/动图 → JPG、PNG、HEIC 单帧，或 GIF/Animated WebP 多帧。
 * GIF/WebP 是普通动画图片，不等价于 Moving Photo、AOD 或动态锁屏。
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { router, AnimatedDrawableDescriptor } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { getAppContext } from '../services/AppContext';
import { AppTheme, Palette, paletteFor, hexToRgba } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { WpButtonKind } from '../common/DesignTokens';
import { GallerySaveResult, saveMediaFile } from '../services/MovingPhotoService';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import { recordImageExportGalleryImport } from '../services/WallpaperImageExportService';
import { cancelImageExportTask, enqueueImageExportTask, getImageExportTask,
  ImageExportTaskRecord, ImageExportTaskStatus, resumeImageExportTask } from '../services/ImageExportTaskManager';
import {
  ImageExportConfig,
  ImageExportFormat,
  ImageLoopMode,
  ImageExportResult,
  IMAGE_EXPORT_MAX_DURATION_MS,
  IMAGE_EXPORT_MIN_FPS,
  IMAGE_EXPORT_MAX_FPS,
  IMAGE_EXPORT_MAX_ANIMATED_FRAMES,
  IMAGE_EXPORT_MAX_GIF_EDGE,
} from '../model/ImageExport';
import { translateAppText } from '../common/AppI18n';
import { WpSliderRow } from '../components/WpSliderRow';
import { WpSegmented } from '../components/WpSegmented';
import { LiquidSurface } from '../components/liquid/GlassSurface';
import { liquidSwitch } from '../components/liquid/LiquidSwitch';
import { ImageContainer, sniffImageSource } from '../model/ImageSourceFormat';

const STATIC_FORMATS: ImageExportFormat[] = ['jpg', 'png', 'heic'];
const PANEL_PAGE_BG: string = '#0B0B0F';
const PANEL_BG: string = 'rgba(28,28,34,0.92)';
const PANEL_CARD_BG: string = 'rgba(255,255,255,0.06)';
const PANEL_CHIP_BG: string = 'rgba(255,255,255,0.08)';
const PANEL_BORDER: string = 'rgba(255,255,255,0.12)';
const PANEL_TEXT_1: string = 'rgba(255,255,255,0.94)';
const PANEL_TEXT_2: string = 'rgba(255,255,255,0.64)';
const PANEL_TEXT_3: string = 'rgba(255,255,255,0.42)';

@Entry
@Component
struct WallpaperImageExportPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  private pageScroller: Scroller = new Scroller();
  @State filePath: string = '';
  @State fileName: string = 'Wallpaper Engine';
  @State sourceType: 'video' | 'animated' | 'scene' = 'video';
  @State format: ImageExportFormat = 'gif';
  @State durationMs: number = 3000;
  @State fps: number = 10;
  @State maxEdge: number = 540;
  @State loopMode: ImageLoopMode = 'auto';
  @State isRunning: boolean = false;
  @State result: ImageExportResult | null = null;
  @State saveText: string = '';
  @State saving: boolean = false;
  @State taskProgress: number = 0;
  @State taskPhase: string = '';
  @State taskStatus: ImageExportTaskStatus = 'queued';
  @State saveSucceeded: boolean = false;
  @State pageReveal: boolean = false;
  /** 横屏宽屏时左右分栏（预览 | 参数面板）。 */
  @State pageLandscape: boolean = false;
  @State previewPlaying: boolean = true;
  @State previewContainer: ImageContainer = 'unknown';
  private previewSourcePath: string = '';
  private previewProbeSequence: number = 0;
  private previewDrawable: AnimatedDrawableDescriptor | null = null;
  private previewDrawablePath: string = '';
  private isActive: boolean = false;
  private operation: number = 0;
  private taskId: string = '';
  private taskTimer: number = -1;
  private revealTimer: number = -1;
  private previewController: VideoController = new VideoController();

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** 深色沉浸编辑页使用暗底调色板，保证主色与语义色在深色玻璃面板上始终清晰可读。 */
  private darkPal(): Palette {
    return paletteFor('dark', this.accentColor);
  }

  private invalidateResult(): void {
    if (this.result !== null || this.saveText.length > 0 || this.saveSucceeded) {
      this.result = null;
      this.saveText = '';
      this.saveSucceeded = false;
    }
  }

  private animatedPreviewDrawable(): AnimatedDrawableDescriptor {
    if (this.previewDrawable === null || this.previewDrawablePath !== this.filePath) {
      this.previewDrawable = new AnimatedDrawableDescriptor(this.toUri(this.filePath));
      this.previewDrawablePath = this.filePath;
    }
    return this.previewDrawable;
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.operation += 1;
    this.previewProbeSequence += 1;
    this.previewSourcePath = '';
    this.previewContainer = 'unknown';
    this.previewDrawable = null;
    this.previewDrawablePath = '';
    this.pageReveal = false;
    this.previewPlaying = true;
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
    }
    this.revealTimer = setTimeout((): void => {
      if (this.isActive) {
        this.pageReveal = true;
      }
      this.revealTimer = -1;
    }, 40);
    // 深色沉浸画布：固定浅色状态栏文字，避免浅色模式下黑字叠在深色顶栏上看不清。
    setImmersivePageChrome(getContext(this) as common.UIAbilityContext, true).catch((): void => {});
    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    if (params === null) {
      return;
    }
    this.filePath = (params['filePath'] as string) ?? '';
    this.fileName = (params['fileName'] as string) ?? 'Waleno';
    const rawType: string = ((params['sourceType'] as string) ?? 'video').toLowerCase();
    this.sourceType = rawType === 'animated' ? 'animated' : rawType === 'scene' ? 'scene' : 'video';
    if (/\.(gif|webp|apng|avif|avis|heic|heif|jxl|mng)$/i.test(this.filePath)) {
      this.sourceType = 'animated';
    }
    this.loadPreviewContainer().catch((): void => {});
    const rawFormat: string = ((params['format'] as string) ?? 'gif').toLowerCase();
    if (rawFormat === 'jpg' || rawFormat === 'png' || rawFormat === 'heic' ||
      rawFormat === 'gif' || rawFormat === 'webp') {
      this.format = rawFormat as ImageExportFormat;
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.operation += 1;
    this.previewProbeSequence += 1;
    this.previewDrawable = null;
    this.previewDrawablePath = '';
    this.stopTaskPolling();
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    try {
      this.previewController.pause();
    } catch (_error) {
      // 预览尚未挂载或正在释放时由组件自身收敛。
    }
    restoreThemedChrome(getContext(this) as common.UIAbilityContext).catch((): void => {});
  }

  build() {
    // 与“转换为实况照片”页同一套布局：顶部返回与标题，中部预览，底部深色玻璃面板放滑杆参数与操作。
    Column() {
      Row({ space: 12 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([PANEL_TEXT_1])
        }
        .type(ButtonType.Circle).width(40).height(40).backgroundColor(PANEL_CHIP_BG)
        .accessibilityText(this.tr('返回'))
        .onClick((): void => { router.back(); })
        Column({ space: 2 }) {
          Text(this.tr(this.pageTitle())).fontSize(18).fontWeight(FontWeight.Medium).fontColor(PANEL_TEXT_1)
          Text(this.fileName).fontSize(12).fontColor(PANEL_TEXT_3).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1)
      }
      .width('100%').padding({ left: 16, right: 16, top: this.topRectHeight + 8, bottom: 8 })

      // 竖屏上下排布；横屏宽屏左右分栏，面板固定宽度贴右侧。
      Flex({ direction: this.pageLandscape ? FlexDirection.Row : FlexDirection.Column }) {
      Row() {
        this.previewStage()
      }
      .flexGrow(1).flexShrink(1).width(this.pageLandscape ? 0 : '100%').height(this.pageLandscape ? '100%' : 0)
      .padding({ left: 20, right: 20, top: 4, bottom: 16 })

      Column({ space: 16 }) {
        if (this.filePath.length === 0) {
          this.emptySourceCard()
        } else {
          Scroll(this.pageScroller) {
            Column({ space: 16 }) {
              this.exportControls()
              if (this.result !== null && this.result.errorCode !== 'cancelled' && !this.isRunning) {
                this.resultPanel(this.result)
              }
            }
            .width('100%')
          }
          .constraintSize({ maxHeight: this.pageLandscape ? 560 : 360 }).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
          .enabled(!this.isRunning)

          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.info_circle')).fontSize(14).fontColor([PANEL_TEXT_3])
            Text(this.tr(this.isAnimatedFormat()
              ? '动画图片不包含声音，最多 150 帧；源文件不会被覆盖。'
              : '静态图片只保留当前首帧；源文件不会被覆盖。'))
              .fontSize(11).lineHeight(15).fontColor(PANEL_TEXT_3).layoutWeight(1)
          }
          .width('100%').alignItems(VerticalAlign.Top)

          if (this.isRunning) {
            this.runningPanel()
          } else if (this.taskStatus === 'paused' && this.taskId.length > 0) {
            WpButton({ label: '恢复任务', kind: WpButtonKind.Secondary, buttonHeight: 48, isEnabled: true,
              onPress: () => this.resumeTask() })
          } else {
            Button(this.tr(this.result !== null ? '重新导出' : '开始导出'))
              .width('100%').height(48).fontSize(16).fontWeight(FontWeight.Medium)
              .fontColor(this.darkPal().onPrimary).backgroundColor(this.darkPal().primary)
              .onClick((): void => { this.startExport(); })
          }
        }
      }
      .width(this.pageLandscape ? 520 : '100%').constraintSize({ maxWidth: 680 })
      .flexShrink(0)
      .alignSelf(this.pageLandscape ? ItemAlign.Center : ItemAlign.Center)
      .margin({ right: this.pageLandscape ? 20 : 0, bottom: this.pageLandscape ? 16 + this.bottomRectHeight : 0 })
      .padding({ left: 20, right: 20, top: 20, bottom: this.pageLandscape ? 20 : 16 + this.bottomRectHeight })
      .borderRadius(this.pageLandscape ? 28 : { topLeft: 28, topRight: 28 })
      .backgroundColor(PANEL_BG)
      .border({ width: this.pageLandscape ? 0.5 : { top: 0.5 }, color: 'rgba(255,255,255,0.12)', style: BorderStyle.Solid })
      .opacity(this.pageReveal ? 1 : 0)
      .translate({ x: this.pageLandscape && !this.pageReveal ? 24 : 0, y: !this.pageLandscape && !this.pageReveal ? 18 : 0 })
      .animation({ duration: 360, curve: Curve.FastOutSlowIn })
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%').height('100%').backgroundColor(PANEL_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange((_old: Area, next: Area): void => {
      this.pageLandscape = Number(next.width) > Number(next.height) && Number(next.width) >= 840;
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

  private openMovingPhotoConverter(): void {
    router.pushUrl({ url: 'pages/MotionWallpaperPage', params: { filePath: this.filePath,
      fileName: this.fileName, sourceType: this.sourceType === 'animated' ? 'animated' : 'video', startMs: 0 } })
      .catch((): void => {});
  }

  private pageTitle(): string {
    if (this.format === 'gif') { return '导出 GIF 动图'; }
    if (this.format === 'webp') { return '导出 WebP 动图'; }
    return '导出静态图片';
  }

  /** 静态图片的文件类型：分段选择（JPG/PNG/HEIC 是互斥的文件格式，不适合做成滑杆）。 */
  @Builder
  private staticTypeSegment(): void {
    WpSegmented({
      labels: STATIC_FORMATS.map((value: ImageExportFormat): string => value.toUpperCase()),
      selected: STATIC_FORMATS.indexOf(this.format),
      neutral: true,
      onSelect: (index: number): void => {
        this.format = STATIC_FORMATS[index];
        this.invalidateResult();
      },
    })
  }

  /** 当前时长下帧率上限：总帧数不超过 150。 */
  private maxFpsForDuration(): number {
    return Math.max(IMAGE_EXPORT_MIN_FPS, Math.min(IMAGE_EXPORT_MAX_FPS,
      Math.floor(IMAGE_EXPORT_MAX_ANIMATED_FRAMES * 1000 / Math.max(1, this.durationMs))));
  }

  @Builder
  private exportControls(): void {
    Column({ space: 16 }) {
      if (!this.isAnimatedFormat()) {
        Column({ space: 8 }) {
          Text(this.tr('文件类型')).fontSize(14).fontColor(PANEL_TEXT_1).width('100%')
          this.staticTypeSegment()
        }
      } else {
        WpSliderRow({ title: '时长', valueText: `${(this.durationMs / 1000).toFixed(1)} ${this.tr('秒')}`, current: this.durationMs, min: 200, max: IMAGE_EXPORT_MAX_DURATION_MS, step: 100, leftHint: '0.2 秒', rightHint: '10 秒', onValueChange: (v: number): void => {
            const nextDuration: number = Math.max(200, Math.min(IMAGE_EXPORT_MAX_DURATION_MS, Math.round(v / 100) * 100));
            const changed: boolean = nextDuration !== this.durationMs;
            this.durationMs = nextDuration;
            this.fps = Math.min(this.fps, this.maxFpsForDuration());
            if (changed) {
              this.invalidateResult();
            }
          } })
        WpSliderRow({ title: '帧率', valueText: `${this.fps} fps · ${Math.max(1, Math.round(this.durationMs * this.fps / 1000))} ${this.tr('帧')}`, current: this.fps, min: IMAGE_EXPORT_MIN_FPS, max: this.maxFpsForDuration(), step: 1, leftHint: '更小', rightHint: '更流畅', onValueChange: (v: number): void => {
            const nextFps: number = Math.max(IMAGE_EXPORT_MIN_FPS, Math.min(this.maxFpsForDuration(), Math.round(v)));
            if (nextFps !== this.fps) {
              this.fps = nextFps;
              this.invalidateResult();
            }
          } })
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(this.tr('首尾往返衔接')).fontSize(14).fontColor(PANEL_TEXT_1)
            Text(this.tr(this.loopMode === 'repeat' ? '按原速自然重复' : '源片段较短时往返播放，避免硬接缝'))
              .fontSize(11).fontColor(PANEL_TEXT_3)
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.loopMode !== 'repeat' })
            .contentModifier(liquidSwitch(this.darkPal().primary, LiquidSurface.PANEL))
            .selectedColor(this.darkPal().primary)
            .onChange((on: boolean): void => {
              const nextMode: ImageLoopMode = on ? 'auto' : 'repeat';
              if (this.loopMode !== nextMode) {
                this.loopMode = nextMode;
                this.invalidateResult();
              }
            })
        }
        .width('100%')
      }
      WpSliderRow({ title: '清晰度', valueText: `${this.tr('最长边')} ${this.maxEdge} px`, current: this.maxEdge, min: 240, max: IMAGE_EXPORT_MAX_GIF_EDGE, step: 20, leftHint: '更小文件', rightHint: '更清晰', onValueChange: (v: number): void => {
          const nextEdge: number = Math.max(240, Math.min(IMAGE_EXPORT_MAX_GIF_EDGE, Math.round(v / 20) * 20));
          if (nextEdge !== this.maxEdge) {
            this.maxEdge = nextEdge;
            this.invalidateResult();
          }
        } })
    }
    .width('100%')
  }

  @Builder
  private previewStage(): void {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (this.useNativeAnimatedPreview()) {
        // 直接把 GIF/WebP 路径交给 Image 可能只显示首帧；缓存 AnimatedDrawableDescriptor
        // 避免滑杆更新或进度轮询时重复重建描述符。它仍然只属于前台 UI，不是系统壁纸入口。
        Image(this.animatedPreviewDrawable())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else if (this.filePath.length > 0 && this.sourceType === 'animated') {
        // 当前设备的 APNG 动画描述符会在 native 层崩溃，不能用 try/catch 保护。
        // 此处仅显示封面；有界自有解码器仍负责完整动画导出。
        Image(this.toUri(this.filePath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else if (this.filePath.length > 0) {
        Video({ src: this.toUri(this.filePath), controller: this.previewController })
          .autoPlay(true)
          .loop(true)
          .muted(true)
          .controls(false)
          .objectFit(ImageFit.Cover)
          .width('100%')
          .height('100%')
      } else {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.picture_fill'))
            .fontSize(34)
            .fontColor(['rgba(255,255,255,0.65)'])
          Text(this.tr('等待素材'))
            .fontSize(14)
            .fontColor('rgba(255,255,255,0.72)')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
      Column({ space: 3 }) {
        Text(this.tr(this.formatTitle()))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text(this.tr(this.sourceType === 'animated' && !this.useNativeAnimatedPreview()
          ? '源预览显示封面，转换时读取全部动画帧'
          : this.isAnimatedFormat() ? '预览静音；导出动画图片不包含声音' : '预览静音；静态输出只保留画面'))
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.68)')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 16 })
      .linearGradient({
        direction: GradientDirection.Top,
        colors: [['rgba(0,0,0,0)', 0], ['rgba(0,0,0,0.78)', 1]],
      })
      Row() {
        Text(this.tr(this.sourceLabel()))
          .fontSize(11)
          .fontColor('#FFFFFF')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(0,0,0,0.44)')
        Blank().layoutWeight(1)
        Column() {
          SymbolGlyph(this.previewPlaying
            ? $r('sys.symbol.pause_fill')
            : $r('sys.symbol.play_fill'))
            .fontSize(17)
            .fontColor(['#FFFFFF'])
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .borderRadius(20)
        .backgroundColor('rgba(0,0,0,0.44)')
        .border({ width: 0.5, color: 'rgba(255,255,255,0.28)', style: BorderStyle.Solid })
        .accessibilityText(this.tr(this.previewPlaying ? '暂停预览' : '播放预览'))
        .visibility(this.sourceType === 'animated' ? Visibility.None : Visibility.Visible)
        .onClick(() => this.togglePreview())
      }
      .width('100%')
      .padding({ left: 14, right: 14 })
      .position({ x: 0, y: 12 })
    }
    .width('100%')
    .height('100%')
    .borderRadius(26)
    .clip(true)
    .backgroundColor('#000000')
    .border({ width: 1, color: 'rgba(255,255,255,0.14)' })
    .shadow({ radius: 18, color: 'rgba(0,0,0,0.22)', offsetY: 6 })
  }

  private useNativeAnimatedPreview(): boolean {
    return this.isActive && this.filePath.length > 0 && this.sourceType === 'animated' &&
      this.previewSourcePath === this.filePath &&
      (this.previewContainer === 'gif' || this.previewContainer === 'webp');
  }

  private async loadPreviewContainer(): Promise<void> {
    const sequence: number = ++this.previewProbeSequence;
    const path: string = this.filePath;
    this.previewSourcePath = '';
    this.previewContainer = 'unknown';
    if (!this.isActive || path.length === 0 || this.sourceType !== 'animated') {
      return;
    }
    let source: fileIo.File | null = null;
    let container: ImageContainer = 'unknown';
    try {
      source = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
      const buffer: ArrayBuffer = new ArrayBuffer(64 * 1024);
      const count: number = await fileIo.read(source.fd, buffer, { offset: 0, length: buffer.byteLength });
      if (count > 0 && count <= buffer.byteLength) {
        container = sniffImageSource(new Uint8Array(buffer, 0, count)).container;
      }
    } catch (_error) {
      // 文件名和路由提示不能放行原生动画描述符；读取失败时保留封面预览。
    } finally {
      if (source !== null) {
        try {
          await fileIo.close(source);
        } catch (_error) {
          // 关闭失败不改变已经读取到的容器提示。
        }
      }
    }
    if (!this.isActive || sequence !== this.previewProbeSequence || path !== this.filePath) {
      return;
    }
    this.previewSourcePath = path;
    this.previewContainer = container;
  }

  private togglePreview(): void {
    if (this.filePath.length === 0 || this.sourceType === 'animated') {
      return;
    }
    this.previewPlaying = !this.previewPlaying;
    try {
      if (this.previewPlaying) {
        this.previewController.start();
      } else {
        this.previewController.pause();
      }
    } catch (_error) {
      // 播放器尚未挂载时，状态会在下一次页面渲染时收敛。
    }
  }

  @Builder
  private emptySourceCard(): void {
    Column({ space: 8 }) {
      Text(this.tr('没有可编辑的素材')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(PANEL_TEXT_1)
      Text(this.tr('请返回下载或本地库重新打开一段视频、场景视频或动图。'))
        .fontSize(12).fontColor(PANEL_TEXT_2).width('100%')
      WpButton({ label: '返回选择素材', kind: WpButtonKind.Primary, buttonHeight: AppTheme.btnMd,
        onPress: () => router.back() })
    }
    .width('100%')
    .padding(16)
    .borderRadius(20)
    .backgroundColor(PANEL_CARD_BG)
    .border({ width: 1, color: PANEL_BORDER, style: BorderStyle.Solid })
  }

  @Builder
  private runningPanel(): void {
    Column({ space: 8 }) {
      Row() {
        Text(this.tr(this.taskPhase.length > 0 ? this.taskPhase : '正在处理'))
          .fontSize(12).fontColor(PANEL_TEXT_2).layoutWeight(1)
        Text(`${this.taskProgress}%`).fontSize(12).fontColor(this.darkPal().primary)
      }
      Progress({ value: this.taskProgress, total: 100, type: ProgressType.Capsule })
        .color(this.darkPal().primary).width('100%').height(8)
      Text(this.tr('准备素材 → 采样帧 → 编码 → 校验'))
        .fontSize(11).fontColor(PANEL_TEXT_3).width('100%')
      WpButton({ label: '取消导出', kind: WpButtonKind.Secondary, buttonHeight: AppTheme.btnMd,
        isEnabled: this.taskId.length > 0, onPress: () => this.cancelExport() })
    }
    .width('100%').padding(14).borderRadius(20)
    .backgroundColor(PANEL_CARD_BG)
    .border({ width: 1, color: PANEL_BORDER, style: BorderStyle.Solid })
  }

  @Builder
  private resultPanel(result: ImageExportResult): void {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        this.resultStatusIcon(result.ok)
        Column({ space: 2 }) {
          Text(this.tr(result.ok ? '导出完成' : '导出失败'))
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor(result.ok ? this.darkPal().success : this.darkPal().danger)
          Text(this.tr(result.ok ? '输出文件已完成校验，可单独保存到图库。' : '输出未完成，请检查素材或重试。'))
            .fontSize(11)
            .fontColor(PANEL_TEXT_3)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      if (result.ok) {
        Row({ space: 8 }) {
          this.metricCell('输出格式', result.format.toUpperCase())
          this.metricCell('尺寸', `${result.width}×${result.height}`)
        }
        .width('100%')
        Row({ space: 8 }) {
          this.metricCell('帧数', `${result.frameCount} 帧`)
          this.metricCell('文件大小', this.formatBytes(result.fileSizeBytes))
        }
        .width('100%')
        Text(`${this.tr('实际时长')} ${(result.durationMs / 1000).toFixed(2)} s · ${this.tr('源音频')}：${this.tr(result.hasAudio ? '有声音' : '无声音')}`)
          .fontSize(12)
          .fontColor(PANEL_TEXT_2)
          .width('100%')
        if (result.frameTimeMs >= 0) {
          Text(`${this.tr('封面')} ${(result.frameTimeMs / 1000).toFixed(3)} s`)
            .fontSize(12)
            .fontColor(PANEL_TEXT_2)
            .width('100%')
        }
        if (result.format === 'gif' || result.format === 'webp') {
          this.loopSummary(result)
          Text(this.tr(this.localizedSeamExplanation(result.seamExplanation))).fontSize(12).fontColor(PANEL_TEXT_3).width('100%')
        }
        Text(this.tr(result.format === 'gif' || result.format === 'webp'
          ? '图片解码已完成；动画图片不包含声音，系统入口仍需设备验证。'
          : '静态图片已生成，可保存到图库或作为普通静态壁纸。'))
          .fontSize(12)
          .fontColor(PANEL_TEXT_2)
          .width('100%')
        this.verificationGroup(result)
        SaveButton({
          icon: SaveIconStyle.FULL_FILLED,
          text: SaveDescription.SAVE_TO_GALLERY,
          buttonType: ButtonType.Capsule,
        })
          .width('100%')
          .height(48)
          .enabled(!this.saving && !this.saveSucceeded)
          .onClick((_event: ClickEvent, status: SaveButtonOnClickResult, error?: BusinessError<void>) => {
            if (this.saving) {
              return;
            }
            if (status === SaveButtonOnClickResult.SUCCESS) {
              this.saveResultToGallery(result);
            } else {
              this.saveSucceeded = false;
              this.saveText = (error?.message && error.message.length > 0) ? error.message : '未获得图库授权';
            }
          })
        if (this.saveText.length > 0) {
          this.saveFeedback(this.saveText, this.saveSucceeded)
        }
        if (result.ok) {
          // 实况照片统一由“转换为实况照片”页处理：直接使用同一源文件，不在这里重复一套生成流程。
          WpButton({
            label: '转换为实况照片',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            isEnabled: !this.isRunning && this.filePath.length > 0,
            onPress: () => this.openMovingPhotoConverter(),
          })
        }
      } else {
        Text(this.tr(result.message)).fontSize(13).fontColor(PANEL_TEXT_2).width('100%')
        WpButton({
          label: '重新导出',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          isEnabled: !this.isRunning && this.filePath.length > 0,
          onPress: () => this.startExport(),
        })
      }
    }
    .width('100%')
    .padding(16)
    .borderRadius(20)
    .backgroundColor(PANEL_CARD_BG)
    .border({ width: 1, color: PANEL_BORDER, style: BorderStyle.Solid })
    .shadow({ radius: 14, color: 'rgba(0,0,0,0.18)', offsetY: 4 })
  }

  @Builder
  private resultStatusIcon(ok: boolean): void {
    Column() {
      SymbolGlyph(ok ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(18)
        .fontColor([ok ? this.darkPal().success : this.darkPal().danger])
    }
    .width(36)
    .height(36)
    .justifyContent(FlexAlign.Center)
    .borderRadius(18)
    .backgroundColor(hexToRgba(ok ? this.darkPal().success : this.darkPal().danger, 0.14))
  }

  @Builder
  private metricCell(label: string, value: string): void {
    Column({ space: 2 }) {
      Text(this.tr(label))
        .fontSize(11)
        .fontColor(PANEL_TEXT_3)
      Text(value)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(PANEL_TEXT_1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor(PANEL_CHIP_BG)
  }

  @Builder
  private loopSummary(result: ImageExportResult): void {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.arrow_clockwise'))
        .fontSize(15)
        .fontColor([this.darkPal().primary])
      Text(this.tr(`循环策略：${result.loopStrategy}`))
        .fontSize(12)
        .fontColor(PANEL_TEXT_1)
        .layoutWeight(1)
      Text(`${this.tr('接缝')} ${(result.seamScore * 100).toFixed(0)} · ${this.tr('重影')} ${(result.ghostingRisk * 100).toFixed(0)}%`)
        .fontSize(11)
        .fontColor(PANEL_TEXT_2)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor(hexToRgba(this.darkPal().primary, 0.14))
  }

  @Builder
  private verificationGroup(result: ImageExportResult): void {
    Column({ space: 6 }) {
      Text(this.tr('验证层级'))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(PANEL_TEXT_2)
        .width('100%')
      Row({ space: 6 }) {
        this.verificationBadge('L0 文件', result.ok)
        this.verificationBadge('L1 解码', result.imageDecoded)
        if (result.format === 'gif' || result.format === 'webp') {
          this.verificationBadge('L2 动画', result.animationDecoded)
        }
      }
      .width('100%')
      Row({ space: 6 }) {
        this.verificationBadge('L3 图库', result.galleryImportValid)
        if (result.format === 'gif' || result.format === 'webp') {
          this.verificationBadge('L4 播放', result.galleryAnimationValid)
        }
      }
      .width('100%')
      Text(this.tr('AOD、锁屏和重启保持仍需系统级实测。'))
        .fontSize(11)
        .fontColor(PANEL_TEXT_3)
        .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(14)
    .backgroundColor(PANEL_CHIP_BG)
  }

  @Builder
  private verificationBadge(label: string, passed: boolean): void {
    Row({ space: 4 }) {
      SymbolGlyph(passed ? $r('sys.symbol.checkmark') : $r('sys.symbol.info_circle'))
        .fontSize(11)
        .fontColor([passed ? this.darkPal().success : PANEL_TEXT_3])
      Text(this.tr(label))
        .fontSize(11)
        .fontColor(passed ? PANEL_TEXT_1 : PANEL_TEXT_3)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .height(28)
    .padding({ left: 7, right: 7 })
    .borderRadius(14)
    .backgroundColor(passed ? hexToRgba(this.darkPal().success, 0.14) : PANEL_CARD_BG)
    .border({ width: 1, color: passed ? hexToRgba(this.darkPal().success, 0.28) : PANEL_BORDER,
      style: BorderStyle.Solid })
    .accessibilityText(this.tr(`${label}${passed ? '，已通过' : '，待验证'}`))
  }

  @Builder
  private saveFeedback(text: string, success: boolean): void {
    Row({ space: 8 }) {
      SymbolGlyph(success ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(16)
        .fontColor([success ? this.darkPal().success : this.darkPal().danger])
      Text(this.tr(text))
        .fontSize(12)
        .fontColor(success ? this.darkPal().success : this.darkPal().danger)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor(hexToRgba(success ? this.darkPal().success : this.darkPal().danger, 0.14))
    .accessibilityText(this.tr(text))
  }


  private startExport(): void {
    if (!this.isActive || this.isRunning || this.filePath.length === 0) {
      return;
    }
    this.isRunning = true;
    this.result = null;
    this.saveText = '';
    this.saveSucceeded = false;
    this.taskProgress = 0;
    this.taskPhase = '等待开始';
    this.taskStatus = 'queued';
    const sequence: number = this.operation + 1;
    this.operation = sequence;
    const config: ImageExportConfig = {
      format: this.format,
      sourceType: this.sourceType,
      startMs: 0,
      targetDurationMs: this.durationMs,
      fps: this.fps,
      maxEdge: this.maxEdge,
      loopCount: 0,
      loopMode: this.loopMode,
    };
    this.taskId = enqueueImageExportTask(this.filePath, this.fileName, config, getAppContext());
    this.startTaskPolling(sequence);
  }

  private startTaskPolling(sequence: number): void {
    this.stopTaskPolling();
    this.taskTimer = setInterval((): void => {
      if (!this.isActive || sequence !== this.operation || this.taskId.length === 0) {
        return;
      }
      const task: ImageExportTaskRecord | null = getImageExportTask(this.taskId, getAppContext());
      if (task === null) {
        return;
      }
      this.taskProgress = task.progress;
      this.taskPhase = task.phase;
      this.taskStatus = task.status;
      if (task.status === 'completed' || task.status === 'failed' || task.status === 'cancelled') {
        this.result = (task.status === 'cancelled' || task.result?.errorCode === 'cancelled') ? null : task.result;
        this.isRunning = false;
        this.stopTaskPolling();
      }
    }, 500);
  }

  private stopTaskPolling(): void {
    if (this.taskTimer !== -1) {
      clearInterval(this.taskTimer);
      this.taskTimer = -1;
    }
  }

  private cancelExport(): void {
    if (this.taskId.length === 0) {
      return;
    }
    cancelImageExportTask(this.taskId, getAppContext());
  }

  private resumeTask(): void {
    if (this.taskId.length === 0 || this.isRunning) {
      return;
    }
    this.isRunning = true;
    this.taskPhase = '恢复任务';
    const sequence: number = this.operation + 1;
    this.operation = sequence;
    resumeImageExportTask(this.taskId, getAppContext()).catch((_error: Error): void => {});
    this.startTaskPolling(sequence);
  }

  private verificationSummary(result: ImageExportResult): string {
    const levels: string[] = ['L0 文件生成'];
    if (result.imageDecoded) {
      levels.push('L1 图片解码');
    }
    if (result.animationDecoded) {
      levels.push('L2 动画帧解码');
    }
    if (result.galleryImportValid) {
      levels.push('L3 图库导入');
    }
    if (result.galleryAnimationValid) {
      levels.push('L4 图库动画播放');
    }
    return `${this.tr('已通过')}：${levels.join('、')}；${this.tr('AOD/锁屏/重启保持仍需系统级实测')}`;
  }

  private formatBytes(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
    }
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }

  private sourceLabel(): string {
    if (this.sourceType === 'scene') {
      return '场景源';
    }
    if (this.sourceType === 'animated') {
      return '动图源';
    }
    return '视频源';
  }

  private sourceIcon(): Resource {
    if (this.sourceType === 'animated') {
      return $r('sys.symbol.livephoto');
    }
    if (this.sourceType === 'scene') {
      return $r('sys.symbol.info_circle');
    }
    return $r('sys.symbol.play_circle_fill');
  }

  private toUri(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (_error) {
      return path;
    }
  }

  private isAnimatedFormat(): boolean {
    return this.format === 'gif' || this.format === 'webp';
  }

  private formatTitle(): string {
    if (this.format === 'jpg') {
      return 'JPG 静态图';
    }
    if (this.format === 'png') {
      return 'PNG 静态图';
    }
    if (this.format === 'heic') {
      return 'HEIC 静态图';
    }
    return this.format === 'webp' ? 'Animated WebP' : 'GIF 动图';
  }

  private localizedSeamExplanation(value: string): string {
    return value;
  }

  private saveResultToGallery(result: ImageExportResult): void {
    if (!this.isActive || this.saving || !result.ok || result.outputPath.length === 0) {
      return;
    }
    this.saving = true;
    this.saveText = '';
    const saveOp: number = this.operation;
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    saveMediaFile(ctx, result.outputPath, this.fileName, false).then((saved: GallerySaveResult): void => {
      if (!this.isActive) {
        return;
      }
      this.saving = false;
      recordImageExportGalleryImport(result, saved.ok);
      if (saveOp !== this.operation) {
        return;
      }
      if (saved.ok) {
        // 克隆结果对象触发 ArkUI @State 引用变更，刷新 L3 图库验证徽章。
        const updated: ImageExportResult = {
          ok: result.ok,
          outputPath: result.outputPath,
          format: result.format,
          sourceType: result.sourceType,
          sourceId: result.sourceId,
          sourceDurationMs: result.sourceDurationMs,
          hasAudio: result.hasAudio,
          frameTimeMs: result.frameTimeMs,
          width: result.width,
          height: result.height,
          frameCount: result.frameCount,
          durationMs: result.durationMs,
          fps: result.fps,
          fileSizeBytes: result.fileSizeBytes,
          reportPath: result.reportPath,
          imageDecoded: result.imageDecoded,
          animationDecoded: result.animationDecoded,
          galleryImportValid: true,
          galleryAnimationValid: result.galleryAnimationValid,
          loopStrategy: result.loopStrategy,
          seamScore: result.seamScore,
          ghostingRisk: result.ghostingRisk,
          seamExplanation: result.seamExplanation,
          errorCode: result.errorCode,
          message: result.message,
        };
        this.result = updated;
      }
      this.saveSucceeded = saved.ok;
      this.saveText = saved.ok ? '已保存到图库；系统动态入口仍需单独验证。' : `保存失败（${saved.errorCode}）`;
    }).catch((): void => {
      if (this.isActive) {
        this.saving = false;
        if (saveOp === this.operation) {
          this.saveSucceeded = false;
          this.saveText = '保存失败，请稍后重试';
        }
      }
    });
  }
}
