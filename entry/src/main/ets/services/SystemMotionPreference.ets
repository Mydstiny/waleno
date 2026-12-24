/**
 * SystemMotionPreference.ets — 把系统无障碍“减少动画”同步到 AppStorage，运行中切换也会生效。
 */
import { accessibility } from '@kit.AccessibilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { REDUCE_MOTION_KEY } from '../common/LiquidMotion';

export class SystemMotionPreference {
  private static listening: boolean = false;

  /** 接口要求具名回调：匿名函数每次都会新建底层对象，无法注销。 */
  private static onReduceChanged(enabled: boolean): void {
    AppStorage.setOrCreate<boolean>(REDUCE_MOTION_KEY, enabled === true);
  }

  static start(): void {
    let enabled: boolean = false;
    try {
      enabled = accessibility.isAnimationReduceEnabledSync();
    } catch (_error) {
      hilog.warn(0x0000, 'SystemMotion', '读取减少动画设置失败');
    }
    AppStorage.setOrCreate<boolean>(REDUCE_MOTION_KEY, enabled);
    if (SystemMotionPreference.listening) { return; }
    try {
      accessibility.onAnimationReduceStateChange(SystemMotionPreference.onReduceChanged);
      SystemMotionPreference.listening = true;
    } catch (_error) {
      hilog.warn(0x0000, 'SystemMotion', '监听减少动画设置失败');
    }
  }
}
