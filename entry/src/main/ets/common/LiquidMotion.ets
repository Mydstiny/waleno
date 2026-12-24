/**
 * LiquidMotion.ets — 玻璃控件与按压反馈共用的动效参数（移植自 RemoteDesktop 的 AppMotion）。
 *
 * 交互动画统一从这里取弹簧和时长：系统打开“减少动画”后，变化直接落位，不再逐处判断。
 */
import { curves } from '@kit.ArkUI';

/** AppStorage 键：系统无障碍“减少动画”是否开启，由 SystemMotionPreference 写入。 */
export const REDUCE_MOTION_KEY: string = 'appSystemReduceMotion';

export class LiquidMotion {
  /** 开关底色、文字颜色等小状态变化。 */
  static readonly quick: number = 180;

  static reduced(): boolean { return AppStorage.get<boolean>(REDUCE_MOTION_KEY) === true; }

  static duration(ms: number): number { return LiquidMotion.reduced() ? 0 : Math.max(0, ms); }

  /** 按压、滑块落位：跟手且不回弹。 */
  static springSnappy(): ICurve { return LiquidMotion.springOf(0.32, 0.86); }

  static springOf(response: number, damping: number): ICurve { return curves.springMotion(response, damping); }

  static ease(ms: number): AnimateParam {
    return { duration: LiquidMotion.duration(ms), curve: Curve.FastOutSlowIn };
  }

  static spring(curve: ICurve = LiquidMotion.springSnappy()): AnimateParam {
    return LiquidMotion.reduced() ? { duration: 0, curve: Curve.Linear } : { curve: curve };
  }
}
