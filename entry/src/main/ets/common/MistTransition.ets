/**
 * MistTransition.ets — 页面切换的“雾散雾聚”动效。
 *
 * 离开的页面逐渐扩散、变糊，进来的页面从雾里逐渐凝聚、变清晰。模糊与缩放都由 animateTo 交给
 * 渲染线程插值，新页面初始化占用主线程时动画也不会停顿。只能改模糊半径：系统没有开放自定义着色器。
 */
import { LiquidMotion } from './LiquidMotion';

/** 雾最浓时的模糊半径（vp）。 */
const MIST_RADIUS: number = 44;
/** 雾最浓时画面放大的比例，表现气体向外扩散。 */
const MIST_SPREAD: number = 0.07;

export const MIST_IN_MS: number = 460;
export const MIST_OUT_MS: number = 380;
/** 标签页切换要先散后聚，两段都更短，避免点按后感觉迟钝。 */
export const MIST_TAB_OUT_MS: number = 150;
export const MIST_TAB_IN_MS: number = 360;

/** 雾散得快、聚得慢：进入用先快后慢的曲线，离开用逐渐加速的曲线。 */
export function mistInCurve(): Curve { return Curve.FastOutSlowIn; }
export function mistOutCurve(): Curve { return Curve.Friction; }

/** 挂在页面根节点上；amount 为 0 时画面完全清晰，为 1 时完全化成雾。 */
export class MistModifier implements AttributeModifier<CommonAttribute> {
  amount: number = 0;

  applyNormalAttribute(instance: CommonAttribute): void {
    instance.blur(this.amount * MIST_RADIUS);
    const scale: number = 1 + this.amount * MIST_SPREAD;
    instance.scale({ x: scale, y: scale });
  }
}

/**
 * 路由页进出时驱动 MistModifier。pageTransition 的回调逐帧触发，这里只在每段开始时提交一次动画，
 * 之后交给渲染线程；同一段的后续回调不再处理。
 */
export class MistRoute {
  private phase: string = '';

  enter(context: UIContext, mist: MistModifier, progress: number): void {
    if (progress >= 1) { this.phase = ''; return; }
    if (this.phase === 'enter') { return; }
    this.phase = 'enter';
    if (LiquidMotion.reduced()) { mist.amount = 0; return; }
    mist.amount = 1;
    context.animateTo({ duration: MIST_IN_MS, curve: mistInCurve() }, (): void => { mist.amount = 0; });
  }

  leave(context: UIContext, mist: MistModifier, progress: number): void {
    if (progress >= 1) { this.phase = ''; return; }
    if (this.phase === 'leave') { return; }
    this.phase = 'leave';
    if (LiquidMotion.reduced()) { return; }
    context.animateTo({ duration: MIST_OUT_MS, curve: mistOutCurve() }, (): void => { mist.amount = 1; });
  }
}
