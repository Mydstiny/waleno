/**
 * FrameStudioPage.ets — 截帧工作台：从视频或动图中任选一帧，设为系统壁纸。
 *
 * 路由参数：
 *   - kind: 'video' | 'animated'
 *   - filePath: 源文件（应用壁纸目录内）
 *   - fileName: 显示名
 *   - resourceSource: 来源（透传给构图页）
 *   - startMs: 视频起始位置（毫秒，可选）
 *   - limitedNotice: 互动/场景壁纸的权限受限说明（可选）
 *
 * 流程：拖动时间轴或胶片条选帧（视频按毫秒，动图按帧序号，可逐帧微调）→“下一步”以原尺寸截取该帧
 * → 打开现有构图页（LocalWallpaperPreviewPage，图片模式，可缩放/移动构图并选择桌面/锁屏）→ 系统静态壁纸设置。
 * 截取的帧是临时文件，由构图页在离开时删除（FrameCaptureService）。
 *
 * ArkTS strict mode: 禁止 any
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { AppTheme, Palette, paletteFor } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { LiquidSurface } from '../components/liquid/GlassSurface';
import { liquidSlider } from '../components/liquid/LiquidSlider';
import { WpButtonKind } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';
import { getAppContext } from '../services/AppContext';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import { captureVideoFrame, probeVideoInfo, VideoInfo } from '../services/VideoThumbnailService';
import { ApngDecodeSession, openApngDecodeSession } from '../services/ApngDecodeService';
import {
  AnimatedInfo,
  decodeAnimatedFrame,
  newFramePath,
  readAnimatedInfo,
  removeTemporaryFrame,
  saveAnimatedFrame,
} from '../services/FrameCaptureService';

const KIND_VIDEO: string = 'video';
const KIND_ANIMATED: string = 'animated';
const FILMSTRIP_COUNT: number = 8;
const FILMSTRIP_EDGE: number = 160;
const DISPLAY_EDGE: number = 1080;
/** 视频逐帧微调的步长（毫秒），约等于 30fps 的一帧。 */
const VIDEO_STEP_MS: number = 33;
const DECODE_DEBOUNCE_MS: number = 60;

@Entry
@Component
struct FrameStudioPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('haloColor') haloColor: string = '#FFFFFF';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State kind: string = KIND_VIDEO;
  @State filePath: string = '';
  @State fileName: string = '';
  @State limitedNotice: string = '';
  @State durationMs: number = 0;
  @State positionMs: number = 0;
  @State frameCount: number = 0;
  @State frameIndex: number = 0;
  @State displayFrame: image.PixelMap | undefined = undefined;
  @State filmstrip: image.PixelMap[] = [];
  @State filmstripPositions: number[] = [];
  @State isPreparing: boolean = true;
  @State isCapturing: boolean = false;
  @State errorText: string = '';
  private resourceSource: string = '';
  private animated: AnimatedInfo = new AnimatedInfo();
  private videoController: VideoController = new VideoController();
  private decodeTimer: number = -1;
  private decodeSequence: number = 0;
  private isActive: boolean = false;
  private startMs: number = 0;

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** 校验路由传入的文件路径严格位于应用壁纸目录内，拒绝空路径、穿越与反斜杠/NUL。 */
  private isAllowedWallpaperPath(rawPath: string): boolean {
    const normalized: string = rawPath.trim();
    if (normalized.length === 0 || normalized.indexOf('..') >= 0 ||
      normalized.indexOf('\\') >= 0 || normalized.indexOf('\u0000') >= 0 ||
      normalized.indexOf('file://') === 0) {
      return false;
    }
    try {
      const root: string = `${getAppContext().filesDir.replace(/\/+$/, '')}/wallpapers/`;
      return normalized.indexOf(root) === 0;
    } catch (_error) {
      return false;
    }
  }

  aboutToAppear(): void {
    this.isActive = true;
    const params: Record<string, Object> = (router.getParams() ?? {}) as Record<string, Object>;
    this.kind = (params['kind'] as string) === KIND_ANIMATED ? KIND_ANIMATED : KIND_VIDEO;
    const rawFilePath: string = (params['filePath'] as string) ?? '';
    this.fileName = (params['fileName'] as string) ?? '';
    this.resourceSource = (params['resourceSource'] as string) ?? '';
    this.limitedNotice = (params['limitedNotice'] as string) ?? '';
    const start: Object | undefined = params['startMs'];
    this.startMs = typeof start === 'number' && start > 0 ? start : 0;
    setImmersivePageChrome(getContext(this) as common.UIAbilityContext, true).catch((): void => {});
    if (!this.isAllowedWallpaperPath(rawFilePath)) {
      this.filePath = '';
      this.isPreparing = false;
      this.errorText = '仅支持应用内已导入的壁纸文件';
      return;
    }
    this.filePath = rawFilePath.trim();
    if (this.kind === KIND_VIDEO) {
      this.prepareVideo();
    } else {
      this.prepareAnimated();
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.decodeSequence += 1;
    if (this.decodeTimer !== -1) {
      clearTimeout(this.decodeTimer);
      this.decodeTimer = -1;
    }
    if (this.kind === KIND_VIDEO) {
      try {
        this.videoController.stop();
      } catch (_error) {
        // 播放器尚未就绪或已销毁时忽略。
      }
    }
    this.releaseFrame(this.displayFrame);
    this.displayFrame = undefined;
    const strip: image.PixelMap[] = this.filmstrip;
    this.filmstrip = [];
    for (let i: number = 0; i < strip.length; i++) {
      this.releaseFrame(strip[i]);
    }
    restoreThemedChrome(getContext(this) as common.UIAbilityContext);
  }

  onPageShow(): void {
    setImmersivePageChrome(getContext(this) as common.UIAbilityContext, true).catch((): void => {});
  }

  private onAppBackgroundChange(): void {
    if (this.appInBackground && this.kind === KIND_VIDEO) {
      try {
        this.videoController.pause();
      } catch (_error) {
        // 播放器尚未就绪。
      }
    }
  }

  private releaseFrame(frame: image.PixelMap | undefined): void {
    if (frame !== undefined) {
      frame.release().catch((): void => {});
    }
  }

  // ==================== 视频 ====================

  private prepareVideo(): void {
    const path: string = this.filePath;
    probeVideoInfo(path).then((info: VideoInfo): void => {
      if (!this.isActive || path !== this.filePath) {
        return;
      }
      this.durationMs = info.durationMs;
      this.positionMs = Math.min(this.startMs, Math.max(0, info.durationMs));
      if (!this.isPreparing) {
        this.seekVideo(this.positionMs);
      }
      this.buildVideoFilmstrip(path, info);
    }).catch((): void => {
      // 元数据探测失败时播放器仍可继续尝试准备。
    });
  }

  private onVideoPrepared(): void {
    this.isPreparing = false;
    this.seekVideo(this.positionMs);
  }

  private seekVideo(ms: number): void {
    const clamped: number = Math.max(0, Math.min(this.durationMs > 0 ? this.durationMs : ms, ms));
    this.positionMs = clamped;
    try {
      this.videoController.setCurrentTime(clamped / 1000, SeekMode.Accurate);
    } catch (_error) {
      // 播放器尚未就绪时，准备完成后会再定位一次。
    }
  }

  /** 胶片条：在时长内均匀取 8 帧缩略图，顺序生成，单帧失败跳过。 */
  private async buildVideoFilmstrip(path: string, info: VideoInfo): Promise<void> {
    if (info.durationMs <= 0) {
      return;
    }
    let source: fileIo.File | null = null;
    let generator: media.AVImageGenerator | null = null;
    const frames: image.PixelMap[] = [];
    const positions: number[] = [];
    try {
      source = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      generator = await media.createAVImageGenerator();
      generator.fdSrc = { fd: source.fd, offset: 0, length: fileIo.statSync(source.fd).size };
      const scale: number = info.width > 0 && info.height > 0
        ? Math.min(1, FILMSTRIP_EDGE / Math.max(info.width, info.height)) : 1;
      const param: media.PixelMapParams = info.width > 0 && info.height > 0
        ? { width: Math.max(1, Math.round(info.width * scale)), height: Math.max(1, Math.round(info.height * scale)) }
        : {};
      for (let i: number = 0; i < FILMSTRIP_COUNT && this.isActive; i++) {
        const ms: number = Math.round(info.durationMs * (i + 0.5) / FILMSTRIP_COUNT);
        try {
          const frame: image.PixelMap = await generator.fetchFrameByTime(ms * 1000,
            media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param);
          frames.push(frame);
          positions.push(ms);
        } catch (_error) {
          // 跳过取不到的位置。
        }
      }
    } catch (_error) {
      // 胶片条只是辅助，失败不影响拖动时间轴选帧。
    } finally {
      if (generator !== null) {
        try {
          await generator.release();
        } catch (_error) {
          // 忽略。
        }
      }
      if (source !== null) {
        try {
          fileIo.closeSync(source);
        } catch (_error) {
          // 忽略。
        }
      }
    }
    if (!this.isActive) {
      for (let i: number = 0; i < frames.length; i++) {
        this.releaseFrame(frames[i]);
      }
      return;
    }
    this.filmstrip = frames;
    this.filmstripPositions = positions;
  }

  // ==================== 动图 ====================

  private prepareAnimated(): void {
    readAnimatedInfo(this.filePath).then((info: AnimatedInfo): void => {
      if (!this.isActive) {
        return;
      }
      this.animated = info;
      this.frameCount = Math.max(1, info.frameCount);
      if (info.frameCount <= 0) {
        this.errorText = '无法读取这张图片的帧';
        this.isPreparing = false;
        return;
      }
      this.showAnimatedFrame(0);
      this.buildAnimatedFilmstrip();
    });
  }

  /** 解码并显示第 index 帧；拖动时按 60ms 防抖，只保留最新一次。 */
  private showAnimatedFrame(index: number): void {
    const clamped: number = Math.max(0, Math.min(this.frameCount - 1, Math.round(index)));
    this.frameIndex = clamped;
    if (this.decodeTimer !== -1) {
      clearTimeout(this.decodeTimer);
    }
    this.decodeTimer = setTimeout((): void => {
      this.decodeTimer = -1;
      this.decodeSequence += 1;
      const sequence: number = this.decodeSequence;
      decodeAnimatedFrame(this.filePath, clamped, DISPLAY_EDGE, this.animated.width, this.animated.height)
        .then((frame: image.PixelMap | null): void => {
          if (!this.isActive || sequence !== this.decodeSequence) {
            this.releaseFrame(frame === null ? undefined : frame);
            return;
          }
          const old: image.PixelMap | undefined = this.displayFrame;
          this.displayFrame = frame === null ? undefined : frame;
          this.releaseFrame(old);
          this.isPreparing = false;
          if (frame === null) {
            this.errorText = '这一帧解码失败，请换一帧';
          } else {
            this.errorText = '';
          }
        });
    }, DECODE_DEBOUNCE_MS);
  }

  private async buildAnimatedFilmstrip(): Promise<void> {
    const count: number = this.frameCount;
    const path: string = this.filePath;
    const frames: image.PixelMap[] = [];
    const positions: number[] = [];
    const slots: number = Math.min(FILMSTRIP_COUNT, count);
    let apngSession: ApngDecodeSession | null = null;
    let source: image.ImageSource | null = null;
    try {
      try {
        apngSession = await openApngDecodeSession(path, (): boolean => !this.isActive);
      } catch (_error) {
        apngSession = null;
      }
      if (apngSession === null) {
        source = image.createImageSource(path);
      }
      const width: number = this.animated.width;
      const height: number = this.animated.height;
      for (let i: number = 0; i < slots && this.isActive; i++) {
        const index: number = Math.min(count - 1, Math.floor(count * (i + 0.5) / slots));
        let frame: image.PixelMap | null = null;
        try {
          if (apngSession !== null) {
            frame = await apngSession.decodeFrame(index, FILMSTRIP_EDGE);
          } else if (source !== null) {
            const options: image.DecodingOptions = { index: index };
            if (width > 0 && height > 0 && Math.max(width, height) > FILMSTRIP_EDGE) {
              const scale: number = FILMSTRIP_EDGE / Math.max(width, height);
              options.desiredSize = {
                width: Math.max(1, Math.round(width * scale)),
                height: Math.max(1, Math.round(height * scale)),
              };
            }
            frame = await source.createPixelMap(options);
          }
        } catch (_error) {
          frame = null;
        }
        if (frame !== null) {
          frames.push(frame);
          positions.push(index);
        }
      }
    } catch (_error) {
      // 胶片条仅作辅助，失败不影响逐帧微调与截取。
    } finally {
      if (apngSession !== null) {
        apngSession.close();
      }
      if (source !== null) {
        try {
          await source.release();
        } catch (_error) {
          // 忽略释放错误。
        }
      }
    }
    if (!this.isActive) {
      for (let i: number = 0; i < frames.length; i++) {
        this.releaseFrame(frames[i]);
      }
      return;
    }
    this.filmstrip = frames;
    this.filmstripPositions = positions;
  }

  /** 动图当前帧在整段中的时间（毫秒），用于显示。 */
  private animatedTimeMs(index: number): number {
    let total: number = 0;
    for (let i: number = 0; i < index && i < this.animated.delays.length; i++) {
      total += this.animated.delays[i];
    }
    return total;
  }

  // ==================== 截取并进入构图 ====================

  private captureAndCompose(): void {
    if (this.isCapturing || this.isPreparing || this.filePath.length === 0 || this.errorText.length > 0) {
      return;
    }
    if (this.kind === KIND_ANIMATED && this.displayFrame === undefined) {
      return;
    }
    this.isCapturing = true;
    const outPath: string = newFramePath();
    const label: string = this.positionLabel();
    const task: Promise<boolean> = this.kind === KIND_VIDEO
      ? captureVideoFrame(this.filePath, this.positionMs, outPath)
      : saveAnimatedFrame(this.filePath, this.frameIndex, outPath);
    task.then((ok: boolean): void => {
      if (!this.isActive) {
        removeTemporaryFrame(outPath);
        return;
      }
      this.isCapturing = false;
      if (!ok) {
        removeTemporaryFrame(outPath);
        this.errorText = '截取失败，请换一帧再试';
        return;
      }
      router.pushUrl({
        url: 'pages/LocalWallpaperPreviewPage',
        params: {
          filePath: outPath,
          fileName: `${this.displayName()} · ${label}`,
          wallpaperType: 'image',
          resourceSource: this.resourceSource,
          temporaryFrame: true,
          limitedNotice: this.limitedNotice,
        },
      }).catch((): void => {
        removeTemporaryFrame(outPath);
        if (this.isActive) {
          this.errorText = '无法打开构图页，请重试';
        }
      });
    }).catch((): void => {
      removeTemporaryFrame(outPath);
      if (this.isActive) {
        this.isCapturing = false;
        this.errorText = '截取失败，请换一帧再试';
      }
    });
  }

  private displayName(): string {
    const name: string = this.fileName.trim()
      .replace(/\.(mp4|mov|m4v|mkv|ts|webm|gif|webp|png|apng|jpg|jpeg|avif|avis|heic|heif|heifs|bmp|tif|tiff|jxl|mng)$/i, '');
    return name.length > 0 ? name : this.tr('壁纸');
  }

  private formatMs(ms: number): string {
    const totalTenths: number = Math.max(0, Math.round(ms / 100));
    const minutes: number = Math.floor(totalTenths / 600);
    const seconds: number = Math.floor((totalTenths % 600) / 10);
    const tenths: number = totalTenths % 10;
    return `${minutes}:${seconds < 10 ? '0' : ''}${seconds}.${tenths}`;
  }

  private positionLabel(): string {
    if (this.kind === KIND_VIDEO) {
      return this.formatMs(this.positionMs);
    }
    return `${this.tr('第')} ${this.frameIndex + 1}/${this.frameCount} ${this.tr('帧')}`;
  }

  private stepFrame(delta: number): void {
    if (this.kind === KIND_VIDEO) {
      this.seekVideo(this.positionMs + delta * VIDEO_STEP_MS);
    } else {
      this.showAnimatedFrame(this.frameIndex + delta);
    }
  }

  private toDisplayUri(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (_error) {
      return path;
    }
  }

  // ==================== 构建 ====================

  @Builder
  stage(): void {
    Stack() {
      if (this.kind === KIND_VIDEO && this.filePath.length > 0) {
        Video({ src: this.toDisplayUri(this.filePath), controller: this.videoController })
          .autoPlay(false)
          .loop(false)
          .muted(true)
          .controls(false)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .onPrepared(() => { this.onVideoPrepared(); })
          .onError(() => {
            this.isPreparing = false;
            this.errorText = '视频无法播放';
          })
      } else if (this.displayFrame !== undefined) {
        Image(this.displayFrame)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.High)
      }
      if (this.isPreparing) {
        LoadingProgress()
          .width(40)
          .height(40)
          .color('#FFFFFF')
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder
  topBar(): void {
    Row() {
      Column() {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(20)
          .fontColor(['#FFFFFF'])
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('rgba(255,255,255,0.12)')
      .accessibilityText(this.tr('返回'))
      .onClick(() => {
        router.back();
      })
      Column() {
        Text(this.tr('选择画面'))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text(this.displayName())
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.65)')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })
      Text(this.positionLabel())
        .fontSize(13)
        .fontColor('#FFFFFF')
        .fontFeature('"tnum" 1')
        .padding({ left: 12, right: 12 })
        .height(32)
        .borderRadius(16)
        .backgroundColor('rgba(255,255,255,0.12)')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.topRectHeight + 6, bottom: 10 })
  }

  @Builder
  filmstripRow(): void {
    if (this.filmstrip.length > 0) {
      Row({ space: 4 }) {
        ForEach(this.filmstrip, (frame: image.PixelMap, index: number) => {
          Image(frame)
            .layoutWeight(1)
            .height(52)
            .objectFit(ImageFit.Cover)
            .borderRadius(6)
            .border({
              width: this.isFilmstripActive(index) ? 2 : 0,
              color: this.pal().primary,
            })
            .opacity(this.isFilmstripActive(index) ? 1 : 0.7)
            .onClick(() => {
              const target: number = this.filmstripPositions[index] ?? 0;
              if (this.kind === KIND_VIDEO) {
                this.seekVideo(target);
              } else {
                this.showAnimatedFrame(target);
              }
            })
        }, (_frame: image.PixelMap, index: number): string => `strip_${index}`)
      }
      .width('100%')
      .margin({ bottom: 10 })
    }
  }

  /** 胶片条中离当前位置最近的一格高亮。 */
  private isFilmstripActive(index: number): boolean {
    const positions: number[] = this.filmstripPositions;
    if (positions.length === 0) {
      return false;
    }
    const current: number = this.kind === KIND_VIDEO ? this.positionMs : this.frameIndex;
    let best: number = 0;
    for (let i: number = 1; i < positions.length; i++) {
      if (Math.abs(positions[i] - current) < Math.abs(positions[best] - current)) {
        best = i;
      }
    }
    return best === index;
  }

  @Builder
  stepButton(icon: Resource, label: string, delta: number): void {
    Column() {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor(['#FFFFFF'])
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(255,255,255,0.12)')
    .accessibilityText(this.tr(label))
    .onClick(() => {
      this.stepFrame(delta);
    })
  }

  @Builder
  controls(): void {
    Column() {
      if (this.limitedNotice.length > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(13)
            .fontColor(['#FFC24B'])
          Text(this.tr(this.limitedNotice))
            .fontSize(11)
            .lineHeight(16)
            .fontColor('rgba(255,255,255,0.75)')
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ bottom: 10 })
      }
      this.filmstripRow()
      Row({ space: 10 }) {
        this.stepButton($r('sys.symbol.chevron_left'), '上一帧', -1)
        Slider({
          value: this.kind === KIND_VIDEO ? this.positionMs : this.frameIndex,
          min: 0,
          max: this.kind === KIND_VIDEO ? Math.max(1, this.durationMs) : Math.max(1, this.frameCount - 1),
          step: this.kind === KIND_VIDEO ? 1 : 1,
          style: SliderStyle.InSet,
        })
          .layoutWeight(1)
          .contentModifier(liquidSlider(this.pal().primary, LiquidSurface.PANEL))
          .accessibilityText(this.tr('拖动选择画面'))
          .onChange((value: number) => {
            if (this.kind === KIND_VIDEO) {
              this.seekVideo(value);
            } else {
              this.showAnimatedFrame(value);
            }
          })
        this.stepButton($r('sys.symbol.chevron_right'), '下一帧', 1)
      }
      .width('100%')
      Row() {
        Text(this.kind === KIND_VIDEO ? this.formatMs(0) : '1')
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.55)')
        Blank()
        Text(this.kind === KIND_VIDEO ? this.formatMs(this.durationMs)
          : `${this.frameCount}${this.animated.delays.length > 0 ? ` · ${this.formatMs(this.animatedTimeMs(this.frameCount))}` : ''}`)
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.55)')
      }
      .width('100%')
      .padding({ left: 54, right: 54 })
      if (this.errorText.length > 0) {
        Text(this.tr(this.errorText))
          .fontSize(12)
          .fontColor('#FF8A80')
          .margin({ top: 6 })
      }
      WpButton({
        label: this.isCapturing ? '正在截取…' : '下一步：构图并设为壁纸',
        kind: WpButtonKind.Primary,
        buttonHeight: AppTheme.btnLg,
        isEnabled: !this.isCapturing && !this.isPreparing && this.filePath.length > 0 &&
          this.errorText.length === 0 && (this.kind === KIND_VIDEO || this.displayFrame !== undefined),
        onPress: () => this.captureAndCompose(),
      })
        .width('100%')
        .margin({ top: 14 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 + this.bottomRectHeight })
    .borderRadius({ topLeft: 28, topRight: 28 })
    .backgroundColor('rgba(16,16,20,0.92)')
  }

  build() {
    Column() {
      this.topBar()
      this.stage()
      this.controls()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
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
}
