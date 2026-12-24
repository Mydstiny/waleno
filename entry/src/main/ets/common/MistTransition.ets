/**
 * MistTransition.ets — 页面切换的“雾散雾聚”。
 *
 * 1. 截下当前画面，从手指点按处开始失焦化开，光在线性空间里散开，颜色保持通透。
 * 2. 整页都化开后才换页：新页面在下面完成布局、载入图片，白底和占位都不会被看到。
 * 3. 两个页面都最模糊时交融，新页面再缓缓对焦变清晰。
 *
 * 思路参考 SwiftUI 的 blurReplace（模糊、轻微缩放与溶解）和 gl-transitions 的 DefocusBlur（失焦时交叠）；着色器为自有实现。
 *
 * 雾由 libmist.so 在独立线程绘制，换页占用主线程时不会停顿。系统打开“减少动画”或无法绘制时直接换页或短淡入。
 */
import mistnapi from 'libmist.so';
import { ComponentContent, curves, router, window } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiquidMotion } from './LiquidMotion';
import { twinDuration, twinMotionScale } from './TwinClock';

const DOMAIN: number = 0x3201;
const TAG: string = 'WPE_Mist';

/** 旧页面化成雾。 */
export const MIST_GATHER_MS: number = 620;
/** 新页面从最模糊到完全清晰。 */
export const MIST_REVEAL_MS: number = 1150;
/** 标签页之间更常切换，略快。 */
export const MIST_TAB_GATHER_MS: number = 500;
export const MIST_TAB_REVEAL_MS: number = 950;
/** 无法绘制雾时的普通淡入。 */
export const MIST_FADE_MS: number = 260;
/** 新页面的图片最多等这么久，之后照常散雾，不让网络拖住切换。 */
export const MIST_ART_WAIT_MS: number = 1200;
/** 新页面刚从雾里出现时的模糊半径（vp）。 */
const VEIL_BLUR: number = 60;
/** 旧页面在对焦前段就已溶去，剩余时间只有新页面在变清晰。 */
const BLEND_SHARE: number = 0.62;
/** 画面本身是柔和的，用较小的画布绘制即可，长边不超过这个像素数。 */
const CANVAS_EDGE: number = 1280;
const POLL_MS: number = 8;
const COVER_LIMIT_MS: number = 1500;

/** 切换期间保持清晰的区域（vp，相对窗口），用于底部标签栏。 */
export interface MistKeep {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface MistPace {
  gather: number;
  reveal: number;
}

const PAGE_PACE: MistPace = { gather: MIST_GATHER_MS, reveal: MIST_REVEAL_MS };
export const MIST_TAB_PACE: MistPace = { gather: MIST_TAB_GATHER_MS, reveal: MIST_TAB_REVEAL_MS };

/** 覆盖层的显示状态；对象引用不变，只改字段。 */
@Observed
export class MistVeilState {
  shown: boolean = false;
  blur: number = 0;
}

@Component
struct MistCanvas {
  @ObjectLink veil: MistVeilState;
  onSize: (width: number, height: number) => void = (): void => {};
  private readonly controller: XComponentController = new XComponentController();
  private ready: boolean = false;
  private edge: string = '';

  private attach(width: number, height: number): void {
    const ui: UIContext = this.getUIContext();
    const wide: number = ui.vp2px(width);
    const tall: number = ui.vp2px(height);
    if (!this.ready || wide < 1 || tall < 1) { return; }
    const shrink: number = Math.min(1, CANVAS_EDGE / Math.max(wide, tall));
    const w: number = Math.round(wide * shrink);
    const h: number = Math.round(tall * shrink);
    if (this.edge === `${w}x${h}`) { return; }
    this.edge = `${w}x${h}`;
    mistnapi.mistAttach(this.controller.getXComponentSurfaceId(), w, h);
    this.onSize(width, height);
  }

  private spanX: number = 0;
  private spanY: number = 0;

  build() {
    Stack() {
      XComponent({ type: XComponentType.TEXTURE, controller: this.controller })
        .width('100%').height('100%').backgroundColor(Color.Transparent)
        .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no')
        .onLoad((): void => { this.ready = true; this.attach(this.spanX, this.spanY); })
        .onDestroy((): void => { this.ready = false; this.edge = ''; mistnapi.mistDetach(); })
    }
    .width('100%').height('100%')
    .opacity(this.veil.shown ? 1 : 0)
    .backdropBlur(this.veil.blur)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no-hide-descendants')
    .onAreaChange((_old: Area, next: Area): void => {
      this.spanX = Number(next.width);
      this.spanY = Number(next.height);
      this.attach(this.spanX, this.spanY);
    })
  }
}

class MistCanvasParams {
  veil: MistVeilState = new MistVeilState();
  onSize: (width: number, height: number) => void = (): void => {};
}

@Builder
function mistCanvas(params: MistCanvasParams) {
  // 覆盖层最外层也必须声明不参与触摸，否则会挡住整页点击。
  Column() { MistCanvas({ veil: params.veil, onSize: params.onSize }).hitTestBehavior(HitTestMode.None) }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.None).focusable(false)
}

function pause(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, ms); });
}

export class MistStage {
  private static win: window.Window | null = null;
  private static ui: UIContext | null = null;
  private static readonly veil: MistVeilState = new MistVeilState();
  private static width: number = 0;
  private static height: number = 0;
  private static fromX: number = 0.5;
  private static fromY: number = 0.5;
  private static fromAt: number = 0;
  /** 旧页面正在散开，还没有换页。 */
  private static gathering: boolean = false;
  private static turn: number = 0;
  private static waiting: number = 0;

  /** 主窗口内容加载后调用一次：舞台盖在所有路由页之上，平时完全透明。 */
  static install(win: window.Window): void {
    try {
      const ui: UIContext = win.getUIContext();
      MistStage.win = win;
      MistStage.ui = ui;
      const params: MistCanvasParams = new MistCanvasParams();
      params.veil = MistStage.veil;
      params.onSize = (width: number, height: number): void => { MistStage.width = width; MistStage.height = height; };
      ui.getOverlayManager().addComponentContent(new ComponentContent<MistCanvasParams>(ui, wrapBuilder<[MistCanvasParams]>(mistCanvas), params));
      // 雾从手指点按的位置散开。
      ui.getUIObserver().on('willClick', (event: ClickEvent): void => { MistStage.touched(event.windowX, event.windowY); });
    } catch (_error) {
      MistStage.win = null;
      hilog.warn(DOMAIN, TAG, 'stage unavailable');
    }
  }

  private static touched(x: number, y: number): void {
    if (MistStage.width <= 0 || MistStage.height <= 0) { return; }
    MistStage.fromX = Math.max(0, Math.min(1, x / MistStage.width));
    MistStage.fromY = Math.max(0, Math.min(1, y / MistStage.height));
    MistStage.fromAt = Date.now();
  }

  static usable(): boolean {
    return MistStage.win !== null && MistStage.width > 0 && !LiquidMotion.reduced();
  }

  /** 页面自身的过渡时长：雾已负责切换时为 0。 */
  static pageMs(): number { return MistStage.usable() ? 0 : LiquidMotion.duration(MIST_FADE_MS); }

  /** 新页面的画面还要等图片：在 aboutToAppear 里调用，图片显示后调用 ready。 */
  static hold(): void { MistStage.waiting = Date.now(); }
  static ready(): void { MistStage.waiting = 0; }

  static push(options: router.RouterOptions): Promise<void> {
    return MistStage.run((): Promise<void> => router.pushUrl(options));
  }

  static replace(options: router.RouterOptions): Promise<void> {
    return MistStage.run((): Promise<void> => router.replaceUrl(options));
  }

  static back(): void {
    MistStage.run((): Promise<void> => { router.back(); return Promise.resolve(); }).catch((): void => {});
  }

  /** 系统返回手势：由雾带着返回；无法绘制时交还系统处理。 */
  static backPressed(): boolean {
    if (!MistStage.usable()) { return false; }
    if (Date.now() - MistStage.fromAt > 400) { MistStage.fromX = 0; MistStage.fromY = 0.5; MistStage.fromAt = Date.now(); }
    MistStage.back();
    return true;
  }

  /** 用雾盖住一次画面变化；change 完成后画面应已是新的内容。 */
  static async run(change: () => Promise<void>, pace: MistPace = PAGE_PACE, keep: MistKeep | null = null): Promise<void> {
    // 正在散开时的重复点按不再处理，避免打开两次。
    if (MistStage.gathering) { return; }
    if (!MistStage.usable()) { await change(); return; }
    MistStage.gathering = true;
    MistStage.turn += 1;
    const turn: number = MistStage.turn;
    MistStage.waiting = 0;
    let covered: boolean = false;
    try {
      covered = await MistStage.gather(pace, keep, turn);
    } catch (_error) {
      covered = false;
    }
    try {
      await change();
    } catch (error) {
      MistStage.gathering = false;
      MistStage.leave(pace, turn);
      throw error as Error;
    }
    MistStage.gathering = false;
    if (!covered) { return; }
    // 新页面至少要完成一次布局和绘制。
    await pause(48);
    const since: number = Date.now();
    while (MistStage.waiting > 0 && Date.now() - since < MIST_ART_WAIT_MS) { await pause(POLL_MS); }
    hilog.info(DOMAIN, TAG, 'art wait %{public}d ms', Date.now() - since);
    MistStage.leave(pace, turn);
  }

  private static async gather(pace: MistPace, keep: MistKeep | null, turn: number): Promise<boolean> {
    const win: window.Window | null = MistStage.win;
    const ui: UIContext | null = MistStage.ui;
    if (win === null || ui === null) { return false; }
    const began: number = Date.now();
    const page: image.PixelMap = await win.snapshot();
    const taken: number = Date.now();
    const w: number = MistStage.width;
    const h: number = MistStage.height;
    // 没有新的点按（例如程序触发）时从画面中央散开。
    if (began - MistStage.fromAt > 1500) { MistStage.fromX = 0.5; MistStage.fromY = 0.5; }
    const params: number[] = [MistStage.fromX, MistStage.fromY, w / h, pace.gather, pace.reveal * BLEND_SHARE, twinMotionScale()];
    if (keep === null) {
      params.push(0, 0, 0, 0, 0);
    } else {
      params.push(keep.left / w, keep.top / h, (keep.left + keep.width) / w, (keep.top + keep.height) / h, keep.height / h / 2);
    }
    const started: boolean = mistnapi.mistGather(page, params);
    page.release().catch((): void => {});
    if (!started) { return false; }
    hilog.info(DOMAIN, TAG, 'snapshot %{public}d ms, upload %{public}d ms', taken - began, Date.now() - taken);
    MistStage.veil.shown = true;
    const limit: number = Date.now() + twinDuration(pace.gather) + COVER_LIMIT_MS;
    while (mistnapi.mistPhase() === 1 && Date.now() < limit && turn === MistStage.turn) { await pause(POLL_MS); }
    // 此刻画面全在雾后：新页面从模糊开始。
    MistStage.veil.blur = VEIL_BLUR;
    return true;
  }

  private static leave(pace: MistPace, turn: number): void {
    const ui: UIContext | null = MistStage.ui;
    if (ui === null || turn !== MistStage.turn) { return; }
    mistnapi.mistReveal();
    const until: number = Date.now() + twinDuration(pace.reveal);
    ui.animateTo({ duration: twinDuration(pace.reveal), curve: curves.cubicBezierCurve(0.46, 0, 0.18, 1) }, (): void => { MistStage.veil.blur = 0; });
    const watch: number = setInterval((): void => {
      if (turn !== MistStage.turn) { clearInterval(watch); return; }
      if (mistnapi.mistPhase() !== 0 || Date.now() < until) { return; }
      clearInterval(watch);
      MistStage.veil.shown = false;
      const stats: number[] = mistnapi.mistStats();
      hilog.info(DOMAIN, TAG, 'frames %{public}d avg %{public}s max %{public}s draw %{public}s', stats[0], stats[1].toFixed(2), stats[2].toFixed(2),
        stats[3].toFixed(2));
    }, 16);
  }
}
