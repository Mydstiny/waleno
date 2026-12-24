/**
 * MovingPhotoEditorPage.ets — 裁剪动态照片：把壁纸视频制作成鸿蒙系统动态照片，保存到图库并引导设置为锁屏动态壁纸。
 *
 * 流程：选择素材 → 时间轴截取 ≤3 秒片段（系统锁屏动态壁纸算法上限约 90 帧） → 选择封面 → 画面比例 / 拖动 / 缩放（锁屏安全区预览）→ 声音
 *      → 导出（原生解码-裁剪-编码，封面取自导出后的视频）→ 最终预览 → 保存到图库（系统安全控件授权）
 *      → 验证资产为动态照片 → 打开系统图库或显示手动指引 → 结果页三行独立状态。
 * 状态边界：已生成 / 已保存到图库 / 已打开系统页面 / 等待用户确认 / 用户已确认（自报）/ 无法打开系统页面 严格分开；
 * 不会把“已保存到图库”说成“壁纸已设置成功”，已写入图库的资产不会因后续步骤失败被删除。
 *
 * 路由参数：filePath、fileName、resourceSource、previewPath、startMs（可选）
 *
 * ArkTS strict mode: 禁止 any
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { recordMotionObservation } from '../services/MotionCapabilityService';
import { beginMediaDiagnostics, mediaFailureStage, recordMediaHandoff, updateMediaDiagnostics } from '../services/DiagnosticsService';
import { KeyCode } from '@kit.InputKit';
import { curves, display, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError, deviceInfo, wallpaper } from '@kit.BasicServicesKit';
import { followsDisplayOrientation, MOTION_CANVAS_ORIENTATIONS, MotionCanvasOrientation, motionCanvasIsLandscape, motionEnlargesSource,
  motionCanvasSize, MotionOutputQuality, MOTION_OUTPUT_QUALITIES, motionOutputLayout, motionOutputQualityHint,
  motionUsesScreenPixels } from '../model/MotionExportPolicy';
import { loadMotionCanvasOrientation, saveMotionCanvasOrientation, loadMotionOutputQuality,
  saveMotionOutputQuality } from '../services/MotionCanvasPreference';
import { WpSegmented } from '../components/WpSegmented';
import { LiquidSurface } from '../components/liquid/GlassSurface';
import { liquidSwitch } from '../components/liquid/LiquidSwitch';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { preferences } from '@kit.ArkData';
import { AppTheme, currentPalette, Palette, paletteFor } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { WpButtonKind, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';
import { WpSliderRow } from '../components/WpSliderRow';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';
import { fetchExactFrame, fetchFramesAt, probeVideoInfo, VideoInfo } from '../services/VideoThumbnailService';
import {
  ClipLayout,
  ClipRange,
  clampRange,
  computeFramingLayout,
  exportKey,
  FRAMING_FILL,
  FRAMING_MAX,
  MAX_CLIP_MS,
  moveEnd,
  moveStart,
  parseClipTimeInput,
} from '../services/MovingPhotoLayout';
import {
  cancelMovingClip,
  cleanupStaleWork,
  ClipResult,
  exportMovingClip,
  GallerySaveResult,
  generateCover,
  movingClipProgress,
  movingPhotoWorkDir,
  openGallery,
  removeWorkFile,
  saveMediaFile,
  saveMovingPhoto,
} from '../services/MovingPhotoService';
import { LocalWallpaper } from '../model/LocalWallpaper';
import { WallpaperResourceSource, WallpaperType, wallpaperResourceSourceLabel } from '../model/WallpaperItem';
import { importPickedWallpaper, queryAllWallpapers } from '../services/LocalWallpaperStore';
import { isPlayableCompatStatus } from '../services/WallpaperProjectResolver';
import { copyPreencodedMovingPhoto, inspectPreencodedMovingPhoto, PreencodedMovingPhotoCheck } from '../services/PreencodedMovingPhoto';
import { hasInternalVideoProbe, probeHiddenVideoWallpaper, HiddenVideoWallpaperProbeResult } from '../services/HiddenVideoWallpaperProbe';
import { exportSingleFileMovingPhoto, removeSingleFileMovingPhoto, SingleFileMovingPhotoResult } from '../services/SingleFileMovingPhoto';

import { MOTION_MAX_SOURCE_MS } from '../model/MotionAccessPolicy';

const FILMSTRIP_COUNT: number = 10;
const HANDLE_W: number = 18;
const TIMELINE_H: number = 56;
const PROGRESS_POLL_MS: number = 200;
const PREFS_NAME: string = 'moving_photo_exports';
const PREFS_KEY: string = 'lastKey';

/** 页面阶段（导出任务状态机）。 */
const PHASE_EDIT: string = 'edit';
const PHASE_EXPORTING: string = 'exporting';
const PHASE_GENERATED: string = 'generated';
/** 无声长片段上限：系统最多处理约 60 帧，更长只剩幻灯片效果。 */
/** 横屏右侧编辑面板宽度。 */
const LANDSCAPE_PANEL_WIDTH: number = 520;
const PHASE_SAVING: string = 'saving';
const PHASE_RESULT: string = 'result';
const PHASE_FAILED: string = 'failed';

/** 导出阶段文案（顺序即进度）。 */
const STAGES: string[] = [
  '正在准备素材', '正在截取视频片段', '正在处理画面比例', '正在生成动态视频', '正在生成封面',
  '正在保存到系统图库', '正在验证动态照片', '正在准备系统设置',
];

/** 系统交接状态。 */
const HANDOFF_NONE: string = '';
const HANDOFF_OPENED: string = 'opened';
const HANDOFF_MANUAL: string = 'manual';
const HANDOFF_DONE: string = 'done';
const HANDOFF_SKIPPED: string = 'skipped';

const SOURCE_RECENT: number = 0;
const SOURCE_DOWNLOADED: number = 1;
const SOURCE_CURRENT: number = 2;
const SOURCE_LOCAL: number = 3;

@Entry
@Component
struct MovingPhotoEditorPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  // 素材
  @State sourcePath: string = '';
  @State sourceName: string = '';
  @State sourceUnsupported: string = '';
  @State srcW: number = 0;
  @State srcH: number = 0;
  @State durationMs: number = 0;
  @State sourceHasAudio: boolean = false;
  @State sourceRotation: number = 0;
  // 片段与封面
  @State rangeStart: number = 0;
  private diagnosticRun: number = 0;
  @State rangeEnd: number = 0;
  @State rangeStartDraft: string | undefined = undefined;
  @State rangeEndDraft: string | undefined = undefined;
  @State rangeInputError: boolean = false;
  @State coverMs: number = 0;
  @State playheadMs: number = 0;
  @State playing: boolean = true;
  @State previewMuted: boolean = true;
  // 画面
  @State focusX: number = 0.5;
  @State focusY: number = 0.5;
  @State showLockscreen: boolean = true;
  /** 连续取景：0=完整画面，1=铺满屏幕，>1 继续放大（替代填充/适应/原始三选一）。 */
  @State framing: number = FRAMING_FILL;
  /** 当前成品是否为长片段单文件路线（>2.9 秒，最多 60 帧）。 */
  @State longOutput: boolean = false;
  /** 横屏宽屏时左右分栏（舞台 | 编辑面板）。 */
  @State pageLandscape: boolean = false;
  @State pageAreaH: number = 0;
  /** 长片段帧融合强度 0–1：60 帧预算下用拖影保留被跳过的运动。 */
  @State blendStrength: number = 0;
  @State keepAudio: boolean = false;
  // 布局测量
  @State stageAreaW: number = 0;
  @State stageAreaH: number = 0;
  @State timelineW: number = 0;
  // 缩略图
  @State filmstrip: image.PixelMap[] = [];
  @State coverFrame: image.PixelMap | undefined = undefined;
  // 导出任务
  @State phase: string = PHASE_EDIT;
  @State stageIndex: number = 0;
  @State progress: number = 0;
  @State clipPath: string = '';
  @State coverPath: string = '';
  @State clipInfo: string = '';
  @State failureText: string = '';
  @State failureRetryable: boolean = true;
  @State saved: GallerySaveResult = new GallerySaveResult();
  @State handoff: string = HANDOFF_NONE;
  @State showConfirmSheet: boolean = false;
  @State duplicateExport: boolean = false;
  @State showSourceSheet: boolean = false;
  @State sourceTab: number = SOURCE_RECENT;
  @State sourceItems: LocalWallpaper[] = [];
  @State fallbackNote: string = '';
  @State systemNote: string = '';
  @State singleFilePath: string = '';
  @State singleFileRunning: boolean = false;
  @State singleFileSaving: boolean = false;
  @State singleFileText: string = '';
  private singleFileSequence: number = 0;
  private exportedCoverRelMs: number = -1;
  private resourceSource: string = '';
  private initialSourcePath: string = '';
  private initialSourceName: string = '';
  private initialStartMs: number = 0;
  private videoController: VideoController = new VideoController();
  private generatedController: VideoController = new VideoController();
  private isActive: boolean = false;
  private loadSequence: number = 0;
  private coverSequence: number = 0;
  private exportSequence: number = 0;
  private progressTimer: number = -1;
  private coverTimer: number = -1;
  private dragStartValue: number = 0;
  private panStartFocusX: number = 0.5;
  private panStartFocusY: number = 0.5;
  private pinchStartFraming: number = FRAMING_FILL;
  @State screenW: number = 1080;
  @State screenH: number = 2400;
  /** 画布方向：自动按设备规则，竖向/横向由用户指定（与动态壁纸页共用偏好）。 */
  @State canvasOrientation: MotionCanvasOrientation = 'auto';
  /** 输出画质：近无损按屏幕原生像素与高码率输出；一般压缩保持锁屏画布与常规码率。 */
  @State outputQuality: MotionOutputQuality = 'lossless';
  private displayW: number = 0;
  private displayH: number = 0;
  private pendingGalleryReturn: boolean = false;

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  private darkPal(): Palette {
    return paletteFor('dark', this.accentColor);
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.resetSingleFile();
    this.singleFileSaving = false;
    const params: Record<string, Object> = (router.getParams() ?? {}) as Record<string, Object>;
    this.initialSourcePath = (params['filePath'] as string) ?? '';
    this.initialSourceName = (params['fileName'] as string) ?? '';
    this.resourceSource = (params['resourceSource'] as string) ?? '';
    const start: Object | undefined = params['startMs'];
    this.initialStartMs = typeof start === 'number' && start > 0 ? start : 0;
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      this.displayW = d.width;
      this.displayH = d.height;
    } catch (_error) {
      // 使用默认比例。
    }
    // 自动：手机竖向，平板与 PC 跟随真实屏幕方向；用户可改为竖向或横向。
    this.canvasOrientation = loadMotionCanvasOrientation(this.ctx());
    this.outputQuality = loadMotionOutputQuality(this.ctx());
    this.applyCanvasSize();
    setImmersivePageChrome(this.ctx(), true).catch((): void => {});
    cleanupStaleWork(this.ctx());
    this.loadSource(this.initialSourcePath, this.initialSourceName, this.initialStartMs);
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.resetSingleFile();
    this.loadSequence += 1;
    this.coverSequence += 1;
    this.exportSequence += 1;
    if (this.phase === PHASE_EXPORTING) {
      cancelMovingClip();
    }
    this.stopProgressTimer();
    if (this.coverTimer !== -1) {
      clearTimeout(this.coverTimer);
      this.coverTimer = -1;
    }
    this.releaseThumbs();
    this.releaseCoverFrame();
    // 导出的中间文件只在本次会话有效；若正在写入系统图库则延迟到保存结束再清理，避免中途删除源文件。
    if (this.phase !== PHASE_SAVING) {
      removeWorkFile(this.ctx(), this.clipPath);
      removeWorkFile(this.ctx(), this.coverPath);
    }
    restoreThemedChrome(this.ctx()).catch((): void => {});
  }

  onPageShow(): void {
    setImmersivePageChrome(this.ctx(), true).catch((): void => {});
    this.syncGeneratedPlayback();
    if (this.pendingGalleryReturn) {
      // 从系统图库返回：本应用拿不到设置结果，保持“等待你确认”，由用户自行确认。
      this.pendingGalleryReturn = false;
    }
  }

  private onAppBackgroundChange(): void {
    this.syncGeneratedPlayback();
    if (this.appInBackground) {
      try {
        this.videoController.pause();
      } catch (_error) {
        // 播放器未就绪。
      }
    } else if (this.isActive && this.phase === PHASE_EDIT && this.playing) {
      try {
        this.videoController.start();
      } catch (_error) {
        // 播放器未就绪。
      }
    }
  }

  private syncGeneratedPlayback(): void {
    try {
      if (this.isActive && !this.appInBackground && this.clipPath.length > 0 &&
        this.phase !== PHASE_EDIT && this.phase !== PHASE_EXPORTING) {
        this.generatedController.start();
      } else {
        this.generatedController.pause();
      }
    } catch (_error) {
      // 尚未准备好时由 onPrepared 再次同步，不在后台自动启动。
    }
  }

  // ==================== 素材 ====================

  /** 加载素材：读取尺寸、时长与音轨，重置片段与画面，生成时间轴缩略图。 */
  private loadSource(path: string, name: string, startMs: number): void {
    this.resetSingleFile();
    this.loadSequence += 1;
    this.coverSequence += 1;
    if (typeof this.coverTimer === 'number' && this.coverTimer !== -1) {
      clearTimeout(this.coverTimer);
      this.coverTimer = -1;
    }
    const sequence: number = this.loadSequence;
    this.releaseThumbs();
    this.releaseCoverFrame();
    this.sourcePath = path;
    this.sourceName = name.replace(/\.(mp4|mov|m4v|mkv|ts|webm|mpkg)$/i, '');
    this.sourceUnsupported = '';
    this.durationMs = 0;
    this.sourceRotation = 0;
    this.framing = FRAMING_FILL;
    this.focusX = 0.5;
    this.focusY = 0.5;
    this.keepAudio = false;
    this.phase = PHASE_EDIT;
    if (path.length === 0 || !/\.(mp4|mov|m4v|mkv|ts|webm)$/i.test(path)) {
      this.sourceUnsupported = path.length === 0 ? '当前素材无法读取' : '当前壁纸只有静态资源，无法制作动态照片';
      return;
    }
    probeVideoInfo(path).then((info: VideoInfo): void => {
      if (!this.isActive || sequence !== this.loadSequence) {
        return;
      }
      if (info.durationMs <= 0 || info.width <= 0 || info.height <= 0) {
        this.sourceUnsupported = '当前素材无法读取或时长异常';
        return;
      }
      this.srcW = info.width;
      this.srcH = info.height;
      this.durationMs = info.durationMs;
      this.sourceHasAudio = info.hasAudio;
      this.sourceRotation = info.rotation;
      const range: ClipRange = clampRange(startMs, startMs + MAX_CLIP_MS, info.durationMs);
      this.rangeStart = range.startMs;
      this.rangeEnd = range.endMs;
      this.coverMs = range.startMs;
      this.playheadMs = range.startMs;
      this.refreshCoverFrame();
      this.buildFilmstrip(path, info, sequence);
    });
  }

  private async buildFilmstrip(path: string, info: VideoInfo, sequence: number): Promise<void> {
    const times: number[] = [];
    for (let i: number = 0; i < FILMSTRIP_COUNT; i++) {
      times.push(info.durationMs * (i + 0.5) / FILMSTRIP_COUNT);
    }
    const frames: (image.PixelMap | null)[] = await fetchFramesAt(path, times, 140, info, false,
      (): boolean => !this.isActive || sequence !== this.loadSequence);
    const kept: image.PixelMap[] = [];
    for (let i: number = 0; i < frames.length; i++) {
      const f: image.PixelMap | null = frames[i];
      if (f !== null) {
        kept.push(f);
      }
    }
    if (!this.isActive || sequence !== this.loadSequence) {
      for (let i: number = 0; i < kept.length; i++) {
        kept[i].release().catch((): void => {});
      }
      return;
    }
    this.filmstrip = kept;
  }

  private releaseThumbs(): void {
    const old: image.PixelMap[] = this.filmstrip;
    this.filmstrip = [];
    for (let i: number = 0; i < old.length; i++) {
      old[i].release().catch((): void => {});
    }
  }

  private releaseCoverFrame(): void {
    const old: image.PixelMap | undefined = this.coverFrame;
    this.coverFrame = undefined;
    if (old !== undefined) {
      old.release().catch((): void => {});
    }
  }

  /** 封面预览：按封面时间精确取帧（防抖 120ms），显示时套用与视频相同的裁剪。 */
  private refreshCoverFrame(): void {
    if (this.coverTimer !== -1) {
      clearTimeout(this.coverTimer);
    }
    this.coverTimer = setTimeout((): void => {
      this.coverTimer = -1;
      this.coverSequence += 1;
      const sequence: number = this.coverSequence;
      const info: VideoInfo = new VideoInfo();
      info.width = this.srcW;
      info.height = this.srcH;
      fetchExactFrame(this.sourcePath, this.coverMs, 480, info).then((frame: image.PixelMap | null): void => {
        if (!this.isActive || sequence !== this.coverSequence) {
          if (frame !== null) {
            frame.release().catch((): void => {});
          }
          return;
        }
        const old: image.PixelMap | undefined = this.coverFrame;
        this.coverFrame = frame === null ? undefined : frame;
        if (old !== undefined) {
          old.release().catch((): void => {});
        }
      });
    }, 120);
  }

  private openSourceSheet(): void {
    queryAllWallpapers().then((items: LocalWallpaper[]): void => {
      if (this.isActive) {
        this.sourceItems = items;
        this.showSourceSheet = true;
      }
    }).catch((): void => {
      this.showSourceSheet = true;
    });
  }

  /** 素材能否导出动态照片；不能时返回原因。 */
  private sourceReason(item: LocalWallpaper): string {
    if (item.wallpaperType === WallpaperType.VIDEO && (isPlayableCompatStatus(item.compatStatus) ||
      item.compatStatus === 'uninspected')) {
      return '';
    }
    if (item.wallpaperType === WallpaperType.SCENE) {
      return '请先在场景预览里转为视频';
    }
    if (item.wallpaperType === WallpaperType.IMAGE) {
      return '当前壁纸只有静态资源';
    }
    if (item.wallpaperType === WallpaperType.WEB) {
      return '请先在网页预览里转为视频';
    }
    return '当前素材无法读取';
  }

  private filteredSources(): LocalWallpaper[] {
    if (this.sourceTab === SOURCE_RECENT) {
      return this.sourceItems.slice(0, 12);
    }
    if (this.sourceTab === SOURCE_DOWNLOADED) {
      return this.sourceItems.filter((item: LocalWallpaper): boolean =>
        item.resourceSource !== WallpaperResourceSource.LOCAL_IMPORT);
    }
    if (this.sourceTab === SOURCE_CURRENT) {
      return this.sourceItems.filter((item: LocalWallpaper): boolean => item.filePath === this.initialSourcePath);
    }
    return this.sourceItems.filter((item: LocalWallpaper): boolean =>
      item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT && item.wallpaperType === WallpaperType.VIDEO);
  }

  private chooseSource(item: LocalWallpaper): void {
    if (this.sourceReason(item).length > 0) {
      return;
    }
    this.showSourceSheet = false;
    this.resourceSource = item.resourceSource;
    this.loadSource(item.filePath, item.fileName, 0);
  }

  /** 本地视频：用系统选择器选择，导入本地库后作为素材。 */
  private pickLocalVideo(): void {
    const options: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
    options.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
    options.maxSelectNumber = 1;
    let importedRowId: number = -1;
    new picker.PhotoViewPicker().select(options).then((result: picker.PhotoSelectResult): Promise<number> | null => {
      const uri: string = result.photoUris.length > 0 ? result.photoUris[0] : '';
      if (uri.length === 0) {
        return null;
      }
      return importPickedWallpaper(uri, `local_video_${Date.now()}.mp4`, WallpaperType.VIDEO);
    }).then((rowId: number | null): Promise<LocalWallpaper[]> | null => {
      if (rowId === null) {
        return null;
      }
      importedRowId = rowId;
      return queryAllWallpapers();
    }).then((items: LocalWallpaper[] | null): void => {
      if (items === null || !this.isActive) {
        return;
      }
      this.sourceItems = items;
      const fresh: LocalWallpaper | undefined = items.find((item: LocalWallpaper): boolean => item.id === importedRowId)
        ?? items.find((item: LocalWallpaper): boolean =>
          item.wallpaperType === WallpaperType.VIDEO && item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT);
      if (fresh !== undefined) {
        this.chooseSource(fresh);
      }
    }).catch((): void => {
      this.fallbackNote = '本地视频导入失败，请重试';
    });
  }

  // ==================== 片段 / 播放 ====================

  private range(): ClipRange {
    const r: ClipRange = new ClipRange();
    r.startMs = this.rangeStart;
    r.endMs = this.rangeEnd;
    return r;
  }

  private applyRange(r: ClipRange): void {
    this.rangeStart = r.startMs;
    this.rangeEnd = r.endMs;
    if (this.isLongRange()) {
      // 长片段固定使用首帧作为封面，切换进入长片段时立即同步封面时间与缩略图。
      if (this.coverMs !== r.startMs) {
        this.coverMs = r.startMs;
        this.refreshCoverFrame();
      }
    } else if (this.coverMs < r.startMs || this.coverMs > r.endMs) {
      this.coverMs = Math.max(r.startMs, Math.min(r.endMs, this.coverMs));
      this.refreshCoverFrame();
    }
    if (this.playheadMs < r.startMs || this.playheadMs > r.endMs) {
      this.seekTo(r.startMs);
    }
  }

  private seekTo(ms: number): void {
    const target: number = Math.max(this.rangeStart, Math.min(this.rangeEnd, ms));
    this.playheadMs = target;
    try {
      this.videoController.setCurrentTime(target / 1000, SeekMode.Accurate);
    } catch (_error) {
      // 播放器未就绪。
    }
  }

  /** 预览只播放选中片段，并循环。 */
  private onVideoUpdate(timeSec: number): void {
    const ms: number = timeSec * 1000;
    this.playheadMs = ms;
    if (ms >= this.rangeEnd - 40 || ms < this.rangeStart - 300) {
      this.seekTo(this.rangeStart);
    }
  }

  private togglePlay(): void {
    this.playing = !this.playing;
    try {
      if (this.playing) {
        this.videoController.start();
      } else {
        this.videoController.pause();
      }
    } catch (_error) {
      // 播放器未就绪。
    }
  }

  private resetAll(): void {
    const r: ClipRange = clampRange(0, MAX_CLIP_MS, this.durationMs, this.maxClipMs());
    this.applyRange(r);
    this.coverMs = r.startMs;
    this.refreshCoverFrame();
    this.framing = FRAMING_FILL;
    this.focusX = 0.5;
    this.focusY = 0.5;
    this.seekTo(r.startMs);
  }

  private setCover(ms: number): void {
    this.coverMs = Math.max(this.rangeStart, Math.min(this.rangeEnd, Math.round(ms)));
    this.refreshCoverFrame();
  }

  // ==================== 画面几何（与导出共用数学） ====================

  private applyCanvasSize(): void {
    let type: string = '';
    try { type = deviceInfo.deviceType; } catch (_error) {}
    const size: number[] = motionCanvasSize(type, this.displayW, this.displayH, this.canvasOrientation);
    this.screenW = size[0];
    this.screenH = size[1];
  }

  private refreshDisplaySize(): void {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      if (d.width !== this.displayW || d.height !== this.displayH) {
        this.displayW = d.width;
        this.displayH = d.height;
        this.applyCanvasSize();
      }
    } catch (_error) {
      // 忽略屏幕尺寸刷新失败。
    }
  }

  private canvasOrientationLabel(): string {
    if (this.canvasOrientation === 'portrait') { return '竖向'; }
    if (this.canvasOrientation === 'landscape') { return '横向'; }
    return '自动';
  }

  private setCanvasOrientation(orientation: MotionCanvasOrientation): void {
    if (orientation === this.canvasOrientation || this.singleFileBusy() || this.phase === PHASE_EXPORTING ||
      this.phase === PHASE_SAVING) { return; }
    this.canvasOrientation = orientation;
    saveMotionCanvasOrientation(this.ctx(), orientation);
    this.applyCanvasSize();
  }

  private setOutputQuality(quality: MotionOutputQuality): void {
    if (quality === this.outputQuality || this.singleFileBusy() || this.phase === PHASE_EXPORTING ||
      this.phase === PHASE_SAVING) { return; }
    this.outputQuality = quality;
    saveMotionOutputQuality(this.ctx(), quality);
  }

  private canvasOrientationHint(): string {
    const landscape: boolean = motionCanvasIsLandscape([this.screenW, this.screenH]);
    if (this.canvasOrientation === 'auto') {
      return this.tr(landscape ? '自动：按当前屏幕生成横向画布' : '自动：按当前屏幕生成竖向画布');
    }
    return this.tr(landscape ? '横向画布，适合横屏或折叠屏展开后使用' : '竖向画布，适合竖握手机使用');
  }

  private layout(): ClipLayout {
    const layout: ClipLayout = computeFramingLayout(this.srcW, this.srcH, this.screenW, this.screenH, this.framing,
      this.focusX, this.focusY);
    let type: string = '';
    try { type = deviceInfo.deviceType; } catch (_error) {}
    // 平板/PC 始终按屏幕像素输出；手机在近无损时按屏幕原生像素，一般压缩保持 1080 宽锁屏画布。
    if (followsDisplayOrientation(type) && motionUsesScreenPixels(true, this.outputQuality)) {
      return motionOutputLayout(layout, this.screenW, this.screenH);
    }
    return this.outputQuality === 'lossless' ? motionOutputLayout(layout, this.screenW, this.screenH) : layout;
  }

  private outputQualityHint(): string {
    const l: ClipLayout = this.layout();
    const hint: string = this.tr(motionOutputQualityHint(this.outputQuality, 0, 0));
    if (l.outW <= 0 || l.outH <= 0) { return hint; }
    const enlargement: string = motionEnlargesSource(l) ? ` · ${this.tr('当前取景会放大源画面')}` : '';
    return `${hint} · ${this.tr('目标尺寸')} ${l.outW}×${l.outH}${enlargement}`;
  }

  private qualityKey(): string {
    const coverPart: number = this.isLongRange() ? this.rangeStart : this.coverMs;
    const blendPart: string = this.isLongRange() ? this.blendStrength.toFixed(2) : '0';
    return `framing-${this.canvasOrientation}-${this.outputQuality}-c${coverPart}-b${blendPart}`;
  }

  /** 保留声音时与相机实况一致（≤2.9 秒）；否则可选到 10 秒，导出为最多 60 帧的单文件实况。 */
  private maxClipMs(): number {
    return this.keepAudio && this.sourceHasAudio ? MAX_CLIP_MS : MOTION_MAX_SOURCE_MS;
  }

  private isLongRange(): boolean {
    return this.rangeEnd - this.rangeStart > MAX_CLIP_MS + 1;
  }

  private framingLabel(): string {
    if (this.framing < 0.04) { return '完整画面'; }
    if (this.framing < FRAMING_FILL - 0.04) { return '留边'; }
    if (this.framing <= FRAMING_FILL + 0.04) { return '铺满屏幕'; }
    return `放大 ${(1 + this.framing - FRAMING_FILL).toFixed(1)}×`;
  }

  private rangeLabel(): string {
    const seconds: number = (this.rangeEnd - this.rangeStart) / 1000;
    if (!this.isLongRange()) {
      return `${this.tr('已选择')} ${seconds.toFixed(1)} ${this.tr('秒')} · ${this.tr('实况')}`;
    }
    const fps: number = Math.min(30, 60 / seconds);
    return `${this.tr('已选择')} ${seconds.toFixed(1)} ${this.tr('秒')} · ${this.tr('每秒')} ${fps.toFixed(fps >= 10 ? 0 : 1)} ${this.tr('帧')}`;
  }

  private setKeepAudio(on: boolean): void {
    this.keepAudio = on;
    if (on && this.isLongRange()) {
      this.applyRange(clampRange(this.rangeStart, this.rangeEnd, this.durationMs, MAX_CLIP_MS));
    }
  }

  /** 舞台（输出画布）在可用区域中的尺寸：保持输出比例。 */
  private stageW(): number {
    const l: ClipLayout = this.layout();
    if (l.outW <= 0 || this.stageAreaW <= 0 || this.stageAreaH <= 0) {
      return 0;
    }
    const aspect: number = l.outW / l.outH;
    return Math.min(this.stageAreaW, this.stageAreaH * aspect);
  }

  private stageH(): number {
    const l: ClipLayout = this.layout();
    return l.outW > 0 ? this.stageW() * l.outH / l.outW : 0;
  }

  /** 视频在舞台中的矩形 [x, y, w, h]：由导出布局反推，所见即所得。 */
  private videoRect(boxW: number, boxH: number): number[] {
    const l: ClipLayout = this.layout();
    if (l.outW <= 0 || l.srcW <= 0) {
      return [0, 0, boxW, boxH];
    }
    const k: number = boxW / l.outW;
    const scale: number = (l.dstW / l.srcW) * k;
    const w: number = this.srcW * scale;
    const h: number = this.srcH * scale;
    const x: number = l.dstX * k - l.srcX * scale;
    const y: number = l.dstY * k - l.srcY * scale;
    return [x, y, w, h];
  }

  // ==================== 导出 ====================

  private openConfirm(): void {
    if (this.sourceUnsupported.length > 0 || this.durationMs <= 0) {
      return;
    }
    const key: string = exportKey(this.sourcePath, this.range(), this.qualityKey(), this.framing, this.focusX, this.focusY,
      this.keepAudio);
    try {
      const prefs: preferences.Preferences = preferences.getPreferencesSync(this.ctx(), { name: PREFS_NAME });
      this.duplicateExport = (prefs.getSync(PREFS_KEY, '') as string) === key;
    } catch (_error) {
      this.duplicateExport = false;
    }
    this.showConfirmSheet = true;
  }


  private singleFileBusy(): boolean {
    return this.singleFileRunning || this.singleFileSaving;
  }

  private resetSingleFile(): void {
    this.singleFileSequence += 1;
    if (!this.singleFileSaving && this.phase !== PHASE_SAVING) {
      removeSingleFileMovingPhoto(this.singleFilePath, this.ctx());
    }
    this.singleFilePath = '';
    this.singleFileRunning = false;
    this.singleFileText = '';
  }

  private cancelSingleFileExport(): void {
    if (!this.singleFileRunning) {
      return;
    }
    this.singleFileSequence += 1;
    this.singleFileRunning = false;
    this.singleFileText = '已取消生成';
  }

  private async startSingleFileExport(): Promise<void> {
    if (!this.isActive || this.singleFileBusy() || this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING ||
      this.clipPath.length === 0 || this.coverPath.length === 0) {
      return;
    }
    if (this.exportedCoverRelMs !== 0) {
      this.singleFileText = '单文件 JPG 请使用片段第一帧作为封面，返回编辑后重新生成。';
      return;
    }
    this.resetSingleFile();
    const ctx: common.UIAbilityContext = this.ctx();
    const sequence: number = this.singleFileSequence;
    const sourceSequence: number = this.exportSequence;
    const clipPath: string = this.clipPath;
    const coverPath: string = `${movingPhotoWorkDir(ctx)}/single_cover_${Date.now()}_${sequence}.jpg`;
    const isCurrent: () => boolean = (): boolean => this.isActive &&
      sequence === this.singleFileSequence && sourceSequence === this.exportSequence;
    this.singleFileRunning = true;
    this.singleFileText = '正在生成单文件 JPG…';
    try {
      // 单文件格式使用片段首帧；不覆盖用户为原实况路线选择的封面。
      const coverOk: boolean = await generateCover(clipPath, 0, coverPath);
      if (!isCurrent()) {
        return;
      }
      if (!coverOk) {
        this.singleFileText = '首帧封面生成失败，请重试。';
        return;
      }
      const result: SingleFileMovingPhotoResult = await exportSingleFileMovingPhoto(coverPath, clipPath,
        { isCancelled: (): boolean => !isCurrent() }, ctx);
      if (!isCurrent()) {
        removeSingleFileMovingPhoto(result.path, ctx);
        return;
      }
      if (!result.ok || result.path.length === 0) {
        removeSingleFileMovingPhoto(result.path, ctx);
        this.singleFileText = result.message;
        return;
      }
      this.singleFilePath = result.path;
      this.singleFileText = '单文件 JPG 已生成，请选择保存位置。';
    } catch (_error) {
      if (isCurrent()) {
        this.singleFileText = '单文件 JPG 生成失败，请重试。';
      }
    } finally {
      removeWorkFile(ctx, coverPath);
      if (isCurrent()) {
        this.singleFileRunning = false;
      }
    }
  }

  private async saveSingleFileToFile(): Promise<void> {
    if (!this.isActive || this.singleFileBusy() || this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING || this.singleFilePath.length === 0) {
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    const sequence: number = this.singleFileSequence;
    const path: string = this.singleFilePath;
    const isCurrent: () => boolean = (): boolean => this.isActive && sequence === this.singleFileSequence;
    this.singleFileSaving = true;
    let source: fileIo.File | null = null;
    let destination: fileIo.File | null = null;
    try {
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [`Wallpaper_${Date.now()}.jpg`];
      options.fileSuffixChoices = ['JPG|.jpg'];
      const uris: string[] = await new picker.DocumentViewPicker(ctx).save(options);
      if (!isCurrent()) {
        return;
      }
      if (uris.length === 0) {
        this.singleFileText = '已取消保存，可重试。';
        return;
      }
      source = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const size: number = fileIo.statSync(source.fd).size;
      if (size <= 0 || size > 80 * 1024 * 1024 + 60) {
        throw new Error('Invalid single-file size');
      }
      destination = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      await fileIo.copyFile(source.fd, destination.fd);
      if (fileIo.statSync(destination.fd).size !== size) {
        throw new Error('Incomplete single-file copy');
      }
      fileIo.fsyncSync(destination.fd);
      if (isCurrent()) {
        this.singleFileText = '单文件 JPG 已保存到所选位置。';
        this.singleFilePath = '';
      }
      removeSingleFileMovingPhoto(path, ctx);
    } catch (_error) {
      if (isCurrent()) {
        this.singleFileText = '保存到文件失败，请重试。';
      }
    } finally {
      if (destination !== null) {
        try { fileIo.closeSync(destination); } catch (_error) {}
      }
      if (source !== null) {
        try { fileIo.closeSync(source); } catch (_error) {}
      }
      if (!isCurrent()) {
        removeSingleFileMovingPhoto(path, ctx);
      }
      this.singleFileSaving = false;
    }
  }

  /** 安全控件授权后立即写入普通图片资源；实况识别由图库异步完成。 */
  private async saveSingleFileToGallery(): Promise<void> {
    if (!this.isActive || this.singleFileBusy() || this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING || this.singleFilePath.length === 0) {
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    const sequence: number = this.singleFileSequence;
    const path: string = this.singleFilePath;
    const isCurrent: () => boolean = (): boolean => this.isActive && sequence === this.singleFileSequence;
    this.singleFileSaving = true;
    try {
      const saved: GallerySaveResult = await saveMediaFile(ctx, path, this.sourceName, false);
      if (!isCurrent()) {
        return;
      }
      if (!saved.ok) {
        this.singleFileText = saved.errorMessage.length > 0 ? saved.errorMessage : '保存到图库失败，请重试。';
        return;
      }
      removeSingleFileMovingPhoto(path, ctx);
      this.singleFilePath = '';
      this.singleFileText = '已保存到图库，实况识别可能需要片刻。请在图库中确认。';
      const opened: boolean = await openGallery(ctx, saved.uri);
      if (isCurrent() && !opened) {
        this.singleFileText = '已保存到图库，请手动打开图库确认是否识别为实况照片。';
      }
    } catch (_error) {
      if (isCurrent()) {
        this.singleFileText = this.singleFilePath.length > 0
          ? '保存到图库失败，请重试。'
          : '已保存到图库，请手动打开图库确认是否识别为实况照片。';
      }
    } finally {
      if (!isCurrent()) {
        removeSingleFileMovingPhoto(path, ctx);
      }
      this.singleFileSaving = false;
    }
  }

  @Builder
  private singleFilePanel(): void {
    if ((this.clipPath.length > 0 && this.coverPath.length > 0) || this.singleFilePath.length > 0) {
      Column({ space: 8 }) {
        Text(this.tr('单文件 JPG 可静态查看，支持的设备可识别为实况照片。锁屏亮屏时短播放，效果因设备而异。'))
          .fontSize(11).fontColor('rgba(255,255,255,0.6)').width('100%')
        if (this.exportedCoverRelMs !== 0) {
          Text(this.tr('单文件 JPG 请使用片段第一帧作为封面，返回编辑后重新生成。'))
            .fontSize(12).fontColor('rgba(255,255,255,0.8)').width('100%')
        }
        WpButton({
          label: this.singleFileRunning ? '正在生成单文件 JPG…' : '生成单文件 JPG',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          isEnabled: !this.singleFileBusy() && !(this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING) && this.singleFilePath.length === 0 && this.exportedCoverRelMs === 0,
          onPress: (): void => { this.startSingleFileExport(); },
        })
        if (this.singleFileRunning) {
          WpButton({
            label: '取消生成',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            onPress: (): void => this.cancelSingleFileExport(),
          })
        }
        if (this.singleFilePath.length > 0) {
          WpButton({
            label: '保存到文件',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            isEnabled: !this.singleFileBusy() && !(this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING),
            onPress: (): void => { this.saveSingleFileToFile(); },
          })
          SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule })
            .width('100%').height(AppTheme.btnMd)
            .enabled(!this.singleFileBusy() && !(this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING))
            .onClick((_event: ClickEvent, status: SaveButtonOnClickResult, error?: BusinessError<void>): void => {
              if (status === SaveButtonOnClickResult.SUCCESS) {
                this.saveSingleFileToGallery();
              } else if (this.isActive) {
                this.singleFileText = error?.message ?? '未获得图库授权';
              }
            })
        }
        if (this.singleFileText.length > 0) {
          Text(this.tr(this.singleFileText))
            .fontSize(12).fontColor('rgba(255,255,255,0.8)').width('100%')
        }
      }
      .width('100%')
    }
  }

  private startExport(): void {
    if (!this.isActive || this.singleFileBusy() || this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING) {
      return;
    }
    if (this.rangeEnd - this.rangeStart > MOTION_MAX_SOURCE_MS) {
      this.fallbackNote = '最多可选取 10 秒。';return;
    }
    this.resetSingleFile();
    this.showConfirmSheet = false;
    try {
      this.videoController.pause();
    } catch (_error) {
      // 播放器未就绪。
    }
    this.playing = false;
    removeWorkFile(this.ctx(), this.clipPath);
    removeWorkFile(this.ctx(), this.coverPath);
    this.clipPath = '';
    this.coverPath = '';
    this.exportedCoverRelMs = -1;
    this.saved = new GallerySaveResult();
    this.handoff = HANDOFF_NONE;
    this.fallbackNote = '';
    this.phase = PHASE_EXPORTING;
    this.stageIndex = 0;
    this.progress = 0;
    this.exportSequence += 1;
    const sequence: number = this.exportSequence;
    const dir: string = movingPhotoWorkDir(this.ctx());
    const stamp: number = Date.now();
    const clipOut: string = `${dir}/clip_${stamp}.mp4`;
    const coverOut: string = `${dir}/cover_${stamp}.jpg`;
    const layout: ClipLayout = this.layout();
    const start: number = this.rangeStart;
    const end: number = this.rangeEnd;
    const coverRel: number = Math.max(0, this.coverMs - start);
    this.exportedCoverRelMs = coverRel;
    this.diagnosticRun = beginMediaDiagnostics(this.srcW, this.srcH, 0);
    this.longOutput = end - start > MAX_CLIP_MS + 1;
    if (this.longOutput) {
      this.runLongExport(sequence, clipOut, coverOut, start, end, layout);
      return;
    }

    // 设备没有 H.264 编码器时，完整且已经是 AVC 的短 MP4 不需要重新编码。
    // 先做严格结构/布局检查，再复制到工作目录；这样离场清理不会误删源资产。
    const sourceInfo: VideoInfo = new VideoInfo();
    sourceInfo.width = this.srcW;
    sourceInfo.height = this.srcH;
    sourceInfo.durationMs = this.durationMs;
    sourceInfo.rotation = this.sourceRotation;
    sourceInfo.hasAudio = this.sourceHasAudio;
    const preencoded: PreencodedMovingPhotoCheck = inspectPreencodedMovingPhoto(this.sourcePath, sourceInfo,
      this.range(), layout);
    const ctx: common.UIAbilityContext = this.ctx();
    if (preencoded.eligible && copyPreencodedMovingPhoto(this.sourcePath, clipOut)) {
      if (sequence === this.exportSequence) {
        this.stopProgressTimer();
      }
      if (!this.isActive || sequence !== this.exportSequence) {
        removeWorkFile(ctx, clipOut);
        return;
      }
      this.clipPath = clipOut;
      updateMediaDiagnostics(this.diagnosticRun, 'cover', this.srcW, this.srcH);
      this.clipInfo = `${this.srcW}×${this.srcH} · ${(this.durationMs / 1000).toFixed(1)} ${this.tr('秒')} · ${this.tr('无声音')}`;
      this.fallbackNote = '已复用源 H.264 MP4，未重新编码；动态照片元数据仍需系统图库验证。';
      this.stageIndex = 4;
      this.progress = 1;
      generateCover(this.sourcePath, coverRel, coverOut).then((coverOk: boolean): void => {
        if (!this.isActive || sequence !== this.exportSequence) {
          removeWorkFile(ctx, clipOut);
          removeWorkFile(ctx, coverOut);
          return;
        }
        if (!coverOk) {
          removeWorkFile(ctx, coverOut);
          this.fail('封面生成失败，可以重试或返回编辑器换一个封面', true);
          return;
        }
        this.coverPath = coverOut;
        this.stageIndex = 5;
        updateMediaDiagnostics(this.diagnosticRun, 'ready');
        this.phase = PHASE_GENERATED;
      }).catch((): void => {
        removeWorkFile(ctx, coverOut);
        if (!this.isActive || sequence !== this.exportSequence) {
          removeWorkFile(ctx, clipOut);
          return;
        }
        this.fail('封面生成失败，可以重试或返回编辑器换一个封面', true);
      });
      return;
    }
    this.stageIndex = 1;
    this.startProgressTimer();
    exportMovingClip(this.sourcePath, clipOut, start, end, layout, this.keepAudio && this.sourceHasAudio, coverRel,
      0, 0, 0, 0, 0, false, 0, this.outputQuality === 'lossless')
      .then((result: ClipResult): Promise<boolean> | null => {
        if (sequence === this.exportSequence) {
          this.stopProgressTimer();
        }
        if (!this.isActive || sequence !== this.exportSequence) {
          removeWorkFile(ctx, clipOut);
          return null;
        }
        if (!result.ok) {
          updateMediaDiagnostics(this.diagnosticRun, mediaFailureStage(result.code));
          removeWorkFile(ctx, clipOut);
          this.fail(this.describeClipFailure(result), result.code !== 'codecUnsupported' &&
            result.code !== 'noVideo' && result.code !== 'nativeUnavailable');
          return null;
        }
        this.clipPath = clipOut;
        recordMotionObservation('encoder', true);
        updateMediaDiagnostics(this.diagnosticRun, 'cover', result.width, result.height,
          result.frames * 1000 / Math.max(1, result.durationMs), result.hdrToneMapped === true);
        this.clipInfo = `${result.width}×${result.height} · ${(result.durationMs / 1000).toFixed(1)} ${this.tr('秒')} · ` +
          `${this.tr(result.hasAudio ? '有声音' : '无声音')}`;
        if (result.width !== layout.outW || result.height !== layout.outH) {
          this.fallbackNote = '已适配设备编码尺寸';
        }
        this.stageIndex = 4;
        this.progress = 1;
        return generateCover(clipOut, Math.min(coverRel, Math.max(0, result.durationMs - 50)), coverOut);
      })
      .then((coverOk: boolean | null): void => {
        if (coverOk === null) {
          return;
        }
        if (!this.isActive || sequence !== this.exportSequence) {
          removeWorkFile(ctx, clipOut);
          removeWorkFile(ctx, coverOut);
          return;
        }
        if (!coverOk) {
          removeWorkFile(ctx, coverOut);
          this.fail('封面生成失败，可以重试或返回编辑器换一个封面', true);
          return;
        }
        this.coverPath = coverOut;
        this.stageIndex = 5;
        updateMediaDiagnostics(this.diagnosticRun, 'ready');
        this.phase = PHASE_GENERATED;
      })
      .catch((): void => {
        if (sequence === this.exportSequence) {
          this.stopProgressTimer();
        }
        removeWorkFile(ctx, coverOut);
        if (!this.isActive || sequence !== this.exportSequence) {
          removeWorkFile(ctx, clipOut);
          return;
        }
        removeWorkFile(ctx, clipOut);
        this.clipPath = '';
        this.coverPath = '';
        this.fail('导出过程出现异常，请重试', true);
      });
  }

  /**
   * 长片段（>2.9 秒）：原生顺序解码按 60 帧预算抽帧编码，再封装为单文件实况 JPG（封面固定为首帧）。
   * 系统壁纸编辑器只处理约 60 帧，更长的配对实况会被退回静态图。
   */
  private async runLongExport(sequence: number, clipOut: string, coverOut: string, start: number, end: number,
    layout: ClipLayout): Promise<void> {
    const ctx: common.UIAbilityContext = this.ctx();
    const current = (): boolean => this.isActive && sequence === this.exportSequence;
    this.stageIndex = 1;
    this.startProgressTimer();
    try {
      const fps: number = Math.min(30, 60000 / Math.max(1, end - start));
      const result: ClipResult = await exportMovingClip(this.sourcePath, clipOut, start, end, layout, false, 0, 0, 0, fps,
        this.blendStrength, 0, false, 0, this.outputQuality === 'lossless');
      if (sequence === this.exportSequence) {
        this.stopProgressTimer();
      }
      if (!current()) { removeWorkFile(ctx, clipOut); return; }
      if (!result.ok) {
        updateMediaDiagnostics(this.diagnosticRun, mediaFailureStage(result.code));
        removeWorkFile(ctx, clipOut);
        this.fail(this.describeClipFailure(result), result.code !== 'codecUnsupported' &&
          result.code !== 'noVideo' && result.code !== 'nativeUnavailable');
        return;
      }
      this.clipPath = clipOut;
      updateMediaDiagnostics(this.diagnosticRun, 'cover', result.width, result.height,
        result.frames * 1000 / Math.max(1, result.durationMs), result.hdrToneMapped === true);
      recordMotionObservation('encoder', true);
      this.clipInfo = `${result.width}×${result.height} · ${(result.durationMs / 1000).toFixed(1)} ${this.tr('秒')} · ` +
        `${result.frames} ${this.tr('帧')} · ${this.tr('无声音')}`;
      if (result.width !== layout.outW || result.height !== layout.outH) {
        this.fallbackNote = '已适配设备编码尺寸';
      }
      this.stageIndex = 4;
      this.progress = 1;
      const coverOk: boolean = await generateCover(clipOut, 0, coverOut);
      if (!current()) {
        removeWorkFile(ctx, clipOut);
        removeWorkFile(ctx, coverOut);
        return;
      }
      if (!coverOk) {
        removeWorkFile(ctx, clipOut);
        removeWorkFile(ctx, coverOut);
        this.clipPath = '';
        this.coverPath = '';
        this.fail('封面生成失败，可以重试', true);
        return;
      }
      this.coverPath = coverOut;
      const single: SingleFileMovingPhotoResult = await exportSingleFileMovingPhoto(coverOut, clipOut,
        { isCancelled: (): boolean => !current() }, ctx);
      if (!current()) {
        removeSingleFileMovingPhoto(single.path, ctx);
        removeWorkFile(ctx, clipOut);
        removeWorkFile(ctx, coverOut);
        return;
      }
      if (!single.ok || single.path.length === 0) {
        removeSingleFileMovingPhoto(single.path, ctx);
        removeWorkFile(ctx, clipOut);
        removeWorkFile(ctx, coverOut);
        this.clipPath = '';
        this.coverPath = '';
        this.fail(single.message, true);
        return;
      }
      this.singleFilePath = single.path;
      this.stageIndex = 5;
      updateMediaDiagnostics(this.diagnosticRun, 'ready');
      this.phase = PHASE_GENERATED;
    } catch (_error) {
      if (sequence === this.exportSequence) {
        this.stopProgressTimer();
      }
      removeWorkFile(ctx, clipOut);
      removeWorkFile(ctx, coverOut);
      if (current()) {
        this.clipPath = '';
        this.coverPath = '';
        this.fail('导出过程出现异常，请重试', true);
      }
    }
  }

  private describeClipFailure(result: ClipResult): string {
    if (result.code === 'cancelled') {
      return '已取消导出';
    }
    if (result.code === 'codecUnsupported') {
      return '当前设备暂不支持该视频编码的动态照片导出';
    }
    if (result.code === 'storage') {
      return '无法写入临时文件，可能是存储空间不足';
    }
    if (result.code === 'nativeUnavailable') {
      return '当前设备暂不支持该类型的动态照片导出';
    }
    return result.message.length > 0 ? result.message : '视频处理失败';
  }

  private fail(text: string, retryable: boolean): void {
    this.failureText = text;
    this.failureRetryable = retryable;
    this.phase = PHASE_FAILED;
  }

  private cancelExport(): void {
    if (this.phase !== PHASE_EXPORTING) {
      return;
    }
    this.exportSequence += 1;
    cancelMovingClip();
    this.stopProgressTimer();
    this.phase = PHASE_EDIT;
  }

  private startProgressTimer(): void {
    this.stopProgressTimer();
    this.progressTimer = setInterval((): void => {
      const p: number = movingClipProgress();
      this.progress = p;
      this.stageIndex = p < 0.08 ? 1 : (p < 0.2 ? 2 : 3);
    }, PROGRESS_POLL_MS);
  }

  private stopProgressTimer(): void {
    if (this.progressTimer !== -1) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  /** SaveButton 授权回调中立即保存动态照片，再验证并尝试打开系统图库。 */
  private saveToGallery(): void {
    if (!this.isActive || this.singleFileBusy() || this.phase === PHASE_SAVING ||
      this.clipPath.length === 0 || this.coverPath.length === 0) {
      return;
    }
    if (this.longOutput && this.singleFilePath.length === 0) {
      this.fail('长片段单文件未就绪，请重试导出', true);
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    const saveSequence: number = this.exportSequence;
    const clipPath: string = this.clipPath;
    const coverPath: string = this.coverPath;
    const singlePath: string = this.longOutput ? this.singleFilePath : '';
    this.phase = PHASE_SAVING;
    this.stageIndex = 5;
    // 长片段以普通 IMAGE_RESOURCE 保存单文件实况，交给图库识别；短片段保存为 MOVING_PHOTO 双资源。
    const saving: Promise<GallerySaveResult> = this.longOutput && singlePath.length > 0
      ? saveMediaFile(ctx, singlePath, this.sourceName, false)
      : saveMovingPhoto(ctx, coverPath, clipPath, this.sourceName);
    saving.then((result: GallerySaveResult): void => {
      if (!this.isActive || saveSequence !== this.exportSequence) {
        return;
      }
      this.saved = result;
      recordMediaHandoff(this.diagnosticRun, result.ok ? 'saved' : 'saveFailed');
      if (!result.ok) {
        this.fail(result.errorCode === 201 || result.errorCode === 13900012
          ? '没有获得保存到图库的授权，请重新点击“保存到图库”'
          : '保存到图库失败，可以重试，或改为保存普通视频 / 静态图片', true);
        return;
      }
      this.stageIndex = 6;
      this.stageIndex = 7;
      this.phase = PHASE_RESULT;
      this.resetSingleFile();
      this.rememberExport();
      this.openSystemGallery();
    }).catch((): void => {
      if (!this.isActive || saveSequence !== this.exportSequence) {
        return;
      }
      this.fail('保存到图库失败，可以重试，或改为保存普通视频 / 静态图片', true);
    }).finally((): void => {
      if (!this.isActive) {
        removeWorkFile(ctx, clipPath);
        removeWorkFile(ctx, coverPath);
        if (singlePath.length > 0) {
          removeSingleFileMovingPhoto(singlePath, ctx);
        }
      }
    });
  }

  private rememberExport(): void {
    try {
      const prefs: preferences.Preferences = preferences.getPreferencesSync(this.ctx(), { name: PREFS_NAME });
      prefs.putSync(PREFS_KEY, exportKey(this.sourcePath, this.range(), this.qualityKey(), this.framing, this.focusX,
        this.focusY, this.keepAudio));
      prefs.flush();
    } catch (_error) {
      // 去重记录失败不影响结果。
    }
  }

  private openSystemGallery(): void {
    const diagnosticRun: number = this.diagnosticRun;
    openGallery(this.ctx(), this.saved.uri).then((opened: boolean): void => {
      if (!this.isActive) {
        return;
      }
      recordMediaHandoff(diagnosticRun, opened ? 'galleryOpened' : 'galleryOpenFailed');
      this.handoff = opened ? HANDOFF_OPENED : HANDOFF_MANUAL;
      this.pendingGalleryReturn = opened;
    });
  }

  /**
   * Explicitly test the documented system-only setVideo API when a generated
   * clip already exists.  A successful call is still reported separately from
   * the Gallery handoff; a permission/runtime failure must remain visible.
   */
  private probeSystemVideoWallpaper(): void {
    if (this.clipPath.length === 0) {
      return;
    }
    probeHiddenVideoWallpaper(this.clipPath, wallpaper.WallpaperType.WALLPAPER_LOCKSCREEN)
      .then((result: HiddenVideoWallpaperProbeResult): void => {
        if (!this.isActive) {
          return;
        }
        if (result.ok) {
          this.handoff = HANDOFF_DONE;
          this.systemNote = '系统 setVideo 已接受锁屏视频壁纸请求';
        } else {
          this.systemNote = `系统 setVideo 未接受（${result.errorCode}）：${result.errorMessage}`;
        }
      })
      .catch((error: Error): void => {
        if (this.isActive) {
          this.systemNote = `系统 setVideo 探针异常：${error.message}`;
        }
      });
  }

  /** 回退：保存普通 MP4 或静态 JPG（同样需要安全控件授权）。 */
  private saveFallback(isVideo: boolean): void {
    const path: string = isVideo ? (this.clipPath.length > 0 ? this.clipPath : this.sourcePath) : this.coverPath;
    if (path.length === 0) {
      this.fallbackNote = isVideo ? '没有可保存的视频' : '还没有生成封面，无法保存静态图片';
      return;
    }
    saveMediaFile(this.ctx(), path, this.sourceName, isVideo).then((result: GallerySaveResult): void => {
      if (this.isActive) {
        this.fallbackNote = result.ok ? (isVideo ? '已保存为普通视频到图库（不是动态照片）' : '已保存为静态图片到图库')
          : '保存失败，请重试';
      }
    });
  }

  private formatMs(ms: number): string {
    const tenths: number = Math.max(0, Math.round(ms / 100));
    const m: number = Math.floor(tenths / 600);
    const s: number = Math.floor((tenths % 600) / 10);
    return `${m}:${s < 10 ? '0' : ''}${s}.${tenths % 10}`;
  }

  private toUri(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (_error) {
      return path;
    }
  }

  // ==================== 构建 ====================

  @Builder
  topBar(): void {
    Row() {
      this.roundIcon($r('sys.symbol.chevron_left'), '返回', (): void => {
        router.back();
      })
      Column() {
        Text(this.tr('裁剪动态照片'))
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text(this.sourceName.length > 0 ? this.sourceName : this.tr('选择素材'))
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.6)')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12, right: 8 })
      if (this.phase === PHASE_EDIT) {
        Text(this.tr('更换素材'))
          .fontSize(13)
          .fontColor('#FFFFFF')
          .height(36)
          .padding({ left: 14, right: 14 })
          .borderRadius(18)
          .backgroundColor('rgba(255,255,255,0.14)')
          .onClick((): void => {
            this.openSourceSheet();
          })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.topRectHeight + 6, bottom: 8 })
  }

  @Builder
  roundIcon(icon: Resource, label: string, action: () => void): void {
    Column() {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor(['#FFFFFF'])
    }
    .width(40)
    .height(40)
    .borderRadius(20)
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(255,255,255,0.14)')
    .responseRegion({ x: -2, y: -2, width: 44, height: 44 })
    .accessibilityText(this.tr(label))
    .onClick((): void => {
      action();
    })
  }

  @Builder
  lockscreenOverlay(boxH: number): void {
    Column() {
      Text(this.clockText())
        .fontSize(Math.max(28, boxH * 0.085))
        .fontWeight(FontWeight.Medium)
        .fontColor('rgba(255,255,255,0.92)')
        .textShadow({ radius: 10, color: 'rgba(0,0,0,0.3)', offsetX: 0, offsetY: 2 })
      Text(this.dateText())
        .fontSize(Math.max(10, boxH * 0.018))
        .fontColor('rgba(255,255,255,0.85)')
    }
    .width('100%')
    .position({ x: 0, y: boxH * 0.1 })
    .hitTestBehavior(HitTestMode.None)
  }

  private clockText(): string {
    const d: Date = new Date();
    return `${d.getHours()}:${d.getMinutes() < 10 ? '0' : ''}${d.getMinutes()}`;
  }

  private dateText(): string {
    const d: Date = new Date();
    return `${d.getMonth() + 1}月${d.getDate()}日`;
  }

  /** 编辑舞台：输出比例的画布，视频按导出布局摆放；拖动移动主体、双指缩放、双击重置。 */
  @Builder
  stage(): void {
    Stack() {
      if (this.sourceUnsupported.length > 0) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(36)
            .fontColor(['#FFC24B'])
          Text(this.tr(this.sourceUnsupported))
            .fontSize(14)
            .fontColor('rgba(255,255,255,0.85)')
            .textAlign(TextAlign.Center)
          WpButton({
            label: '选择其他壁纸',
            kind: WpButtonKind.Secondary,
            buttonHeight: AppTheme.btnMd,
            onPress: (): void => {
              this.openSourceSheet();
            },
          })
            .width(180)
        }
        .padding(24)
      } else if (this.stageW() > 0) {
        Stack() {
          Video({ src: this.toUri(this.sourcePath), controller: this.videoController })
            .autoPlay(true)
            .loop(false)
            .muted(this.previewMuted)
            .controls(false)
            .objectFit(ImageFit.Fill)
            .width(this.videoRect(this.stageW(), this.stageH())[2])
            .height(this.videoRect(this.stageW(), this.stageH())[3])
            .position({ x: this.videoRect(this.stageW(), this.stageH())[0], y: this.videoRect(this.stageW(), this.stageH())[1] })
            .onPrepared((): void => {
              this.seekTo(this.rangeStart);
              if (!this.playing) {
                this.videoController.pause();
              }
            })
            .onUpdate((info: PlaybackInfo): void => {
              this.onVideoUpdate(info.time);
            })
            .onFinish((): void => {
              this.seekTo(this.rangeStart);
              if (this.playing) {
                this.videoController.start();
              }
            })
          if (this.showLockscreen) {
            this.lockscreenOverlay(this.stageH())
          }
        }
        .width(this.stageW())
        .height(this.stageH())
        .clip(true)
        .borderRadius(18)
        .backgroundColor('#000000')
        .border({ width: 1, color: 'rgba(255,255,255,0.18)' })
        .gesture(GestureGroup(GestureMode.Parallel,
          PanGesture({ distance: 4 })
            .onActionStart((): void => {
              this.panStartFocusX = this.focusX;
              this.panStartFocusY = this.focusY;
            })
            .onActionUpdate((event: GestureEvent): void => {
              const rect: number[] = this.videoRect(this.stageW(), this.stageH());
              const overflowX: number = rect[2] - this.stageW();
              const overflowY: number = rect[3] - this.stageH();
              if (overflowX > 1) {
                this.focusX = Math.max(0, Math.min(1, this.panStartFocusX - event.offsetX / overflowX));
              }
              if (overflowY > 1) {
                this.focusY = Math.max(0, Math.min(1, this.panStartFocusY - event.offsetY / overflowY));
              }
            }),
          PinchGesture()
            .onActionStart((): void => {
              this.pinchStartFraming = this.framing;
            })
            .onActionUpdate((event: GestureEvent): void => {
              // 双指缩放与“画面”滑杆是同一个值：对数映射，捏合手感均匀。
              this.framing = Math.max(0, Math.min(FRAMING_MAX,
                this.pinchStartFraming + Math.log2(Math.max(0.1, event.scale)) * 1.2));
            }),
          // 单击切换锁屏时间示意，双击复位取景。
          GestureGroup(GestureMode.Exclusive,
            TapGesture({ count: 2 }).onAction((): void => {
              this.framing = FRAMING_FILL;
              this.focusX = 0.5;
              this.focusY = 0.5;
            }),
            TapGesture({ count: 1 }).onAction((): void => {
              this.showLockscreen = !this.showLockscreen;
            }))))
      }
    }
    .width('100%')
    .layoutWeight(1)
    .onAreaChange((_old: Area, next: Area): void => {
      this.stageAreaW = Number(next.width) - 32;
      this.stageAreaH = Number(next.height) - 8;
    })
  }

  @Builder
  playbackRow(): void {
    Row({ space: 10 }) {
      this.roundIcon(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'),
        this.playing ? '暂停' : '播放', (): void => {
          this.togglePlay();
        })
      if (this.sourceHasAudio) {
        this.roundIcon(this.previewMuted ? $r('sys.symbol.speaker_slash_fill') : $r('sys.symbol.speaker_wave_2_fill'),
          this.previewMuted ? '打开预览声音' : '预览静音', (): void => {
            this.previewMuted = !this.previewMuted;
          })
      }
      Column() {
        Text(this.rangeLabel())
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text(`${this.formatMs(this.rangeStart)} – ${this.formatMs(this.rangeEnd)} · ${this.tr('总长')} ${this.formatMs(this.durationMs)} · ${this.tr('循环播放')}`)
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.6)')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(this.tr('设为封面'))
        .fontSize(13)
        .fontColor(this.darkPal().onPrimary)
        .height(36)
        .padding({ left: 12, right: 12 })
        .borderRadius(18)
        .backgroundColor(this.darkPal().primary)
        .accessibilityText(this.tr('把当前画面设为封面'))
        .onClick((): void => {
          this.setCover(this.playheadMs);
        })
    }
    .width('100%')
  }

  /** 时间轴：两侧预留 HANDLE_W 边距容纳起止手柄，内部为缩略图 + 片段高亮 + 播放头 + 封面标记。 */
  @Builder
  timeline(): void {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        Row() {
          ForEach(this.filmstrip, (frame: image.PixelMap, index: number) => {
            Image(frame)
              .layoutWeight(1)
              .height(TIMELINE_H)
              .objectFit(ImageFit.Cover)
          }, (_frame: image.PixelMap, index: number): string => `tl_${index}`)
        }
        .width('100%')
        .height(TIMELINE_H)
        .borderRadius(10)
        .clip(true)
        .backgroundColor('rgba(255,255,255,0.08)')
        .onClick((event: ClickEvent): void => {
          if (this.timelineW > 0 && this.durationMs > 0) {
            this.seekTo(event.x / this.timelineW * this.durationMs);
          }
        })
        // 片段外变暗。
        Column()
          .width(this.msToX(this.rangeStart))
          .height(TIMELINE_H)
          .backgroundColor('rgba(0,0,0,0.6)')
          .borderRadius({ topLeft: 10, bottomLeft: 10 })
          .hitTestBehavior(HitTestMode.None)
        Column()
          .width(Math.max(0, this.timelineW - this.msToX(this.rangeEnd)))
          .height(TIMELINE_H)
          .backgroundColor('rgba(0,0,0,0.6)')
          .borderRadius({ topRight: 10, bottomRight: 10 })
          .position({ x: this.msToX(this.rangeEnd), y: 0 })
          .hitTestBehavior(HitTestMode.None)
        // 片段边框。
        Column()
          .width(Math.max(0, this.msToX(this.rangeEnd) - this.msToX(this.rangeStart)))
          .height(TIMELINE_H)
          .border({ width: { top: 3, bottom: 3 }, color: this.darkPal().primary })
          .position({ x: this.msToX(this.rangeStart), y: 0 })
          .hitTestBehavior(HitTestMode.None)
        // 封面标记。
        Column()
          .width(4)
          .height(10)
          .borderRadius(2)
          .backgroundColor('#FFC24B')
          .position({ x: this.msToX(this.coverMs) - 2, y: TIMELINE_H + 3 })
          .hitTestBehavior(HitTestMode.None)
        // 播放头。
        Column()
          .width(2)
          .height(TIMELINE_H + 8)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 4, color: 'rgba(0,0,0,0.5)' })
          .position({ x: this.msToX(this.playheadMs) - 1, y: -4 })
          .hitTestBehavior(HitTestMode.None)
        // 开始控制点。
        this.handle(true)
        this.handle(false)
      }
      .width('100%')
      .height(TIMELINE_H + 14)
      .onAreaChange((_old: Area, next: Area): void => {
        this.timelineW = Number(next.width);
      })
    }
    .width('100%')
    .padding({ left: HANDLE_W, right: HANDLE_W })
  }

  @Builder
  handle(isStart: boolean): void {
    Column() {
      Column()
        .width(3)
        .height(18)
        .borderRadius(2)
        .backgroundColor('rgba(0,0,0,0.55)')
    }
    .width(HANDLE_W)
    .height(TIMELINE_H)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.darkPal().primary)
    .borderRadius(isStart ? { topLeft: 10, bottomLeft: 10 } : { topRight: 10, bottomRight: 10 })
    .position({ x: isStart ? this.msToX(this.rangeStart) - HANDLE_W : this.msToX(this.rangeEnd), y: 0 })
    .responseRegion({ x: -10, y: -6, width: HANDLE_W + 20, height: TIMELINE_H + 12 })
    .focusable(true)
    .accessibilityText(this.tr(isStart ? '片段开始位置，可用方向键调整' : '片段结束位置，可用方向键调整'))
    .onKeyEvent((event: KeyEvent): void => {
      if (event.type !== KeyType.Down) { return; }
      const delta: number = event.keyCode === KeyCode.KEYCODE_DPAD_LEFT ? -100
        : (event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT ? 100 : 0);
      if (delta === 0) { return; }
      event.stopPropagation();
      this.setRangeBoundary(isStart, (isStart ? this.rangeStart : this.rangeEnd) + delta);
    })
    .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 1 })
      .onActionStart((): void => {
        this.dragStartValue = isStart ? this.rangeStart : this.rangeEnd;
      })
      .onActionUpdate((event: GestureEvent): void => {
        if (this.timelineW <= 0) {
          return;
        }
        const value: number = this.dragStartValue + event.offsetX / this.timelineW * this.durationMs;
        this.setRangeBoundary(isStart, value);
      }))
  }

  private setRangeBoundary(isStart: boolean, value: number): void {
    this.rangeInputError = false;
    const next: ClipRange = isStart ? moveStart(this.range(), value, this.durationMs, this.maxClipMs())
      : moveEnd(this.range(), value, this.durationMs, this.maxClipMs());
    this.applyRange(next);
    this.seekTo(isStart ? next.startMs : Math.max(next.startMs, next.endMs - 1000));
  }

  private commitRangeTime(isStart: boolean): void {
    const draft: string | undefined = isStart ? this.rangeStartDraft : this.rangeEndDraft;
    if (draft === undefined) { return; }
    if (isStart) { this.rangeStartDraft = undefined; }
    else { this.rangeEndDraft = undefined; }
    const value: number = parseClipTimeInput(draft);
    if (value < 0) { this.rangeInputError = true; return; }
    this.setRangeBoundary(isStart, value);
  }

  @Builder
  rangeTimeField(isStart: boolean): void {
    Column({ space: 4 }) {
      Text(this.tr(isStart ? '开始时间（秒）' : '结束时间（秒）'))
        .fontSize(12).fontColor('rgba(255,255,255,0.72)').width('100%')
      TextInput({
        text: isStart ? (this.rangeStartDraft ?? `${this.rangeStart / 1000}`)
          : (this.rangeEndDraft ?? `${this.rangeEnd / 1000}`),
      })
        .width('100%').constraintSize({ minHeight: 44 })
        .type(InputType.NUMBER_DECIMAL).enterKeyType(EnterKeyType.Done)
        .fontSize(14).fontColor(Color.White).backgroundColor('rgba(255,255,255,0.12)')
        .accessibilityText(this.tr(isStart ? '开始时间（秒）' : '结束时间（秒）'))
        .onChange((text: string): void => {
          if (isStart) { this.rangeStartDraft = text; } else { this.rangeEndDraft = text; }
        })
        .onSubmit((): void => { this.commitRangeTime(isStart); })
        .onBlur((): void => { this.commitRangeTime(isStart); })
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }

  private msToX(ms: number): number {
    return this.durationMs > 0 ? Math.max(0, Math.min(this.timelineW, ms / this.durationMs * this.timelineW)) : 0;
  }

  @Builder
  chip(label: string, selected: boolean, action: () => void): void {
    Text(this.tr(label))
      .fontSize(13)
      .fontColor(selected ? this.darkPal().onPrimary : 'rgba(255,255,255,0.85)')
      .height(34)
      .padding({ left: 12, right: 12 })
      .borderRadius(17)
      .backgroundColor(selected ? this.darkPal().primary : 'rgba(255,255,255,0.1)')
      .responseRegion({ x: 0, y: -5, width: '100%', height: 44 })
      .onClick((): void => {
        action();
      })
  }

  /** 封面缩略图：套用与视频相同的裁剪，确认封面构图。 */
  @Builder
  coverThumb(): void {
    Stack() {
      if (this.coverFrame !== undefined) {
        Image(this.coverFrame)
          .objectFit(ImageFit.Fill)
          .width(this.videoRect(this.coverBoxW(), this.coverBoxH())[2])
          .height(this.videoRect(this.coverBoxW(), this.coverBoxH())[3])
          .position({ x: this.videoRect(this.coverBoxW(), this.coverBoxH())[0], y: this.videoRect(this.coverBoxW(), this.coverBoxH())[1] })
      }
    }
    .width(this.coverBoxW())
    .height(this.coverBoxH())
    .clip(true)
    .borderRadius(8)
    .backgroundColor('#000000')
    .border({ width: 1.5, color: '#FFC24B' })
  }

  private coverBoxH(): number {
    return 64;
  }

  private coverBoxW(): number {
    const l: ClipLayout = this.layout();
    return l.outH > 0 ? Math.round(64 * l.outW / l.outH) : 36;
  }

  @Builder
  optionsPanel(): void {
    Column({ space: 10 }) {
      // 封面：缩略图 + 片段内滑杆；长片段单文件路线固定使用首帧。
      Row({ space: 12 }) {
        this.coverThumb()
        Column() {
          WpSliderRow({ title: '封面', valueText: this.isLongRange() ? this.tr('首帧') : this.formatMs(this.coverMs), current: this.isLongRange() ? this.rangeStart : this.coverMs, min: this.rangeStart, max: this.rangeEnd, step: 50, isEnabled: !this.isLongRange(), onValueChange: (v: number): void => { this.setCover(v); } })
        }
        .layoutWeight(1)
      }
      .width('100%')
      // 画布方向：折叠屏展开或横屏时可选横向。
      Column({ space: 6 }) {
        Text(this.tr('画布方向')).fontSize(13).fontColor('#FFFFFF').width('100%')
        WpSegmented({
          labels: ['自动', '竖向', '横向'],
          selected: MOTION_CANVAS_ORIENTATIONS.indexOf(this.canvasOrientation),
          isEnabled: !this.singleFileBusy() && !(this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING),
          onSelect: (index: number): void => { this.setCanvasOrientation(MOTION_CANVAS_ORIENTATIONS[index]); },
        })
        Text(this.canvasOrientationHint()).fontSize(11).fontColor('rgba(255,255,255,0.5)').width('100%')
      }.width('100%')
      // 输出画质：近无损按屏幕原生分辨率与高码率；一般压缩文件更小。
      Column({ space: 6 }) {
        Text(this.tr('输出画质')).fontSize(13).fontColor('#FFFFFF').width('100%')
        WpSegmented({
          labels: ['近无损', '一般压缩'],
          selected: MOTION_OUTPUT_QUALITIES.indexOf(this.outputQuality),
          isEnabled: !this.singleFileBusy() && !(this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING),
          onSelect: (index: number): void => { this.setOutputQuality(MOTION_OUTPUT_QUALITIES[index]); },
        })
        Text(this.outputQualityHint()).fontSize(11).fontColor('rgba(255,255,255,0.5)').width('100%')
      }.width('100%')
      // 画面：连续取景，可在上方画面中拖动、双指缩放，双击复位。
      WpSliderRow({ title: '画面', valueText: this.tr(this.framingLabel()), current: this.framing, min: 0, max: FRAMING_MAX, step: 0.01, isEnabled: true, onValueChange: (v: number): void => { this.framing = Math.max(0, Math.min(FRAMING_MAX, v)); } })
      if (this.isLongRange()) {
        // 长片段每个输出帧跨越多帧源画面：融合窗口内的帧，用自然拖影代替跳帧顿挫。
        WpSliderRow({ title: '运动模糊', valueText: this.blendStrength < 0.02 ? this.tr('关闭') : `${Math.round(this.blendStrength * 100)}%`,
          current: this.blendStrength, min: 0, max: 1, step: 0.05, leftHint: '清晰跳帧', rightHint: '平滑拖影',
          onValueChange: (v: number): void => { this.blendStrength = Math.max(0, Math.min(1, v)); } })
      }
      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text(this.tr(this.sourceHasAudio ? '保留原声' : '原视频没有声音'))
            .fontSize(13)
            .fontColor(this.sourceHasAudio ? '#FFFFFF' : 'rgba(255,255,255,0.45)')
          Text(this.tr(this.keepAudio && this.sourceHasAudio ? '与相机实况一致，片段最长 2.9 秒' : '最多可选取 10 秒。'))
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.5)')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.keepAudio })
          .contentModifier(liquidSwitch(this.darkPal().primary, LiquidSurface.PANEL))
          .enabled(this.sourceHasAudio)
          .selectedColor(this.darkPal().primary)
          .onChange((on: boolean): void => {
            this.setKeepAudio(on);
          })
      }
      .width('100%')
      Text(this.tr(this.isLongRange()
        ? '超过 3 秒的片段会生成单文件实况照片：系统最多播放 60 帧，时长越长越像幻灯片。'
        : (this.rangeEnd - this.rangeStart > 2050
          ? '设为壁纸时系统只取前 60 帧（约 2 秒），超出部分只在图库实况中播放。单击画面切换锁屏预览，双击复位取景。'
          : '单击画面切换锁屏预览，双击复位取景。保存后可在图库中设置为锁屏动态壁纸。')))
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.55)')
        .width('100%')
      Text(this.outputInfo())
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.55)')
        .width('100%')
    }
    .width('100%')
  }

  private outputInfo(): string {
    const l: ClipLayout = this.layout();
    const seconds: string = ((this.rangeEnd - this.rangeStart) / 1000).toFixed(1);
    if (this.isLongRange()) {
      return `${this.tr('输出')} ${l.outW}×${l.outH} · ${seconds} ${this.tr('秒')} · 60 ${this.tr('帧')} · ${this.tr('单文件实况')} · ${this.tr('无声音')}`;
    }
    return `${this.tr('输出')} ${l.outW}×${l.outH} · ${seconds} ${this.tr('秒')} · H.264 · ` +
      `${this.tr(this.keepAudio && this.sourceHasAudio ? '保留声音' : '无声音')} · ${this.tr('保存到系统图库')}`;
  }

  private portraitOptionsMaxHeight(): number {
    return this.pageAreaH > 0 ? Math.max(140, Math.min(280, Math.round(this.pageAreaH * 0.30))) : 220;
  }

  @Builder
  editPanel(): void {
    Column({ space: 12 }) {
      this.playbackRow()
      this.timeline()
      Row({ space: 8 }) {
        this.rangeTimeField(true)
        this.rangeTimeField(false)
      }.width('100%')
      if (this.rangeInputError) {
        Text(this.tr('请输入有效的时间秒数')).fontSize(12).fontColor('#FFC24B').width('100%')
      }
      if (this.pageLandscape) {
        this.optionsPanel()
      } else {
        // 竖屏下约束参数区高度并可独立滚动，保证上方取景舞台与底部主按钮始终可见可点。
        Scroll() {
          this.optionsPanel()
        }
        .width('100%')
        .constraintSize({ maxHeight: this.portraitOptionsMaxHeight() })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
      WpButton({
        label: '导出动态照片并前往设置',
        kind: WpButtonKind.Primary,
        buttonHeight: AppTheme.btnLg,
        isEnabled: this.durationMs > 0 && this.sourceUnsupported.length === 0,
        onPress: (): void => {
          this.openConfirm();
        },
      })
        .width('100%')
      Text(this.tr('动态照片会保存到系统图库，随后需要你在图库中确认设置为锁屏动态壁纸。'))
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.5)')
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 12 + this.bottomRectHeight })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('rgba(18,18,22,0.96)')
  }

  @Builder
  stageRow(index: number): void {
    Row({ space: 10 }) {
      if (index < this.stageIndex) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(18)
          .fontColor(['#34C759'])
      } else if (index === this.stageIndex && (this.phase === PHASE_EXPORTING || this.phase === PHASE_SAVING)) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color('#FFFFFF')
      } else {
        Circle({ width: 16, height: 16 })
          .fill(Color.Transparent)
          .stroke('rgba(255,255,255,0.35)')
          .strokeWidth(1.5)
          .margin(1)
      }
      Text(this.tr(STAGES[index]))
        .fontSize(14)
        .fontColor(index <= this.stageIndex ? '#FFFFFF' : 'rgba(255,255,255,0.45)')
    }
    .width('100%')
    .height(30)
  }

  @Builder
  exportingPanel(): void {
    Column({ space: 6 }) {
      ForEach(this.phase === PHASE_SAVING ? [0, 1, 2, 3, 4, 5, 6, 7] : [0, 1, 2, 3, 4], (i: number) => {
        this.stageRow(i)
      }, (i: number): string => `st_${i}_${this.stageIndex}_${this.phase}`)
      Progress({ value: Math.round(this.progress * 100), total: 100, type: ProgressType.Capsule })
        .color(this.darkPal().primary)
        .width('100%')
        .height(8)
        .margin({ top: 8 })
      if (this.phase === PHASE_EXPORTING) {
        WpButton({
          label: '取消导出',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.cancelExport();
          },
        })
          .width('100%')
          .margin({ top: 10 })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 16 + this.bottomRectHeight })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('rgba(18,18,22,0.96)')
  }

  /** 最终预览：直接播放导出的视频与封面（即最终保存的内容）。 */
  @Builder
  finalPreview(): void {
    Stack() {
      Video({ src: this.toUri(this.clipPath), controller: this.generatedController })
        .autoPlay(false)
        .loop(true)
        .muted(!this.keepAudio)
        .controls(false)
        .objectFit(ImageFit.Contain)
        .width('100%')
        .height('100%')
        .onPrepared((): void => {
          this.syncGeneratedPlayback();
        })
      if (this.showLockscreen) {
        this.lockscreenOverlay(this.stageH())
      }
      if (this.coverPath.length > 0) {
        Column({ space: 4 }) {
          Image(this.toUri(this.coverPath))
            .width(54)
            .height(54 * this.stageH() / Math.max(1, this.stageW()))
            .objectFit(ImageFit.Cover)
            .borderRadius(6)
            .border({ width: 1.5, color: '#FFC24B' })
          Text(this.tr('封面'))
            .fontSize(10)
            .fontColor('#FFFFFF')
        }
        .position({ x: 10, y: 10 })
      }
    }
    .width(this.stageW())
    .height(this.stageH())
    .clip(true)
    .borderRadius(18)
    .backgroundColor('#000000')
  }

  @Builder
  generatedPanel(): void {
    Column({ space: 10 }) {
      this.statusLine(true, '动态照片已生成')
      Text(this.clipInfo)
        .fontSize(12)
        .fontColor('rgba(255,255,255,0.6)')
        .width('100%')
      if (this.fallbackNote.length > 0) {
        Text(this.tr(this.fallbackNote))
          .fontSize(11)
          .fontColor('#FFC24B')
          .width('100%')
      }
      if (this.systemNote.length > 0) {
        Text(this.tr(this.systemNote))
          .fontSize(11)
          .fontColor(this.systemNote.includes('已接受') ? '#34C759' : '#FFC24B')
          .width('100%')
      }
      Text(this.tr('确认片段、封面和锁屏效果后，点击下方按钮写入系统图库（系统会通过安全控件授权本次保存）。'))
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.55)')
        .width('100%')
      SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY, buttonType: ButtonType.Capsule })
        .width('100%')
        .height(AppTheme.btnLg)
        .backgroundColor(this.darkPal().primary)
        .fontColor(this.darkPal().onPrimary)
        .iconColor(this.darkPal().onPrimary)
        .enabled(!this.singleFileBusy())
        .onClick((_event: ClickEvent, result: SaveButtonOnClickResult, error?: BusinessError<void>): void => {
          if (result === SaveButtonOnClickResult.SUCCESS) {
            this.saveToGallery();
          } else {
            this.fail(`没有获得保存到图库的授权${error !== undefined ? `（${error.code}）` : ''}`, true);
          }
        })
      if (!this.longOutput) {
        this.singleFilePanel()
      }
      if (hasInternalVideoProbe()) {
        WpButton({
          label: '尝试系统视频壁纸接口',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.probeSystemVideoWallpaper();
          },
        })
          .width('100%')
      }
      WpButton({
        label: '返回编辑',
        kind: WpButtonKind.Secondary,
        buttonHeight: AppTheme.btnMd,
        isEnabled: !this.singleFileBusy(),
        onPress: (): void => {
          if (this.singleFileBusy()) {
            return;
          }
          this.resetSingleFile();
          this.phase = PHASE_EDIT;
          this.playing = true;
        },
      })
        .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 16 + this.bottomRectHeight })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('rgba(18,18,22,0.96)')
  }

  @Builder
  statusLine(done: boolean, text: string): void {
    Row({ space: 10 }) {
      if (done) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(18)
          .fontColor(['#34C759'])
      } else {
        Circle({ width: 16, height: 16 })
          .fill(Color.Transparent)
          .stroke('rgba(255,255,255,0.5)')
          .strokeWidth(1.5)
          .margin(1)
      }
      Text(this.tr(text))
        .fontSize(15)
        .fontColor('#FFFFFF')
        .layoutWeight(1)
    }
    .width('100%')
    .constraintSize({ minHeight: 30 })
  }

  @Builder
  manualSteps(): void {
    Column({ space: 4 }) {
      ForEach(['打开系统图库', '找到刚刚保存的动态照片', '打开这张动态照片', '点击“更多”', '点击“设置为壁纸”',
        '选择“锁屏壁纸”', '点击应用'], (step: string, index: number) => {
        Text(`${index + 1}. ${this.tr(step)}`)
          .fontSize(13)
          .fontColor('rgba(255,255,255,0.8)')
          .width('100%')
      }, (step: string): string => step)
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor('rgba(255,255,255,0.08)')
  }

  @Builder
  resultPanel(): void {
    Column({ space: 10 }) {
      if (!this.longOutput) {
        this.singleFilePanel()
      }
      if (this.handoff === HANDOFF_SKIPPED) {
        this.statusLine(true, '动态照片已保存到图库')
        this.statusLine(false, '你尚未完成壁纸设置')
        Text(this.tr('稍后可以从图库中打开这张动态照片并设置为锁屏壁纸。'))
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.6)')
          .width('100%')
      } else {
        this.statusLine(true, '动态照片已生成')
        this.statusLine(true, '已保存到系统图库')
        if (this.handoff === HANDOFF_DONE) {
          this.statusLine(true, '你已确认在系统界面设置了锁屏壁纸')
        } else if (this.handoff === HANDOFF_OPENED) {
          this.statusLine(false, '已打开系统图库，请确认锁屏壁纸')
        } else if (this.handoff === HANDOFF_MANUAL) {
          this.statusLine(false, '请按照操作说明手动设置锁屏壁纸')
        } else {
          this.statusLine(false, '正在准备系统设置')
        }
      }
      if (this.saved.verifyChecked && !this.saved.verifiedMovingPhoto) {
        Text(this.tr('系统没有把这张照片识别为动态照片，可以重试导出，或改为保存普通视频。'))
          .fontSize(12)
          .fontColor('#FFC24B')
          .width('100%')
      }
      if (this.handoff === HANDOFF_MANUAL) {
        Text(this.tr('动态照片已经保存到图库，请按照操作说明手动设置。'))
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.7)')
          .width('100%')
      }
      if (this.handoff !== HANDOFF_DONE) {
        this.manualSteps()
      }
      Row({ space: 10 }) {
        WpButton({
          label: '打开图库',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.openSystemGallery();
          },
        })
          .layoutWeight(1)
        WpButton({
          label: this.handoff === HANDOFF_DONE || this.handoff === HANDOFF_SKIPPED ? '完成' : '我已设置好',
          kind: WpButtonKind.Primary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            if (this.handoff === HANDOFF_DONE || this.handoff === HANDOFF_SKIPPED) {
              router.back();
            } else {
              this.handoff = HANDOFF_DONE;
            }
          },
        })
          .layoutWeight(1)
      }
      .width('100%')
      if (this.handoff !== HANDOFF_DONE && this.handoff !== HANDOFF_SKIPPED) {
        Text(this.tr('暂时不设置'))
          .fontSize(13)
          .fontColor('rgba(255,255,255,0.6)')
          .height(40)
          .onClick((): void => {
            this.handoff = HANDOFF_SKIPPED;
          })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 16 + this.bottomRectHeight })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('rgba(18,18,22,0.96)')
  }

  @Builder
  failedPanel(): void {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(18)
          .fontColor(['#FF6B61'])
        Text(this.tr(this.failureText))
          .fontSize(14)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
      }
      .width('100%')
      if (this.saved.ok) {
        Text(this.tr('动态照片已经保存到图库，请按照操作说明手动设置。'))
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.7)')
          .width('100%')
      }
      Row({ space: 10 }) {
        if (this.failureRetryable) {
          WpButton({
            label: '重试',
            kind: WpButtonKind.Primary,
            buttonHeight: AppTheme.btnMd,
            onPress: (): void => {
              if (this.clipPath.length > 0 && this.coverPath.length > 0 &&
                (!this.longOutput || this.singleFilePath.length > 0)) {
                this.phase = PHASE_GENERATED;
              } else {
                this.startExport();
              }
            },
          })
            .layoutWeight(1)
        }
        WpButton({
          label: '返回编辑器',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.phase = PHASE_EDIT;
            this.playing = true;
          },
        })
          .layoutWeight(1)
      }
      .width('100%')
      Row({ space: 10 }) {
        SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE, buttonType: ButtonType.Capsule })
          .width('58%')
          .height(AppTheme.btnMd)
          .backgroundColor('rgba(255,255,255,0.12)')
          .fontColor('#FFFFFF')
          .iconColor('#FFFFFF')
          .onClick((_event: ClickEvent, result: SaveButtonOnClickResult): void => {
            if (result === SaveButtonOnClickResult.SUCCESS) {
              this.saveFallback(true);
            }
          })
        Text(this.tr('保存为普通 MP4'))
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.6)')
      }
      .width('100%')
      if (this.coverPath.length > 0) {
        Row({ space: 10 }) {
          SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_IMAGE, buttonType: ButtonType.Capsule })
            .width('58%')
            .height(AppTheme.btnMd)
            .backgroundColor('rgba(255,255,255,0.12)')
            .fontColor('#FFFFFF')
            .iconColor('#FFFFFF')
            .onClick((_event: ClickEvent, result: SaveButtonOnClickResult): void => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.saveFallback(false);
              }
            })
          Text(this.tr('保存为静态 JPG'))
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.6)')
        }
        .width('100%')
      }
      if (this.fallbackNote.length > 0) {
        Text(this.tr(this.fallbackNote))
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.75)')
          .width('100%')
      }
      Text(this.tr('重新选择其他壁纸'))
        .fontSize(13)
        .fontColor(this.darkPal().primary)
        .height(40)
        .onClick((): void => {
          this.phase = PHASE_EDIT;
          this.openSourceSheet();
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 16 + this.bottomRectHeight })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('rgba(18,18,22,0.96)')
  }

  @Builder
  confirmSheet(): void {
    Column({ space: 10 }) {
      Text(this.tr('导出动态照片'))
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .width('100%')
      this.confirmRow('视频片段', `${((this.rangeEnd - this.rangeStart) / 1000).toFixed(1)} ${this.tr('秒')}`)
      this.confirmRow('画布方向', this.tr(this.canvasOrientationLabel()))
      this.confirmRow('输出画质', this.tr(this.outputQuality === 'lossless' ? '近无损' : '一般压缩'))
      this.confirmRow('声音', this.tr(this.keepAudio && this.sourceHasAudio ? '保留原声音' : '无声音'))
      this.confirmRow('画面', this.tr(this.framingLabel()))
      this.confirmRow('封面', this.isLongRange() ? this.tr('片段首帧') : this.formatMs(this.coverMs))
      this.confirmRow('保存位置', this.tr(this.isLongRange() ? '系统图库（单文件实况，最多 60 帧）' : '系统图库（动态照片）'))
      Text(this.tr('生成后需要你在系统图库中确认设置为锁屏壁纸；应用不会静默修改系统壁纸。'))
        .fontSize(12)
        .fontColor(this.pal().text2)
        .width('100%')
      if (this.duplicateExport) {
        Text(this.tr('你已经导出过相同设置的动态照片，继续会在图库中再保存一份。'))
          .fontSize(12)
          .fontColor('#E8A33D')
          .width('100%')
      }
      Row({ space: 10 }) {
        WpButton({
          label: '取消',
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.showConfirmSheet = false;
          },
        })
          .layoutWeight(1)
        WpButton({
          label: '开始导出',
          kind: WpButtonKind.Primary,
          buttonHeight: AppTheme.btnMd,
          onPress: (): void => {
            this.startExport();
          },
        })
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 22, bottom: 28 })
  }

  @Builder
  confirmRow(label: string, value: string): void {
    Row() {
      Text(this.tr(label))
        .fontSize(14)
        .fontColor(this.pal().text2)
      Blank()
      Text(value)
        .fontSize(14)
        .fontColor(this.pal().text)
    }
    .width('100%')
    .height(36)
  }

  @Builder
  sourceSheet(): void {
    Column({ space: 10 }) {
      Text(this.tr('选择素材'))
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .width('100%')
      Row({ space: 8 }) {
        ForEach(['最近使用', '已下载壁纸', '当前预览', '本地视频'], (label: string, index: number) => {
          Text(this.tr(label))
            .fontSize(13)
            .fontColor(this.sourceTab === index ? this.pal().onPrimary : this.pal().text)
            .height(32)
            .padding({ left: 12, right: 12 })
            .borderRadius(16)
            .backgroundColor(this.sourceTab === index ? this.pal().primary : this.pal().surface)
            .onClick((): void => {
              this.sourceTab = index;
            })
        }, (label: string, index: number): string => `${label}_${index}_${this.sourceTab}`)
      }
      .width('100%')
      Scroll() {
        Column({ space: 8 }) {
          if (this.sourceTab === SOURCE_LOCAL) {
            WpButton({
              label: '从图库选择本地视频',
              kind: WpButtonKind.Secondary,
              buttonHeight: AppTheme.btnMd,
              onPress: (): void => {
                this.pickLocalVideo();
              },
            })
              .width('100%')
          }
          ForEach(this.filteredSources(), (item: LocalWallpaper) => {
            Row({ space: 12 }) {
              Stack() {
                if (item.previewPath.length > 0) {
                  Image(this.toUri(item.previewPath))
                    .width('100%')
                    .height('100%')
                    .objectFit(ImageFit.Cover)
                } else if (item.wallpaperType === WallpaperType.IMAGE) {
                  Image(this.toUri(item.filePath))
                    .width('100%')
                    .height('100%')
                    .objectFit(ImageFit.Cover)
                }
              }
              .width(48)
              .height(84)
              .borderRadius(10)
              .clip(true)
              .backgroundColor(this.pal().surfaceSolid)
              Column({ space: 3 }) {
                Text(item.fileName.replace(/\.(mp4|mov|m4v|mkv|ts|webm|mpkg|gif|jpg|jpeg|png|webp)$/i, ''))
                  .fontSize(15)
                  .fontColor(this.pal().text)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${this.tr(wallpaperResourceSourceLabel(item.resourceSource))} · ${this.tr('已下载')}`)
                  .fontSize(12)
                  .fontColor(this.pal().text2)
                Text(this.tr(this.sourceReason(item).length > 0 ? this.sourceReason(item) : '支持导出动态照片'))
                  .fontSize(12)
                  .fontColor(this.sourceReason(item).length > 0 ? this.pal().text3 : this.pal().success)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .padding(8)
            .borderRadius(14)
            .backgroundColor(item.filePath === this.sourcePath ? this.pal().surface : Color.Transparent)
            .opacity(this.sourceReason(item).length > 0 ? 0.55 : 1)
            .onClick((): void => {
              this.chooseSource(item);
            })
          }, (item: LocalWallpaper): string => `${item.id}_${item.filePath}`)
          if (this.filteredSources().length === 0 && this.sourceTab !== SOURCE_LOCAL) {
            Text(this.tr('这里还没有素材'))
              .fontSize(13)
              .fontColor(this.pal().text3)
              .padding(20)
          }
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: 460 })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 22, bottom: 28 })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column()
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showConfirmSheet, this.confirmSheet(), {
          height: SheetSize.FIT_CONTENT,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: (this.currentTheme !== '' || this.accentColor !== '') ? currentPalette().bg : currentPalette().bg,
          blurStyle: BlurStyle.Regular,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.45)',
          onDisappear: (): void => {
            this.showConfirmSheet = false;
          },
        })
      Column()
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showSourceSheet, this.sourceSheet(), {
          height: SheetSize.FIT_CONTENT,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: (this.currentTheme !== '' || this.accentColor !== '') ? currentPalette().bg : currentPalette().bg,
          blurStyle: BlurStyle.Regular,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.45)',
          onDisappear: (): void => {
            this.showSourceSheet = false;
          },
        })
      Column() {
        this.topBar()
        if ((this.phase === PHASE_EDIT || this.phase === PHASE_EXPORTING) && this.pageLandscape) {
          // 横屏平板：左侧取景舞台，右侧可滚动的编辑面板。
          Row({ space: 16 }) {
            Column() {
              this.stage()
            }
            .layoutWeight(1)
            .height('100%')
            Scroll() {
              Column() {
                if (this.phase === PHASE_EDIT) {
                  this.editPanel()
                } else {
                  this.exportingPanel()
                }
              }
              .width('100%')
            }
            .width(LANDSCAPE_PANEL_WIDTH)
            .height('100%')
            .align(Alignment.Top)
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .borderRadius(26)
            .clip(true)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ right: 16, bottom: 12 + this.bottomRectHeight })
        } else if (this.phase === PHASE_EDIT || this.phase === PHASE_EXPORTING) {
          this.stage()
          if (this.phase === PHASE_EDIT) {
            this.editPanel()
          } else {
            this.exportingPanel()
          }
        } else {
          Scroll() {
            Column({ space: 12 }) {
              if (this.clipPath.length > 0 && this.stageW() > 0) {
                this.finalPreview()
              }
              if (this.phase === PHASE_SAVING) {
                this.exportingPanel()
              } else if (this.phase === PHASE_GENERATED) {
                this.generatedPanel()
              } else if (this.phase === PHASE_RESULT) {
                this.resultPanel()
              } else {
                this.failedPanel()
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange((_old: Area, next: Area): void => {
      const w: number = Number(next.width);
      const h: number = Number(next.height);
      this.pageAreaH = h;
      this.pageLandscape = w > h && w >= 840;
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
