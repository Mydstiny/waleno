/**
 * TrimTimeline.ets — 胶片时间轴：拖两端裁切，拖中间平移整段，两侧按钮逐 0.1 秒微调。
 *
 * 取值归调用方：startMs / endMs 传入，拖动时回调新值；上限与版本限制由调用方收紧。
 */
import { image } from '@kit.ImageKit';
import { translateAppText } from '../common/AppI18n';
import { Palette, paletteFor } from '../common/Theme';
import { fetchFramesAt, VideoInfo } from '../services/VideoThumbnailService';

const TRACK_HEIGHT: number = 60;
const GRIP_WIDTH: number = 16;
/** 手指离两端多近算抓住裁切柄。 */
const GRIP_REACH: number = 26;
const TILE_WIDTH: number = 46;
const TILE_LIMIT: number = 24;
const NUDGE_MS: number = 100;
const TEXT_1: string = 'rgba(255,255,255,0.94)';
const TEXT_2: string = 'rgba(255,255,255,0.64)';
const CHIP_BG: string = 'rgba(255,255,255,0.08)';

type Grab = 'none' | 'start' | 'end' | 'body';

@Component
export struct TrimTimeline {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop @Watch('reload') sourcePath: string = '';
  /** 动图没有逐帧缩略图时，用原图平铺。 */
  @Prop isVideo: boolean = true;
  @Prop @Watch('reload') durationMs: number = 0;
  @Prop sourceW: number = 0;
  @Prop sourceH: number = 0;
  @Prop startMs: number = 0;
  @Prop endMs: number = 0;
  @Prop headMs: number = 0;
  @Prop playing: boolean = false;
  @Prop isEnabled: boolean = true;
  onStart: (ms: number) => void = (_ms: number): void => {};
  onEnd: (ms: number) => void = (_ms: number): void => {};
  onShift: (startMs: number) => void = (_ms: number): void => {};
  onTogglePlay: () => void = (): void => {};
  @State private tiles: (image.PixelMap | null)[] = [];
  @State private trackWidth: number = 0;
  @State private grab: Grab = 'none';
  private grabX: number = 0;
  private grabStart: number = 0;
  private loadId: number = 0;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor('dark', this.accentColor); }

  aboutToAppear(): void { this.reload(); }
  aboutToDisappear(): void {
    this.loadId += 1;
    this.release(this.tiles);
    this.tiles = [];
  }

  private release(maps: (image.PixelMap | null)[]): void {
    maps.forEach((map: image.PixelMap | null): void => { map?.release().catch((): void => {}); });
  }

  private async reload(): Promise<void> {
    const id: number = ++this.loadId;
    if (!this.isVideo || this.durationMs <= 0 || this.trackWidth <= 0 || this.sourcePath.length === 0) { return; }
    const count: number = Math.max(4, Math.min(TILE_LIMIT, Math.ceil(this.trackWidth / TILE_WIDTH)));
    const times: number[] = [];
    for (let i: number = 0; i < count; i++) { times.push((i + 0.5) * this.durationMs / count); }
    const info: VideoInfo = new VideoInfo();
    info.width = this.sourceW;
    info.height = this.sourceH;
    const maps: (image.PixelMap | null)[] = await fetchFramesAt(this.sourcePath, times, 200, info, false, (): boolean => id !== this.loadId);
    if (id !== this.loadId) { this.release(maps); return; }
    const old: (image.PixelMap | null)[] = this.tiles;
    this.tiles = maps;
    this.release(old);
  }

  private x(ms: number): number {
    return this.durationMs > 0 ? Math.max(0, Math.min(1, ms / this.durationMs)) * this.trackWidth : 0;
  }

  private clock(ms: number): string {
    const total: number = Math.max(0, Math.round(ms / 100)) / 10;
    const minutes: number = Math.floor(total / 60);
    const seconds: number = total - minutes * 60;
    return `${minutes}:${seconds < 10 ? '0' : ''}${seconds.toFixed(1)}`;
  }

  private beginDrag(x: number): void {
    if (!this.isEnabled || this.durationMs <= 0) { this.grab = 'none'; return; }
    const left: number = Math.abs(x - this.x(this.startMs));
    const right: number = Math.abs(x - this.x(this.endMs));
    if (Math.min(left, right) <= GRIP_REACH) {
      // 选区很窄时按手指在哪一侧决定抓哪个柄。
      this.grab = left === right ? 'end' : left < right ? 'start' : 'end';
    } else {
      this.grab = x > this.x(this.startMs) && x < this.x(this.endMs) ? 'body' : 'none';
    }
    this.grabX = x;
    this.grabStart = this.grab === 'end' ? this.endMs : this.startMs;
  }

  private drag(x: number): void {
    if (this.grab === 'none' || this.trackWidth <= 0) { return; }
    const value: number = this.grabStart + (x - this.grabX) / this.trackWidth * this.durationMs;
    if (this.grab === 'start') { this.onStart(Math.max(0, Math.min(this.endMs - NUDGE_MS, value))); }
    else if (this.grab === 'end') { this.onEnd(value); }
    else { this.onShift(value); }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        if (this.isVideo) {
          Button() {
            SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill')).fontSize(18).fontColor([TEXT_1])
          }
          .type(ButtonType.Circle).width(44).height(44).backgroundColor(CHIP_BG)
          .accessibilityText(this.tr(this.playing ? '暂停' : '播放'))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 }).onClick((): void => { this.onTogglePlay(); })
        }
        Stack({ alignContent: Alignment.TopStart }) {
          Row() {
            if (this.isVideo) {
              ForEach(this.tiles, (map: image.PixelMap | null) => {
                Image(map ?? undefined).objectFit(ImageFit.Cover).height('100%').layoutWeight(1).draggable(false)
              }, (_map: image.PixelMap | null, index: number): string => `${this.loadId}_${index}`)
            } else {
              Image(`file://${this.sourcePath}`).objectFit(ImageFit.Cover).height('100%').width('100%').draggable(false)
            }
          }
          .width('100%').height('100%').borderRadius(12).clip(true).backgroundColor(CHIP_BG)
          Column().height('100%').width(this.x(this.startMs)).backgroundColor('rgba(8,8,12,0.68)').borderRadius({ topLeft: 12, bottomLeft: 12 })
          Column().height('100%').width(Math.max(0, this.trackWidth - this.x(this.endMs))).position({ x: this.x(this.endMs) })
            .backgroundColor('rgba(8,8,12,0.68)').borderRadius({ topRight: 12, bottomRight: 12 })
          if (this.isVideo && this.headMs > this.startMs && this.headMs < this.endMs && this.grab === 'none') {
            Column().width(2).height('100%').borderRadius(1).backgroundColor('#FFFFFF').shadow({ radius: 4, color: 'rgba(0,0,0,0.5)' })
              .position({ x: this.x(this.headMs) - 1 })
          }
          // 选区边框与两端裁切柄；选区极窄时仍保持两个柄可见。
          Row() {
            this.grip()
            Blank()
            this.grip()
          }
          .width(Math.max(GRIP_WIDTH * 2, this.x(this.endMs) - this.x(this.startMs))).height('100%')
          .position({ x: Math.max(0, Math.min(this.trackWidth - GRIP_WIDTH * 2, this.x(this.startMs))) })
          .border({ width: 2.5, color: this.pal().primary }).borderRadius(12).clip(true)
        }
        .layoutWeight(1).height(TRACK_HEIGHT)
        .opacity(this.isEnabled ? 1 : 0.5)
        .onAreaChange((_old: Area, next: Area): void => {
          const width: number = Number(next.width);
          if (Math.abs(width - this.trackWidth) > 1) { this.trackWidth = width; this.reload(); }
        })
        .gesture(PanGesture({ distance: 2, direction: PanDirection.Horizontal })
          .onActionStart((event: GestureEvent): void => { this.beginDrag(event.fingerList[0].localX - event.offsetX); this.drag(event.fingerList[0].localX); })
          .onActionUpdate((event: GestureEvent): void => { this.drag(event.fingerList[0].localX); })
          .onActionEnd((): void => { this.grab = 'none'; })
          .onActionCancel((): void => { this.grab = 'none'; }))
        .accessibilityText(`${this.tr('片段')} ${this.clock(this.startMs)} – ${this.clock(this.endMs)}`)
      }.width('100%')
      Row() {
        TrimEdge({ title: '起点', value: this.clock(this.startMs), isEnabled: this.isEnabled,
          onNudge: (direction: number): void => { this.onStart(this.startMs + direction * NUDGE_MS); } })
        Blank()
        Text(`${((this.endMs - this.startMs) / 1000).toFixed(1)} ${this.tr('秒')}`).fontSize(13).fontColor(TEXT_2).fontFeature('"tnum" 1')
        Blank()
        TrimEdge({ title: '终点', value: this.clock(this.endMs), isEnabled: this.isEnabled,
          onNudge: (direction: number): void => { this.onEnd(this.endMs + direction * NUDGE_MS); } })
      }.width('100%')
    }.width('100%')
  }

  @Builder
  private grip() {
    Column() { Column().width(3).height(18).borderRadius(2).backgroundColor(this.pal().onPrimary) }
      .width(GRIP_WIDTH).height('100%').justifyContent(FlexAlign.Center).backgroundColor(this.pal().primary)
  }
}

/** 一端的时间与逐 0.1 秒微调；用 @Prop 组件，时间变化才会刷新（多参数 @Builder 不会）。 */
@Component
struct TrimEdge {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @Prop title: string = '';
  @Prop value: string = '';
  @Prop isEnabled: boolean = true;
  onNudge: (direction: number) => void = (_direction: number): void => {};

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  @Builder
  private nudge(direction: number) {
    Button() { SymbolGlyph(direction < 0 ? $r('sys.symbol.minus') : $r('sys.symbol.plus')).fontSize(13).fontColor([TEXT_1]) }
      .type(ButtonType.Circle).width(30).height(30).backgroundColor(CHIP_BG)
      .accessibilityText(`${this.tr(this.title)} ${direction < 0 ? '-' : '+'}0.1 ${this.tr('秒')}`)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 }).onClick((): void => { this.onNudge(direction); })
  }

  build() {
    Row({ space: 6 }) {
      this.nudge(-1)
      Column() {
        Text(this.tr(this.title)).fontSize(10).fontColor(TEXT_2)
        Text(this.value).fontSize(13).fontWeight(FontWeight.Medium).fontColor(TEXT_1).fontFeature('"tnum" 1')
      }.constraintSize({ minWidth: 46 })
      this.nudge(1)
    }.enabled(this.isEnabled)
  }
}
