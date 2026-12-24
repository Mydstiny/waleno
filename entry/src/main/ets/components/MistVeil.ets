/**
 * MistVeil.ets — 叠在模糊画面上的几团雾，让切换时浓淡不均，像气体飘散而不是整块毛玻璃。
 */
import { display } from '@kit.ArkUI';

/** 一团雾：位置与飘移按页面宽高的百分比，直径按较长边的百分比。 */
interface MistPuff {
  x: number;
  y: number;
  size: number;
  driftX: number;
  driftY: number;
  alpha: number;
}

const PUFFS: MistPuff[] = [
  { x: 14, y: 22, size: 88, driftX: -14, driftY: -10, alpha: 0.62 },
  { x: 82, y: 12, size: 74, driftX: 18, driftY: -14, alpha: 0.5 },
  { x: 52, y: 55, size: 104, driftX: 6, driftY: -20, alpha: 0.46 },
  { x: 90, y: 78, size: 82, driftX: 16, driftY: 8, alpha: 0.58 },
  { x: 24, y: 92, size: 92, driftX: -18, driftY: 12, alpha: 0.54 },
];

@Component
export struct MistVeil {
  @StorageProp('currentTheme') currentTheme: string = 'light';
  /** 0 清晰，1 最浓。 */
  @Prop amount: number = 0;
  @State private w: number = 0;
  @State private h: number = 0;

  /** 从未显示过的标签页还没有布局，先按屏幕尺寸估算，避免第一次出现时雾团凭空跳出。 */
  aboutToAppear(): void {
    try {
      const screen: display.Display = display.getDefaultDisplaySync();
      this.w = this.getUIContext().px2vp(screen.width);
      this.h = this.getUIContext().px2vp(screen.height);
    } catch (_error) {
      this.w = 0;
    }
  }

  private tint(alpha: number): string {
    return this.currentTheme === 'dark' ? `rgba(96,108,128,${alpha * 0.7})` : `rgba(246,249,255,${alpha})`;
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(PUFFS, (puff: MistPuff) => {
        Column().width(this.span(puff)).height(this.span(puff))
          .radialGradient({
            center: ['50%', '50%'], radius: this.span(puff) / 2,
            colors: [[this.tint(puff.alpha), 0], [this.tint(puff.alpha * 0.6), 0.45], [this.tint(0), 1]],
          })
          .translate({
            x: this.w * (puff.x + puff.driftX * (1 - this.amount)) / 100 - this.span(puff) / 2,
            y: this.h * (puff.y + puff.driftY * (1 - this.amount)) / 100 - this.span(puff) / 2,
          })
          .scale({ x: 0.7 + this.amount * 0.4, y: 0.7 + this.amount * 0.3 })
          .opacity(this.amount)
      }, (puff: MistPuff) => `${puff.x}_${puff.y}`)
    }
    .width('100%').height('100%').clip(true).hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants')
    .onAreaChange((_old: Area, next: Area): void => { this.w = Number(next.width); this.h = Number(next.height); })
  }

  private span(puff: MistPuff): number { return Math.max(this.w, this.h) * puff.size / 100; }
}

class MistVeilParams { amount: number = 0; }

/** 以 overlay 挂在页面根节点上；按引用传参，浓度变化才会刷新。 */
@Builder
export function mistVeilLayer($$: MistVeilParams) {
  // 覆盖层最外层也必须声明不参与触摸，否则会挡住整页点击。
  Column() { MistVeil({ amount: $$.amount }).hitTestBehavior(HitTestMode.None) }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.None).focusable(false)
}
