/**
 * LiquidPress.ets — 按钮的按压反馈（移植自 RemoteDesktop）：像一滴玻璃略微鼓起、边缘变亮并浮起，松手后平稳回落。
 */
import { LiquidMotion } from '../../common/LiquidMotion';

/** 宽按钮主要在高度上鼓起，并排的按钮不会碰到一起。 */
export function liquidPressScale(pressed: boolean, round: boolean = false): ScaleOptions {
  if (!pressed || LiquidMotion.reduced()) { return { x: 1, y: 1 }; }
  return round ? { x: 1.1, y: 1.1 } : { x: 1.025, y: 1.07 };
}

export function liquidRimColor(pressed: boolean, dark: boolean): string {
  if (!pressed) { return 'rgba(255,255,255,0)'; }
  return dark ? 'rgba(255,255,255,0.5)' : 'rgba(255,255,255,0.95)';
}

export function liquidPressShadow(pressed: boolean, dark: boolean): ShadowOptions {
  if (!pressed) { return { radius: 0, color: 'rgba(0,0,0,0)', offsetX: 0, offsetY: 0 }; }
  return dark ? { radius: 24, color: 'rgba(0,0,0,0.42)', offsetX: 0, offsetY: 8 }
    : { radius: 24, color: 'rgba(0,0,0,0.10)', offsetX: 0, offsetY: 6 };
}

export function liquidPressLight(pressed: boolean): number { return pressed ? 1.08 : 1; }

/** 减少动画时没有缩放，用变暗代替，保证按压仍有反馈。 */
export function liquidPressOpacity(pressed: boolean): number {
  return pressed && LiquidMotion.reduced() ? 0.7 : 1;
}

export function liquidPressMotion(): AnimateParam { return LiquidMotion.spring(); }
