/** Video/animated inputs share a finite timeline; system replay remains firmware controlled.
 * Compatibility exports at most60frames. Explicit30/60fps exports keep file cadence and bounded duration.
 * Phone and tablet targets are separate; a high file frame rate does not promise a system presentation rate.
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { recordMotionObservation } from '../services/MotionCapabilityService';
import { beginMediaDiagnostics, mediaFailureStage, recordMediaHandoff, updateMediaDiagnostics, updateMediaSourceRate } from '../services/DiagnosticsService';
import { router, display } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { deviceInfo, BusinessError } from '@kit.BasicServicesKit';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { WpSliderRow } from '../components/WpSliderRow';
import { TrimTimeline } from '../components/TrimTimeline';
import { WpSegmented } from '../components/WpSegmented';
import { averageVideoBitrate } from '../model/Mp4AverageBitrate';
import { FileByteSource } from '../services/content/MpkgFileIo';
import { LiquidSurface } from '../components/liquid/GlassSurface';
import { liquidSwitch } from '../components/liquid/LiquidSwitch';
import { AnimatedInfo, readAnimatedInfo } from '../services/FrameCaptureService';
import { probeVideoInfo, VideoInfo } from '../services/VideoThumbnailService';
import { cancelMovingClip, cleanupStaleWork, generateCover, movingClipProgress, movingPhotoWorkDir, removeWorkFile,
  saveMediaFile, saveMovingPhoto, openGallery, GallerySaveResult, exportMovingClip, ClipResult } from '../services/MovingPhotoService';
import { computeFramingLayout, ClipLayout, FRAMING_FILL, FRAMING_MAX, MAX_CLIP_MS } from '../services/MovingPhotoLayout';
import { exportSingleFileMovingPhoto, removeSingleFileMovingPhoto, SingleFileMovingPhotoResult } from '../services/SingleFileMovingPhoto';
import { MotionLengthMode, MotionQuality, MotionTimelinePlan, planMotionTimeline } from '../model/MotionTimeline';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import { motionDurationLimit, motionOutputLayout, fitMotionPreview,
  motionVideoTransitionLimit, followsDisplayOrientation, MotionCanvasOrientation, MOTION_CANVAS_ORIENTATIONS,
  motionCanvasSize, motionCanvasIsLandscape, motionEnlargesSource, MotionOutputQuality, MOTION_OUTPUT_QUALITIES, motionUsesScreenPixels,
  motionOutputQualityHint } from '../model/MotionExportPolicy';
import { loadMotionCanvasOrientation, saveMotionCanvasOrientation, loadMotionOutputQuality,
  saveMotionOutputQuality } from '../services/MotionCanvasPreference';
import { exportMotionTimeline } from '../services/MotionTimelineExportService';
import { LoopSeamMatch } from '../model/LoopSeamSearch';
import { searchVideoLoopSeam, suggestShortClip } from '../services/LoopSeamSearchService';
import { searchAnimatedLoopSeam } from '../services/AnimatedLoopSeamSearchService';
import { MOTION_MAX_REPEATS, assertMotionPlanLimits, motionPlanWithinLimits, motionSourceEndLimit } from '../model/MotionAccessPolicy';
import { motionCapabilitySnapshot } from '../services/MotionCapabilityService';
import { motionConversionText } from '../services/MotionConversionCopy';
import { prepareVideoSource, PreparedVideoSource, PreparedVideoError } from '../services/PreparedVideoSourceService';

/** 页面阶段：调参 → 生成中 → 成品可保存 → 已保存。 */
interface ShortClipUndo {
  start: number;
  end: number;
  length: number;
  quality: MotionQuality;
  mode: MotionLengthMode;
  count: number;
  seam: number;
  single: boolean;
  interpolation: boolean;
  cover: number;
}

type MotionStage = 'edit' | 'busy' | 'ready' | 'saved';

const MIN_PLAY_MS: number = 100;
const PAGE_BG: string = '#0B0B0F';
const PANEL_BG: string = 'rgba(28,28,34,0.92)';
const CHIP_BG: string = 'rgba(255,255,255,0.08)';
const SECTION_BG: string = 'rgba(255,255,255,0.05)';
const TEXT_1: string = 'rgba(255,255,255,0.94)';
const TEXT_2: string = 'rgba(255,255,255,0.64)';
const TEXT_3: string = 'rgba(255,255,255,0.42)';

@Entry
@Component
struct MotionWallpaperPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('appInBackground') @Watch('pauseBackgroundPreview') appInBackground: boolean = false;
  /** 设备能力：不开放时只保留兼容档。 */
  @StorageProp('motionAdvancedEnabled') @Watch('capabilityChanged') advancedMotion: boolean = false;
  @State motionForced: boolean = false;
  /** 手机竖屏：功能重叠的控件合并为入口，点开底部弹窗调整（'' 表示未打开）。 */
  @State entrySheetShown: boolean = false;
  @State entrySheet: string = '';
  private preparingVideoSource: boolean = false;
  @State sourcePath: string = '';
  @State sourceName: string = '';
  @State sourceKind: 'video' | 'animated' = 'video';
  @State sourceDuration: number = 0;
  @State sourceW: number = 0;
  @State sourceH: number = 0;
  @State playMs: number = 4000;
  @State lengthMode: MotionLengthMode = 'duration';
  @State quality: MotionQuality = 'smooth30';
  /** 实验能力默认关闭；只用于无声视频60fps输出。 */
  @State motionInterpolation: boolean = false;
  @State repeatCount: number = 1;
  @State startMs: number = 0;
  /** 源区间右端点，0使用原文件结尾；只有用户操作才改变。 */
  @State sourceEndMs: number = 0;
  @State analyzingSeam: boolean = false;
  @State analyzingMode: 'none' | 'seam' = 'none';
  @State private shortStart: number = -1;
  @State private undoShort: ShortClipUndo | null = null;
  @State seamSuggestion: LoopSeamMatch | null = null;
  @State seamStatus: string = '';
  /** 接缝过渡时长：0 为直接重复，大于 0 为交叉溶解。 */
  @State seamMs: number = 0;
  /** 用户明确选择时处理单轮首尾；普通的一次播放仍保留完整源区间。 */
  @State singleCycleSeam: boolean = false;
  /** 连续取景：0=完整画面，1=铺满屏幕，>1 继续放大；预览与成品使用同一布局。 */
  @State framing: number = FRAMING_FILL;
  @State focusX: number = 0.5;
  @State focusY: number = 0.5;
  /** 封面在成品片段内的时间（毫秒）。 */
  @State coverOffsetMs: number = 0;
  @State sourceHasAudio: boolean = false;
  @State keepAudio: boolean = false;
  /** 取景框实际宽度（vp），用于把导出布局映射到预览。 */
  @State frameW: number = 0;
  @State previewBoxW: number = 0;
  @State previewBoxH: number = 0;
  @State coverPath: string = '';
  /** 当前成品是否为带声音的配对实况。 */
  @State pairedOutput: boolean = false;
  /** 横屏宽屏时左右分栏（预览 | 参数面板）。 */
  @State pageLandscape: boolean = false;
  @State viewportWidth: number = 360;
  private isTablet: boolean = false;
  private panStartX: number = 0.5;
  private panStartY: number = 0.5;
  @State @Watch('onStageChange') stage: MotionStage = 'edit';
  @State generateProgress: number = 0;
  private progressTimer: number = -1;
  @State saving: boolean = false;
  @State savedAssetUri: string = '';
  @State private recognition: string = 'unknown';
  @State private previewLoop: boolean = false;
  @State private headMs: number = 0;
  @State private sourcePlaying: boolean = false;
  /** 取景框上的锁屏时间参考。 */
  @State private showLockClock: boolean = true;
  /** 横屏右栏当前的工具页。 */
  @State private toolIndex: number = 0;
  @State private targetScreen: number = 0;
  @State outputPath: string = '';
  @State clipPath: string = '';
  @State statusText: string = '正在读取源文件…';
  @State outputSummary: string = '';
  private diagnosticRun: number = 0;
  @State outputInterpolationSummary: string = '';
  private active: boolean = false;
  private generation: number = 0;
  private seamGeneration: number = 0;
  private sourceVideoInfo: VideoInfo | null = null;
  /** 壁纸目标尺寸：随画布方向切换而变化，预览与导出布局都依赖它。 */
  @State screenW: number = 1080;
  @State screenH: number = 2330;
  /** 画布方向：自动按设备规则，竖向/横向由用户指定（折叠屏展开时常用横向）。 */
  @State canvasOrientation: MotionCanvasOrientation = 'auto';
  /** 输出画质：近无损按屏幕原生像素与高码率输出；一般压缩保持原有画布与码率。 */
  @State outputQuality: MotionOutputQuality = 'lossless';
  private displayW: number = 0;
  private displayH: number = 0;
  private previewController: VideoController = new VideoController();

  private tr(value: string): string { return motionConversionText(translateAppText(value, this.appLanguage), this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private darkPal(): Palette { return paletteFor('dark', this.accentColor); }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }
  private blocked(): boolean { return this.stage === 'busy' || this.saving || this.analyzingSeam; }
  private toUri(path: string): string { return path.startsWith('file://') ? path : `file://${path}`; }
  private onStageChange(): void {
    if (this.stage === 'busy') {
      this.startProgressTimer();
    } else {
      this.stopProgressTimer();
    }
  }
  private startProgressTimer(): void {
    this.stopProgressTimer();
    this.progressTimer = setInterval((): void => {
      if (!this.active || this.stage !== 'busy') {
        this.stopProgressTimer();
        return;
      }
      if (!this.preparingVideoSource) {
        const p: number = movingClipProgress();
        if (p > 0) {
          this.generateProgress = Math.max(this.generateProgress, Math.min(0.92, p));
        }
      }
    }, 200);
  }
  private stopProgressTimer(): void {
    if (this.progressTimer >= 0) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }
  /** 屏幕旋转、折叠屏展开或窗口尺寸变化后刷新真实屏幕像素与画布尺寸。 */
  private refreshDisplaySize(): void {
    try {
      const screen: display.Display = display.getDefaultDisplaySync();
      this.isTablet = followsDisplayOrientation(deviceInfo.deviceType);
      if (screen.width !== this.displayW || screen.height !== this.displayH) {
        this.displayW = screen.width;
        this.displayH = screen.height;
        this.applyCanvasSize();
        if (!this.blocked() && this.sourceDuration > 0) { this.syncPlayLength(); }
      }
    } catch (_error) {}
  }
  private pauseBackgroundPreview(): void {
    if (this.appInBackground) { this.pausePreview(); this.cancelSeamSearch(); }
  }
  private pausePreview(): void {
    try { this.previewController.pause(); } catch (_error) {}
  }
  onPageHide(): void { this.pausePreview(); this.cancelSeamSearch(); }
  onBackPress(): boolean {
    return false;
  }

  aboutToAppear(): void {
    this.active = true;
    const capability = motionCapabilitySnapshot().access;
    this.motionForced = capability.forced;
    // 未通过检测的设备（含强制打开）默认兼容档，高帧率需用户主动选择。
    if (!capability.supported) { this.quality = 'compatibility'; }
    this.sourceEndMs = 0;
    this.lengthMode = 'duration';
    this.repeatCount = 1;
    this.singleCycleSeam = false;
    this.motionInterpolation = false;
    this.sourceVideoInfo = null;
    this.shortStart = -1;
    this.seamSuggestion = null;
    this.seamStatus = '';
    const params: Record<string, Object> = (router.getParams() ?? {}) as Record<string, Object>;
    this.sourcePath = (params['filePath'] as string) ?? '';
    this.sourceName = (params['fileName'] as string) ?? 'Waleno';
    this.sourceKind = params['sourceType'] === 'animated' ? 'animated' : 'video';
    const requestedStart: Object | undefined = params['startMs'];
    this.startMs = typeof requestedStart === 'number' && Number.isFinite(requestedStart) && requestedStart > 0
      ? Math.round(requestedStart) : 0;
    try {
      const screen: display.Display = display.getDefaultDisplaySync();
      this.isTablet = followsDisplayOrientation(deviceInfo.deviceType);
      this.displayW = screen.width;
      this.displayH = screen.height;
    } catch (_error) {}
    this.canvasOrientation = loadMotionCanvasOrientation(this.ctx());
    this.outputQuality = loadMotionOutputQuality(this.ctx());
    this.applyCanvasSize();
    cleanupStaleWork(this.ctx());
    setImmersivePageChrome(this.ctx(), true).catch((): void => {});
    this.loadSource();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.generation += 1;
    this.seamGeneration += 1;
    this.stopProgressTimer();
    if (this.stage === 'busy' || this.preparingVideoSource) { cancelMovingClip(); }
    // 保存中的文件由保存任务 finally 回收。
    if (!this.saving) { this.clearOutput(); }
    restoreThemedChrome(this.ctx()).catch((): void => {});
  }

  private async loadSource(): Promise<void> {
    const generation: number = ++this.generation;
    try {
      if (this.sourceKind === 'video') {
        const info: VideoInfo = await probeVideoInfo(this.sourcePath);
        if (!this.active || generation !== this.generation) { return; }
        this.sourceW = info.width;
        this.sourceH = info.height;
        this.sourceDuration = info.durationMs;
        this.sourceHasAudio = info.hasAudio;
        this.sourceVideoInfo = info;
      } else {
        const info: AnimatedInfo = await readAnimatedInfo(this.sourcePath);
        if (!this.active || generation !== this.generation) { return; }
        this.sourceW = info.width;
        this.sourceH = info.height;
        this.sourceDuration = info.frameCount > 1
          ? (info.delays.length === info.frameCount ? info.delays.reduce((sum: number, delay: number): number => sum + Math.max(1, delay), 0)
            : info.frameCount * 1000 / 30) : 0;
      }
      // 默认取源周期与 4 秒中较短者：短动图保持完整一轮，长视频保持流畅。
      if (this.sourceDuration > 0) {
        this.startMs = Math.min(this.startMs, this.maxStartMs());
        this.playMs = this.clampPlay(Math.min(4000, Math.max(MIN_PLAY_MS, this.sourceDuration)));
      }
      this.statusText = this.sourceDuration > 0 ? '' : '此来源没有可用的动态帧，请先导出可播放的视频或动图。';
    } catch (_error) {
      if (this.active && generation === this.generation) { this.statusText = '无法读取该来源的动态帧。'; }
    }
  }

  private clampPlay(value: number): number {
    const maximum: number = this.maxPlayMs();
    return Number.isFinite(value) ? Math.max(Math.min(MIN_PLAY_MS, maximum),
      Math.min(maximum, Math.round(value / 100) * 100)) : Math.min(4000, maximum);
  }

  /** 带声音的配对实况与相机实况一致，最长 2.9 秒且不能重复；其余采用所选输出档位的时长上限。 */
  private maxPlayMs(): number {
    if (this.audioRoute()) {
      return Math.max(MIN_PLAY_MS, Math.min(MAX_CLIP_MS, this.sourceEnd() - this.startMs));
    }
    const maximum: number = motionDurationLimit(this.quality);
    const count: number = this.allowedRepeatCount();
    if (count < 1) { return Math.min(maximum, Math.max(100, this.sourceEnd() - this.startMs)); }
    return Math.min(maximum, this.countPlan(count).durationMs);
  }

  private allowedRepeatCount(): number {
    let maximum: number = 0;
    for (let count: number = 1; count <= MOTION_MAX_REPEATS; count++) {
      try { if (!motionPlanWithinLimits(this.countPlan(count))) { break; }maximum = count; }
      catch (_error) { break; }
    }
    return maximum;
  }

  private audioRoute(): boolean {
    return this.sourceKind === 'video' && this.sourceHasAudio && this.keepAudio;
  }

  /** 次数表示完整源周期；溶解会重叠首尾，但不改变源运动速度。 */
  private countPlan(count: number): MotionTimelinePlan {
    return planMotionTimeline({ sourceDurationMs: this.sourceDuration, startMs: this.startMs,
      endMs: this.sourceEnd(), mode: 'count', repeatCount: count, totalDurationMs: this.playMs,
      seam: (count > 1 || this.singleCycleSeam) && this.seamMs > 0 ? 'crossfade' : 'cut',
      transitionMs: Math.max(this.seamStep(), this.seamMs), quality: this.quality });
  }

  /** 只提供在当前档位时长范围内可实际建立的连续次数，不静默截断周期。 */
  private maxRepeatCount(): number {
    if (this.audioRoute() || this.sourceEnd() - this.startMs < MIN_PLAY_MS) { return 0; }
    let low: number = 0;
    let high: number = MOTION_MAX_REPEATS;
    while (low < high) {
      const count: number = Math.ceil((low + high) / 2);
      try {
        if (this.countPlan(count).durationMs > this.maxPlayMs()) { high = count - 1; }
        else { low = count; }
      } catch (_error) { high = count - 1; }
    }
    return low;
  }

  private syncPlayLength(): void {
    this.seamMs = Math.min(this.seamMs, this.maxSeamMs());
    if (this.singleCycleSeam && (this.lengthMode !== 'count' || this.repeatCount !== 1 ||
        this.seamMs <= 0 || !this.singleCycleSeamAvailable())) { this.singleCycleSeam = false; }
    const maximum: number = this.maxRepeatCount();
    if (this.audioRoute() || maximum < 1) {
      this.lengthMode = 'duration';this.singleCycleSeam = false;
    }
    if (this.lengthMode === 'count') {
      this.repeatCount = Math.max(1, Math.min(maximum, this.repeatCount));
      this.playMs = this.countPlan(this.repeatCount).durationMs;
    } else {
      this.playMs = this.clampPlay(this.playMs);
    }
    this.coverOffsetMs = Math.min(this.coverOffsetMs, this.clipLengthMs() - 50);
  }

  private setLengthMode(mode: MotionLengthMode): void {
    if (this.blocked() || this.audioRoute() || (mode === 'count' && this.maxRepeatCount() < 1)) { return; }
    if (mode === this.lengthMode) { return; }
    if (mode === 'count') {
      this.repeatCount = Math.max(1, Math.round(this.playMs / this.countPlan(1).cycleDurationMs));
    }
    this.lengthMode = mode;
    this.singleCycleSeam = false;
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  private setRepeatCount(value: number): void {
    if (this.blocked() || this.audioRoute() || !Number.isFinite(value) || this.maxRepeatCount() < 1) { return; }
    this.lengthMode = 'count';
    this.repeatCount = Math.max(1, Math.min(this.maxRepeatCount(), Math.round(value)));
    if (this.repeatCount !== 1) { this.singleCycleSeam = false; }
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  /** 按当前方向重新计算壁纸目标尺寸。 */
  private applyCanvasSize(): void {
    let type: string = '';
    try { type = deviceInfo.deviceType; } catch (_error) {}
    const size: number[] = this.displayW > 0 && this.displayH > 0
      ? motionCanvasSize(type, this.displayW, this.displayH, this.canvasOrientation)
      : motionCanvasSize(type, 0, 0, this.canvasOrientation);
    this.screenW = size[0];
    this.screenH = size[1];
  }

  private setCanvasOrientation(orientation: MotionCanvasOrientation): void {
    if (this.blocked() || orientation === this.canvasOrientation) { return; }
    this.canvasOrientation = orientation;
    saveMotionCanvasOrientation(this.ctx(), orientation);
    this.applyCanvasSize();
    this.invalidateOutput();
    if (this.sourceDuration > 0) { this.syncPlayLength(); } else { this.seamMs = Math.min(this.seamMs, this.maxSeamMs()); }
  }

  private setOutputQuality(quality: MotionOutputQuality): void {
    if (this.blocked() || quality === this.outputQuality) { return; }
    this.outputQuality = quality;
    saveMotionOutputQuality(this.ctx(), quality);
    this.invalidateOutput();
    if (this.sourceDuration > 0) { this.syncPlayLength(); } else { this.seamMs = Math.min(this.seamMs, this.maxSeamMs()); }
  }

  private outputQualityHintText(): string {
    const out: ClipLayout = this.layout();
    const hint: string = this.tr(motionOutputQualityHint(this.outputQuality, 0, 0));
    if (out.outW <= 0 || out.outH <= 0) { return hint; }
    const enlargement: string = motionEnlargesSource(out) ? ` · ${this.tr('当前取景会放大源画面')}` : '';
    return `${hint} · ${this.tr('目标尺寸')} ${out.outW}×${out.outH}${enlargement}`;
  }

  @Builder
  private outputQualityControls() {
    Column({ space: 8 }) {
      Row() {
        Text(this.tr('输出画质')).fontSize(14).fontColor(TEXT_1)
        Blank()
      }.width('100%')
      WpSegmented({
        labels: ['近无损', '一般压缩'],
        selected: MOTION_OUTPUT_QUALITIES.indexOf(this.outputQuality),
        isEnabled: !this.blocked(),
        onSelect: (index: number): void => { this.setOutputQuality(MOTION_OUTPUT_QUALITIES[index]); },
      })
      Text(this.outputQualityHintText()).fontSize(11).fontColor(TEXT_3).width('100%')
    }.width('100%')
  }

  private canvasOrientationHint(): string {
    const landscape: boolean = motionCanvasIsLandscape([this.screenW, this.screenH]);
    const out: ClipLayout = this.layout();
    const size: string = out.outW > 0 && out.outH > 0 ? ` · ${out.outW}×${out.outH}` : '';
    if (this.canvasOrientation === 'auto') {
      return this.tr(landscape ? '自动：按当前屏幕生成横向画布' : '自动：按当前屏幕生成竖向画布') + size;
    }
    return this.tr(landscape ? '横向画布，适合横屏或折叠屏展开后使用' : '竖向画布，适合竖握手机使用') + size;
  }

  @Builder
  private canvasOrientationControls() {
    Column({ space: 8 }) {
      Row() {
        Text(this.tr('画布方向')).fontSize(14).fontColor(TEXT_1)
        Blank()
      }.width('100%')
      WpSegmented({
        labels: ['自动', '竖向', '横向'],
        selected: MOTION_CANVAS_ORIENTATIONS.indexOf(this.canvasOrientation),
        isEnabled: !this.blocked(),
        onSelect: (index: number): void => { this.setCanvasOrientation(MOTION_CANVAS_ORIENTATIONS[index]); },
      })
      Text(this.canvasOrientationHint()).fontSize(11).fontColor(TEXT_3).width('100%')
    }.width('100%')
  }

  private layout(): ClipLayout {
    const layout: ClipLayout = computeFramingLayout(this.sourceW, this.sourceH, this.screenW, this.screenH,
      this.framing, this.focusX, this.focusY);
    // 平板与 PC 一直按屏幕像素；手机选近无损时也放开 1080 宽画布，按屏幕原生分辨率输出。
    return motionUsesScreenPixels(this.isTablet, this.outputQuality)
      ? motionOutputLayout(layout, this.screenW, this.screenH) : layout;
  }

  private previewSize(): number[] {
    return fitMotionPreview(this.screenW, this.screenH, this.previewBoxW, Math.max(0, this.previewBoxH - 20));
  }

  /** 从成品读取的实际平均码率；读不出时为 0，摘要省略该项。 */
  private measuredBitrate(path: string): number {
    let source: FileByteSource | null = null;
    try {
      source = FileByteSource.openReadOnly(path);
      return averageVideoBitrate(source);
    } catch (_error) {
      return 0;
    } finally {
      source?.close();
    }
  }

  private framingLabel(): string {
    if (this.framing < 0.04) { return '完整画面'; }
    if (this.framing < FRAMING_FILL - 0.04) { return '留边'; }
    if (this.framing <= FRAMING_FILL + 0.04) { return '铺满屏幕'; }
    return `放大 ${(1 + this.framing - FRAMING_FILL).toFixed(1)}×`;
  }

  /** 成品片段长度：用于封面滑杆范围。 */
  private clipLengthMs(): number {
    return Math.max(MIN_PLAY_MS, this.playMs);
  }

  /** 起点之后剩余的源长度不足播放时长时需要重复，接缝选项才有意义。 */
  private needsRepeat(): boolean {
    if (this.lengthMode === 'count' && !this.audioRoute()) { return this.repeatCount > 1; }
    return this.sourceDuration > 0 && this.playMs > this.sourceEnd() - this.startMs + 1;
  }

  private sourceEnd(): number {
    // 路由起点可能先于异步源信息抵达；加载阶段没有可选区间。
    if (this.sourceDuration <= 0) { return 0; }
    const safeStart: number = Math.min(this.sourceDuration, Math.max(0, this.startMs));
    const limit: number = motionSourceEndLimit(this.sourceDuration, safeStart);
    const minimum: number = Math.min(limit, safeStart + MIN_PLAY_MS);
    const requested: number = this.sourceEndMs > 0 ? this.sourceEndMs : this.sourceDuration;
    return Math.max(minimum, Math.min(requested, limit));
  }

  private maxStartMs(): number {
    return Math.max(0, this.sourceDuration - Math.min(MIN_PLAY_MS, this.sourceDuration));
  }

  private plannedFrames(): string {
    try { return this.plan().frameCount.toString(); } catch (_error) { return '—'; }
  }

  private effectiveFps(): number {
    if (this.audioRoute()) { return 30; }
    try { return this.plan().fps; } catch (_error) { return 0; }
  }

  private plan(): MotionTimelinePlan {
    if (this.lengthMode === 'count' && !this.audioRoute()) { return this.countPlan(this.repeatCount); }
    return planMotionTimeline({ sourceDurationMs: this.sourceDuration, startMs: this.startMs, endMs: this.sourceEnd(), mode: 'duration',
      repeatCount: 1, totalDurationMs: this.playMs, seam: this.needsRepeat() && this.seamMs > 0 ? 'crossfade' : 'cut',
      transitionMs: Math.max(this.seamStep(), this.seamMs), quality: this.quality });
  }

  /** 能力变化（设置里重新检测/实测/强制开关）后，收回不再开放的高帧率选择。 */
  private capabilityChanged(): void {
    this.motionForced = motionCapabilitySnapshot().access.forced;
    if (this.advancedMotion || this.quality === 'compatibility' || this.blocked()) { return; }
    this.quality = 'compatibility';
    this.motionInterpolation = false;
    this.syncPlayLength();
    this.invalidateOutput();
  }

  private setQuality(quality: MotionQuality): void {
    if (this.blocked() || this.audioRoute() || quality === this.quality) { return; }
    if (!this.advancedMotion && quality !== 'compatibility') { return; }
    this.quality = quality;
    if (quality !== 'smooth60') { this.motionInterpolation = false; }
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  private setMotionInterpolation(on: boolean): void {
    if (this.blocked() || this.sourceKind !== 'video' || this.audioRoute() || this.quality !== 'smooth60') { return; }
    this.motionInterpolation = on;
    this.invalidateOutput();
  }

  private interpolationSummary(result: ClipResult): string {
    const count: number = result.interpolatedFrames ?? 0;
    if (!Number.isSafeInteger(count) || count <= 0 || count > 18000) {
      return this.tr('本次未新增运动帧，已保留原有画面。');
    }
    return `${this.tr('运动补帧：单轮新增')} ${count} ${this.tr('帧')}` +
      ((result.interpolationFallback ?? '').length > 0 ? ` · ${this.tr('部分位置保留原有画面')}` : '');
  }

  private fluencyLevel(): number {
    const fps: number = this.effectiveFps();
    return fps >= 20 ? 3 : (fps >= 8 ? 2 : 1);
  }

  private fluencyLabel(): string {
    const level: number = this.fluencyLevel();
    return level === 3 ? '流畅' : (level === 2 ? '均衡' : '幻灯片感');
  }

  private formatClock(ms: number): string {
    const total: number = Math.max(0, Math.round(ms / 100)) / 10;
    const minutes: number = Math.floor(total / 60);
    const seconds: number = total - minutes * 60;
    return `${minutes}:${seconds < 10 ? '0' : ''}${seconds.toFixed(1)}`;
  }

  private formatSeconds(ms: number): string {
    const value: number = ms / 1000;
    return Number.isInteger(value) ? `${value}` : value.toFixed(1);
  }

  private lockTime(): string {
    const now: Date = new Date();
    const minute: number = now.getMinutes();
    return `${now.getHours()}:${minute < 10 ? '0' : ''}${minute}`;
  }

  private lockDate(): string {
    const now: Date = new Date();
    const days: string[] = ['日', '一', '二', '三', '四', '五', '六'];
    return `${now.getMonth() + 1}月${now.getDate()}日 星期${days[now.getDay()]}`;
  }

  /** 参数变化后旧成品失效，回到调参阶段。 */
  private invalidateOutput(): void {
    this.undoShort = null;
    this.seamGeneration += 1;
    this.shortStart = -1;
    this.seamSuggestion = null;
    this.seamStatus = '';
    if (this.stage === 'ready' || this.stage === 'saved') {
      this.clearOutput();
      this.stage = 'edit';
      this.statusText = '';
    }
  }

  private setPlay(value: number): void {
    if (this.blocked()) { return; }
    this.lengthMode = 'duration';
    this.singleCycleSeam = false;
    this.playMs = this.clampPlay(value);
    this.startMs = Math.min(this.startMs, this.maxStartMs());
    this.coverOffsetMs = Math.min(this.coverOffsetMs, this.clipLengthMs() - 50);
    this.invalidateOutput();
    this.seekPreview();
  }

  private setFraming(value: number): void {
    if (this.blocked()) { return; }
    this.framing = Math.max(0, Math.min(FRAMING_MAX, value));
    this.invalidateOutput();
  }

  private setCover(value: number): void {
    if (this.blocked() || !this.audioRoute()) { return; }
    this.coverOffsetMs = Math.max(0, Math.min(this.clipLengthMs() - 50, Math.round(value / 100) * 100));
    this.invalidateOutput();
    // 拖动封面时预览停在该帧，点按取景框继续播放。
    if (this.sourceKind === 'video' && this.clipPath.length === 0) {
      try {
        this.previewController.pause();
        this.previewController.setCurrentTime((this.startMs + this.coverOffsetMs % Math.max(1,
          this.sourceEnd() - this.startMs)) / 1000, SeekMode.Accurate);
      } catch (_error) {}
    }
  }

  private setSeam(value: number): void {
    if (this.blocked()) { return; }
    this.seamMs = Math.max(0, Math.min(this.maxSeamMs(), Math.round(value / this.seamStep()) * this.seamStep()));
    this.syncPlayLength();
    this.invalidateOutput();
  }

  private seamStep(): number { return this.sourceKind === 'video' && this.quality === 'smooth60' ? 50 : 100; }

  private maxSeamMs(): number {
    if (this.sourceKind !== 'video' || this.quality === 'compatibility') { return 1500; }
    const layout: ClipLayout = this.layout();
    return motionVideoTransitionLimit(layout.outW, layout.outH, this.quality === 'smooth60' ? 60 : 30,
      Math.max(0, this.sourceEnd() - this.startMs));
  }

  private singleCycleSeamAvailable(): boolean {
    const source: number = this.sourceEnd() - this.startMs;
    return !this.audioRoute() && source >= 1000 &&
      (this.sourceKind !== 'video' || source <= 300000) && this.maxSeamMs() >= this.seamStep();
  }

  private setSingleCycleSeam(on: boolean): void {
    if (this.blocked() || this.lengthMode !== 'count' || this.repeatCount !== 1 ||
        !this.singleCycleSeamAvailable()) { return; }
    this.singleCycleSeam = on;
    if (on && this.seamMs <= 0) { this.seamMs = Math.min(300, this.maxSeamMs()); }
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  private setKeepAudio(on: boolean): void {
    if (this.blocked()) { return; }
    this.keepAudio = on;
    if (on) { this.motionInterpolation = false; }
    this.syncPlayLength();
    this.startMs = Math.min(this.startMs, this.maxStartMs());
    this.coverOffsetMs = Math.min(this.coverOffsetMs, this.clipLengthMs() - 50);
    this.invalidateOutput();
  }

  /** 取景框内拖动：在被裁掉的方向上移动可见区域。 */
  private onPan(dx: number, dy: number): void {
    if (this.blocked() || this.clipPath.length > 0 || this.frameW <= 0) { return; }
    const l: ClipLayout = this.layout();
    const k: number = l.dstW / Math.max(1, l.srcW);
    const ds: number = this.frameW / Math.max(1, l.outW);
    const rangeX: number = (this.sourceW - l.srcW) * k * ds;
    const rangeY: number = (this.sourceH - l.srcH) * k * ds;
    if (rangeX > 1) { this.focusX = Math.max(0, Math.min(1, this.panStartX - dx / rangeX)); }
    if (rangeY > 1) { this.focusY = Math.max(0, Math.min(1, this.panStartY - dy / rangeY)); }
  }

  private setStart(value: number): void {
    if (this.blocked() || !Number.isFinite(value)) { return; }
    const prevLength: number = Math.max(MIN_PLAY_MS, this.sourceEnd() - this.startMs);
    const maximum: number = this.maxStartMs();
    const nextStart: number = Math.max(0, Math.min(maximum, value >= maximum - 50 ? maximum : Math.round(value / 100) * 100));
    this.startMs = nextStart;
    // 锚定既有终点，避免把起点滑到末尾再滑回时永久压缩片段长度；仅在起点越过终点时整体前推。
    if (this.sourceEndMs > 0 && nextStart + MIN_PLAY_MS > this.sourceEndMs) {
      this.sourceEndMs = Math.min(this.sourceDuration, nextStart + prevLength);
    }
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  /** 整段平移：长度不变，两端都不越界。 */
  private shiftRange(value: number): void {
    if (this.blocked() || !Number.isFinite(value)) { return; }
    const length: number = this.sourceEnd() - this.startMs;
    const next: number = Math.max(0, Math.min(this.sourceDuration - length, Math.round(value / 100) * 100));
    this.startMs = next;
    this.sourceEndMs = next + length;
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  private togglePreview(): void {
    try { if (this.sourcePlaying) { this.previewController.pause(); } else { this.previewController.start(); } } catch (_error) {}
  }

  private setSourceEnd(value: number, snap: boolean = true): void {
    if (this.blocked() || !Number.isFinite(value)) { return; }
    const minimum: number = Math.min(this.sourceDuration, this.startMs + MIN_PLAY_MS);
    const maximum: number = motionSourceEndLimit(this.sourceDuration, this.startMs);
    const end: number = snap ? (value >= maximum - 50 ? maximum : Math.round(value / 100) * 100) : value;
    this.sourceEndMs = Math.max(minimum, Math.min(maximum, end));
    this.syncPlayLength();
    this.invalidateOutput();
    this.seekPreview();
  }

  private cancelSeamSearch(): void {
    if (!this.analyzingSeam) { return; }
    this.seamGeneration += 1;
    if (this.preparingVideoSource) { cancelMovingClip(); }
    this.seamStatus = '正在取消接缝分析…';
  }

  private async findLoopSeam(short: boolean = false): Promise<void> {
    if (!this.active || this.blocked() || this.appInBackground || this.audioRoute() ||
        (this.sourceKind === 'video' && this.sourceVideoInfo === null) || this.sourceEnd() - this.startMs < 1000) { return; }
    this.analyzingSeam = true;
    this.analyzingMode = 'seam';
    this.pausePreview();
    this.shortStart = -1;
    this.seamSuggestion = null;
    this.seamStatus = '正在比较首尾画面与运动趋势…';
    const generation: number = ++this.seamGeneration;
    const current = (): boolean => this.active && !this.appInBackground && generation === this.seamGeneration;
    const layout: ClipLayout = this.layout();
    const analysisEndMs: number = Math.min(this.sourceEnd(), this.startMs + 300000);
    let prepared: PreparedVideoSource | null = null;
    try {
      if (this.sourceKind === 'video') {
        this.preparingVideoSource = true;
        try { prepared = await prepareVideoSource(this.ctx(), this.sourcePath, this.startMs, analysisEndMs,
          false, (): boolean => !current()); }
        finally { this.preparingVideoSource = false; }
        if (!current()) { return; }
      }
      if (short && prepared !== null && this.sourceVideoInfo !== null) {
        const start: number = await suggestShortClip({ sourcePath: prepared.path,
          inputTimelineOffsetUs: prepared.timelineOffsetUs, info: this.sourceVideoInfo,
          startMs: this.startMs, endMs: analysisEndMs,
          crop: { x: layout.srcX / this.sourceW, y: layout.srcY / this.sourceH,
            width: layout.srcW / this.sourceW, height: layout.srcH / this.sourceH },
          cancelled: (): boolean => !current() });
        if (!current()) { return; }
        if (!prepared.current()) { throw new PreparedVideoError('源视频已变化，请重新分析'); }
        this.shortStart = start;
        this.seamStatus = start < 0 ? '未找到合适的短片，请手动选段。' : '已找到短片，采用后才会调整选区。';
        return;
      }
      const suggestion: LoopSeamMatch = this.sourceKind === 'animated' ? await searchAnimatedLoopSeam({
        sourcePath: this.sourcePath, startMs: this.startMs, endMs: analysisEndMs,
        crop: { x: layout.srcX / this.sourceW, y: layout.srcY / this.sourceH,
          width: layout.srcW / this.sourceW, height: layout.srcH / this.sourceH }, cancelled: (): boolean => !current() })
        : await searchVideoLoopSeam({ sourcePath: prepared?.path ?? this.sourcePath,
        inputTimelineOffsetUs: prepared?.timelineOffsetUs ?? 0,
        info: this.sourceVideoInfo as VideoInfo, startMs: this.startMs, endMs: analysisEndMs,
        crop: { x: layout.srcX / this.sourceW, y: layout.srcY / this.sourceH,
          width: layout.srcW / this.sourceW, height: layout.srcH / this.sourceH }, cancelled: (): boolean => !current() });
      if (!current()) { return; }
      if (prepared !== null && !prepared.current()) { throw new PreparedVideoError('源视频已变化，请重新分析'); }
      this.seamSuggestion = suggestion;
      this.seamStatus = suggestion.improved ? '找到更接近的接缝，采用后会裁去少量结尾。'
        : '未找到更好的接缝，可保留原区间或手动调整过渡。';
    } catch (error) {
      if (current()) { this.seamStatus = error instanceof PreparedVideoError ? error.message : '接缝分析失败，请手动调整区间或过渡。'; }
    } finally {
      prepared?.release(this.ctx());
      this.analyzingSeam = false;
      this.analyzingMode = 'none';
      if (this.active && generation !== this.seamGeneration) { this.seamStatus = '已取消接缝分析'; }
    }
  }

  private hasSeamSuggestion(): boolean {
    return this.seamSuggestion !== null && this.seamSuggestion.improved;
  }

  private seamSuggestionLabel(): string {
    const suggestion: LoopSeamMatch | null = this.seamSuggestion;
    return suggestion === null ? '' : `${this.tr('建议终点')} ${this.formatClock(suggestion.endMs)} · ${this.tr('裁去')} ${this.formatSeconds(suggestion.trimmedMs)} ${this.tr('秒')}`;
  }

  private applySeamSuggestion(): void {
    const suggestion: LoopSeamMatch | null = this.seamSuggestion;
    if (!this.active || this.blocked() || suggestion === null || !suggestion.improved ||
        suggestion.startMs !== this.startMs || suggestion.endMs > this.sourceEnd() ||
        suggestion.endMs - this.startMs < MIN_PLAY_MS) { return; }
    this.setSourceEnd(suggestion.endMs, false);
    this.seamStatus = '已采用建议的循环区间';
  }

  private seekPreview(): void {
    if (this.sourceKind !== 'video' || this.clipPath.length > 0) { return; }
    try { this.previewController.setCurrentTime(this.startMs / 1000, SeekMode.Accurate); } catch (_error) {}
  }

  /** 编辑时预览完整所选源区间；生成后由成品视频预览接缝。 */
  private onSourceProgress(seconds: number): void {
    if (this.clipPath.length > 0 || this.sourceDuration <= 0) { return; }
    const windowEnd: number = this.lengthMode === 'count' ? this.sourceEnd()
      : Math.min(this.sourceEnd(), this.startMs + this.playMs);
    this.headMs = seconds * 1000;
    if (seconds * 1000 >= windowEnd - 60) { this.seekPreview(); }
  }

  private clearOutput(): void {
    this.savedAssetUri = '';
    this.recognition = 'unknown';
    removeSingleFileMovingPhoto(this.outputPath, this.ctx());
    removeWorkFile(this.ctx(), this.clipPath);
    removeWorkFile(this.ctx(), this.coverPath);
    this.outputPath = '';
    this.clipPath = '';
    this.coverPath = '';
    this.pairedOutput = false;
    this.outputSummary = '';
    this.outputInterpolationSummary = '';
  }

  private async generate(): Promise<void> {
    if (!this.active || this.blocked() || this.sourceDuration <= 0) { return; }
    this.entrySheetShown = false;
    let plan: MotionTimelinePlan;
    try { plan = this.plan();assertMotionPlanLimits(plan); } catch (error) { this.statusText = (error as Error).message; return; }
    const interpolationRequested: boolean = this.motionInterpolation && this.sourceKind === 'video' &&
      plan.quality === 'smooth60' && !this.audioRoute();
    this.clearOutput();
    this.generateProgress = 0;
    this.stage = 'busy';
    const generation: number = ++this.generation;
    const current = (): boolean => this.active && generation === this.generation;
    const ctx: common.UIAbilityContext = this.ctx();
    const root: string = movingPhotoWorkDir(ctx);
    const stamp: number = Date.now();
    const clip: string = `${root}/clip_${stamp}_cycle.mp4`;
    const cover: string = `${root}/cover_${stamp}_cycle.jpg`;
    let single: string = '';
    let retained: boolean = false;
    const paired: boolean = this.audioRoute();
    const coverRel: number = paired ? Math.max(0, this.coverOffsetMs) : 0;
    const diagnosticRun: number = beginMediaDiagnostics(this.sourceW, this.sourceH, 0);
    this.diagnosticRun = diagnosticRun;
    let prepared: PreparedVideoSource | null = null;
    try {
      if (this.sourceKind === 'video') {
        const prepareEndMs: number = Math.round(paired ? this.startMs + this.playMs
          : (this.needsRepeat() || plan.seam !== 'cut' ? plan.sourceStartMs + plan.sourceDurationMs
            : Math.min(plan.sourceStartMs + plan.sourceDurationMs, this.startMs + this.playMs)));
        if (prepareEndMs - this.startMs > 300000) {
          this.statusText = '单段视频处理最长 5 分钟，请缩短源区间或播放时长后重试。';
          return;
        }
        updateMediaDiagnostics(diagnosticRun, 'hdr');
        this.statusText = '正在准备视频颜色与选取区间…';
        this.preparingVideoSource = true;
        try {
          prepared = await prepareVideoSource(ctx, this.sourcePath, this.startMs, prepareEndMs,
            paired, (): boolean => !current());
        } finally {
          this.preparingVideoSource = false;
        }
        if (!current()) { return; }
        updateMediaSourceRate(diagnosticRun, prepared?.sourceFps ?? 0);
      }
      updateMediaDiagnostics(diagnosticRun, 'encoding', 0, 0, 0, prepared?.toneMapped === true);
      const inputPath: string = prepared?.path ?? this.sourcePath;
      const inputOffset: number = prepared?.timelineOffsetUs ?? 0;
      this.statusText = paired ? '正在编码带声音的实况片段…' : `正在采样 ${plan.frameCount} 帧并编码…`;
      const layout: ClipLayout = this.layout();
      const inputWidth: number = prepared !== null && prepared.toneMapped ? prepared.outputWidth : this.sourceW;
      const inputHeight: number = prepared !== null && prepared.toneMapped ? prepared.outputHeight : this.sourceH;
      if (inputWidth > 0 && inputHeight > 0 && this.sourceW > 0 && this.sourceH > 0) {
        const scaleX: number = inputWidth / this.sourceW;
        const scaleY: number = inputHeight / this.sourceH;
        layout.srcX *= scaleX;layout.srcW *= scaleX;
        layout.srcY *= scaleY;layout.srcH *= scaleY;
      }
      const highQuality: boolean = this.outputQuality === 'lossless';
      // 高清：先裁出可见区域再直接缩放到屏幕分辨率，避免整帧缩到 720 后再放大。
      let encoded: ClipResult | null = null;
      if (paired) {
        // 配对实况：与相机实况一致的 ≤2.9 秒 30fps 片段，保留音轨并写入封面时间。
        const native: ClipResult = await exportMovingClip(inputPath, clip, this.startMs,
          this.startMs + this.playMs, layout, true, coverRel, 0, 0, 0, 0, 0, false, inputOffset, highQuality);
        if (!current()) { return; }
        if (!native.ok) { updateMediaDiagnostics(diagnosticRun, mediaFailureStage(native.code));
          if (mediaFailureStage(native.code) === 'encoderSetup') { recordMotionObservation('encoder', false); }
          this.statusText = native.message; return; }
        encoded = native;
      } else {
        if (this.sourceKind === 'video' && plan.seam === 'cut') {
          // 只有周期与输出帧网格对齐时才能复用压缩样本；其它情况按完整时间线采样。
          const repeat: boolean = this.needsRepeat();
          const native: ClipResult = await exportMovingClip(inputPath, clip, this.startMs,
            repeat ? plan.sourceStartMs + plan.sourceDurationMs :
              Math.min(plan.sourceStartMs + plan.sourceDurationMs, this.startMs + this.playMs), layout, false, 0,
            plan.quality === 'compatibility' ? 0 : plan.quality === 'smooth60' ? 60 : 30,
            (repeat || plan.quality !== 'compatibility') ? plan.durationMs : 0,
            plan.quality === 'compatibility' ? plan.fps : 0, 0, 0, interpolationRequested, inputOffset, highQuality);
          if (!current()) { return; }
          if (!native.ok && native.code !== 'resampleRequired') {
            updateMediaDiagnostics(diagnosticRun, mediaFailureStage(native.code));
          if (mediaFailureStage(native.code) === 'encoderSetup') { recordMotionObservation('encoder', false); }
          this.statusText = native.message; return;
          }
          if (native.ok) { encoded = native; }
        }
        if (encoded === null) {
          const result: ClipResult = await exportMotionTimeline({ sourcePath: inputPath,
            inputTimelineOffsetUs: inputOffset,
            sequencePath: `${root}/clip_${stamp}_cycle.wpef`, outputPath: clip, sourceKind: this.sourceKind,
            layout, layoutSourceWidth: inputWidth, layoutSourceHeight: inputHeight,
            coverMs: 0, motionInterpolation: interpolationRequested, highQuality,
            cancelled: (): boolean => !current() }, plan);
          if (!current()) { return; }
          if (!result.ok) { updateMediaDiagnostics(diagnosticRun, mediaFailureStage(result.code)); this.statusText = result.message; return; }
          encoded = result;
        }
      }
      recordMotionObservation('encoder', true);
      const frames: number = encoded.frames;
      const durationMs: number = encoded.durationMs;
      updateMediaDiagnostics(diagnosticRun, 'cover', encoded.width, encoded.height, frames * 1000 / Math.max(1, durationMs),
        encoded.hdrToneMapped === true);
      const sizeAdjusted: boolean = encoded.width !== layout.outW || encoded.height !== layout.outH;
      const sizeText: string = `${encoded.width}×${encoded.height}` +
        (sizeAdjusted ? ` · ${this.tr('已适配设备编码尺寸')}` : '');
      const bitrate: number = encoded.encoderBitrate ?? 0;
      const rateText: string = bitrate > 0 ? ' · ' + this.tr('编码目标') + ' ' +
        (bitrate / 1000000).toFixed(2) + ' Mbps' + (encoded.bitrateFallback ? ' · ' + this.tr('码率已下调') : '') : '';
      const averageBitrate: number = this.measuredBitrate(clip);
      const averageText: string = averageBitrate > 0 ? ' · ' + this.tr('实际平均') + ' ' +
        (averageBitrate / 1000000).toFixed(2) + ' Mbps' : '';
      const lengthText: string = `${(durationMs / 1000).toFixed(1)} ${this.tr('秒')} · ${this.tr(`${frames} 帧`)}` + rateText + averageText;
      if (prepared !== null && !prepared.current()) { throw new PreparedVideoError('源视频已变化，请重新生成'); }
      this.generateProgress = Math.max(this.generateProgress, 0.92);
      this.statusText = '正在生成封面与动态照片…';
      const coverOk: boolean = await generateCover(clip, Math.min(coverRel, Math.max(0, durationMs - 50)), cover);
      if (!current()) { return; }
      if (prepared !== null && !prepared.current()) { throw new PreparedVideoError('源视频已变化，请重新生成'); }
      if (!coverOk) { this.statusText = '封面生成失败，请重试。'; return; }
      if (paired) {
        this.clipPath = clip;
        this.coverPath = cover;
        this.pairedOutput = true;
        this.outputSummary = `${sizeText} · ${lengthText} · ${this.tr(encoded.hasAudio ? '有声音' : '无声音')}` +
          (prepared?.toneMapped === true ? ' · HDR→SDR' : '');
        this.statusText = '';
        retained = true;
        updateMediaDiagnostics(diagnosticRun, 'ready');
        return;
      }
      this.generateProgress = Math.max(this.generateProgress, 0.96);
      updateMediaDiagnostics(diagnosticRun, 'container');
      const container: SingleFileMovingPhotoResult = await exportSingleFileMovingPhoto(cover, clip,
        { isCancelled: (): boolean => !current() }, ctx);
      single = container.path;
      if (!current()) { return; }
      if (prepared !== null && !prepared.current()) { throw new PreparedVideoError('源视频已变化，请重新生成'); }
      if (!container.ok) { this.statusText = container.message; return; }
      this.outputPath = single;
      this.clipPath = clip;
      this.outputSummary = `${sizeText} · ${lengthText} · ` +
        `${(container.bytes / 1024 / 1024).toFixed(1)} MB` + (prepared?.toneMapped === true ? ' · HDR→SDR' : '');
      if (interpolationRequested) {
        this.outputInterpolationSummary = this.interpolationSummary(encoded);
      }
      this.statusText = '';
      retained = true;
      updateMediaDiagnostics(diagnosticRun, 'ready');
    } catch (error) {
      if (current()) { this.statusText = error instanceof PreparedVideoError ? error.message : '转换失败，源格式或编码器可能不支持当前参数。'; }
    } finally {
      if (this.progressTimer >= 0) {
        clearInterval(this.progressTimer);
        this.progressTimer = -1;
      }
      if (!current() && !retained) { updateMediaDiagnostics(diagnosticRun, 'cancelled'); }
      prepared?.release(ctx);
      if (!retained || !paired) { removeWorkFile(ctx, cover); }
      if (!retained) {
        removeWorkFile(ctx, clip);
        removeSingleFileMovingPhoto(single, ctx);
      }
      if (this.active) {
        if (retained) { this.generateProgress = 1; }
        this.stage = retained ? 'ready' : 'edit';
        if (!current()) { this.statusText = '已取消，临时文件已清理。'; }
      }
    }
  }

  private cancel(): void {
    if (this.stage !== 'busy') { return; }
    // 等待当前生成任务回收，期间不允许开启第二个任务。
    this.generation += 1;
    cancelMovingClip();
    this.statusText = '正在取消并清理临时文件…';
  }

  private async saveGallery(): Promise<void> {
    if (!this.active || this.appInBackground || this.blocked() || (this.outputPath.length === 0 && !this.pairedOutput)) { return; }
    if (this.savedAssetUri.length > 0) { await this.openSavedGallery();return; }
    if (this.stage === 'saved') { return; }
    const ctx: common.UIAbilityContext = this.ctx();
    const clip: string = this.clipPath;
    const cover: string = this.coverPath;
    const path: string = this.outputPath;
    const generation: number = this.generation;
    this.saving = true;
    try {
      // 配对实况以 MOVING_PHOTO 双资源保存；单文件以普通 IMAGE_RESOURCE 导入，交给图库识别 trailer。
      const saved: GallerySaveResult = this.pairedOutput
        ? await saveMovingPhoto(ctx, cover, clip, this.sourceName)
        : await saveMediaFile(ctx, path, this.sourceName, false);
      if (!this.active || generation !== this.generation) { return; }
      recordMediaHandoff(this.diagnosticRun, saved.ok ? 'saved' : 'saveFailed');
      if (!saved.ok) { this.statusText = saved.errorMessage || '保存失败，请重试。'; return; }
      this.recognition = !saved.verifyChecked ? 'unknown' : saved.verifiedMovingPhoto ? 'motion' : 'still';
      recordMediaHandoff(this.diagnosticRun, 'saved', this.recognition, this.targetScreen);
      this.savedAssetUri = saved.uri || '';
      this.stage = 'saved';
      this.statusText = '';
      if (!this.savedAssetUri) { this.statusText = '已提交保存，请在图库核对。无法自动定位，请勿重复保存。'; return; }
      if (!this.appInBackground && saved.uri.length > 0 && this.recognition !== 'still') {
        const opened: boolean = await openGallery(ctx, saved.uri);
        if (generation === this.generation) { recordMediaHandoff(this.diagnosticRun, opened ? 'galleryOpened' : 'galleryOpenFailed'); }
        if (!opened && this.active && generation === this.generation) { this.statusText = '已保存，请在图库中打开这张动态照片。'; }
      }
    } catch (_error) {
      if (this.active && generation === this.generation) { this.statusText = '保存或打开图库失败，请重试。'; }
    } finally {
      if (!this.active) {
        removeSingleFileMovingPhoto(path, ctx);
        removeWorkFile(ctx, clip);
        removeWorkFile(ctx, cover);
      }
      this.saving = false;
    }
  }

  private async openSavedGallery(): Promise<void> {
    if (!this.active || this.appInBackground || this.blocked() || this.savedAssetUri.length === 0) { return; }
    const generation: number = this.generation;
    const uri: string = this.savedAssetUri;
    this.saving = true;
    try {
      const opened: boolean = await openGallery(this.ctx(), uri);
      if (generation === this.generation) { recordMediaHandoff(this.diagnosticRun, opened ? 'galleryOpened' : 'galleryOpenFailed'); }
      if (this.active && generation === this.generation && this.savedAssetUri === uri && !opened) {
        this.statusText = '已保存，请在图库中打开这张动态照片。';
      }
    } catch (_error) {
      if (this.active && generation === this.generation) { this.statusText = '已保存，暂时无法打开图库，请稍后重试。'; }
    } finally {
      if (!this.active) { this.clearOutput(); }
      this.saving = false;
    }
  }

  // ───────────────────────── 视图 ─────────────────────────

  @Builder
  private topBar() {
    Row({ space: 12 }) {
      Button() {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([TEXT_1])
      }
      .type(ButtonType.Circle).width(40).height(40).backgroundColor(CHIP_BG)
      .accessibilityText(this.tr('返回'))
      .onClick((): void => { router.back(); })
      Column({ space: 2 }) {
        Text(this.tr('转换为实况照片')).fontSize(18).fontWeight(FontWeight.Medium).fontColor(TEXT_1)
        Text(this.sourceName).fontSize(12).fontColor(TEXT_3).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button() {
        SymbolGlyph($r('sys.symbol.clock')).fontSize(20).fontColor([this.showLockClock ? this.darkPal().onPrimary : TEXT_1])
      }
      .type(ButtonType.Circle).width(40).height(40).backgroundColor(this.showLockClock ? this.darkPal().primary : CHIP_BG)
      .accessibilityText(this.tr(this.showLockClock ? '隐藏锁屏时间' : '显示锁屏时间'))
      .onClick((): void => { this.showLockClock = !this.showLockClock; })
    }
    .width('100%').padding({ left: this.pageLandscape ? 24 : 16, right: this.pageLandscape ? 24 : 16, top: this.topRectHeight + 8, bottom: 8 })
  }

  /** 源画面在取景框中的实际尺寸与偏移（vp），与导出布局一一对应。 */
  private mediaRect(): number[] {
    const l: ClipLayout = this.layout();
    if (this.frameW <= 0 || l.outW <= 0 || l.srcW <= 0) { return [0, 0, 0, 0]; }
    const k: number = l.dstW / l.srcW;
    const ds: number = this.frameW / l.outW;
    return [(l.dstX - l.srcX * k) * ds, (l.dstY - l.srcY * k) * ds, this.sourceW * k * ds, this.sourceH * k * ds];
  }

  @Builder
  private previewMedia() {
    if (this.clipPath.length > 0) {
      Video({ src: this.toUri(this.clipPath), controller: this.previewController })
        .autoPlay(true).loop(this.previewLoop).muted(!this.pairedOutput).controls(false)
        .objectFit(ImageFit.Cover).width('100%').height('100%')
        .onPrepared((): void => { if (this.active && !this.appInBackground) { this.previewController.start(); } })
        .onError((): void => { this.statusText = '预览加载失败，请在图库中核对生成结果。'; })
    } else if (this.sourceKind === 'video' && this.sourcePath.length > 0) {
      Video({ src: this.toUri(this.sourcePath), controller: this.previewController })
        .autoPlay(true).loop(true).muted(true).controls(false)
        .objectFit(ImageFit.Fill)
        .width(this.mediaRect()[2]).height(this.mediaRect()[3])
        .position({ x: this.mediaRect()[0], y: this.mediaRect()[1] })
        .onPrepared((): void => {
          if (!this.active || this.appInBackground) { return; }
          this.seekPreview();
          this.previewController.start();
        })
        .onStart((): void => { this.sourcePlaying = true; })
        .onPause((): void => { this.sourcePlaying = false; })
        .onUpdate((event: PlaybackInfo): void => { this.onSourceProgress(event.time); })
    } else if (this.sourcePath.length > 0) {
      Image(this.toUri(this.sourcePath)).objectFit(ImageFit.Fill)
        .width(this.mediaRect()[2]).height(this.mediaRect()[3])
        .position({ x: this.mediaRect()[0], y: this.mediaRect()[1] })
    }
  }

  /** 手机比例取景框：按导出布局显示源画面，叠加锁屏时间；拖动调整取景，点按继续播放。 */
  @Builder
  private phoneFrame() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.previewMedia()
      if (this.showLockClock) {
      Column({ space: 2 }) {
        Text(this.lockDate()).fontSize(Math.min(11, Math.max(7, this.frameW * 0.065)))
          .maxLines(1).fontColor('rgba(255,255,255,0.88)')
        Text(this.lockTime()).fontSize(Math.min(44, Math.max(16, this.frameW * 0.27)))
          .maxLines(1).fontWeight(FontWeight.Lighter).fontColor('rgba(255,255,255,0.92)')
      }
      .width('100%')
      .margin({ top: 28 })
      .shadow({ radius: 12, color: 'rgba(0,0,0,0.35)' })
      .hitTestBehavior(HitTestMode.None)
      .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))
      }
      Row() {
        Text(this.clipPath.length > 0 ? this.tr('成品预览') : this.tr(this.framing > FRAMING_FILL + 0.04 ? '拖动调整取景' : '所选片段'))
          .fontSize(11).fontColor(TEXT_1)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(12).backgroundColor('rgba(0,0,0,0.45)')
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Bottom)
      .padding({ bottom: 14 })
      .hitTestBehavior(HitTestMode.None)
    }
    .width(this.previewSize()[0]).height(this.previewSize()[1])
    .id('motion_wallpaper_frame')
    .borderRadius(26)
    .clip(true)
    .backgroundColor('#000000')
    .border({ width: 1, color: 'rgba(255,255,255,0.14)' })
    .onAreaChange((_old: Area, next: Area): void => { this.frameW = Number(next.width); })
    .gesture(PanGesture({ distance: 4 })
      .onActionStart((): void => { this.panStartX = this.focusX; this.panStartY = this.focusY; })
      .onActionUpdate((event: GestureEvent): void => { this.onPan(event.offsetX, event.offsetY); })
      .onActionEnd((): void => {
        if (!this.blocked() && this.clipPath.length === 0 && (this.focusX !== this.panStartX || this.focusY !== this.panStartY)) {
          this.invalidateOutput();
        }
      }))
    .onClick((): void => {
      if (this.sourceKind === 'video') {
        try { this.previewController.start(); } catch (_error) {}
      }
    })
  }

  /** 三段式输出帧率提示，不代表系统实测帧率。 */
  @Builder
  private fluencyMeter() {
    Row({ space: 6 }) {
      Row({ space: 3 }) {
        ForEach([1, 2, 3], (level: number) => {
          Column()
            .width(14).height(5).borderRadius(3)
            .backgroundColor(level <= this.fluencyLevel() ? this.darkPal().primary : 'rgba(255,255,255,0.16)')
        }, (level: number): string => `${level}`)
      }
      Text(`${this.tr(this.fluencyLabel())} · ${this.tr('每秒')} ${this.effectiveFps().toFixed(this.effectiveFps() >= 10 ? 0 : 1)} ${this.tr('帧')}`)
        .fontSize(12).fontColor(TEXT_2)
    }
  }

  // ── 分组控件：片段 → 画面 → 输出，按操作顺序排列 ──

  /** 片段：源区间、起止点与智能寻找接缝。横屏时放在预览下方，竖屏时为面板第一组。 */
  @Builder
  private sourceSection() {
    Column({ space: 12 }) {
      Row() {
        Text(this.tr('片段')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(TEXT_2)
        Blank()
        Text(`${this.formatClock(this.startMs)} – ${this.formatClock(this.sourceEnd())}`)
          .fontSize(12).fontColor(TEXT_3).fontFeature('"tnum" 1')
      }.width('100%')
      this.sourceBody()
    }
    .width('100%').padding(16).borderRadius(20).backgroundColor(SECTION_BG)
    // 分析期间保持父容器可交互，确保「取消分析」可点，其余滑杆按各自 isEnabled 禁用。
    .enabled(this.stage !== 'busy' && !this.saving)
  }

  /** 片段主体：Pad 卡片与手机弹窗共用。 */
  @Builder
  private sourceBody() {
    this.timeline()
    // 生成中/已生成时保留这一行只置灰，避免卡片高度变化带动预览跳动。
    if (!this.audioRoute() && this.sourceEnd() - this.startMs >= 1000) {
      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text(this.tr('智能寻找接缝')).fontSize(14).fontColor(TEXT_1)
          Text(this.tr('在结尾附近寻找更接近的画面，采用建议后才会裁切。')).fontSize(11).fontColor(TEXT_3)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.hasSeamSuggestion()) {
          Button(this.tr('采用建议')).height(34).fontSize(12).enabled(!this.blocked())
            .fontColor(this.darkPal().onPrimary).backgroundColor(this.darkPal().primary)
            .onClick((): void => { this.applySeamSuggestion(); })
        }
        Button(this.tr(this.analyzingSeam && this.analyzingMode === 'seam' ? '取消分析' : '分析首尾'))
          .fontSize(12).fontColor(this.darkPal().primary).backgroundColor(CHIP_BG).height(34)
          .enabled(this.stage === 'edit' && !this.saving && (!this.analyzingSeam || this.analyzingMode === 'seam'))
          .opacity(this.stage === 'edit' && !this.saving && (!this.analyzingSeam || this.analyzingMode === 'seam') ? 1 : 0.45)
          .onClick((): void => {
            if (this.analyzingSeam && this.analyzingMode === 'seam') { this.cancelSeamSearch(); }
            else { this.findLoopSeam(); }
          })
      }.width('100%')
      if (this.undoShort !== null && this.stage === 'edit') {
        Button(this.tr('撤回短片建议')).height(34).fontSize(13).fontColor(TEXT_1).backgroundColor(CHIP_BG).enabled(!this.blocked()).onClick((): void => {
          const undo: ShortClipUndo | null = this.undoShort;
          if (!undo || this.blocked()) { return; }
          this.startMs = undo.start;
          this.sourceEndMs = undo.end;
          this.quality = this.advancedMotion ? undo.quality : 'compatibility';
          this.lengthMode = undo.mode;
          this.repeatCount = undo.count;
          this.playMs = undo.length;
          this.seamMs = undo.seam;
          this.coverOffsetMs = undo.cover;
          this.singleCycleSeam = undo.single;
          this.motionInterpolation = this.quality === 'smooth60' && undo.interpolation;
          this.syncPlayLength();
          this.invalidateOutput();
          this.seekPreview();
        })
      }
      if (this.sourceKind === 'video' && this.sourceEnd() - this.startMs > 2000 && this.stage === 'edit') {
        Row({ space: 8 }) {
          Button(this.tr('寻找 2 秒短片')).height(34).fontSize(13).fontColor(TEXT_1).backgroundColor(CHIP_BG).enabled(!this.blocked())
            .onClick((): void => { this.findLoopSeam(true); })
          if (this.shortStart >= 0) {
            Button(this.tr('采用建议') + ' · ' + this.formatSeconds(this.shortStart) + 's')
              .enabled(!this.blocked())
              .onClick((): void => {
                if (this.blocked() || this.shortStart < this.startMs || this.shortStart + 2000 > this.sourceEnd()) { return; }
                const undo: ShortClipUndo = { start: this.startMs, end: this.sourceEndMs, length: this.playMs,
                  quality: this.quality, mode: this.lengthMode, count: this.repeatCount, seam: this.seamMs,
                  single: this.singleCycleSeam, interpolation: this.motionInterpolation, cover: this.coverOffsetMs };
                this.startMs = this.shortStart;
                this.sourceEndMs = this.startMs + 2000;
                this.quality = 'compatibility';
                this.motionInterpolation = false;
                this.setPlay(2000);
                this.undoShort = undo;
              })
          }
        }.width('100%')
      }
      if (this.hasSeamSuggestion()) {
        Text(this.seamSuggestionLabel()).fontSize(12).fontColor(TEXT_2).width('100%')
      }
    }
    if (!this.audioRoute()) {
      Text(this.tr('可在任意位置选取最多 10 秒，最多重复 3 次。')).fontSize(11).fontColor(TEXT_3).width('100%')
    }
  }

  /** 胶片时间轴：裁切、平移与播放控制。 */
  @Builder
  private timeline() {
    TrimTimeline({
      sourcePath: this.sourcePath, isVideo: this.sourceKind === 'video', durationMs: this.sourceDuration,
      sourceW: this.sourceW, sourceH: this.sourceH, startMs: this.startMs, endMs: this.sourceEnd(),
      headMs: this.headMs, playing: this.sourcePlaying, isEnabled: !this.blocked() && this.sourceDuration > MIN_PLAY_MS,
      onStart: (ms: number): void => { this.setStart(ms); },
      onEnd: (ms: number): void => { this.setSourceEnd(ms); },
      onShift: (ms: number): void => { this.shiftRange(ms); },
      onTogglePlay: (): void => { this.togglePreview(); },
    })
  }

  /** 画面：取景与封面。 */
  @Builder
  private frameSection() {
    Column({ space: 12 }) {
      this.frameBody()
    }
    .width('100%').padding(16).borderRadius(20).backgroundColor(SECTION_BG)
    .enabled(!this.blocked())
  }

  /** 输出：帧率、时长或次数、接缝、声音。 */
  @Builder
  private outputSection() {
    Column({ space: 14 }) {
      if (!this.audioRoute()) { this.qualityControls() }
      this.timingBody()
      this.audioRow()
    }
    .width('100%').padding(16).borderRadius(20).backgroundColor(SECTION_BG)
    .enabled(!this.blocked())
  }

  /** 画面主体：取景与封面。 */
  @Builder
  private frameBody() {
    this.canvasOrientationControls()
    this.outputQualityControls()
    WpSliderRow({
      title: '取景',
      valueText: this.tr(this.framingLabel()),
      current: this.framing,
      min: 0,
      max: FRAMING_MAX,
      step: 0.01,
      leftHint: '完整画面',
      rightHint: '放大 3×',
      isEnabled: !this.blocked(),
      onValueChange: (v: number): void => { this.setFraming(v); },
    })
    WpSliderRow({
      title: '封面',
      valueText: this.audioRoute() ? this.formatClock(this.coverOffsetMs) : this.tr('首帧'),
      current: this.audioRoute() ? this.coverOffsetMs : 0,
      min: 0,
      max: Math.max(100, this.clipLengthMs() - 50),
      step: 100,
      leftHint: '片段开始',
      rightHint: '片段结束',
      isEnabled: !this.blocked() && this.audioRoute(),
      onValueChange: (v: number): void => { this.setCover(v); },
    })
    if (!this.audioRoute()) {
      Text(this.tr('无声单文件实况固定使用片段首帧作为封面。')).fontSize(11).fontColor(TEXT_3).width('100%')
    }
  }

  /** 时长与循环主体：时长或次数、精确输入、接缝过渡、单周期。 */
  @Builder
  private timingBody() {
    if (!this.audioRoute()) { this.lengthModeControls() }
    if (this.lengthMode === 'count' && !this.audioRoute()) {
      if (this.maxRepeatCount() > 1) {
        WpSliderRow({
          title: '重复次数',
          valueText: `${this.repeatCount} ${this.tr('次')}`,
          current: this.repeatCount,
          min: 1,
          max: this.maxRepeatCount(),
          step: 1,
          leftHint: '一轮',
          rightHint: '更多轮',
          isEnabled: !this.blocked(),
          onValueChange: (v: number): void => { this.setRepeatCount(v); },
        })
      } else {
        Text(`${this.tr('重复次数')} 1 ${this.tr('次')}`).fontSize(14).fontColor(TEXT_1).width('100%')
      }
      Text(`${this.tr('总播放时长')} ${this.formatSeconds(this.playMs)} ${this.tr('秒')} · ${this.tr('保持原速')}`)
        .fontSize(12).fontColor(TEXT_2).width('100%')
    } else {
      WpSliderRow({
        title: '播放时长',
        valueText: `${this.formatSeconds(this.playMs)} ${this.tr('秒')}`,
        current: this.playMs,
        min: MIN_PLAY_MS,
        max: this.maxPlayMs(),
        step: 100,
        leftHint: '更流畅',
        rightHint: this.audioRoute() ? '实况上限' : '更长',
        isEnabled: !this.blocked(),
        onValueChange: (v: number): void => { this.setPlay(v); },
      })
    }
    if ((this.needsRepeat() || this.singleCycleSeam) && !this.audioRoute()) {
      WpSliderRow({
        title: '接缝过渡',
        valueText: this.seamMs > 0 ? `${this.seamMs} ${this.tr('毫秒')}` : this.tr('直接重复'),
        current: this.seamMs,
        min: 0,
        max: Math.max(this.seamStep(), this.maxSeamMs()),
        step: this.seamStep(),
        leftHint: '直接重复',
        rightHint: '柔和溶解',
        isEnabled: !this.blocked(),
        onValueChange: (v: number): void => { this.setSeam(v); },
      })
    }
    if (this.lengthMode === 'count' && this.repeatCount === 1 && this.singleCycleSeamAvailable()) {
      this.singleCycleControls()
    }
  }

  /** 保留原声：开启后锁定帧率，归在「帧率与声音」。 */
  @Builder
  private audioRow() {
    if (this.sourceKind === 'video' && this.sourceHasAudio) {
      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text(this.tr('保留原声')).fontSize(14).fontColor(TEXT_1)
          Text(this.tr(this.keepAudio ? '保存为带声音的实况照片；在图库中设为壁纸时，系统播放约 2 秒，播完停在最后一帧。'
            : '开启后保存为带声音的实况照片，最长 2.9 秒，不能选择帧率。'))
            .fontSize(11).fontColor(TEXT_3)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.keepAudio })
          .contentModifier(liquidSwitch(this.darkPal().primary, LiquidSurface.PANEL))
          .enabled(!this.blocked())
          .selectedColor(this.darkPal().primary)
          .onChange((on: boolean): void => { this.setKeepAudio(on); })
      }
      .width('100%')
    }
  }

  /** 当前设备开放的帧率档：未开放长周期时只剩兼容档。 */
  private qualityOptions(): MotionQuality[] {
    return (this.advancedMotion ? ['compatibility', 'smooth30', 'smooth60'] : ['compatibility']) as MotionQuality[];
  }

  @Builder
  private qualityControls() {
    Column({ space: 8 }) {
      Row() {
        Text(this.tr('帧率')).fontSize(14).fontColor(TEXT_1)
        Blank()
        this.fluencyMeter()
      }.width('100%')
      // 分段控件：选中高亮块滑动切换。
      WpSegmented({
        labels: this.qualityOptions().map((quality: MotionQuality): string =>
          quality === 'compatibility' ? '兼容 · 60帧' : quality === 'smooth30' ? '30fps' : '60fps'),
        selected: this.qualityOptions().indexOf(this.quality),
        isEnabled: !this.blocked(),
        onSelect: (index: number): void => { this.setQuality(this.qualityOptions()[index]); },
      })
      if (!this.advancedMotion) {
        Text(this.tr('兼容档最多 60 帧。可分别实测锁屏和桌面效果。'))
          .fontSize(11).fontColor(TEXT_3).width('100%')
      } else if (this.motionForced) {
        Text(this.tr('已强制打开：这台设备未通过检测，高帧率与长片段生成后系统可能只显示静态封面。'))
          .fontSize(11).fontColor('#F08C00').width('100%')
      } else {
        Text(this.tr(this.quality === 'compatibility' ? '默认兼容输出；长片段会降低每秒帧数。' : '按所选帧率输出，系统实际播放以设备为准。'))
          .fontSize(11).fontColor(TEXT_3).width('100%')
      }
      Text(this.tr('预计总帧数') + ' · ' + this.plannedFrames())
        .fontSize(12).fontColor(TEXT_2)
      if (this.quality === 'compatibility' && this.playMs > 2000) {
        Button(this.tr('试用 2 秒流畅短片')).enabled(!this.blocked())
          .onClick((): void => { this.setPlay(2000); })
      }
      if (this.sourceKind === 'video' && this.quality === 'smooth60') {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(this.tr('运动补帧（实验）')).fontSize(14).fontColor(TEXT_1)
            Text(this.tr('尝试将30fps视频补至60fps；生成更慢，复杂画面可能出现重影。'))
              .fontSize(11).fontColor(TEXT_3)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.motionInterpolation })
            .contentModifier(liquidSwitch(this.darkPal().primary, LiquidSurface.PANEL))
            .id('motion_interpolation_toggle').accessibilityText(this.tr('运动补帧（实验）'))
            .selectedColor(this.darkPal().primary).enabled(!this.blocked())
            .onChange((on: boolean): void => { this.setMotionInterpolation(on); })
        }.width('100%').padding({ top: 4 })
      }
    }.width('100%')
  }

  @Builder
  private lengthModeControls() {
    Column({ space: 8 }) {
      WpSegmented({
        labels: ['按总时长', '按重复次数'],
        selected: this.lengthMode === 'count' ? 1 : 0,
        disabledIndex: this.maxRepeatCount() > 0 ? -1 : 1,
        isEnabled: !this.blocked(),
        onSelect: (index: number): void => { this.setLengthMode(index === 1 ? 'count' : 'duration'); },
      })
      if (this.maxRepeatCount() < 1) {
        Text(this.tr('源区间超过当前档位时长，请调整区间或输出档位。')).fontSize(11).fontColor(TEXT_3).width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  private singleCycleControls() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.tr('处理一轮的首尾')).fontSize(14).fontColor(TEXT_1)
        Text(this.tr('生成后可预览首尾接续效果，系统重播由系统决定。'))
          .fontSize(11).fontColor(TEXT_3)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.singleCycleSeam })
        .contentModifier(liquidSwitch(this.darkPal().primary, LiquidSurface.PANEL))
        .id('motion_single_cycle_seam')
        .accessibilityText(this.tr('处理一轮的首尾'))
        .selectedColor(this.darkPal().primary).enabled(!this.blocked())
        .onChange((on: boolean): void => { this.setSingleCycleSeam(on); })
    }.width('100%')
  }

  /** 面板可滚动部分：横屏为分组卡片（片段在预览下方）；竖屏为合并入口，点开弹窗调整。 */
  @Builder
  private controls() {
    if (this.pageLandscape) {
      Column({ space: 14 }) {
        if (this.toolIndex === 0) { this.frameSection() }
        else { this.outputSection() }
      }
      .width('100%')
    } else {
      Column({ space: 12 }) {
        Column() { this.timeline() }.width('100%').padding(14).borderRadius(20).backgroundColor(SECTION_BG)
        this.phoneEntries()
      }.width('100%')
    }
  }

  // ── 手机：合并入口 + 弹窗 ──

  private entryKinds(): string[] {
    return ['source', 'frame', 'timing', 'rate'];
  }

  private entryTitle(kind: string): string {
    if (kind === 'source') { return '接缝与短片'; }
    if (kind === 'frame') { return '画面'; }
    if (kind === 'timing') { return '时长与循环'; }
    return '帧率与声音';
  }

  private entryIcon(kind: string): Resource {
    if (kind === 'source') { return $r('sys.symbol.play_circle_fill'); }
    if (kind === 'frame') { return $r('sys.symbol.picture_fill'); }
    if (kind === 'timing') { return $r('sys.symbol.arrow_clockwise'); }
    return $r('sys.symbol.bolt_fill');
  }

  /** 入口摘要：当前设置一行概括，随调整实时变化。 */
  private entrySummary(kind: string): string {
    if (kind === 'source') {
      if (this.analyzingSeam && this.analyzingMode === 'seam') { return this.tr('正在分析…'); }
      const range: string = `${this.formatClock(this.startMs)} – ${this.formatClock(this.sourceEnd())} · ${this.formatSeconds(this.sourceEnd() - this.startMs)} ${this.tr('秒')}`;
      return this.hasSeamSuggestion() ? `${range} · ${this.tr('有接缝建议')}` : range;
    }
    if (kind === 'frame') {
      const orientation: string = this.canvasOrientation === 'portrait' ? '竖向画布'
        : this.canvasOrientation === 'landscape' ? '横向画布' : '自动方向';
      const quality: string = this.outputQuality === 'lossless' ? '近无损' : '一般压缩';
      const coverText: string = this.audioRoute() ? this.formatClock(this.coverOffsetMs) : this.tr('首帧');
      return `${this.tr(orientation)} · ${this.tr(quality)} · ${this.tr(this.framingLabel())} · ${this.tr('封面')} ${coverText}`;
    }
    if (kind === 'timing') {
      const length: string = this.lengthMode === 'count' && !this.audioRoute()
        ? `${this.tr('重复')} ${this.repeatCount} ${this.tr('次')}` : `${this.tr('总时长')} ${this.formatSeconds(this.playMs)} ${this.tr('秒')}`;
      if (this.audioRoute()) { return length; }
      const seam: string = (this.needsRepeat() || this.singleCycleSeam)
        ? (this.seamMs > 0 ? `${this.tr('溶解')} ${this.seamMs} ${this.tr('毫秒')}` : this.tr('直接重复')) : this.tr('单次播放');
      return `${length} · ${seam}`;
    }
    if (this.audioRoute()) { return this.tr('含声音 · 最长 2.9 秒'); }
    const rate: string = this.quality === 'compatibility' ? this.tr('兼容 · 60帧') : this.quality === 'smooth30' ? '30fps' : '60fps';
    return `${rate} · ${this.tr(this.fluencyLabel())}`;
  }

  private openEntry(kind: string): void {
    if (this.stage === 'busy' || this.saving) { return; }
    if (this.analyzingSeam && !(kind === 'source' && this.analyzingMode === 'seam')) { return; }
    this.entrySheet = kind;
    this.entrySheetShown = true;
  }

  /** 竖屏工具条：横向卡片显示图标、名称与当前摘要，点开弹窗调整；把高度留给预览。 */
  @Builder
  private phoneEntries() {
    Column({ space: 8 }) {
      if (this.stage === 'ready' || this.stage === 'saved') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.info_circle')).fontSize(13).fontColor([TEXT_3])
          Text(this.tr('修改设置后需重新生成')).fontSize(12).fontColor(TEXT_3)
        }
        .width('100%').transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
      }
      Scroll() {
        Row({ space: 10 }) {
          ForEach(this.entryKinds(), (kind: string) => {
            Column({ space: 6 }) {
              Row() {
                SymbolGlyph(this.entryIcon(kind)).fontSize(20).fontColor([this.darkPal().primary])
                Blank()
                if (kind === 'rate' && !this.advancedMotion && !this.audioRoute()) {
                  Text(this.tr('兼容版')).fontSize(10).fontColor('#F08C00')
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(6).backgroundColor('#1FF08C00')
                }
              }.width('100%').height(22)
              Text(this.tr(this.entryTitle(kind))).fontSize(14).fontWeight(FontWeight.Medium).fontColor(TEXT_1)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.entrySummary(kind)).fontSize(11).fontColor(TEXT_2).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                // 必须显式传参：系统实现会读取 options.flipDirection，空参数在设备上抛 TypeError。
                .contentTransition(new NumericTextTransition({ flipDirection: FlipDirection.DOWN, enableBlur: false }))
            }
            .width(136).padding(12).alignItems(HorizontalAlign.Start).borderRadius(18).backgroundColor(SECTION_BG)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
            .accessibilityGroup(true)
            .accessibilityText(`${this.tr(this.entryTitle(kind))}，${this.entrySummary(kind)}`)
            .onClick((): void => { this.openEntry(kind); })
            .id('motion_entry_' + kind)
          }, (kind: string): string => kind)
        }
      }
      .width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring).align(Alignment.Start)
    }
    .width('100%')
    .opacity(this.blocked() ? 0.5 : 1).animation({ duration: 220, curve: Curve.FastOutSlowIn })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 24 }))
      .animation({ duration: 360, curve: Curve.FastOutSlowIn }))
  }

  /** 入口弹窗：标题 + 完成，正文复用 Pad 分组主体；按内容自适应高度。 */
  @Builder
  private entrySheetContent() {
    Column({ space: 14 }) {
      Row() {
        Text(this.tr(this.entryTitle(this.entrySheet))).fontSize(18).fontWeight(FontWeight.Bold).fontColor(TEXT_1)
        Blank()
        Button(this.tr('完成')).height(34).fontSize(14).padding({ left: 16, right: 16 })
          .fontColor(this.darkPal().onPrimary).backgroundColor(this.darkPal().primary)
          .onClick((): void => { this.entrySheetShown = false; })
      }.width('100%')
      Column({ space: 14 }) {
        if (this.entrySheet === 'source') {
          this.sourceBody()
        } else if (this.entrySheet === 'frame') {
          this.frameBody()
        } else if (this.entrySheet === 'timing') {
          this.timingBody()
        } else if (this.entrySheet === 'rate') {
          if (!this.audioRoute()) { this.qualityControls() }
          this.audioRow()
        }
      }
      // 分析期间保持弹窗主体可交互以便点击「取消分析」，各输入控件按 !this.blocked() 单独禁用。
      .width('100%').enabled(this.stage !== 'busy' && !this.saving)
      if (this.seamStatus.length > 0 && this.entrySheet === 'source') {
        Text(this.tr(this.seamStatus)).fontSize(12).fontColor(TEXT_2).width('100%')
      }
    }
    .width('100%').padding({ left: 20, right: 20, top: 16, bottom: 28 + this.bottomRectHeight })
    .backgroundColor(PANEL_BG)
  }

  /** 底部固定区的状态行：转换状态与接缝分析状态统一在这里显示。 */
  @Builder
  private statusLine() {
    if (this.statusText.length > 0 && this.stage !== 'busy') {
      Text(this.tr(this.statusText)).fontSize(12).fontColor(TEXT_2).width('100%')
    }
    if (this.seamStatus.length > 0) {
      Text(this.tr(this.seamStatus)).id('motion_seam_status')
        .fontSize(12).fontColor(TEXT_2).width('100%')
    }
  }

  @Builder
  private guideStep(index: number, text: string) {
    Row({ space: 10 }) {
      Text(`${index}`).fontSize(12).fontColor(this.darkPal().onPrimary).textAlign(TextAlign.Center)
        .width(20).height(20).borderRadius(10).backgroundColor(this.darkPal().primary)
      Text(this.tr(text)).fontSize(13).fontColor(TEXT_1).layoutWeight(1)
    }
    .width('100%')
  }

  @Builder
  private actionArea() {
    if (this.stage === 'busy') {
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          LoadingProgress().width(22).height(22).color(this.darkPal().primary)
          Text(this.tr(this.statusText)).fontSize(13).fontColor(TEXT_2).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${Math.round(Math.max(0, Math.min(1, this.generateProgress)) * 100)}%`)
            .fontSize(12).fontWeight(FontWeight.Medium).fontColor(TEXT_1).fontFeature('"tnum" 1')
          Text(this.tr('取消')).fontSize(14).fontColor(TEXT_1)
            .padding({ left: 14, right: 14, top: 6, bottom: 6 }).borderRadius(16).backgroundColor(CHIP_BG)
            .onClick((): void => { this.cancel(); })
        }.width('100%').alignItems(VerticalAlign.Center)
        Progress({
          value: Math.round(Math.max(0, Math.min(1, this.generateProgress)) * 100),
          total: 100,
          type: ProgressType.Capsule,
        })
          .width('100%').height(6)
          .color(this.darkPal().primary)
          .backgroundColor('rgba(255,255,255,0.14)')
      }
      .width('100%')
      .transition(TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.FastOutSlowIn }))
    } else if (this.stage === 'ready' || this.stage === 'saved') {
      Column({ space: 12 }) {
        Row() {
          Text(this.outputSummary).fontSize(13).fontColor(TEXT_2).layoutWeight(1).wordBreak(WordBreak.BREAK_WORD)
          Blank()
          Text(this.tr('重新调整')).fontSize(13).fontColor(this.darkPal().primary)
            .enabled(!this.blocked())
            .onClick((): void => { if (!this.blocked()) { this.invalidateOutput(); } })
        }
        .width('100%')
        if (this.outputInterpolationSummary.length > 0) {
          Text(this.outputInterpolationSummary).id('motion_interpolation_result')
            .fontSize(12).fontColor(TEXT_2).width('100%')
        }
        Button(this.tr(this.previewLoop ? '循环预览中，切换为单次播放' : '单次预览，切换为循环播放'))
          .width('100%').height(40).fontSize(14).fontColor(TEXT_1).backgroundColor(CHIP_BG)
          .enabled(!this.blocked()).onClick((): void => {
            this.previewLoop = !this.previewLoop;
            try { this.previewController.setCurrentTime(0); this.previewController.start(); } catch (_error) {}
          })
        if (this.stage === 'saved') {
          Column({ space: 8 }) {
            Text(this.tr(this.recognition === 'motion' ? '图库已识别为动态照片' :
              this.recognition === 'still' ? '图库未识别动态效果，可保留静图或重新调整短片。' :
              '已保存，请在图库确认是否有动态效果。')).fontColor(TEXT_1).width('100%')
            Select([{ value: this.tr('仅桌面') }, { value: this.tr('仅锁屏') }, { value: this.tr('锁屏和桌面') }])
              .selected(this.targetScreen).value(this.tr(['仅桌面', '仅锁屏', '锁屏和桌面'][this.targetScreen]))
              .onSelect((index: number): void => {
                this.targetScreen = index;
                recordMediaHandoff(this.diagnosticRun, 'saved', this.recognition, index);
              })
            this.guideStep(1, '在图库中打开这张照片，点右上角“更多”')
            this.guideStep(2, this.recognition === 'still' ? '如需静图，可选择设置为壁纸' : '选择“设置为壁纸”，确认左下角“动态”已开启')
            this.guideStep(3, this.targetScreen === 0 ? '只选择桌面。没有此选项时请取消。' :
              this.targetScreen === 1 ? '只选择锁屏。没有此选项时请取消。' : '点“应用”，选择锁屏和桌面')
          }
          .padding(12).borderRadius(14).backgroundColor(CHIP_BG)
        }
        if (this.stage === 'saved') {
          Button(this.tr('打开已保存的照片'))
            .id('motion_saved_photo:' + this.savedAssetUri)
            .width('100%').height(48).fontSize(16).fontColor(this.darkPal().onPrimary)
            .backgroundColor(this.darkPal().primary).enabled(!this.blocked() && this.savedAssetUri.length > 0)
            .onClick((): void => { this.openSavedGallery(); })
        } else {
          SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY, buttonType: ButtonType.Capsule })
            .width('100%').height(48).enabled(!this.blocked())
            .onClick((_event: ClickEvent, result: SaveButtonOnClickResult, error?: BusinessError<void>): void => {
              if (result === SaveButtonOnClickResult.SUCCESS) { this.saveGallery(); }
              else { this.statusText = (error?.message && error.message.length > 0) ? error.message : '未获得图库保存授权'; }
            })
        }
      }
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 12 }))
        .animation({ duration: 260, curve: Curve.FastOutSlowIn }))
    } else {
      Button(this.tr('生成动态照片'))
        .width('100%').height(48).fontSize(16).fontWeight(FontWeight.Medium)
        .fontColor(this.darkPal().onPrimary).backgroundColor(this.darkPal().primary)
        .enabled(this.sourceDuration > 0 && !this.blocked())
        .opacity(this.sourceDuration > 0 && !this.blocked() ? 1 : 0.45)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .onClick((): void => { this.generate(); })
        .transition(TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.FastOutSlowIn }))
    }
  }

  @Builder
  private previewArea() {
    Row() {
      this.phoneFrame()
    }
    .width('100%').layoutWeight(1)
    .justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
    .padding({ top: 4, bottom: this.pageLandscape ? 0 : 16 })
    .onAreaChange((_old: Area, next: Area): void => {
      this.previewBoxW = Number(next.width);this.previewBoxH = Number(next.height);
    })
  }

  /** 操作面板：可滚动的分组卡片 + 固定的状态与主按钮。横屏不再额外套一层面板底色。 */
  @Builder
  private panel() {
    Column({ space: 12 }) {
      if (this.pageLandscape) {
        WpSegmented({ labels: ['画面', '输出'], itemHeight: 38, labelSize: 14,
          selected: Math.min(this.toolIndex, 1), isEnabled: this.stage !== 'busy',
          onSelect: (index: number): void => { this.toolIndex = index; } })
      }
      Scroll() {
        this.controls()
      }
      .constraintSize({ maxHeight: this.pageLandscape ? '100%' : 360 })
      .layoutWeight(this.pageLandscape ? 1 : 0).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
      .enabled(this.stage !== 'busy')

      Column({ space: 12 }) {
        this.statusLine()
        this.actionArea()
      }
      .width('100%')
      .padding(this.pageLandscape ? 16 : 0)
      .borderRadius(this.pageLandscape ? 20 : 0)
      .backgroundColor(this.pageLandscape ? SECTION_BG : Color.Transparent)
    }
    .width(this.pageLandscape ? 440 : '100%')
    .height(this.pageLandscape ? '100%' : 'auto')
    .id('motion_wallpaper_controls')
    .flexShrink(0)
    .padding(this.pageLandscape ? 0 : { left: 16, right: 16, top: 16, bottom: 16 + this.bottomRectHeight })
    .borderRadius(this.pageLandscape ? 0 : { topLeft: 28, topRight: 28 })
    .backgroundColor(this.pageLandscape ? Color.Transparent : PANEL_BG)
    .border({ width: this.pageLandscape ? 0 : { top: 0.5 }, color: 'rgba(255,255,255,0.12)', style: BorderStyle.Solid })
    .bindSheet($$this.entrySheetShown, this.entrySheetContent(), {
      height: SheetSize.FIT_CONTENT, preferType: SheetType.BOTTOM, dragBar: true, showClose: false,
      backgroundColor: PANEL_BG, maskColor: 'rgba(0,0,0,0.25)',
      onDisappear: (): void => { this.entrySheet = ''; },
    })
  }

  build() {
    Column() {
      this.topBar()
      if (this.pageLandscape) {
        // 宽屏：左栏预览与片段（时间相关操作贴近画面），右栏画面/输出与生成按钮。
        Row({ space: 24 }) {
          Column({ space: 16 }) {
            this.previewArea()
            this.sourceSection()
          }
          .layoutWeight(1).height('100%')
          this.panel()
        }
        .width('100%').layoutWeight(1).alignItems(VerticalAlign.Top)
        .padding({ left: 24, right: 24, top: 4, bottom: 16 + this.bottomRectHeight })
      } else {
        this.previewArea()
        this.panel()
      }
    }
    .width('100%').height('100%').backgroundColor(PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange((_old: Area, next: Area): void => {
      this.viewportWidth = Number(next.width);
      const nextLandscape: boolean = Number(next.width) > Number(next.height) && Number(next.width) >= 840;
      if (nextLandscape && !this.pageLandscape) { this.entrySheetShown = false; }
      this.pageLandscape = nextLandscape;
      this.refreshDisplaySize();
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
}
