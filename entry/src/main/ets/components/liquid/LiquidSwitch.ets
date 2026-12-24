/**
 * LiquidSwitch.ets — 系统 Toggle（开关）的玻璃外观（移植自 RemoteDesktop）：按住和滑过时旋钮变成透明玻璃，落定后恢复白色；
 * 可点按、拖动或轻扫。取值、onChange、可用状态和无障碍仍由外层 Toggle 负责：
 * `Toggle({ type: ToggleType.Switch, isOn }).contentModifier(liquidSwitch(color))`
 */
import { LiquidMotion } from '../../common/LiquidMotion';
import { GlassAsk, GlassCanvas, glassColor, GlassKind, glassPill, GlassTurn, LIQUID_TOUCH_TARGET, liquidDark, liquidGround,
  LiquidSurface } from './GlassSurface';

/** 尺寸取自 Liquid Glass UI 的 Switch：轨道 137 x 60、旋钮 81 x 51，以及画布四周的余量。 */
const UNITS_H: number = 60;
const TRACK_HEIGHT: number = 22;
const UNIT: number = TRACK_HEIGHT / UNITS_H;
const TRACK_WIDTH: number = 137 * UNIT;
const KNOB_WIDTH: number = 81 * UNIT;
const KNOB_HEIGHT: number = 51 * UNIT;
const KNOB_INSET: number = (TRACK_HEIGHT - KNOB_HEIGHT) / 2;
const TRAVEL: number = TRACK_WIDTH - KNOB_WIDTH - KNOB_INSET * 2;
const MARGIN_X: number = 60 * UNIT;
const MARGIN_TOP: number = 50 * UNIT;
const CANVAS_W: number = TRACK_WIDTH + MARGIN_X * 2;
const CANVAS_H: number = TRACK_HEIGHT + MARGIN_TOP + 130 * UNIT;
/** 松手时仍快于此速度（vp/ms）按轻扫方向切换。 */
const FLICK_SPEED: number = 0.11;
const FLICK_MS: number = 80;

const OFF_COLOR: string = 'rgba(120,120,128,0.28)';

export class LiquidSwitchModifier implements ContentModifier<ToggleConfiguration> {
  onColor: string;
  surface: LiquidSurface;

  constructor(onColor: string, surface: LiquidSurface) {
    this.onColor = onColor;
    this.surface = surface;
  }

  applyContent(): WrappedBuilder<[ToggleConfiguration]> {
    return LIQUID_SWITCH_CONTENT;
  }
}

export function liquidSwitch(onColor: string, surface: LiquidSurface = LiquidSurface.APP): LiquidSwitchModifier {
  return new LiquidSwitchModifier(onColor, surface);
}

@Builder
function liquidSwitchContent(config: ToggleConfiguration) {
  LiquidSwitchFace({
    isOn: config.isOn,
    isEnabled: config.enabled,
    onColor: (config.contentModifier as LiquidSwitchModifier).onColor,
    surface: (config.contentModifier as LiquidSwitchModifier).surface,
    onFlip: (value: boolean): void => { config.triggerChange(value); }
  })
}

/** 所有开关共用一个构建器：每次新建会让 ArkUI 重建旋钮而不是移动它。 */
const LIQUID_SWITCH_CONTENT: WrappedBuilder<[ToggleConfiguration]> = wrapBuilder(liquidSwitchContent);

@Component
struct LiquidSwitchFace {
  @StorageProp('currentTheme') theme: string = 'light';
  @Prop @Watch('cross') isOn: boolean = false;
  @Prop isEnabled: boolean = true;
  @Prop onColor: string = '#007DFF';
  @Prop surface: LiquidSurface = LiquidSurface.APP;
  onFlip: (value: boolean) => void = (_value: boolean): void => {};
  /** 普通旋钮显示的状态：玻璃出场前可能暂时落后于 isOn。 */
  @State private shown: boolean = false;
  @State private held: boolean = false;
  @State private pressX: number = 0;
  @State private drag: number = -1;
  @State private glass: boolean = false;
  @State private there: boolean = false;
  private from: number = 0;
  private trail: number[] = [];
  private times: number[] = [];
  private readonly turn: GlassTurn = new GlassTurn((up: boolean, there: boolean): void => {
    this.glass = up;
    this.there = there;
    if (there || !up) { this.shown = this.isOn; }
  }, (): void => { this.shown = this.isOn; });

  aboutToAppear(): void {
    this.shown = this.isOn;
    GlassTurn.warm();
  }

  aboutToDisappear(): void { this.turn.stop(); }

  private cross(): void {
    if (this.turn.wake()) {
      if (!this.held) { this.turn.letGo(); }
      if (!this.there) { return; }
    }
    this.shown = this.isOn;
  }

  private ask(on: boolean, held: boolean, drag: number): number[] {
    const ask: GlassAsk = new GlassAsk();
    ask.canvasW = CANVAS_W;
    ask.canvasH = CANVAS_H;
    ask.left = MARGIN_X;
    ask.middle = MARGIN_TOP + TRACK_HEIGHT / 2;
    ask.length = TRACK_WIDTH;
    ask.thickness = TRACK_HEIGHT;
    ask.value = on ? 1 : 0;
    ask.drag = drag;
    ask.pressed = held;
    ask.pressX = this.pressX;
    ask.track = glassColor(OFF_COLOR);
    ask.fill = glassColor(this.onColor);
    ask.ground = glassColor(liquidGround(this.surface, this.theme));
    ask.knob = glassColor('#FFFFFF');
    // 静止时与普通旋钮一样平。
    ask.edge = ask.knob;
    ask.dark = liquidDark(this.surface, this.theme);
    return ask.numbers();
  }

  private pill(x: number, y: number, w: number, h: number): string {
    const ui: UIContext = this.getUIContext();
    return glassPill(ui.vp2px(x), ui.vp2px(y), ui.vp2px(w), ui.vp2px(h));
  }

  private hold(x: number): void {
    if (!this.isEnabled) { return; }
    this.pressX = x - KNOB_INSET - KNOB_WIDTH / 2 - (this.isOn ? TRAVEL : 0);
    this.held = true;
    this.turn.wake();
  }

  private letGo(): void {
    if (!this.held) { return; }
    this.held = false;
    this.turn.letGo();
  }

  /** 拖动后松手：落到较近的一端，或顺着轻扫方向。 */
  private drop(): void {
    if (this.drag < 0) { return; }
    const last: number = this.times.length - 1;
    const span: number = last > 0 ? this.times[last] - this.times[0] : 0;
    const speed: number = span > 0 && span <= FLICK_MS * 2 ? (this.trail[last] - this.trail[0]) / span : 0;
    const next: boolean = Math.abs(speed) >= FLICK_SPEED ? speed > 0 : this.drag > 0.5;
    this.drag = -1;
    this.letGo();
    if (next !== this.isOn) { this.onFlip(next); }
  }

  build() {
    Row() {
      Stack({ alignContent: Alignment.Start }) {
        Stack({ alignContent: Alignment.Start }) {
          // 与玻璃画布同一坐标，交接时不跳动。
          Path().width(CANVAS_W).height(CANVAS_H).strokeWidth(0).fill(this.shown ? this.onColor : OFF_COLOR)
            .commands(this.pill(MARGIN_X, MARGIN_TOP, TRACK_WIDTH, TRACK_HEIGHT)).position({ x: -MARGIN_X, y: -MARGIN_TOP })
            .animation(LiquidMotion.ease(LiquidMotion.quick))
          Path().width(CANVAS_W).height(CANVAS_H).strokeWidth(0).fill('#FFFFFF')
            .commands(this.pill(MARGIN_X + KNOB_INSET, MARGIN_TOP + KNOB_INSET, KNOB_WIDTH, KNOB_HEIGHT))
            .position({ x: -MARGIN_X, y: -MARGIN_TOP }).translate({ x: this.shown ? TRAVEL : 0 })
            .animation(LiquidMotion.spring())
        }
        .width(TRACK_WIDTH).height(TRACK_HEIGHT).hitTestBehavior(HitTestMode.None)
        // 整组一帧内隐藏或恢复，不受内部动画影响。
        .visibility(this.there ? Visibility.Hidden : Visibility.Visible)
        if (this.glass) {
          GlassCanvas({ kind: GlassKind.SWITCH, from: this.ask(this.shown, false, -1), numbers: this.ask(this.isOn, this.held, this.drag),
            onDrawn: (drawn: boolean): void => { this.turn.drawn(drawn); } })
            .width(CANVAS_W).height(CANVAS_H).position({ x: -MARGIN_X, y: -MARGIN_TOP })
            .opacity(this.there ? 1 : 0).hitTestBehavior(HitTestMode.None)
        }
      }
      .width(TRACK_WIDTH).height(TRACK_HEIGHT)
    }
    .justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
    .constraintSize({ minWidth: TRACK_WIDTH, minHeight: TRACK_HEIGHT })
    // 由外层 Toggle 朗读；热区补足 44 vp 高。
    .accessibilityLevel('no')
    .responseRegion({ x: 0, y: -(LIQUID_TOUCH_TARGET - TRACK_HEIGHT) / 2, width: '100%', height: LIQUID_TOUCH_TARGET })
    .opacity(this.isEnabled ? 1 : 0.6)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) { this.hold(event.touches[0].x); }
      if ((event.type === TouchType.Up || event.type === TouchType.Cancel) && this.drag < 0) { this.letGo(); }
    })
    .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 3 })
      .onActionStart((event: GestureEvent): void => {
        // 触控板双指滚动没有手指信息，不当作拖动。
        if (!this.isEnabled || event.fingerList.length === 0) { return; }
        this.from = this.isOn ? 1 : 0;
        this.drag = this.from;
        this.trail = [];
        this.times = [];
      })
      .onActionUpdate((event: GestureEvent): void => {
        if (this.drag < 0) { return; }
        this.drag = Math.max(0, Math.min(1, this.from + event.offsetX / TRAVEL));
        const now: number = Date.now();
        this.trail.push(event.offsetX);
        this.times.push(now);
        while (this.times.length > 2 && now - this.times[0] > FLICK_MS) { this.trail.shift(); this.times.shift(); }
      })
      .onActionEnd((): void => { this.drop(); })
      .onActionCancel((): void => {
        this.drag = -1;
        this.letGo();
      }))
    .onClick((): void => { if (this.isEnabled) { this.onFlip(!this.isOn); } })
  }
}
