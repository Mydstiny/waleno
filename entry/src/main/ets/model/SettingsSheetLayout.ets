/** RD式居中宽弹窗：按实际窗口留白，不用物理屏幕宽度替代分屏窗口。 */
export function settingsSheetWidth(breakpoint: string, viewportWidth: number): number | undefined {
  if (breakpoint === 'sm') { return undefined; }
  if (!Number.isFinite(viewportWidth) || viewportWidth <= 0) { return 520; }
  return Math.min(720, Math.max(1, viewportWidth - 48));
}

/**
 * 教程类弹窗（引导中心、更新日志、快速认识、网络加速教程）在 Pad 上用更大的窗口：
 * 横屏时左右分栏需要宽度，最宽 960，两侧各留 32。
 */
export function settingsTutorialSheetWidth(breakpoint: string, viewportWidth: number): number | undefined {
  if (breakpoint === 'sm') { return undefined; }
  if (!Number.isFinite(viewportWidth) || viewportWidth <= 0) { return 720; }
  return Math.min(960, Math.max(1, viewportWidth - 64));
}

/** 教程类弹窗的高度：按窗口高度留出上下边距，最高 760；窗口太矮时不小于 360。 */
export function settingsTutorialSheetHeight(viewportHeight: number): number {
  if (!Number.isFinite(viewportHeight) || viewportHeight <= 0) { return 560; }
  return Math.min(760, Math.max(360, viewportHeight - 56));
}
