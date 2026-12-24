/**
 * LiquidSlider.ets — 系统 Slider 的玻璃外观（移植自 RemoteDesktop）：按住时白色滑块鼓成透镜，折射下方轨道。
 *
 * 只替换绘制与手势，取值、onChange 模式和无障碍仍由外层 Slider 负责：
 * `Slider({ … }).contentModifier(liquidSlider(color, LiquidSurface.PANEL))`
 */
import { LiquidMotion } from '../../common/LiquidMotion';
import { GLASS_FADE_MS, GlassAsk, GlassCanvas, glassColor, GlassKind, glassPill, GlassTurn, LIQUID_TOUCH_TARGET, liquidDark,
  liquidGround, LiquidSurface } from './GlassSurface';

/** 尺寸按 Liquid Glass UI 的 RangeSlider 换算：以轨道厚度（原单位 32）为基准。 */
const THICKNESS: number = 10;
const MARGIN_X: number = THICKNESS * 80 / 32;
const MARGIN_TOP: number = THICKNESS * 80 / 32;
const MARGIN_BOTTOM: number = THICKNESS * 220 / 32;
const THUMB_W: number = THICKNESS * 132 / 32;
const THUMB_H: number = THICKNESS * 68 / 32;

export class LiquidSliderModifier implements ContentModifier<SliderConfiguration> {
  color: string;
  surface: LiquidSurface;

  constructor(color: string, surface: LiquidSurface) {
    this.color = color;
    this.surface = surface;
  }

  applyContent(): WrappedBuilder<[SliderConfiguration]> { return LIQUID_SLIDER_CONTENT; }
}

export function liquidSlider(color: string, surface: LiquidSurface = LiquidSurface.APP): LiquidSliderModifier {
  return new LiquidSliderModifier(color, surface);
}

@Builder
function liquidSliderContent(config: SliderConfiguration) {
  LiquidSliderFace({
    value: config.value, min: config.min, max: config.max, step: config.step, isEnabled: config.enabled,
    color: (config.contentModifier as LiquidSliderModifier).color, surface: (config.contentModifier as LiquidSliderModifier).surface,
    onSlide: (value: number, mode: SliderChangeMode): void => { config.triggerChange(value, mode); }
  })
}

const LIQUID_SLIDER_CONTENT: WrappedBuilder<[SliderConfiguration]> = wrapBuilder(liquidSliderContent);

@Component
struct LiquidSliderFace {
  @StorageProp('currentTheme') theme: string = 'light';
  @Prop @Watch('onValue') value: number = 0;
  @Prop @Watch('onValue') min: number = 0;
  @Prop @Watch('onValue') max: number = 100;
  @Prop step: number = 1;
  @Prop isEnabled: boolean = true;
  @Prop color: string = '#007DFF';
  @Prop surface: LiquidSurface = LiquidSurface.APP;
  onSlide: (value: number, mode: SliderChangeMode) => void = (_value: number, _mode: SliderChangeMode): void => {};
  @State private length: number = 0;
  /** 当前位置，0..1。 */
  @State private shown: number = 0;
  @State private held: boolean = false;
  @State private pressX: number = 0;
  @State private glass: boolean = false;
  @State private there: boolean = false;
  private dragging: boolean = false;
  private from: number = 0;
  private readonly turn: GlassTurn = new GlassTurn((up: boolean, there: boolean): void => {
    this.glass = up;
    this.there = there;
  }, (): void => {});

  aboutToAppear(): void {
    this.shown = this.part(this.value);
    GlassTurn.warm();
  }

  aboutToDisappear(): void { this.turn.stop(); }

  private onValue(): void { if (!this.dragging) { this.shown = this.part(this.value); } }

  private part(value: number): number {
    return this.max > this.min ? Math.max(0, Math.min(1, (value - this.min) / (this.max - this.min))) : 0;
  }

  private stepped(part: number): number {
    const step: number = this.step > 0 ? this.step : 1;
    const raw: number = this.min + Math.max(0, Math.min(1, part)) * (this.max - this.min);
    const value: number = this.min + Math.round((raw - this.min) / step) * step;
    // 消除 0.1 + 0.2 一类的浮点尾数。
    return Math.min(this.max, Math.max(this.min, Math.round(value * 1e6) / 1e6));
  }

  private slide(part: number, mode: SliderChangeMode): void {
    const value: number = this.stepped(part);
    this.shown = this.part(value);
    this.onSlide(value, mode);
  }

  /** 以轨道中线为中心的胶囊。 */
  private pill(x: number, height: number, width: number): string {
    const ui: UIContext = this.getUIContext();
    return glassPill(ui.vp2px(MARGIN_X + x), ui.vp2px(MARGIN_TOP - height / 2), ui.vp2px(width), ui.vp2px(height));
  }

  private thumbX(): number { return Math.max(0, Math.min(this.length - THUMB_W, this.shown * this.length - THUMB_W / 2)); }

  private dark(): boolean { return liquidDark(this.surface, this.theme); }

  private trackColor(): string { return this.dark() ? '#4A4B52' : '#D3D3D8'; }

  private ask(held: boolean): number[] {
    const ask: GlassAsk = new GlassAsk();
    ask.canvasW = this.length + MARGIN_X * 2;
    ask.canvasH = MARGIN_TOP + MARGIN_BOTTOM;
    ask.left = MARGIN_X;
    ask.middle = MARGIN_TOP;
    ask.length = this.length;
    ask.thickness = THICKNESS;
    ask.value = this.shown;
    ask.pressed = held;
    ask.pressX = this.pressX;
    ask.track = glassColor(this.trackColor());
    ask.fill = glassColor(this.color);
    ask.ground = glassColor(liquidGround(this.surface, this.theme));
    // 静止时与普通滑块一样平。
    ask.edge = ask.knob;
    ask.dark = this.dark();
    return ask.numbers();
  }

  private letGo(): void {
    this.held = false;
    this.turn.letGo();
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      Stack({ alignContent: Alignment.Start }) {
        // 与玻璃画布同一坐标，交接时不跳动。
        if (this.length > 0) {
          Path().width(this.length + MARGIN_X * 2).height(MARGIN_TOP + MARGIN_BOTTOM).strokeWidth(0).fill(this.trackColor())
            .commands(this.pill(0, THICKNESS, this.length))
            .position({ x: -MARGIN_X, y: LIQUID_TOUCH_TARGET / 2 - MARGIN_TOP }).hitTestBehavior(HitTestMode.None)
          if (this.shown > 0) {
            Path().width(this.length + MARGIN_X * 2).height(MARGIN_TOP + MARGIN_BOTTOM).strokeWidth(0).fill(this.color)
              .commands(this.pill(0, THICKNESS, Math.max(THICKNESS, this.shown * this.length)))
              .position({ x: -MARGIN_X, y: LIQUID_TOUCH_TARGET / 2 - MARGIN_TOP }).hitTestBehavior(HitTestMode.None)
          }
          Path().width(this.length + MARGIN_X * 2).height(MARGIN_TOP + MARGIN_BOTTOM).strokeWidth(0).fill('#FFFFFF')
            .commands(this.pill(0, THUMB_H, THUMB_W))
            .position({ x: -MARGIN_X, y: LIQUID_TOUCH_TARGET / 2 - MARGIN_TOP }).translate({ x: this.thumbX() }).hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%').height('100%').visibility(this.there || this.length <= 0 ? Visibility.Hidden : Visibility.Visible)
      if (this.glass && this.length > 0) {
        // 画布尺寸固定，长度变化时换一张。
        ForEach([Math.round(this.length)], (_length: number): void => {
          GlassCanvas({ kind: GlassKind.SLIDER, from: this.ask(false), numbers: this.ask(this.held),
            onDrawn: (drawn: boolean): void => { this.turn.drawn(drawn); } })
            .width(this.length + MARGIN_X * 2).height(MARGIN_TOP + MARGIN_BOTTOM)
            .position({ x: -MARGIN_X, y: LIQUID_TOUCH_TARGET / 2 - MARGIN_TOP })
            .opacity(this.there ? 1 : 0).animation({ duration: this.there ? 0 : GLASS_FADE_MS }).hitTestBehavior(HitTestMode.None)
        }, (length: number): string => length.toString())
      }
    }
    .width('100%').height(LIQUID_TOUCH_TARGET).opacity(this.isEnabled ? 1 : 0.45)
    .accessibilityLevel('no')
    .onSizeChange((_old: SizeOptions, now: SizeOptions): void => { this.length = Number(now.width ?? 0); })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.isEnabled && this.length > 0) {
        const off: number = event.touches[0].x - this.shown * this.length;
        this.pressX = Math.max(-THUMB_W / 2, Math.min(THUMB_W / 2, off));
        this.from = this.shown;
        this.held = Math.abs(off) <= THUMB_W / 2 + 8;
        if (this.held) { this.turn.wake(); }
      }
      if ((event.type === TouchType.Up || event.type === TouchType.Cancel) && !this.dragging) { this.letGo(); }
    })
    .gesture(GestureGroup(GestureMode.Exclusive,
      PanGesture({ direction: PanDirection.Horizontal, distance: 2 })
        .onActionStart((event: GestureEvent): void => {
          if (!this.isEnabled || this.length <= 0 || event.fingerList.length === 0) { return; }
          this.dragging = true;
          this.held = true;
          this.turn.wake();
          // 从轨道上开始拖：以手指位置为起点。
          const x: number = event.fingerList[0].localX;
          if (Math.abs(x - this.from * this.length) > THUMB_W / 2 + 8) { this.from = x / this.length; }
          this.slide(this.from, SliderChangeMode.Begin);
        })
        .onActionUpdate((event: GestureEvent): void => {
          if (this.dragging) { this.slide(this.from + event.offsetX / this.length, SliderChangeMode.Moving); }
        })
        .onActionEnd((event: GestureEvent): void => {
          if (!this.dragging) { return; }
          this.dragging = false;
          this.letGo();
          this.slide(this.from + event.offsetX / this.length, SliderChangeMode.End);
        })
        .onActionCancel((): void => {
          if (!this.dragging) { return; }
          this.dragging = false;
          this.letGo();
          this.slide(this.shown, SliderChangeMode.End);
        }),
      TapGesture()
        .onAction((event: GestureEvent): void => {
          const x: number = event.fingerList.length > 0 ? event.fingerList[0].localX : -1;
          // 点在滑块上不改变取值。
          if (!this.isEnabled || x < 0 || this.length <= 0 || Math.abs(x - this.shown * this.length) <= THUMB_W / 2) { return; }
          if (this.turn.wake()) { this.turn.letGo(); }
          this.getUIContext().animateTo(LiquidMotion.spring(), (): void => { this.slide(x / this.length, SliderChangeMode.Click); });
        })))
  }
}
