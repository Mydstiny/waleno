/**
 * SceneStudioPage.ets — 场景壁纸：实时渲染、触摸视差、截图与转换。
 *
 * 路由参数：scenePath（scene.pkg、.mpkg 或场景 JSON）、title、resourceSource。
 * 渲染器打不开时，解包的场景 JSON 可以退回图层基础预览（SceneRendererPage）。
 */
import { MistStage } from '../common/MistTransition';
import { display, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { translateAppText } from '../common/AppI18n';
import { LiveConvertOptions, LiveConvertPanel } from '../components/LiveConvertPanel';
import { LIVE_CLIP_EDGES, LiveClipPlan, planLiveClip } from '../model/LiveClipPlan';
import { parseWallpaperResourceSource, WallpaperResourceSource } from '../model/WallpaperItem';
import { getAppContext } from '../services/AppContext';
import { fitLiveClip } from '../services/LiveClipService';
import { SceneEngine, sceneIssueLabels, SceneSound } from '../services/SceneEngine';
import { restoreThemedChrome, setImmersivePageChrome } from '../services/WindowChromeService';

const TEXT_1: string = 'rgba(255,255,255,0.94)';
const TEXT_2: string = 'rgba(255,255,255,0.7)';
const CHIP_BG: string = 'rgba(20,20,26,0.55)';

/** 场景提交后第一帧上屏所需的时间余量。 */
const FIRST_FRAME_MS: number = 180;

@Entry
@Component
struct SceneStudioPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('appInBackground') @Watch('syncPlayback') appInBackground: boolean = false;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @State private title: string = '';
  @State private loading: boolean = true;
  @State private failed: boolean = false;
  @State private playing: boolean = true;
  @State private cover: boolean = true;
  @State private missing: string[] = [];
  @State private hasSound: boolean = false;
  @State private soundOn: boolean = false;
  private posterPath: string = '';
  /** 第一帧上屏前由预览图垫底。 */
  @State private drawn: boolean = false;
  @State private slow: boolean = false;
  private slowTimer: number = -1;
  private soundPath: string = '';
  private soundVolume: number = 1;
  private player: media.AVPlayer | null = null;
  private soundFile: fileIo.File | null = null;
  @State @Watch('syncPlayback') private converting: boolean = false;
  @State private pageVisible: boolean = true;
  private resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT;
  private scenePath: string = '';
  private engine: SceneEngine | null = null;
  private active: boolean = false;
  private surfaceId: string = '';
  private surfaceW: number = 0;
  private surfaceH: number = 0;
  private stageW: number = 1;
  private stageH: number = 1;
  private controller: SceneSurface = new SceneSurface();

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }

  onBackPress(): boolean { return MistStage.backPressed(); }

  aboutToAppear(): void {
    this.active = true;
    const params: Record<string, Object> = (router.getParams() ?? {}) as Record<string, Object>;
    this.scenePath = typeof params['scenePath'] === 'string' ? params['scenePath'] as string : '';
    this.title = typeof params['title'] === 'string' ? (params['title'] as string).replace(/\.(mpkg|pkg|json)$/i, '') : '';
    const poster: Object = params['previewPath'];
    if (typeof poster === 'string' && poster.length > 0) {
      this.posterPath = fileUri.getUriFromPath(poster);
      MistStage.hold();
    }
    this.slowTimer = setTimeout((): void => { this.slow = true; }, 1500);
    const source: Object = params['resourceSource'];
    this.resourceSource = parseWallpaperResourceSource(typeof source === 'string' ? source : '');
    this.controller.changed = (id: string, w: number, h: number): void => {
      this.surfaceId = id;
      this.surfaceW = w;
      this.surfaceH = h;
      this.present();
    };
    this.controller.gone = (): void => {
      this.surfaceId = '';
      this.engine?.hide();
    };
    setImmersivePageChrome(this.ctx(), true).catch((): void => {});
    this.open();
  }

  aboutToDisappear(): void {
    this.active = false;
    clearTimeout(this.slowTimer);
    this.engine?.close();
    this.engine = null;
    this.releaseSound();
    this.dropSound(this.soundPath);
    restoreThemedChrome(this.ctx()).catch((): void => {});
  }

  onPageShow(): void { this.pageVisible = true; this.syncPlayback(); }
  onPageHide(): void { this.pageVisible = false; this.syncPlayback(); }

  /** 只打开应用自己壁纸目录里的文件。 */
  private allowedPath(): boolean {
    const root: string = `${getAppContext().filesDir}/`;
    return this.scenePath.startsWith(root) && this.scenePath.indexOf('..') < 0 && this.scenePath.indexOf('\u0000') < 0;
  }

  private async open(): Promise<void> {
    this.loading = true;
    this.failed = false;
    let engine: SceneEngine | null = null;
    try {
      if (this.allowedPath()) { engine = await SceneEngine.open(this.scenePath); }
    } catch (_error) {
      engine = null;
    }
    if (!this.active) { engine?.close(); return; }
    this.loading = false;
    if (engine === null) { this.failed = true; MistStage.ready(); return; }
    this.engine = engine;
    this.missing = sceneIssueLabels(engine.report.issues);
    this.prepareSound(engine);
    this.present();
  }

  /** 取作品的背景声音；默认静音，由用户打开。 */
  private async prepareSound(engine: SceneEngine): Promise<void> {
    const list: SceneSound[] = await engine.sounds();
    if (!this.active || list.length === 0) { return; }
    const extension: string = (list[0].file.match(/\.(mp3|wav|ogg|flac|m4a|aac)$/i) ?? ['.mp3'])[0].toLowerCase();
    const path: string = `${this.ctx().cacheDir}/scene_sound_${Date.now()}${extension}`;
    if (!(await engine.saveSound(list[0].index, path))) { return; }
    if (!this.active) { this.dropSound(path); return; }
    this.soundPath = path;
    this.soundVolume = Math.max(0, Math.min(1, list[0].volume));
    this.hasSound = true;
  }

  private dropSound(path: string): void {
    try { if (path.length > 0) { fileIo.unlinkSync(path); } } catch (_error) {}
  }

  private async toggleSound(): Promise<void> {
    this.soundOn = !this.soundOn;
    if (this.soundOn && this.player === null) {
      try {
        const player: media.AVPlayer = await media.createAVPlayer();
        if (!this.active) { player.release().catch((): void => {}); return; }
        this.player = player;
        player.on('error', (): void => { this.soundOn = false; this.releaseSound(); });
        player.on('stateChange', (state: string): void => {
          if (state === 'initialized') { player.prepare().catch((): void => {}); }
          if (state === 'prepared') { player.loop = true; player.setVolume(this.soundVolume); this.syncSound(); }
        });
        player.url = `fd://${this.openSound()}`;
      } catch (_error) {
        this.soundOn = false;
        this.releaseSound();
      }
      return;
    }
    this.syncSound();
  }

  private openSound(): number {
    this.soundFile = fileIo.openSync(this.soundPath, fileIo.OpenMode.READ_ONLY);
    return this.soundFile.fd;
  }

  private syncSound(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) { return; }
    const wanted: boolean = this.soundOn && this.playing && this.pageVisible && !this.appInBackground && !this.converting;
    if (wanted && (player.state === 'prepared' || player.state === 'paused' || player.state === 'completed')) { player.play().catch((): void => {}); }
    if (!wanted && player.state === 'playing') { player.pause().catch((): void => {}); }
  }

  private releaseSound(): void {
    this.player?.release().catch((): void => {});
    this.player = null;
    if (this.soundFile !== null) { try { fileIo.closeSync(this.soundFile); } catch (_error) {} this.soundFile = null; }
  }

  private present(): void {
    if (this.engine === null || this.surfaceId.length === 0 || this.surfaceW < 2 || this.surfaceH < 2) { return; }
    this.engine.show(this.surfaceId, this.surfaceW, this.surfaceH, this.cover);
    this.syncPlayback();
    if (!this.drawn) { setTimeout((): void => { this.drawn = true; MistStage.ready(); }, FIRST_FRAME_MS); }
  }

  private syncPlayback(): void {
    this.engine?.play(this.playing && this.pageVisible && !this.appInBackground && !this.converting);
    this.syncSound();
  }

  private async capture(): Promise<image.PixelMap | null> {
    const engine: SceneEngine | null = this.engine;
    const plan: LiveClipPlan | null = this.planFor(true, LIVE_CLIP_EDGES[1], 30, 1);
    if (engine === null || plan === null) { return null; }
    const pixels: ArrayBuffer | null = await engine.frame(engine.shownSeconds(), plan.width, plan.height, false);
    return pixels === null ? null : image.createPixelMap(pixels, { size: { width: plan.width, height: plan.height },
      srcPixelFormat: image.PixelMapFormat.RGBA_8888, pixelFormat: image.PixelMapFormat.RGBA_8888, alphaType: image.AlphaType.OPAQUE });
  }

  private planFor(screen: boolean, edge: number, fps: number, seconds: number): LiveClipPlan | null {
    let width: number = this.engine?.report.width ?? 0;
    let height: number = this.engine?.report.height ?? 0;
    if (screen) {
      try {
        const own: display.Display = display.getDefaultDisplaySync();
        width = own.width;
        height = own.height;
      } catch (_error) {}
    }
    return planLiveClip(width, height, edge, fps, seconds, true);
  }

  private async begin(options: LiveConvertOptions): Promise<LiveClipPlan | null> {
    const plan: LiveClipPlan | null = this.planFor(options.screen, LIVE_CLIP_EDGES[options.high ? 1 : 0], options.fps, options.seconds);
    return plan === null ? null : await fitLiveClip(plan);
  }

  private touch(event: TouchEvent): void {
    if (this.engine === null || event.touches.length === 0) { return; }
    // 松手后回到居中，视差平滑归位。
    const lifted: boolean = event.type === TouchType.Up || event.type === TouchType.Cancel;
    this.engine.pointer(lifted ? 0.5 : event.touches[0].x / this.stageW, lifted ? 0.5 : event.touches[0].y / this.stageH, !lifted);
  }

  @Builder
  private roundButton(icon: Resource, label: string, action: () => void) {
    Button() { SymbolGlyph(icon).fontSize(20).fontColor([TEXT_1]) }
      .type(ButtonType.Circle).width(42).height(42).backgroundColor(CHIP_BG).backdropBlur(20)
      .accessibilityText(this.tr(label)).clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 }).onClick(action)
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      XComponent({ type: XComponentType.SURFACE, controller: this.controller })
        .width('100%').height('100%')
        .onAreaChange((_old: Area, next: Area): void => {
          this.stageW = Math.max(1, Number(next.width));
          this.stageH = Math.max(1, Number(next.height));
        })
        .onTouch((event: TouchEvent): void => { this.touch(event); })

      if (!this.drawn && !this.failed) {
        // 先看到作品预览图，场景画出第一帧后再淡入；打开偏慢时才显示进度。
        Stack() {
          if (this.posterPath.length > 0) {
            Image(this.posterPath).width('100%').height('100%').objectFit(ImageFit.Cover).blur(36).scale({ x: 1.15, y: 1.15 }).accessibilityLevel('no')
              .onComplete((): void => { MistStage.ready(); }).onError((): void => { MistStage.ready(); })
          }
          if (this.slow) {
            LoadingProgress().width(36).height(36).color(TEXT_1).transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
              .accessibilityText(this.tr('正在打开场景…'))
          }
        }.width('100%').height('100%').clip(true).backgroundColor('#0B0B0F').hitTestBehavior(HitTestMode.None)
        .transition(TransitionEffect.OPACITY.animation({ duration: 700, curve: Curve.EaseInOut }))
      }
      if (this.failed) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill')).fontSize(44).fontColor([TEXT_2])
          Text(this.tr('这个场景暂时无法渲染')).fontSize(18).fontWeight(FontWeight.Medium).fontColor(TEXT_1)
          Text(this.tr('文件可能不完整，或使用了当前版本尚未支持的格式。')).fontSize(14).fontColor(TEXT_2).textAlign(TextAlign.Center)
          if (this.scenePath.toLowerCase().endsWith('.json')) {
            Button(this.tr('打开基础预览')).fontSize(15).fontColor(TEXT_1).backgroundColor('rgba(255,255,255,0.14)')
              .onClick((): void => {
                MistStage.replace({ url: 'pages/SceneRendererPage',
                  params: { scenePath: this.scenePath, title: this.title, resourceSource: this.resourceSource } }).catch((): void => {});
              })
          }
        }.width('100%').height('100%').padding(32).justifyContent(FlexAlign.Center).backgroundColor('#0B0B0F')
      }

      Column({ space: 8 }) {
        Row({ space: 10 }) {
          this.roundButton($r('sys.symbol.chevron_left'), '返回', (): void => { MistStage.back(); })
          Text(this.title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(TEXT_1).layoutWeight(1).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).textShadow({ radius: 8, color: 'rgba(0,0,0,0.5)' })
          if (!this.loading && !this.failed && !this.converting) {
            if (this.hasSound) {
              if (this.soundOn) { this.roundButton($r('sys.symbol.speaker_wave_2_fill'), '关闭声音', (): void => { this.toggleSound(); }) }
              else { this.roundButton($r('sys.symbol.speaker_slash_fill'), '打开声音', (): void => { this.toggleSound(); }) }
            }
            if (this.cover) {
              this.roundButton($r('sys.symbol.arrow_down_right_and_arrow_up_left'), '完整显示', (): void => { this.cover = false; this.present(); })
            } else {
              this.roundButton($r('sys.symbol.arrow_up_left_and_arrow_down_right'), '铺满屏幕', (): void => { this.cover = true; this.present(); })
            }
            if (this.playing) {
              this.roundButton($r('sys.symbol.pause_fill'), '暂停', (): void => { this.playing = false; this.syncPlayback(); })
            } else {
              this.roundButton($r('sys.symbol.play_fill'), '播放', (): void => { this.playing = true; this.syncPlayback(); })
            }
          }
        }.width('100%')
        if (this.missing.length > 0 && !this.converting) {
          Text(`${this.tr('未还原：')}${this.missing.map((label: string): string => this.tr(label)).join(this.appLanguage === 'zh' ? '、' : ', ')}`)
            .fontSize(12).fontColor(TEXT_2).padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(14).backgroundColor(CHIP_BG).backdropBlur(20)
        }
      }
      .width('100%').alignItems(HorizontalAlign.Start).padding({ left: 16, right: 16, top: this.topRectHeight + 8 })
      .hitTestBehavior(HitTestMode.Transparent)

      if (!this.loading && !this.failed) {
        Column() {
          LiveConvertPanel({
            fileName: this.title, resourceSource: this.resourceSource, hasOwnShape: true,
            suspended: this.appInBackground || !this.pageVisible, converting: this.converting,
            capture: (): Promise<image.PixelMap | null> => this.capture(),
            begin: (options: LiveConvertOptions): Promise<LiveClipPlan | null> => this.begin(options),
            read: (_index: number, seconds: number, plan: LiveClipPlan): Promise<ArrayBuffer | null> =>
              this.engine === null ? Promise.resolve(null) : this.engine.frame(seconds, plan.width, plan.height, true),
          })
        }
        .width('100%').height('100%').justifyContent(FlexAlign.End).padding({ bottom: 20 + this.bottomRectHeight })
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%').height('100%').backgroundColor('#0B0B0F')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  /** 切换由雾化舞台负责；无法绘制雾时短暂淡入。 */
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: MistStage.pageMs() }).opacity(0)
    PageTransitionExit({ type: RouteType.None, duration: MistStage.pageMs() }).opacity(1)
  }
}

/** 把 Surface 的生命周期转成页面回调；尺寸为像素。 */
class SceneSurface extends XComponentController {
  changed: (id: string, width: number, height: number) => void = (_id: string, _w: number, _h: number): void => {};
  gone: () => void = (): void => {};

  onSurfaceChanged(surfaceId: string, rect: SurfaceRect): void {
    this.changed(surfaceId, rect.surfaceWidth, rect.surfaceHeight);
  }
  onSurfaceDestroyed(_surfaceId: string): void { this.gone(); }
}
