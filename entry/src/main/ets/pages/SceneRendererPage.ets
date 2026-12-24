/**
 * SceneRendererPage.ets — Scene 壁纸渲染页
 *
 * 当前版本是 BasicPreview/LegacyScene 后端：ArkUI Stack 显示位图图层与受限粒子近似；
 * shader、材质/模型、脚本、视差和音频响应不执行，并由 SceneCompatibility 生成明确的
 * 降级清单（readyWithLimitations / missingAssets），不把部分渲染误报成完整
 * Wallpaper Engine Scene 引擎，也不对作者图层附加任何伪造的摆动动效。
 * 仓库未包含 GPL scene_renderer native 库。
 *
 * 路由参数:
 *   - scenePath: string (project.json 文件路径)
 *   - title: string (显示名称)
 *
 * ArkTS strict mode: 禁止 any
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { promptAction, router } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppTheme, Palette, paletteFor } from '../common/Theme';
import { WpButton } from '../components/WpButton';
import { WpButtonKind } from '../common/DesignTokens';
import { ImageObject, ParticleObject, SceneObject, SceneWallpaper, SoundObject } from '../scene/SceneTypes';
import { parseScene } from '../scene/SceneParser';
import { WpTopBar } from '../components/WpTopBar';
import { getAppContext } from '../services/AppContext';
import {
  parseWallpaperResourceSource,
  WallpaperResourceSource,
  wallpaperResourceSourceLabel,
} from '../model/WallpaperItem';
import { translateAppText } from '../common/AppI18n';
import { image } from '@kit.ImageKit';
import { CaptureFrameButton } from '../components/CaptureFrameButton';
import {
  buildSceneCompatibilityReport,
  isRenderableImageFact,
  SCENE_STATUS_MISSING_ASSETS,
  SceneCompatibilityReport,
  SceneLayerFact,
} from '../scene/SceneCompatibility';

const DOMAIN = 0x000A;
const TAG = 'SceneRendererPage';
const MAX_SCENE_METADATA_BYTES = 4 * 1024 * 1024;
const LOCAL_WALLPAPER_DIRECTORY = 'wallpapers';
const SCENE_CAPTURE_ID: string = 'sceneCaptureStage';
const AUDIO_INIT_TIMEOUT_MS: number = 5000;

/**
 * 页面状态。
 * LIMITED_PREVIEW：基础预览已真实显示至少一个图层，同时列出降级清单（readyWithLimitations）。
 * MISSING_ASSETS：元数据可读，但没有任何图层能被基础预览显示，不用空画布冒充成功。
 */
enum RenderState {
  LOADING,
  LIMITED_PREVIEW,
  MISSING_ASSETS,
  ERROR,
}

/** 粒子近似时钟单次最大步长，避免回到前台后一次跳过巨量时间。 */
const MAX_SCENE_CLOCK_STEP_MS = 250;
/** 粒子近似的刷新间隔；逻辑时间按真实耗时推进，与刷新间隔无关。 */
const SCENE_PARTICLE_FRAME_MS = 80;

@Entry
@Component
struct SceneRendererPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** 截取场景画面层（componentSnapshot）。 */
  private async snapshotScene(): Promise<image.PixelMap | null> {
    this.statusMessage = '';
    try {
      return await this.getUIContext().getComponentSnapshot().get(SCENE_CAPTURE_ID);
    } catch (_error) {
      return null;
    }
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  /** 场景数据 */
  @State scene: SceneWallpaper | null = null;
  /** 渲染状态 */
  @State renderState: RenderState = RenderState.LOADING;
  /** 当前状态说明；基础预览和错误态共用状态文本 */
  @State statusMessage: string = '';
  /** 音频对象只在用户明确点击后播放；不含音频频谱响应。 */
  @State sceneAudioStatus: string = '';
  @State sceneAudioEnabled: boolean = false;
  @State sceneAudioReady: boolean = false;
  /** 显示标题 */
  @State displayTitle: string = 'Scene 壁纸';
  @State resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT;
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private scenePath: string = '';
  private isActive: boolean = false;
  private pageVisible: boolean = true;
  private loadTimer: number = -1;
  private loadSequence: number = 0;
  private sceneAnimationTimer: number = -1;
  /** 粒子近似使用的逻辑时间（秒），按真实耗时累计，后台暂停。 */
  @State sceneClockSeconds: number = 0;
  @State private freezeParticles: boolean = false;
  private sceneClockLastMs: number = 0;
  /** 基础预览能力报告：显示了什么、降级了什么。 */
  @State sceneReport: SceneCompatibilityReport = new SceneCompatibilityReport();
  private sceneAudioPlayer: media.AVPlayer | null = null;
  private sceneAudioFile: fileIo.File | null = null;
  private sceneAudioSequence: number = 0;
  /** 预解析的资源路径缓存：assetPath -> file URI / 沙箱绝对路径，避免在 build 中逐帧 statSync。 */
  private resolvedAssetUris: Map<string, string> = new Map<string, string>();
  private resolvedAssetPaths: Map<string, string> = new Map<string, string>();

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  /** 粒子近似随应用前后台暂停/恢复，避免后台持续触发重绘。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive || this.scene === null) {
      return;
    }
    if (this.appInBackground) {
      this.clearSceneAnimationTimer();
      this.pauseSceneAudio();
    } else if (this.pageVisible && this.renderState === RenderState.LIMITED_PREVIEW) {
      this.sceneClockLastMs = Date.now();
      this.scheduleSceneAnimationTimer();
      this.resumeSceneAudio();
    }
  }

  onPageShow(): void {
    this.pageVisible = true;
    if (!this.isActive || this.appInBackground || this.scene === null ||
      this.renderState !== RenderState.LIMITED_PREVIEW) {
      return;
    }
    this.sceneClockLastMs = Date.now();
    this.scheduleSceneAnimationTimer();
    this.resumeSceneAudio();
  }

  onPageHide(): void {
    this.pageVisible = false;
    if (!this.isActive || this.scene === null) {
      return;
    }
    this.clearSceneAnimationTimer();
    this.pauseSceneAudio();
  }

  aboutToAppear(): void {
    this.clearLoadTimer();
    this.clearSceneAnimationTimer();
    this.loadSequence += 1;
    this.isActive = true;
    this.pageVisible = true;
    this.sceneClockSeconds = 0;
    this.sceneClockLastMs = 0;
    this.sceneReport = new SceneCompatibilityReport();
    this.sceneAudioStatus = '';
    this.sceneAudioEnabled = false;
    this.sceneAudioReady = false;
    this.resolvedAssetUris.clear();
    this.resolvedAssetPaths.clear();
    this.releaseSceneAudio();
    this.scene = null;
    this.renderState = RenderState.LOADING;
    this.statusMessage = '';
    this.displayTitle = 'Scene 壁纸';
    this.resourceSource = WallpaperResourceSource.LOCAL_IMPORT;
    this.scenePath = '';

    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    let rawScenePath: string = '';
    if (params !== null) {
      const rawPath: Object = params['scenePath'];
      rawScenePath = typeof rawPath === 'string' ? rawPath.trim() : '';
      const rawTitle: Object = params['title'];
      const title: string = typeof rawTitle === 'string' ? rawTitle.trim() : '';
      if (title.length > 0) {
        this.displayTitle = title;
      }
      const rawSource: Object = params['resourceSource'];
      this.resourceSource = parseWallpaperResourceSource(typeof rawSource === 'string' ? rawSource : '');
    }

    hilog.info(DOMAIN, TAG, 'SceneRendererPage opened');

    if (rawScenePath.length === 0) {
      this.showError('缺少场景文件路径');
      return;
    }

    this.scenePath = this.normalizeScenePath(rawScenePath);
    if (!this.isAllowedScenePath(this.scenePath)) {
      this.showError('仅支持应用壁纸目录中已导入的 Scene 元数据');
      return;
    }

    this.scheduleLoad(this.scenePath);
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.pageVisible = false;
    this.loadSequence += 1;
    this.clearLoadTimer();
    this.clearSceneAnimationTimer();
    this.resolvedAssetUris.clear();
    this.resolvedAssetPaths.clear();
    this.releaseSceneAudio();
  }

  build() {
    Column() {
      WpTopBar({
        title: this.displayTitle,
        showBack: true,
        backLabel: '返回',
        onBack: () => this.leavePage(),
      })

      // 内容区
      if (this.renderState === RenderState.LOADING) {
        this.loadingView()
      } else if (this.renderState === RenderState.ERROR) {
        this.errorView()
      } else if (this.renderState === RenderState.LIMITED_PREVIEW) {
        this.scenePreviewView()
      } else if (this.renderState === RenderState.MISSING_ASSETS) {
        this.missingAssetsView()
      } else {
        this.errorView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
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

  // ==================== 加载/错误 ====================

  @Builder
  loadingView(): void {
    Column() {
      LoadingProgress()
        .width(48)
        .height(48)
        .color(this.pal().tagText)
        .margin({ bottom: AppTheme.spacing.md })
      Text(this.tr('正在读取 Scene 元数据…'))
        .fontSize(AppTheme.fontSize.body)
        .fontColor(this.pal().text3)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityText(this.tr('正在读取 Scene 元数据'))
  }

  @Builder
  errorView(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(48)
        .fontColor([this.pal().danger])
        .margin({ bottom: AppTheme.spacing.md })
      Text(this.tr('无法加载场景'))
        .fontSize(AppTheme.fontSize.bodyLarge)
        .fontColor(this.pal().text2)
        .margin({ bottom: AppTheme.spacing.xs })
        .accessibilityText(this.tr('Scene 元数据读取失败'))
      Text(this.tr(this.statusMessage))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .maxLines(3)
        .textAlign(TextAlign.Center)
        .width('80%')

      if (this.canRetry()) {
        WpButton({
          label: '重试读取',
          kind: WpButtonKind.Primary,
          buttonHeight: AppTheme.btnMd,
          accessibilityLabel: '重试读取 Scene 元数据',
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
        accessibilityLabel: '返回上一级',
        onPress: () => this.leavePage(),
      })
        .width('78%')
        .margin({ top: this.canRetry() ? AppTheme.spacing.sm : AppTheme.spacing.xl })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 元数据可读但没有可显示图层：列出缺失原因，不展示空画布。 */
  @Builder
  missingAssetsView(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(48)
        .fontColor([this.pal().score])
        .margin({ bottom: AppTheme.spacing.md })
      Text(this.tr('基础预览无法显示此场景'))
        .fontSize(AppTheme.fontSize.bodyLarge)
        .fontColor(this.pal().text2)
        .margin({ bottom: AppTheme.spacing.xs })
      Text(this.tr(this.sceneLimitationsText()))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .maxLines(6)
        .textAlign(TextAlign.Center)
        .width('84%')
      Text(this.tr('完整场景需要材质、shader 与脚本运行时，当前版本尚未提供。'))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .maxLines(3)
        .textAlign(TextAlign.Center)
        .width('84%')
        .margin({ top: AppTheme.spacing.sm })
      WpButton({
        label: '返回',
        kind: WpButtonKind.Secondary,
        buttonHeight: AppTheme.btnMd,
        accessibilityLabel: '返回上一级',
        onPress: () => this.leavePage(),
      })
        .width('78%')
        .margin({ top: AppTheme.spacing.xl })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityGroup(true)
  }

  /**
   * Scene 基础预览：仅显示资源存在的位图图层与受限粒子近似，按作者给出的静态变换摆放。
   * shader、材质/模型、视差和音频响应不执行，降级清单在顶部与信息区显示。
   */
  @Builder
  private scenePreviewView(): void {
    Column() {
      if (this.scene !== null) {
        Stack() {
          // 只包含场景画面的容器：截取画面时只截这一层，不含顶部说明文字。
          Stack() {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(this.sceneBackgroundColor())

            ForEach(this.scene.objects, (object: SceneObject, index: number) => {
              this.sceneObjectView(object, index)
            }, (object: SceneObject, index: number): string => `${object.id}_${index}`)
          }
          .width('100%')
          .height('100%')
          .id(SCENE_CAPTURE_ID)

          Column() {
            Text(this.tr('Scene 基础预览'))
              .fontSize(AppTheme.fontSize.bodyLarge)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
            Text(this.tr(this.sceneSupportSummary()))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor('rgba(255,255,255,0.78)')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: AppTheme.spacing.xs })
          }
          .width('100%')
          .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md, top: AppTheme.spacing.md, bottom: AppTheme.spacing.md })
          .backgroundColor('rgba(0,0,0,0.46)')
          .position({ x: '0%', y: '0%' })
          .accessibilityGroup(true)
          .accessibilityText(this.tr(`Scene 基础预览，${this.metadataAccessibilityText()}`))
        }
        .width('100%')
        .layoutWeight(1)
        .aspectRatio(this.sceneAspectRatio())

        if (this.sceneReport.particles > 0) {
          Row({ space: 12 }) {
            Button(this.tr(this.freezeParticles ? '恢复粒子动画' : '暂停粒子动画')).height(44)
              .onClick((): void => {
                this.freezeParticles = !this.freezeParticles;
                this.clearSceneAnimationTimer();
                this.sceneClockLastMs = Date.now();
                if (!this.freezeParticles) { this.scheduleSceneAnimationTimer(); }
              })
            Button(this.tr('回到起点')).height(44).onClick((): void => {
              this.sceneClockSeconds = 0;
              this.sceneClockLastMs = Date.now();
            })
          }.width('100%').justifyContent(FlexAlign.Center)
        }
        CaptureFrameButton({
          fileName: this.displayTitle,
          resourceSource: this.resourceSource,
          limitedNotice: '基础预览只显示部分图层，截取的画面可能与原作不同。',
          tint: this.pal().primary,
          buttonEnabled: !this.appInBackground,
          capture: (): Promise<image.PixelMap | null> => this.snapshotScene(),
          onFailed: (message: string): void => {
            this.statusMessage = message;
            promptAction.showToast({ message: this.tr(message), duration: 2000 });
          },
        })
          .margin({ top: AppTheme.spacing.md })

        if (this.statusMessage.length > 0) {
          Text(this.tr(this.statusMessage))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().danger)
            .maxLines(2)
            .textAlign(TextAlign.Center)
            .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md })
            .margin({ top: AppTheme.spacing.xs })
        }

        Column() {
          Text(this.tr(this.metadataTitle()))
            .fontSize(AppTheme.fontSize.bodyLarge)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.tr(`作者：${this.metadataAuthor()} · ${this.metadataDimensions()}`))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: AppTheme.spacing.xs })
          Text(this.tr(`来源：${wallpaperResourceSourceLabel(this.resourceSource)}`))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: AppTheme.spacing.xs })
          Text(this.tr(this.sceneAudioStatus.length > 0
            ? this.sceneAudioStatus
            : this.sceneLimitationsText()))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: AppTheme.spacing.xs })
        }
        .width('100%')
        .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md, top: AppTheme.spacing.sm, bottom: AppTheme.spacing.sm })
        .backgroundColor(this.pal().card)

        if (this.countVisibleSceneObjectsByType(this.scene.objects, 'sound') > 0) {
          WpButton({
            label: this.sceneAudioEnabled ? '暂停场景音频' : '播放场景音频',
            kind: this.sceneAudioEnabled ? WpButtonKind.Secondary : WpButtonKind.Primary,
            buttonHeight: AppTheme.btnMd,
            isEnabled: this.sceneAudioReady && !this.appInBackground,
            accessibilityLabel: this.sceneAudioEnabled
              ? '暂停场景音频；当前仅播放，不含音频响应'
              : '播放场景音频；当前仅播放，不含音频响应',
            onPress: () => this.toggleSceneAudio(),
          })
            .width('88%')
            .margin({ top: AppTheme.spacing.sm, bottom: AppTheme.spacing.sm })
        }
      }

      WpButton({
        label: '返回',
        kind: WpButtonKind.Secondary,
        buttonHeight: AppTheme.btnMd,
        accessibilityLabel: '返回上一级',
        onPress: () => this.leavePage(),
      })
        .width('78%')
        .margin({ top: AppTheme.spacing.sm, bottom: AppTheme.spacing.md })
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private sceneObjectView(object: SceneObject, index: number): void {
    if (object.visible) {
      if (this.isRenderableImageObject(object)) {
        Image(this.sceneAssetUri(this.sceneObjectImage(object)))
          .width(this.sceneImageWidth(object))
          .height(this.sceneImageHeight(object))
          .objectFit(this.sceneImageFit(object))
          .brightness(this.sceneImageBrightness(object))
          .contrast(this.sceneImageContrast(object))
          .saturate(this.sceneImageSaturation(object))
          .opacity(this.sceneImageOpacity(object))
          .position({ x: this.sceneImageX(object), y: this.sceneImageY(object) })
          .rotate({ angle: this.sceneLayerAngle(object) })
          .accessibilityText(this.tr(`${object.name.length > 0 ? object.name : 'Scene 图片层'}，图片层`))
      }
      if (this.sceneObjectType(object) === 'particle') {
        this.particleLayerView(object)
      }
      ForEach(object.children, (child: SceneObject, childIndex: number) => {
        this.sceneObjectView(child, childIndex)
      }, (child: SceneObject, childIndex: number): string => `${child.id}_${index}_${childIndex}`)
    }
  }

  /**
   * 用固定上限的彩色圆点近似粒子系统，避免在手机端创建不受控的节点数量。
   * 这不是完整的 Wallpaper Engine 粒子引擎；shader、碰撞和材质仍在状态栏中明确说明。
   */
  @Builder
  private particleLayerView(object: SceneObject): void {
    if (object.objectType === 'particle') {
      ForEach(this.particleIndices(object as ParticleObject), (seed: number) => {
        Row()
          .width(this.particleDimension(object as ParticleObject, seed))
          .height(this.particleDimension(object as ParticleObject, seed))
          .borderRadius(AppTheme.radius.full)
          .backgroundColor(this.particleColor(object as ParticleObject, seed))
          .opacity(this.sceneLayerAlpha(object))
          .position({
            x: this.particlePositionX(object as ParticleObject, seed),
            y: this.particlePositionY(object as ParticleObject, seed),
          })
      }, (seed: number): string => `${object.id}_particle_${seed}`)
    }
  }

  // ==================== 业务逻辑 ====================

  /** 加载并解析 scene */
  private loadScene(path: string): void {
    if (!this.isActive) {
      return;
    }
    const normalizedPath: string = this.normalizeScenePath(path);
    if (!this.isAllowedScenePath(normalizedPath)) {
      this.showError('仅支持应用壁纸目录中已导入的 Scene 元数据');
      return;
    }

    this.scenePath = normalizedPath;
    this.scene = null;
    this.statusMessage = '';
    this.sceneAudioStatus = '';
    this.sceneAudioEnabled = false;
    this.sceneAudioReady = false;
    this.resolvedAssetUris.clear();
    this.resolvedAssetPaths.clear();
    this.releaseSceneAudio();
    this.renderState = RenderState.LOADING;

    try {
      const stat: fileIo.Stat = fileIo.statSync(normalizedPath);
      if (stat.size <= 0 || stat.size > MAX_SCENE_METADATA_BYTES) {
        this.showError('Scene 元数据文件大小不受支持');
        return;
      }
      const jsonStr: string = fileIo.readTextSync(normalizedPath);
      const scene: SceneWallpaper | null = parseScene(jsonStr);

      if (scene !== null) {
        this.scene = scene;
        // 在构建渲染树前一次性预解析并缓存全部图层资源，避免 80ms 刷新周期中重复 statSync。
        this.preResolveSceneAssets(scene.objects);
        const facts: SceneLayerFact[] = [];
        this.collectSceneLayerFacts(scene.objects, facts);
        const report: SceneCompatibilityReport = buildSceneCompatibilityReport(facts, scene.parallaxIntensity);
        this.sceneReport = report;
        this.statusMessage = '';
        if (report.status === SCENE_STATUS_MISSING_ASSETS) {
          this.renderState = RenderState.MISSING_ASSETS;
          hilog.info(DOMAIN, TAG, '场景元数据可读，但基础预览没有可显示图层');
          return;
        }
        this.renderState = RenderState.LIMITED_PREVIEW;
        this.prepareSceneAudio(scene);
        this.sceneClockSeconds = 0;
        this.sceneClockLastMs = Date.now();
        this.scheduleSceneAnimationTimer();
        hilog.info(DOMAIN, TAG, '场景元数据已读取，进入基础预览（有限能力）');
      } else {
        this.showError('Scene 元数据格式无效，无法读取 project.json');
      }
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'Scene 元数据读取失败');
      this.showError('无法读取 Scene 元数据，请确认文件仍在应用壁纸目录中');
    }
  }

  /** 允许用户在文件暂时不可读或索引尚未完成时重新读取元数据。 */
  private retryLoad(): void {
    if (!this.canRetry()) {
      return;
    }
    this.scheduleLoad(this.scenePath);
  }

  private canRetry(): boolean {
    return this.isActive && this.scenePath.length > 0 && this.isAllowedScenePath(this.scenePath);
  }

  private showError(message: string): void {
    if (!this.isActive) {
      return;
    }
    this.scene = null;
    this.clearSceneAnimationTimer();
    this.releaseSceneAudio();
    this.renderState = RenderState.ERROR;
    this.statusMessage = message;
  }

  private leavePage(): void {
    if (!this.isActive) {
      return;
    }
    this.isActive = false;
    this.loadSequence += 1;
    this.clearLoadTimer();
    router.back();
  }

  /** 延迟到下一轮事件循环读取，让加载态先完成一次渲染。 */
  private scheduleLoad(path: string): void {
    if (!this.isActive) {
      return;
    }
    this.clearLoadTimer();
    this.scene = null;
    this.statusMessage = '';
    this.renderState = RenderState.LOADING;
    const sequence: number = this.loadSequence + 1;
    this.loadSequence = sequence;
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (!this.isActive || sequence !== this.loadSequence) {
        return;
      }
      this.loadScene(path);
    }, 0);
  }

  private clearLoadTimer(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
      this.loadTimer = -1;
    }
  }

  /**
   * 只有存在粒子近似层时才需要刷新；没有粒子的场景保持作者给出的静态画面，
   * 不再用定时器驱动任何伪造动效。逻辑时间按真实耗时推进，单步有上限。
   */
  private scheduleSceneAnimationTimer(): void {
    if (this.freezeParticles) { return; }
    if (this.appInBackground || this.sceneReport.particles <= 0) {
      return;
    }
    if (!this.pageVisible) {
      return;
    }
    this.clearSceneAnimationTimer();
    this.sceneAnimationTimer = setTimeout((): void => {
      this.sceneAnimationTimer = -1;
      if (!this.isActive || !this.pageVisible || this.scene === null) {
        return;
      }
      const now: number = Date.now();
      const step: number = Math.max(0, Math.min(MAX_SCENE_CLOCK_STEP_MS, now - this.sceneClockLastMs));
      this.sceneClockLastMs = now;
      this.sceneClockSeconds += step / 1000;
      this.scheduleSceneAnimationTimer();
    }, SCENE_PARTICLE_FRAME_MS);
  }

  private clearSceneAnimationTimer(): void {
    if (this.sceneAnimationTimer !== -1) {
      clearTimeout(this.sceneAnimationTimer);
      this.sceneAnimationTimer = -1;
    }
  }

  /** 准备 Scene 中的第一个音频对象；使用 fdSrc + 状态机监听，等待 initialized 后再 prepare。 */
  private async prepareSceneAudio(scene: SceneWallpaper): Promise<void> {
    const sound: SoundObject | null = this.findFirstSceneSound(scene.objects);
    if (sound === null) {
      return;
    }
    if (sound.path.trim().length === 0) {
      this.sceneAudioStatus = '音频资源未找到，仍可继续查看图片和粒子层';
      return;
    }
    const audioPath: string = this.sceneAssetPath(sound.path);
    if (audioPath.length === 0) {
      this.sceneAudioStatus = '音频资源未找到';
      return;
    }
    const sequence: number = this.sceneAudioSequence + 1;
    this.sceneAudioSequence = sequence;
    let player: media.AVPlayer | null = null;
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(audioPath, fileIo.OpenMode.READ_ONLY);
      player = await media.createAVPlayer();
      if (!this.isCurrentSceneAudio(sequence)) {
        await this.safeReleaseAudioPlayer(player);
        this.safeCloseAudioFile(file);
        return;
      }
      await this.attachAudioListenersAndInitialize(player, file, sound.loop, sequence);
      if (!this.isCurrentSceneAudio(sequence)) {
        await this.safeReleaseAudioPlayer(player);
        this.safeCloseAudioFile(file);
        return;
      }
      await player.prepare();
      if (!this.isCurrentSceneAudio(sequence)) {
        await this.safeReleaseAudioPlayer(player);
        this.safeCloseAudioFile(file);
        return;
      }
      player.loop = sound.loop;
      player.setVolume(Math.max(0, Math.min(1, sound.volume)));
      this.sceneAudioPlayer = player;
      this.sceneAudioFile = file;
      this.sceneAudioReady = true;
      this.sceneAudioStatus = '音频已准备，点击播放（仅播放，不含音频响应）';
    } catch (_error) {
      if (player !== null) {
        await this.safeReleaseAudioPlayer(player);
      }
      if (file !== null) {
        this.safeCloseAudioFile(file);
      }
      if (this.isActive && sequence === this.sceneAudioSequence) {
        this.sceneAudioReady = false;
        this.sceneAudioEnabled = false;
        this.sceneAudioStatus = '音频预览不可用，仍可继续查看图片和粒子层';
      }
    }
  }

  /** 注册 AVPlayer 状态/错误监听并通过 fdSrc 推进到 initialized 状态。 */
  private attachAudioListenersAndInitialize(
    player: media.AVPlayer,
    file: fileIo.File,
    loop: boolean,
    sequence: number,
  ): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      let settled: boolean = false;
      const finishOk = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(initTimer);
        resolve();
      };
      const finishErr = (reason: Error): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(initTimer);
        reject(reason);
      };
      const initTimer: number = setTimeout((): void => {
        finishErr(new Error('audio init timeout'));
      }, AUDIO_INIT_TIMEOUT_MS);

      player.on('stateChange', (state: string, _reason: media.StateChangeReason): void => {
        if (state === 'initialized') {
          finishOk();
          return;
        }
        if (state === 'error' || state === 'released') {
          finishErr(new Error('audio entered terminal state'));
          if (this.isCurrentSceneAudio(sequence)) {
            this.sceneAudioEnabled = false;
            this.sceneAudioReady = false;
            this.sceneAudioStatus = '音频预览不可用，仍可继续查看图片和粒子层';
          }
          return;
        }
        if (state === 'completed' && !loop && this.isCurrentSceneAudio(sequence)) {
          this.sceneAudioEnabled = false;
          this.sceneAudioStatus = '音频已播放完毕（仅播放，不含音频响应）';
        }
      });

      player.on('error', (_err: BusinessError): void => {
        finishErr(new Error('audio playback error'));
        if (this.isCurrentSceneAudio(sequence)) {
          this.sceneAudioEnabled = false;
          this.sceneAudioReady = false;
          this.sceneAudioStatus = '音频播放出错，请检查本地音频格式';
        }
      });

      try {
        player.fdSrc = { fd: file.fd };
      } catch (_error) {
        finishErr(new Error('failed to assign audio fdSrc'));
      }
    });
  }

  private toggleSceneAudio(): void {
    if (!this.isActive || this.appInBackground || !this.pageVisible || !this.sceneAudioReady ||
      this.sceneAudioPlayer === null) {
      return;
    }
    if (this.sceneAudioEnabled) {
      this.sceneAudioEnabled = false;
      this.sceneAudioPlayer.pause().then((): void => {
        if (this.isActive && !this.sceneAudioEnabled) {
          this.sceneAudioStatus = '音频已暂停（仅播放，不含音频响应）';
        }
      }).catch((): void => {
        this.sceneAudioStatus = '音频暂停失败，请稍后重试';
      });
      return;
    }
    this.sceneAudioEnabled = true;
    this.sceneAudioPlayer.play().then((): void => {
      if (this.isActive && this.sceneAudioEnabled) {
        this.sceneAudioStatus = '场景音频播放中（仅播放，不含音频响应）';
      }
    }).catch((): void => {
      this.sceneAudioEnabled = false;
      this.sceneAudioStatus = '音频播放失败，请检查本地音频格式';
    });
  }

  private pauseSceneAudio(): void {
    if (this.sceneAudioPlayer === null || !this.sceneAudioReady || !this.sceneAudioEnabled) {
      return;
    }
    this.sceneAudioPlayer.pause().catch((): void => {
      // 后台释放窗口时播放器可能已经进入 stopped/released，忽略状态收敛错误。
    });
  }

  private resumeSceneAudio(): void {
    if (!this.isActive || this.appInBackground || !this.pageVisible || this.sceneAudioPlayer === null ||
      !this.sceneAudioReady || !this.sceneAudioEnabled) {
      return;
    }
    this.sceneAudioPlayer.play().catch((): void => {
      this.sceneAudioEnabled = false;
      this.sceneAudioStatus = '前台恢复音频失败，请重新点击播放';
    });
  }

  private async releaseSceneAudio(): Promise<void> {
    this.sceneAudioSequence += 1;
    const player: media.AVPlayer | null = this.sceneAudioPlayer;
    const file: fileIo.File | null = this.sceneAudioFile;
    this.sceneAudioPlayer = null;
    this.sceneAudioFile = null;
    this.sceneAudioReady = false;
    this.sceneAudioEnabled = false;
    if (player !== null) {
      try {
        await player.stop();
      } catch (_error) {
        // 已停止或未准备完成时继续释放 native 播放器。
      }
      await this.safeReleaseAudioPlayer(player);
    }
    if (file !== null) {
      this.safeCloseAudioFile(file);
    }
  }

  private async safeReleaseAudioPlayer(player: media.AVPlayer): Promise<void> {
    try {
      player.off('stateChange');
      player.off('error');
    } catch (_error) {
      // 取消监听失败不影响后续释放。
    }
    try {
      await player.release();
    } catch (_error) {
      // 释放失败不影响页面退出和其它 Scene 状态。
    }
  }

  private safeCloseAudioFile(file: fileIo.File): void {
    try {
      fileIo.closeSync(file);
    } catch (_error) {
      // 文件句柄已关闭时忽略。
    }
  }

  private isCurrentSceneAudio(sequence: number): boolean {
    return this.isActive && sequence === this.sceneAudioSequence && !this.appInBackground;
  }

  private findFirstSceneSound(objects: SceneObject[]): SoundObject | null {
    for (let i: number = 0; i < objects.length; i++) {
      const object: SceneObject = objects[i];
      if (object.visible && this.sceneObjectType(object) === 'sound') {
        return object as SoundObject;
      }
      const child: SoundObject | null = this.findFirstSceneSound(object.children);
      if (child !== null) {
        return child;
      }
    }
    return null;
  }

  private countVisibleSceneObjectsByType(objects: SceneObject[], objectType: string): number {
    let count: number = 0;
    for (let i: number = 0; i < objects.length; i++) {
      const object: SceneObject = objects[i];
      if (object.visible && this.sceneObjectType(object) === objectType) {
        count += 1;
      }
      count += this.countVisibleSceneObjectsByType(object.children, objectType);
    }
    return count;
  }

  private sceneAspectRatio(): number {
    if (this.scene === null || this.scene.width <= 0 || this.scene.height <= 0) {
      return 16 / 9;
    }
    return this.scene.width / this.scene.height;
  }

  private sceneBackgroundColor(): string {
    if (this.scene === null) {
      return '#000000';
    }
    return `rgba(${this.colorByte(this.scene.backgroundColor.x)},${this.colorByte(this.scene.backgroundColor.y)},${this.colorByte(this.scene.backgroundColor.z)},1)`;
  }

  private colorByte(value: number): number {
    return Math.max(0, Math.min(255, Math.round(value <= 1 ? value * 255 : value)));
  }

  private sceneLayerWidth(object: SceneObject): string {
    return `${this.scenePercent(this.sceneNormalizedValue(object.transform.size.x, this.sceneWidth()))}`;
  }

  private sceneLayerHeight(object: SceneObject): string {
    return `${this.scenePercent(this.sceneNormalizedValue(object.transform.size.y, this.sceneHeight()))}`;
  }

  private sceneLayerX(object: SceneObject): string {
    return `${this.scenePercent(this.sceneNormalizedValue(object.transform.position.x, this.sceneWidth()))}`;
  }

  private sceneLayerY(object: SceneObject): string {
    return `${this.scenePercent(this.sceneNormalizedValue(object.transform.position.y, this.sceneHeight()))}`;
  }

  private sceneWidth(): number {
    return this.scene !== null && this.scene.width > 0 ? this.scene.width : 1;
  }

  private sceneHeight(): number {
    return this.scene !== null && this.scene.height > 0 ? this.scene.height : 1;
  }

  private sceneNormalizedValue(value: number, dimension: number): number {
    if (Math.abs(value) <= 1) {
      return value;
    }
    return dimension > 0 ? value / dimension : 0;
  }

  private scenePercent(value: number): string {
    return `${Math.max(0, Math.min(100, Math.round(value * 100)))}%`;
  }

  private sceneLayerAlpha(object: SceneObject): number {
    return Math.max(0, Math.min(1, object.transform.alpha));
  }

  private sceneImageBrightness(object: SceneObject): number {
    const image: ImageObject = object as ImageObject;
    return this.sceneImageFilterValue(image.brightness, 1);
  }

  private sceneImageWidth(object: SceneObject): string {
    const image: ImageObject = object as ImageObject;
    return image.fullscreen ? '100%' : this.sceneLayerWidth(object);
  }

  private sceneImageHeight(object: SceneObject): string {
    const image: ImageObject = object as ImageObject;
    return image.fullscreen ? '100%' : this.sceneLayerHeight(object);
  }

  private sceneImageFit(object: SceneObject): ImageFit {
    const image: ImageObject = object as ImageObject;
    return image.fullscreen ? ImageFit.Cover : ImageFit.Contain;
  }

  private sceneImageX(object: SceneObject): string {
    const image: ImageObject = object as ImageObject;
    return image.fullscreen ? '0%' : this.sceneLayerX(object);
  }

  private sceneImageY(object: SceneObject): string {
    const image: ImageObject = object as ImageObject;
    return image.fullscreen ? '0%' : this.sceneLayerY(object);
  }

  private sceneImageContrast(object: SceneObject): number {
    const image: ImageObject = object as ImageObject;
    return this.sceneImageFilterValue(image.contrast, 1);
  }

  private sceneImageSaturation(object: SceneObject): number {
    const image: ImageObject = object as ImageObject;
    return this.sceneImageFilterValue(image.saturation, 1);
  }

  private sceneImageOpacity(object: SceneObject): number {
    const image: ImageObject = object as ImageObject;
    const colorAlpha: number = Number.isFinite(image.color.w)
      ? Math.max(0, Math.min(1, image.color.w)) : 1;
    return this.sceneLayerAlpha(object) * colorAlpha;
  }

  private sceneImageFilterValue(value: number, fallback: number): number {
    if (!Number.isFinite(value)) {
      return fallback;
    }
    return Math.max(0, Math.min(3, value));
  }

  /** 只使用作者声明的静态角度；视差未接传感器，不叠加任何周期摆动。 */
  private sceneLayerAngle(object: SceneObject): number {
    const angle: number = object.transform.angle;
    return Number.isFinite(angle) ? angle * 180 / Math.PI : 0;
  }

  /** 图片层是否可由基础预览真实显示（资源存在且为位图）。 */
  private isRenderableImageObject(object: SceneObject): boolean {
    if (this.sceneObjectType(object) !== 'image') {
      return false;
    }
    const fact: SceneLayerFact = new SceneLayerFact();
    fact.kind = 'image';
    fact.assetPath = this.sceneObjectImage(object);
    fact.assetResolved = this.sceneAssetUri(fact.assetPath).length > 0;
    fact.visible = object.visible;
    return isRenderableImageFact(fact);
  }

  /** 递归收集图层事实；资源存在性在应用壁纸目录内实际 stat。 */
  private collectSceneLayerFacts(objects: SceneObject[], facts: SceneLayerFact[]): void {
    for (let i: number = 0; i < objects.length; i++) {
      const object: SceneObject = objects[i];
      const fact: SceneLayerFact = new SceneLayerFact();
      fact.kind = this.sceneObjectType(object);
      fact.visible = object.visible;
      if (fact.kind === 'image') {
        const image: ImageObject = object as ImageObject;
        fact.assetPath = this.sceneObjectImage(object);
        fact.assetResolved = this.sceneAssetUri(fact.assetPath).length > 0;
        fact.passCount = Array.isArray(image.passes) ? image.passes.length : 0;
      } else if (fact.kind === 'sound') {
        const sound: SoundObject = object as SoundObject;
        fact.assetPath = sound.path;
        fact.assetResolved = this.sceneAssetUri(sound.path).length > 0;
      }
      facts.push(fact);
      if (object.visible) {
        this.collectSceneLayerFacts(object.children, facts);
      }
    }
  }

  /** 降级清单文本；没有降级项时说明为基础预览。 */
  private sceneLimitationsText(): string {
    const limitations: string[] = this.sceneReport.limitations;
    if (limitations.length === 0) {
      return '基础预览：已显示全部位图图层';
    }
    const translated: string[] = [];
    for (let i: number = 0; i < limitations.length; i++) {
      translated.push(this.tr(limitations[i]));
    }
    return translated.join(this.appLanguage === 'en' ? '; ' : '；');
  }

  /** 加载场景时一次性预解析并缓存全部资源，避免在渲染循环中反复触发磁盘 statSync。 */
  private preResolveSceneAssets(objects: SceneObject[]): void {
    for (let i: number = 0; i < objects.length; i++) {
      const object: SceneObject = objects[i];
      const kind: string = this.sceneObjectType(object);
      if (kind === 'image') {
        this.resolveAndCacheSceneAsset(this.sceneObjectImage(object));
      } else if (kind === 'sound') {
        const sound: SoundObject = object as SoundObject;
        this.resolveAndCacheSceneAsset(sound.path);
      }
      if (object.children.length > 0) {
        this.preResolveSceneAssets(object.children);
      }
    }
  }

  private resolveAndCacheSceneAsset(assetPath: string): void {
    if (this.resolvedAssetUris.has(assetPath)) {
      return;
    }
    const absolutePath: string = this.lookupSceneAssetPathOnDisk(assetPath);
    if (absolutePath.length === 0) {
      this.resolvedAssetUris.set(assetPath, '');
      this.resolvedAssetPaths.set(assetPath, '');
      return;
    }
    this.resolvedAssetPaths.set(assetPath, absolutePath);
    this.resolvedAssetUris.set(assetPath, fileUri.getUriFromPath(absolutePath));
  }

  private lookupSceneAssetPathOnDisk(assetPath: string): string {
    let relative: string = assetPath.trim().replace(/\\/g, '/');
    while (relative.indexOf('./') === 0) {
      relative = relative.substring(2);
    }
    if (relative.length === 0 || relative.indexOf('..') >= 0 || relative.indexOf('\u0000') >= 0 ||
      relative.indexOf('://') >= 0 || relative.charAt(0) === '/') {
      return '';
    }
    const slash: number = this.scenePath.lastIndexOf('/');
    if (slash <= 0) {
      return '';
    }
    const baseDirectories: string[] = [this.scenePath.substring(0, slash)];
    const packageRoot: string = this.scenePackageRoot();
    if (packageRoot.length > 0 && baseDirectories.indexOf(packageRoot) < 0) {
      baseDirectories.push(packageRoot);
    }
    for (let i: number = 0; i < baseDirectories.length; i++) {
      const absolutePath: string = `${baseDirectories[i]}/${relative}`;
      if (!this.isAllowedSceneAssetPath(absolutePath)) {
        continue;
      }
      try {
        fileIo.statSync(absolutePath);
        return absolutePath;
      } catch (_error) {
        // 当前层级没有资源时继续尝试包根目录。
      }
    }
    return '';
  }

  private sceneAssetUri(assetPath: string): string {
    return this.resolvedAssetUris.get(assetPath) ?? '';
  }

  private sceneAssetPath(assetPath: string): string {
    return this.resolvedAssetPaths.get(assetPath) ?? '';
  }

  /** Workshop 的 project.json 可能位于子目录；根目录回退保持同一应用沙箱。 */
  private scenePackageRoot(): string {
    const match: RegExpMatchArray | null =
      this.scenePath.match(/^(.*\/(?:workshop_\d+|local_package_\d+_\d+))\//);
    if (match !== null && match.length > 1) {
      return match[1];
    }
    return '';
  }

  private resolveFilesDir(): string {
    try {
      const appFilesDir: string = getAppContext().filesDir.replace(/\/+$/, '');
      if (appFilesDir.length > 0) {
        return appFilesDir;
      }
    } catch (_error) {
      // 应用上下文尚未初始化时回退到组件上下文。
    }
    try {
      const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      return context.filesDir.replace(/\/+$/, '');
    } catch (_error) {
      return '';
    }
  }

  private isAllowedSceneAssetPath(path: string): boolean {
    const normalizedPath: string = path.trim();
    if (normalizedPath.length === 0 || normalizedPath.indexOf('..') >= 0 ||
      normalizedPath.indexOf('\\') >= 0 || normalizedPath.indexOf('\u0000') >= 0 ||
      normalizedPath.indexOf('://') >= 0) {
      return false;
    }
    const filesDir: string = this.resolveFilesDir();
    if (filesDir.length === 0) {
      return false;
    }
    return normalizedPath.indexOf(`${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`) === 0;
  }

  private sceneSupportSummary(): string {
    if (this.scene === null) {
      return 'Scene 元数据不可用';
    }
    const report: SceneCompatibilityReport = this.sceneReport;
    const shown: string = `已显示 ${report.renderableImages} 个图片层 · ${report.particles} 个粒子近似层`;
    const degraded: number = report.limitations.length;
    return degraded > 0 ? `${shown} · ${degraded} 项能力已降级` : shown;
  }

  private sceneObjectType(object: SceneObject): string {
    return object.objectType;
  }

  private sceneObjectImage(object: SceneObject): string {
    return object.image ?? '';
  }

  private particleIndices(particle: ParticleObject): number[] {
    const count: number = Math.max(0, Math.min(40, Math.round(particle.count)));
    const indices: number[] = [];
    for (let i: number = 0; i < count; i++) {
      indices.push(i);
    }
    return indices;
  }

  private particleAge(particle: ParticleObject, seed: number): number {
    const lifetime: number = Math.max(0.5, Math.min(30, particle.lifetime));
    const elapsed: number = this.sceneClockSeconds + seed * 0.37;
    const wrapped: number = elapsed % lifetime;
    return wrapped < 0 ? wrapped + lifetime : wrapped;
  }

  private particleProgress(particle: ParticleObject, seed: number): number {
    return Math.min(1, Math.max(0, this.particleAge(particle, seed) /
      Math.max(0.5, Math.min(30, particle.lifetime))));
  }

  private particleNoise(seed: number, salt: number): number {
    const raw: number = Math.sin(seed * 12.9898 + salt * 78.233) * 43758.5453;
    return raw - Math.floor(raw);
  }

  private particlePositionX(particle: ParticleObject, seed: number): string {
    const age: number = this.particleAge(particle, seed);
    const base: number = this.sceneNormalizedValue(particle.transform.position.x, this.sceneWidth());
    const spread: number = this.sceneNormalizedValue(particle.transform.size.x, this.sceneWidth());
    const drift: number = particle.speed.x * age / this.sceneWidth();
    const spawn: number = (this.particleNoise(seed, 1) - 0.5) * Math.max(0.02, spread);
    return this.scenePercent(base + spawn + drift);
  }

  private particlePositionY(particle: ParticleObject, seed: number): string {
    const age: number = this.particleAge(particle, seed);
    const base: number = this.sceneNormalizedValue(particle.transform.position.y, this.sceneHeight());
    const spread: number = this.sceneNormalizedValue(particle.transform.size.y, this.sceneHeight());
    const drift: number = (particle.speed.y * age + 0.5 * particle.gravity.y * age * age) /
      this.sceneHeight();
    const spawn: number = (this.particleNoise(seed, 2) - 0.5) * Math.max(0.02, spread);
    return this.scenePercent(base + spawn + drift);
  }

  private particleDimension(particle: ParticleObject, seed: number): string {
    const progress: number = this.particleProgress(particle, seed);
    const size: number = particle.startSize + (particle.endSize - particle.startSize) * progress;
    const normalized: number = Math.abs(size) <= 1 ? Math.abs(size) : Math.abs(size) / this.sceneWidth();
    return `${Math.max(0.35, Math.min(5, Math.round(normalized * 1000) / 10))}%`;
  }

  private particleColor(particle: ParticleObject, seed: number): string {
    const progress: number = this.particleProgress(particle, seed);
    const color = (start: number, end: number): number => start + (end - start) * progress;
    const startColor = particle.startColor;
    const endColor = particle.endColor;
    return `rgba(${this.colorByte(color(startColor.x, endColor.x))},` +
      `${this.colorByte(color(startColor.y, endColor.y))},` +
      `${this.colorByte(color(startColor.z, endColor.z))},` +
      `${Math.max(0, Math.min(1, color(startColor.w, endColor.w)))})`;
  }

  private normalizeScenePath(path: string): string {
    let normalizedPath: string = path.trim();
    if (normalizedPath.toLowerCase().indexOf('file://') === 0) {
      normalizedPath = normalizedPath.substring('file://'.length);
    } else if (normalizedPath.indexOf('://') >= 0) {
      return '';
    }

    if (normalizedPath.length === 0 || normalizedPath.indexOf('?') >= 0 ||
      normalizedPath.indexOf('#') >= 0 || normalizedPath.indexOf('\\') >= 0 ||
      normalizedPath.indexOf('\u0000') >= 0) {
      return '';
    }

    try {
      normalizedPath = decodeURIComponent(normalizedPath);
    } catch (_error) {
      return '';
    }

    if (normalizedPath.indexOf('://') >= 0 || normalizedPath.indexOf('?') >= 0 ||
      normalizedPath.indexOf('#') >= 0 || normalizedPath.indexOf('..') >= 0 ||
      normalizedPath.indexOf('\\') >= 0 || normalizedPath.indexOf('\u0000') >= 0) {
      return '';
    }
    return normalizedPath.trim();
  }

  private isAllowedScenePath(path: string): boolean {
    const normalizedPath: string = this.normalizeScenePath(path);
    if (normalizedPath.length === 0 ||
      !/\.json$/i.test(normalizedPath)) {
      return false;
    }
    const filesDir: string = this.resolveFilesDir();
    if (filesDir.length === 0) {
      return false;
    }
    const wallpaperRoot: string = `${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`;
    return normalizedPath.indexOf(wallpaperRoot) === 0;
  }

  private metadataTitle(): string {
    if (this.scene === null || typeof this.scene.title !== 'string' || this.scene.title.trim().length === 0) {
      return '未命名 Scene';
    }
    return this.scene.title.trim();
  }

  private metadataAuthor(): string {
    if (this.scene === null || typeof this.scene.author !== 'string' || this.scene.author.trim().length === 0) {
      return '未知作者';
    }
    return this.scene.author.trim();
  }

  private metadataDimensions(): string {
    if (this.scene === null) {
      return '场景尺寸未知';
    }
    return `画布：${this.scene.width} × ${this.scene.height} · ${this.scene.objects.length} 个对象`;
  }

  private metadataAccessibilityText(): string {
    return `已读取 Scene 元数据：${this.metadataTitle()}，作者${this.metadataAuthor()}，${this.metadataDimensions()}，来源${wallpaperResourceSourceLabel(this.resourceSource)}`;
  }

}
