/**
 * DeviceSupportRegistry.ets — 动态壁纸在各类设备上的开放状态（纯数据，介绍、能力检测与更新日志共用）。
 *
 * 依据 2026-10-22 两机实测：Pad 编辑器跳过相机实况处理、原样播放长视频；手机超过约 180 帧退回静态。
 * 2026-11-18：长周期动态壁纸目前只在麒麟 9020 及以下芯片的 Pad 上确认正常，更新芯片的 Pad 仍受系统限制。
 * 电脑样本已核对。状态改变时只改这里，避免各处说法不一。
 */

export type DeviceSupportKind = 'open' | 'exploring' | 'pending';

export interface DeviceSupportItem {
  id: string;
  device: string;
  /** SF 符号名，界面映射为系统图标。 */
  symbol: string;
  kind: DeviceSupportKind;
  status: string;
  desc: string;
}

const DEVICE_SUPPORT_ITEMS: DeviceSupportItem[] = [
  {
    id: 'device-pad', device: 'Pad', symbol: 'picture_fill', kind: 'open', status: '部分开放',
    desc: 'MLR-AL10 曾在亮屏后播放长片段，片尾未自动重播。其他机型请实测。',
  },
  {
    id: 'device-phone', device: '手机', symbol: 'play_circle_fill', kind: 'exploring', status: '探索中',
    desc: '建议先试兼容短片。60 帧是兼容档总帧数上限。',
  },
  {
    id: 'device-pc', device: '鸿蒙电脑', symbol: 'cloud_fill', kind: 'exploring', status: '应用内可播放',
    desc: 'MOR-W52 已验证应用内播放。仅设桌面的样本显示封面，未确认自动重播。',
  },
];

/** 一句话概括，用于更新日志等。 */
export const DEVICE_SUPPORT_SUMMARY: string = '动态效果取决于系统和应用位置。';

export function deviceSupportItems(): DeviceSupportItem[] {
  return DEVICE_SUPPORT_ITEMS.map((item: DeviceSupportItem): DeviceSupportItem => ({
    id: item.id, device: item.device, symbol: item.symbol, kind: item.kind, status: item.status, desc: item.desc,
  }));
}

/** 状态颜色：已开放/部分开放绿色、探索中橙色、筹备中紫色。 */
export function deviceSupportHue(kind: string): string {
  if (kind === 'open') { return '#00B8A9'; }
  if (kind === 'exploring') { return '#F08C00'; }
  return '#9B5DE5';
}
