/**
 * GlassSurface.ets — 玻璃控件的画布、颜色换算和出场时机（移植自 RemoteDesktop）。
 *
 * 静止时控件只是普通组件；被按住或切换时才挂上 XComponent，由 libglasscontrol.so 绘制，落定后卸下。
 */
import glassnapi from 'libglasscontrol.so';
import { LiquidMotion } from '../../common/LiquidMotion';

/** 触控热区的最小边长。 */
export const LIQUID_TOUCH_TARGET: number = 44;

/** 控件所在的表面：跟随应用主题的页面，或始终深色的编辑面板。 */
export enum LiquidSurface {
  APP = 0,
  PANEL = 1
}

export function liquidDark(surface: LiquidSurface, theme: string): boolean {
  return surface === LiquidSurface.PANEL || theme === 'dark';
}

/** 控件背后的大致底色：玻璃边缘会折射出它。 */
export function liquidGround(surface: LiquidSurface, theme: string): string {
  if (surface === LiquidSurface.PANEL) { return '#1C1C22'; }
  return theme === 'dark' ? '#1C1C1E' : '#FFFFFF';
}

/** 把 '#RGB'、'#RRGGBB'、'#AARRGGBB'、'rgb(a)(…)' 解析为 0..1 的红绿蓝与不透明度；无法解析时为灰色。 */
export function glassColor(text: string): number[] {
  const hex: string = /^#([0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$/.exec(text)?.[1] ?? '';
  if (hex.length > 0) {
    const six: string = hex.length === 3 ? Array.from(hex).map((c: string): string => c + c).join('') : hex.slice(-6);
    const n: number = parseInt(six, 16);
    return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255, hex.length === 8 ? parseInt(hex.slice(0, 2), 16) / 255 : 1];
  }
  const parts: number[] = (/^rgba?\(([^)]*)\)$/.exec(text.trim())?.[1] ?? '').split(',').map((one: string): number => parseFloat(one));
  return parts.length >= 3 && parts.every((one: number): boolean => Number.isFinite(one)) ?
    [parts[0] / 255, parts[1] / 255, parts[2] / 255, parts.length > 3 ? parts[3] : 1] : [0.5, 0.5, 0.5, 1];
}

/** 把 over 叠在不透明的 under 上。 */
export function glassLaid(over: number[], under: number[]): number[] {
  return [0, 1, 2].map((i: number): number => over[i] * over[3] + under[i] * (1 - over[3])).concat([1]);
}

/** 两个不透明颜色的对比度，1..21。 */
export function glassContrast(a: number[], b: number[]): number {
  const light = (c: number[]): number => {
    const l: number[] = c.slice(0, 3).map((v: number): number => v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4));
    return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2];
  };
  const one: number = light(a);
  const two: number = light(b);
  return (Math.max(one, two) + 0.05) / (Math.min(one, two) + 0.05);
}

/** 数值与 cpp/glasscontrol/glass_control.h 的 Kind 一致。 */
export enum GlassKind {
  SLIDER = 0,
  SWITCH = 1,
  CHECKBOX = 2,
  TABS = 3
}

export interface GlassPicture {
  pixels: ArrayBuffer;
  width: number;
  height: number;
}

/** 玻璃控件的目标状态，顺序与 cpp/glasscontrol/glass_control.h 的 Param 一致；长度单位 vp。 */
export class GlassAsk {
  canvasW: number = 0;
  canvasH: number = 0;
  left: number = 0;
  middle: number = 0;
  length: number = 0;
  thickness: number = 0;
  value: number = 0;
  drag: number = -1;
  pressed: boolean = false;
  pressX: number = 0;
  track: number[] = glassColor('#C6C5C9');
  fill: number[] = glassColor('#0A6CFF');
  ground: number[] = glassColor('#FFFFFF');
  knob: number[] = glassColor('#FFFFFF');
  edge: number[] = glassColor('#E9EBEF');
  ink: number[] = glassColor('#1D1D1F');
  under: number[] = glassColor('#1D1D1F');
  dark: boolean = false;
  extra: number = 0;
  options: number = 0;
  gap: number = 0;

  numbers(): number[] {
    const rgb = (c: number[]): number[] => c.slice(0, 3);
    return [this.canvasW, this.canvasH, this.left, this.middle, this.length, this.thickness, this.value, this.drag,
      this.pressed ? 1 : 0, this.pressX, 0]
      .concat(this.track, rgb(this.fill), rgb(this.ground), rgb(this.knob), rgb(this.edge), rgb(this.ink), rgb(this.under),
        [this.dark ? 1 : 0, LiquidMotion.reduced() ? 1 : 0, this.extra, this.options, this.gap]);
  }
}

/** 超过这个时间画布还没画出来，就按普通动画走。 */
const COME_MS: number = 320;
/** 松手后多久认为已落定、光已熄灭。 */
const REST_MS: number = 1100;
/** 比落定更早的到位时刻：被盖住的文字可以换成最终颜色。 */
const LANDED_MS: number = 700;
/** 普通控件先恢复显示，画布再淡出并卸下。 */
export const GLASS_FADE_MS: number = 140;
const LEAVE_MS: number = 220;
const MISSES: number = 6;

/** 管理一个控件何时换上玻璃：从被触摸或改变开始，到落定为止。静止的控件没有额外开销。 */
export class GlassTurn {
  private static misses: number = 0;
  private static warmed: boolean = false;
  private up: boolean = false;
  private leaving: boolean = false;
  private coming: number = -1;
  private resting: number = -1;
  private readonly show: (up: boolean, there: boolean) => void;
  private readonly late: () => void;
  private readonly landed: () => void;
  private landing: number = -1;

  /** show：画布是否挂载、是否已画出；late：没有及时画出；landed：已到位，稍后卸下。 */
  constructor(show: (up: boolean, there: boolean) => void, late: () => void, landed: () => void = (): void => {}) {
    this.show = show;
    this.late = late;
    this.landed = landed;
  }

  /** 第一个控件出现时就在后台编译着色器。 */
  static warm(): void {
    if (GlassTurn.warmed || LiquidMotion.reduced()) { return; }
    GlassTurn.warmed = true;
    glassnapi.glassWarm();
  }

  /** 被触摸或即将移动；返回 false 表示这次不用玻璃。 */
  wake(): boolean {
    if (LiquidMotion.reduced() || GlassTurn.misses >= MISSES) { return false; }
    this.rest(false);
    if (!this.up) {
      this.up = true;
      this.show(true, false);
      this.coming = setTimeout((): void => { this.miss(); }, COME_MS);
    } else if (this.leaving) {
      this.show(true, true);
    }
    this.leaving = false;
    return true;
  }

  /** 画布已画出，或无法绘制。 */
  drawn(well: boolean): void {
    if (this.coming !== -1) { clearTimeout(this.coming); this.coming = -1; }
    if (!this.up) { return; }
    if (!well) { this.miss(); return; }
    GlassTurn.misses = 0;
    this.show(true, true);
  }

  /** 已松手。 */
  letGo(): void { this.rest(true); }

  stop(): void {
    this.rest(false);
    if (this.coming !== -1) { clearTimeout(this.coming); this.coming = -1; }
    this.up = false;
    this.leaving = false;
  }

  private rest(soon: boolean): void {
    if (this.resting !== -1) { clearTimeout(this.resting); this.resting = -1; }
    if (this.landing !== -1) { clearTimeout(this.landing); this.landing = -1; }
    if (!soon || !this.up) { return; }
    this.landing = setTimeout((): void => {
      this.landing = -1;
      this.landed();
    }, LANDED_MS);
    this.resting = setTimeout((): void => {
      // 先恢复普通控件，等它上屏后再卸画布，避免出现空白帧。
      this.leaving = true;
      this.show(true, false);
      this.resting = setTimeout((): void => {
        this.resting = -1;
        this.stop();
        this.show(false, false);
      }, LEAVE_MS);
    }, REST_MS);
  }

  private miss(): void {
    GlassTurn.misses++;
    this.stop();
    this.show(false, false);
    this.late();
  }
}

/** 玻璃画布：只负责显示，触摸由外层控件处理；挂载期间尺寸不变。 */
@Component
export struct GlassCanvas {
  kind: GlassKind = GlassKind.SLIDER;
  /** 起始状态，随后运动到 numbers。 */
  from: number[] = [];
  @Prop @Watch('push') numbers: number[] = [];
  makeLabels: () => GlassPicture | null = (): GlassPicture | null => null;
  onDrawn: (drawn: boolean) => void = (_drawn: boolean): void => {};
  private glassId: number = 0;
  private timer: number = -1;
  private readonly controller: XComponentController = new XComponentController();

  aboutToDisappear(): void { this.stop(); }

  /** 被观察的数组原生侧读不了，复制成普通数组。 */
  private plain(list: number[]): number[] {
    const out: number[] = [];
    for (const one of list) { out.push(one); }
    return out;
  }

  private start(): void {
    const ui: UIContext = this.getUIContext();
    if (this.glassId !== 0 || this.from.length < 2) { return; }
    this.glassId = glassnapi.glassCreate(this.controller.getXComponentSurfaceId(), this.kind, Math.round(ui.vp2px(this.from[0])),
      Math.round(ui.vp2px(this.from[1])), this.plain(this.from));
    if (this.glassId === 0) { this.onDrawn(false); return; }
    if (this.kind === GlassKind.TABS) {
      const picture: GlassPicture | null = this.makeLabels();
      if (picture === null) { this.onDrawn(false); return; }
      glassnapi.glassLabels(this.glassId, picture.pixels, picture.width, picture.height);
    }
    this.push();
    this.timer = setInterval((): void => {
      if (!glassnapi.glassDrawn(this.glassId)) { return; }
      clearInterval(this.timer);
      this.timer = -1;
      this.onDrawn(true);
    }, 8);
  }

  private stop(): void {
    if (this.timer !== -1) { clearInterval(this.timer); this.timer = -1; }
    if (this.glassId !== 0) { glassnapi.glassDestroy(this.glassId); this.glassId = 0; }
  }

  private push(): void {
    if (this.glassId !== 0) { glassnapi.glassSet(this.glassId, this.plain(this.numbers)); }
  }

  build() {
    XComponent({ type: XComponentType.TEXTURE, controller: this.controller })
      .width('100%').height('100%')
      .backgroundColor(Color.Transparent).hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no')
      .onLoad((): void => { this.start(); })
      .onDestroy((): void => { this.stop(); })
  }
}

/** 与玻璃轮廓一致的胶囊路径（系统圆角略方），单位 px，用于 Path。 */
export function glassPill(x: number, y: number, width: number, height: number): string {
  const r: number = height / 2;
  const end: number = x + Math.max(width, height);
  const f = (n: number): string => n.toFixed(2);
  return `M${f(x + r)} ${f(y)} L${f(end - r)} ${f(y)} A${f(r)} ${f(r)} 0 0 1 ${f(end - r)} ${f(y + height)} L${f(x + r)} ${f(y + height)} A${f(r)} ${f(r)} 0 0 1 ${f(x + r)} ${f(y)} Z`;
}
