/**
 * TwinClock.ets — 数字孪生平台（tools/twin-studio）用的时间倍率，只在调试包生效（移植自 RemoteDesktop）。
 *
 * 1 为正常速度；0.1 表示动画放慢十倍，便于录屏后逐帧检查。只有 EntryAbility 能修改，
 * 且只读取调试包的启动参数 twinMotionScale，正式包始终为 1。
 */
const SLOWEST: number = 0.02;
let scale: number = 1;

/** 设置倍率并返回实际生效的值；无效输入恢复为 1。 */
export function setTwinMotionScale(next: number): number {
  scale = Number.isFinite(next) && next > 0 ? Math.max(SLOWEST, Math.min(1, next)) : 1;
  return scale;
}

export function twinMotionScale(): number { return scale; }

/** 按倍率拉长的时长。 */
export function twinDuration(ms: number): number { return ms <= 0 || scale >= 0.999 ? ms : Math.round(ms / scale); }
