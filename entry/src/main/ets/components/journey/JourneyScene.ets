/**
 * JourneyScene.ets — 引导页顶部的连接示意：手机 → 中间站 → Steam。
 *
 * 已打通的线段点亮，正在检查时有光点沿线移动，失败时停在断开的位置，全部完成时终点扩散一圈光环。
 * 系统打开“减少动画”后只切换颜色，不播放循环动画。
 */
import { LiquidMotion } from '../../common/LiquidMotion';
import { hexToRgba, Palette, paletteFor } from '../../common/Theme';

export type JourneyMood = 'idle' | 'working' | 'ok' | 'failed';
const NODE: number = 54;
const DOTS: number[] = [0, 1, 2];

@Component
struct JourneyPulse {
  @Prop color: string = '#007DFF';
  @Prop repeat: boolean = true;
  @State private grown: boolean = false;

  build() {
    Circle().width(NODE).height(NODE).fill(this.color).fillOpacity(this.grown ? 0 : 0.35)
      .scale(this.grown ? { x: 1.7, y: 1.7 } : { x: 1, y: 1 })
      .onAppear((): void => {
        if (LiquidMotion.reduced()) { return; }
        this.getUIContext().animateTo({ duration: this.repeat ? 1600 : 900, curve: Curve.EaseOut, iterations: this.repeat ? -1 : 1 }, (): void => { this.grown = true; });
      })
      .hitTestBehavior(HitTestMode.None)
  }
}

/** 一段连线；open 点亮，moving 时光点流动，broken 时中间断开。 */
@Component
struct JourneyWire {
  @Prop color: string = '#007DFF';
  @Prop dim: string = '#33808080';
  @Prop open: boolean = false;
  @Prop moving: boolean = false;
  @Prop broken: boolean = false;
  @State private wide: number = 0;
  @State private run: boolean = false;

  build() {
    Stack({ alignContent: Alignment.Start }) {
      Row({ space: this.broken ? 14 : 0 }) {
        Column().height(4).layoutWeight(1).borderRadius(2).backgroundColor(this.dim)
        Column().height(4).layoutWeight(1).borderRadius(2).backgroundColor(this.dim)
      }.width('100%').animation(LiquidMotion.spring())
      Column().height(4).width(this.open ? '100%' : '0%').borderRadius(2).backgroundColor(this.color)
        .animation({ duration: LiquidMotion.duration(620), curve: Curve.FastOutSlowIn })
      if (this.moving && !LiquidMotion.reduced()) {
        ForEach(DOTS, (index: number) => {
          Circle().width(8).height(8).fill(this.color).shadow({ radius: 8, color: this.color })
            .translate({ x: this.run ? this.wide : -8 })
            .opacity(this.run ? 0.2 : 1)
            .animation({ duration: 1300, delay: index * 260, iterations: -1, curve: Curve.EaseInOut })
        }, (index: number): string => `${index}`)
      }
    }
    .width('100%').height(12).clip(false)
    .onAreaChange((_old: Area, next: Area): void => { this.wide = Number(next.width); })
    .onAppear((): void => { this.run = true; })
  }
}

@Component
export struct JourneyScene {
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('haloColor') haloColor: string = '#FFFFFF';
  /** 中间站：network 为加速节点，backend 为自己的服务器。 */
  @Prop flow: string = 'network';
  /** 已打通的段数：0、1、2。 */
  @Prop reached: number = 0;
  @Prop mood: JourneyMood = 'idle';

  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor, this.haloColor); }
  private tone(): string { return this.mood === 'failed' ? this.pal().danger : this.mood === 'ok' ? this.pal().success : this.pal().primary; }
  private glyph(index: number): Resource {
    if (index === 1) { return this.flow === 'backend' ? $r('sys.symbol.cloud_fill') : $r('sys.symbol.bolt_fill'); }
    return this.flow === 'backend' ? $r('sys.symbol.gamecontroller_fill') : $r('sys.symbol.picture_fill');
  }

  build() {
    Row() {
      ForEach([0, 1, 2], (index: number) => {
        Stack() {
          if (this.mood === 'working' && index === Math.min(2, this.reached + 1)) { JourneyPulse({ color: this.tone(), repeat: true }) }
          if (this.mood === 'ok' && this.reached >= 2 && index === 2) { JourneyPulse({ color: this.tone(), repeat: false }) }
          Column() {
            if (index === 0) {
              // 系统符号里没有手机外形，直接画一个。
              Column() { Column().width(6).height(2).borderRadius(1).backgroundColor('#FFFFFF') }
                .width(17).height(28).borderRadius(5).border({ width: 2.2, color: '#FFFFFF' }).justifyContent(FlexAlign.End).padding({ bottom: 2 })
            } else {
              SymbolGlyph(this.mood === 'ok' && this.reached >= 2 && index === 2 ? $r('sys.symbol.checkmark') : this.glyph(index)).fontSize(24)
                .fontColor([index <= this.reached ? '#FFFFFF' : this.pal().text3])
            }
          }
          .width(NODE).height(NODE).borderRadius(NODE / 2).justifyContent(FlexAlign.Center)
          .backgroundColor(index <= this.reached ? this.tone() : this.pal().surfaceSolid)
          .border({ width: 1, color: index <= this.reached ? 'rgba(255,255,255,0.25)' : this.pal().divider })
          .scale(index === this.reached ? { x: 1.08, y: 1.08 } : { x: 1, y: 1 })
          .animation(LiquidMotion.spring())
        }.width(NODE).height(NODE)
        if (index < 2) {
          // 自定义组件自身不参与父布局的权重分配，由外层容器占位。
          Column() {
            JourneyWire({ color: this.tone(), dim: hexToRgba(this.pal().primary, 0.16), open: this.reached > index,
              moving: this.mood === 'working' && this.reached === index, broken: this.mood === 'failed' && this.reached === index })
          }.layoutWeight(1).margin({ left: 6, right: 6 })
        }
      }, (index: number): string => `${index}`)
    }
    .width('100%').constraintSize({ maxWidth: 420 }).height(96).padding({ left: 6, right: 6 })
    .accessibilityLevel('no-hide-descendants')
  }
}
