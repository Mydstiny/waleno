/**
 * WpSegmented.ets — 统一的分段选择。选中胶囊以弹簧滑到新位置，途中变成玻璃透镜并折射经过的文字；也可按住胶囊左右拖动。
 * 玻璃来不及绘制或系统减少动画时，退回普通胶囊的拉伸滑动或直接落位。移植自 RemoteDesktop 的 SlidingSegment。
 *
 * 取值归调用方：selected 传入、onSelect 传出。点按后胶囊立即移动；调用方没有接受（selected 未变）时自动滑回。
 *
 * 用 @Prop 组件而不是多参数 @Builder：选中项变化时需要刷新（见 WpSliderRow 的同类说明）。
 */
import { ColorMetrics, curves, LengthMetrics, LengthMetricsUnit } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiquidMotion } from '../common/LiquidMotion';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { GLASS_FADE_MS, GlassAsk, GlassCanvas, glassColor, glassContrast, GlassKind, glassLaid, GlassPicture, GlassTurn,
  LIQUID_TOUCH_TARGET, liquidDark, liquidGround, LiquidSurface } from './liquid/GlassSurface';

/** 胶囊与轨道边缘、选项之间的间隙。 */
const TRACK_PADDING: number = 3;
const OPTION_GAP: number = 2;
const LABEL_PADDING: number = 4;
const LABEL_MIN_SIZE: number = 10;
const LABEL_MAX_FONT_SCALE: number = 1.3;
/** 普通胶囊张开成透镜时放大的比例（按胶囊高度）与文字放大倍数。 */
const LENS_LIFT: number = 0.2;
const LENS_MAGNIFY: number = 1.06;
/** 普通胶囊滑动时的拉伸：距离的占比，且不超过一格宽度的占比。 */
const STRETCH_OF_DISTANCE: number = 0.35;
const STRETCH_LIMIT: number = 0.4;
const LENS_TRAVEL_MS: number = 240;
const GLASS_PAD_X: number = 16;
/** 等调用方更新 selected 的时间；超过后仍未接受就滑回。 */
const REFUSED_MS: number = 360;

@Component
export struct WpSegmented {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop labels: string[] = [];
  @Prop @Watch('follow') selected: number = 0;
  /** 不可选的项（-1 表示都可选）。 */
  @Prop disabledIndex: number = -1;
  @Prop isEnabled: boolean = true;
  /** 默认用于深色编辑面板；放在跟随主题的页面上时传 APP。 */
  @Prop surface: LiquidSurface = LiquidSurface.PANEL;
  /** 中性胶囊（浅色半透明），用于不强调主题色的格式类选项。 */
  @Prop neutral: boolean = false;
  @Prop itemHeight: number = 32;
  @Prop labelSize: number = 13;
  /** 每项的完整朗读名称；缺省时朗读 labels。 */
  @Prop spokenLabels: string[] = [];
  onSelect: (index: number) => void = (_index: number): void => {};
  /** 普通胶囊所在的选项。 */
  @State private shown: number = 0;
  /** 最终要停留的选项；普通胶囊可能还没到（shown）。 */
  @State private goal: number = 0;
  @State private trackWidth: number = 0;
  @State private hoverIndex: number = -1;
  @State private pressIndex: number = -1;
  @State private stretch: number = 0;
  @State private travelling: boolean = false;
  /** 拖动时胶囊左边缘与透镜中心的位置；-1 表示没有拖动。 */
  @State private dragX: number = -1;
  @State private lensX: number = -1;
  @State private glassUp: boolean = false;
  @State private there: boolean = false;
  /** 文字已换成没有玻璃时的颜色。 */
  @State private landed: boolean = true;
  private travelTimer: number = -1;
  private refusedTimer: number = -1;
  private readonly turn: GlassTurn = new GlassTurn((up: boolean, there: boolean): void => {
    this.glassUp = up;
    this.there = there;
    if (!there) { this.landed = true; }
    if (there) { this.shown = this.goal; }
  }, (): void => { this.slidePlain(this.goal); }, (): void => { this.landed = true; });

  aboutToAppear(): void {
    this.shown = this.selected;
    this.goal = this.selected;
    GlassTurn.warm();
  }

  aboutToDisappear(): void {
    clearTimeout(this.travelTimer);
    clearTimeout(this.refusedTimer);
    this.turn.stop();
  }

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private dark(): boolean { return liquidDark(this.surface, this.currentTheme); }
  private isDisabled(index: number): boolean { return !this.isEnabled || index === this.disabledIndex; }

  /** 外部改变 selected 时胶囊同样滑过去。 */
  private follow(): void { this.slideTo(this.selected); }

  private choose(index: number): void {
    this.onSelect(index);
    clearTimeout(this.refusedTimer);
    this.refusedTimer = setTimeout((): void => { this.slideTo(this.selected); }, REFUSED_MS);
  }

  private slideTo(index: number): void {
    // 手指正拖着胶囊时，以松手位置为准。
    if (this.dragX >= 0 || this.goal === index) { return; }
    this.goal = index;
    if (index >= 0 && this.shown >= 0 && this.trackWidth > 0 && this.turn.wake()) {
      if (this.pressIndex < 0) { this.turn.letGo(); }
      if (this.there) {
        this.landed = false;
        this.shown = index;
      }
      return;
    }
    this.slidePlain(index);
  }

  /** 没有玻璃时的滑动：右移时左边缘滞后、左移时领先，胶囊沿途拉长。 */
  private slidePlain(index: number): void {
    const from: number = this.shown;
    if (from === index) { return; }
    const ui: UIContext = this.getUIContext();
    ui.animateTo(LiquidMotion.spring(LiquidMotion.springOf(index > from ? 0.4 : 0.28, 0.88)), (): void => { this.shown = index; });
    if (from < 0 || index < 0 || this.trackWidth <= 0 || LiquidMotion.reduced()) { return; }
    const reach: number = Math.min(Math.abs(index - from) * this.optionStep() * STRETCH_OF_DISTANCE, this.itemWidth() * STRETCH_LIMIT);
    ui.keyframeAnimateTo({ iterations: 1 }, [
      { duration: 110, curve: Curve.EaseOut, event: (): void => { this.stretch = reach; } },
      { duration: 260, curve: curves.cubicBezierCurve(0.22, 1, 0.36, 1), event: (): void => { this.stretch = 0; } }
    ]);
    clearTimeout(this.travelTimer);
    this.travelling = true;
    this.travelTimer = setTimeout((): void => { this.travelling = false; }, LENS_TRAVEL_MS);
  }

  private itemWidth(): number {
    const count: number = Math.max(1, this.labels.length);
    return Math.max(0, (this.trackWidth - TRACK_PADDING * 2 - (count - 1) * OPTION_GAP) / count);
  }

  private optionStep(): number { return this.itemWidth() + OPTION_GAP; }

  private pillX(): number { return this.dragX >= 0 ? this.dragX : this.shown * this.optionStep(); }

  private lensOpen(): boolean {
    return !LiquidMotion.reduced() &&
      (this.travelling || this.dragX >= 0 || (this.pressIndex >= 0 && this.pressIndex === this.shown));
  }

  private lensScale(length: number): number {
    return this.lensOpen() && length > 0 ? 1 + this.itemHeight * LENS_LIFT / length : 1;
  }

  /** 离 x 最近且可选的选项，没有则为 -1。 */
  private nearestOption(x: number): number {
    let best: number = -1;
    let gap: number = Number.MAX_VALUE;
    for (let i: number = 0; i < this.labels.length; i++) {
      const away: number = Math.abs(i * this.optionStep() + this.itemWidth() / 2 - x);
      if (!this.isDisabled(i) && away < gap) {
        best = i;
        gap = away;
      }
    }
    return best;
  }

  /** 胶囊跟随手指，经过的选项先换成选中颜色，松手才真正选择。 */
  private dragTo(fingerX: number): void {
    const near: number = this.nearestOption(fingerX);
    if (near < 0 || this.trackWidth <= 0) { return; }
    const last: number = (this.labels.length - 1) * this.optionStep();
    this.getUIContext().animateTo(LiquidMotion.spring(LiquidMotion.springOf(0.16, 0.9)), (): void => {
      this.dragX = Math.max(0, Math.min(last, fingerX - this.itemWidth() / 2));
      this.shown = near;
    });
    this.lensX = TRACK_PADDING + Math.max(0, fingerX);
  }

  private endDrag(chooses: boolean): void {
    if (this.dragX < 0) { return; }
    const target: number = chooses && this.isEnabled ? this.shown : this.selected;
    this.getUIContext().animateTo(LiquidMotion.spring(), (): void => {
      this.dragX = -1;
      this.shown = target;
    });
    this.goal = target;
    this.lensX = -1;
    this.turn.letGo();
    if (target !== this.selected) { this.choose(target); }
  }

  private touchSlack(): number { return Math.max(0, (LIQUID_TOUCH_TARGET - this.itemHeight) / 2); }

  private trackFill(): string {
    return this.surface === LiquidSurface.PANEL ? 'rgba(255,255,255,0.08)' : this.pal().surface;
  }

  private pillFill(): string {
    if (!this.neutral) { return this.pal().primary; }
    return this.dark() ? 'rgba(255,255,255,0.16)' : '#FFFFFF';
  }

  private pillInk(): string {
    if (!this.neutral) { return this.pal().onPrimary; }
    return this.surface === LiquidSurface.PANEL ? 'rgba(255,255,255,0.94)' : this.pal().text;
  }

  private otherInk(): string {
    return this.surface === LiquidSurface.PANEL ? 'rgba(255,255,255,0.64)' : this.pal().text2;
  }

  private labelColor(index: number): string {
    // 玻璃盖住的文字由玻璃自己绘制，下面保持未选中颜色。
    return this.shown === index && this.landed ? this.pillInk() : this.otherInk();
  }

  private labelScale(index: number): number {
    if (this.shown === index) { return this.lensOpen() ? LENS_MAGNIFY : 1; }
    return this.pressIndex === index && !LiquidMotion.reduced() ? 0.96 : 1;
  }

  /** 未选中项被悬停或按下时的浅底。 */
  private optionFill(index: number): string {
    if (this.shown === index || this.isDisabled(index)) { return 'rgba(0,0,0,0)'; }
    if (this.pressIndex === index) { return this.dark() ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.06)'; }
    if (this.hoverIndex === index) { return this.dark() ? 'rgba(255,255,255,0.05)' : 'rgba(0,0,0,0.03)'; }
    return 'rgba(0,0,0,0)';
  }

  private spoken(index: number): string {
    const name: string = index < this.spokenLabels.length ? this.spokenLabels[index] : this.labels[index];
    return this.tr(`${name}，${this.selected === index ? '已选中' : '点击选择'}`);
  }

  private glassPadTop(): number { return Math.round(this.itemHeight * 0.3 + 6); }
  private glassWidth(): number { return this.trackWidth + GLASS_PAD_X * 2; }
  private glassHeight(): number {
    return this.itemHeight + TRACK_PADDING * 2 + this.glassPadTop() + Math.round(this.itemHeight * 1.1 + 8);
  }

  private ask(at: number, held: boolean, lensX: number): number[] {
    const ask: GlassAsk = new GlassAsk();
    const ground: number[] = glassColor(liquidGround(this.surface, this.currentTheme));
    const track: number[] = glassLaid(glassColor(this.trackFill()), ground);
    const ink: number[] = glassLaid(glassColor(this.pillInk()), track);
    const other: number[] = glassLaid(glassColor(this.otherInk()), track);
    ask.canvasW = this.glassWidth();
    ask.canvasH = this.glassHeight();
    ask.left = GLASS_PAD_X;
    ask.middle = this.glassPadTop() + this.itemHeight / 2 + TRACK_PADDING;
    ask.length = this.trackWidth;
    ask.thickness = this.itemHeight + TRACK_PADDING * 2;
    ask.value = at;
    ask.drag = lensX;
    ask.pressed = held;
    ask.track = track;
    ask.ground = ground;
    ask.knob = glassLaid(glassColor(this.pillFill()), track);
    ask.edge = ask.knob;
    ask.ink = glassLaid(glassColor(this.pillInk()), ask.knob);
    // 透明玻璃下的文字也用选中颜色，除非它在轨道上看不清。
    ask.under = glassContrast(ink, track) >= glassContrast(other, track) ? ink : other;
    ask.dark = this.dark();
    ask.extra = TRACK_PADDING;
    ask.options = this.labels.length;
    ask.gap = OPTION_GAP;
    return ask.numbers();
  }

  /** 按实际位置把文字画成一张图，供玻璃折射。 */
  private labelPicture(): GlassPicture | null {
    try {
      const ui: UIContext = this.getUIContext();
      const w: number = Math.round(ui.vp2px(this.glassWidth()));
      const h: number = Math.round(ui.vp2px(this.glassHeight()));
      const canvas: OffscreenCanvas = new OffscreenCanvas(w, h, LengthMetricsUnit.PX);
      const ctx: OffscreenCanvasRenderingContext2D = canvas.getContext('2d', new RenderingContextSettings(true));
      const scaled = (size: number): number => Math.min(ui.fp2px(size), ui.vp2px(size) * LABEL_MAX_FONT_SCALE);
      const room: number = ui.vp2px(this.itemWidth() - LABEL_PADDING * 2);
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = '#FFFFFF';
      this.labels.forEach((label: string, index: number): void => {
        const text: string = this.tr(label);
        let size: number = Math.round(scaled(this.labelSize));
        ctx.font = `normal 500 ${size}px sans-serif`;
        const wide: number = ctx.measureText(text).width;
        if (wide > room && wide > 0) {
          size = Math.max(Math.round(scaled(LABEL_MIN_SIZE)), Math.floor(size * room / wide));
          ctx.font = `normal 500 ${size}px sans-serif`;
        }
        ctx.fillText(text, ui.vp2px(GLASS_PAD_X + TRACK_PADDING + index * this.optionStep() + this.itemWidth() / 2),
          ui.vp2px(this.glassPadTop() + TRACK_PADDING + this.itemHeight / 2), room);
      });
      const data: ImageData = ctx.getImageData(0, 0, w, h);
      return { pixels: data.data.buffer.slice(0) as ArrayBuffer, width: data.width, height: data.height };
    } catch (_error) {
      hilog.warn(0x0000, 'WpSegmented', '分段文字图生成失败，改用普通滑动');
      return null;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      if (this.trackWidth > 0) {
        // 整组一帧内隐藏或恢复，不受内部动画影响。
        Row() {
          Column()
            .backgroundColor(this.pillFill())
            .opacity(this.shown >= 0 && this.shown < this.labels.length ? 1 : 0)
            .border({ width: 0.5, color: this.lensOpen() ? 'rgba(255,255,255,0.55)' : 'rgba(255,255,255,0)' })
            .scale({ x: this.lensScale(this.itemWidth()), y: this.lensScale(this.itemHeight) })
            .animation(LiquidMotion.spring())
            // 位置和宽度只由 slideTo / dragTo 驱动，轨道宽度变化时直接到位。
            .width(this.itemWidth() + this.stretch).height(this.itemHeight).borderRadius(this.itemHeight / 2)
            .translate({ x: this.pillX() })
        }
        .visibility(this.there ? Visibility.Hidden : Visibility.Visible)
      }
      Row({ space: OPTION_GAP }) {
        ForEach(this.labels, (label: string, index: number): void => {
          Text(this.tr(label))
            .fontSize(this.labelSize).maxFontSize(this.labelSize).minFontSize(LABEL_MIN_SIZE)
            .maxFontScale(LABEL_MAX_FONT_SCALE).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontWeight(this.shown === index ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.labelColor(index))
            .textAlign(TextAlign.Center).layoutWeight(1).height(this.itemHeight)
            .padding({ left: LABEL_PADDING, right: LABEL_PADDING }).borderRadius(this.itemHeight / 2)
            .backgroundColor(this.optionFill(index))
            .scale({ x: this.labelScale(index), y: this.labelScale(index) })
            .opacity(index === this.disabledIndex ? 0.4 : 1)
            .animation(LiquidMotion.ease(LiquidMotion.quick))
            .responseRegion({ x: 0, y: -this.touchSlack(), width: '100%', height: this.itemHeight + this.touchSlack() * 2 })
            .enabled(!this.isDisabled(index))
            .focusable(!this.isDisabled(index))
            .focusBox({
              margin: LengthMetrics.vp(1),
              strokeColor: ColorMetrics.resourceColor(this.pal().primary),
              strokeWidth: LengthMetrics.vp(2)
            })
            .accessibilityText(this.spoken(index))
            .accessibilityRole(AccessibilityRoleType.RADIO)
            .accessibilityChecked(this.selected === index)
            .onHover((isHover: boolean): void => {
              if (isHover) { this.hoverIndex = index; } else if (this.hoverIndex === index) { this.hoverIndex = -1; }
            })
            .onTouch((event: TouchEvent): void => {
              if (event.type === TouchType.Down && !this.isDisabled(index)) {
                this.pressIndex = index;
                if (this.shown >= 0 && this.trackWidth > 0) { this.turn.wake(); }
              }
              if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                this.pressIndex = -1;
                if (this.dragX < 0) { this.turn.letGo(); }
              }
            })
            .onClick((): void => {
              if (this.isDisabled(index) || (this.selected === index && this.goal === index)) { return; }
              this.slideTo(index);
              this.choose(index);
            })
        }, (label: string, index: number): string => `${index}:${label}`)
      }
      .width('100%')
      .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 6 })
        .onActionStart((event: GestureEvent): void => {
          // 触控板双指滚动没有手指信息，留给页面滚动。
          if (this.isEnabled && event.fingerList.length > 0 && this.labels.length > 1) { this.dragTo(event.fingerList[0].localX); }
        })
        .onActionUpdate((event: GestureEvent): void => {
          if (this.dragX >= 0 && event.fingerList.length > 0) { this.dragTo(event.fingerList[0].localX); }
        })
        .onActionEnd((): void => { this.endDrag(true); })
        .onActionCancel((): void => { this.endDrag(false); }))
      if (this.glassUp && this.trackWidth > 0) {
        // 画布尺寸固定、文字只画一次；宽度或选项变化时换一张。
        ForEach([`${Math.round(this.trackWidth)}|${this.labels.join('|')}`], (_key: string): void => {
          GlassCanvas({
            kind: GlassKind.TABS,
            from: this.ask(this.shown, false, -1),
            numbers: this.ask(this.goal, this.pressIndex >= 0 && this.pressIndex === this.goal, this.lensX),
            makeLabels: (): GlassPicture | null => this.labelPicture(),
            onDrawn: (drawn: boolean): void => { this.turn.drawn(drawn); }
          })
            .width(this.glassWidth()).height(this.glassHeight())
            .position({ x: -GLASS_PAD_X - TRACK_PADDING, y: -this.glassPadTop() - TRACK_PADDING })
            .opacity(this.there ? 1 : 0).animation({ duration: this.there ? 0 : GLASS_FADE_MS }).hitTestBehavior(HitTestMode.None)
        }, (key: string): string => key)
      }
    }
    .width('100%').height(this.itemHeight + TRACK_PADDING * 2).padding(TRACK_PADDING)
    .borderRadius(this.itemHeight / 2 + TRACK_PADDING)
    .backgroundColor(this.trackFill())
    .opacity(this.isEnabled ? 1 : 0.5)
    .onAreaChange((_old: Area, next: Area): void => {
      const width: number = Number(next.width);
      if (Number.isFinite(width) && Math.abs(width - this.trackWidth) > 0.5) { this.trackWidth = width; }
    })
  }
}
