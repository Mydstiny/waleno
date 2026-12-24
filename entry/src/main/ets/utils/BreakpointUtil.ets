/**
 * BreakpointUtil.ets — 响应式断点工具类 (移植自 RemoteDesktop)
 *
 * 基于华为官方一次开发多端部署规范 (API 23)。
 * 使用 window.on('windowSizeChange') 监听窗口变化, 支持 PC 自由窗口模式。
 *
 * 横向断点 (以窗口宽度 vp 为基准):
 *   sm   [320, 600)   — 手机竖屏
 *   md   [600, 840)   — 手机横屏 / 小平板
 *   lg   [840, 1440)  — 平板 / 折叠屏展开
 *   xl   [1440, +∞)  — PC / 大屏
 *
 * isWideScreen(): lg / xl  — 适合侧边导航栏
 * isPC():        xl       — 适合键盘/鼠标/多窗交互
 * phone 设备族固定使用 sm；tablet/2in1/pc 继续按窗口宽度计算，避免手机模拟器的大虚拟窗口误入 Pad 布局。
 */
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { display } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';

const TAG = 'BreakpointUtil';
const DOMAIN = 0x0020;

const BP_MD_MIN = 600;
const BP_LG_MIN = 840;
const BP_XL_MIN = 1440;

let gBp: string = 'sm';
let gWidth: number = 360;
// Keep the physical device family separate from the window width.  A phone
// emulator may expose a tablet-sized virtual window (for example when its
// display profile is rotated or scaled), but it must still use the phone UI.
let gDeviceType: string = 'unknown';
let gWindow: window.Window | null = null;
let gSizeChange: ((size: window.Size) => void) | null = null;
let gDisplayChange: ((displayId: number) => void) | null = null;
let gLayoutChanged: (() => void) | null = null;

/** Convert with the window's own UI context, including its current display density. */
function windowPxToVp(win: window.Window, px: number): number {
  if (!Number.isFinite(px) || px <= 0) { return 0; }
  try {
    const value: number = win.getUIContext().px2vp(px);
    if (Number.isFinite(value) && value > 0) { return value; }
  } catch (_e) { /* UI content may not be ready yet. */ }
  try {
    const displayId: number | undefined = win.getWindowProperties().displayId;
    if (displayId !== undefined) {
      const d: display.Display = display.getDisplayByIdSync(displayId);
      if (Number.isFinite(d.densityPixels) && d.densityPixels > 0) {
        return px / d.densityPixels;
      }
    }
  } catch (_e) { /* Keep the last valid layout instead of inventing a density. */ }
  return 0;
}

function calcBp(w: number): string {
  if (w >= BP_XL_MIN) { return 'xl'; }
  if (w >= BP_LG_MIN) { return 'lg'; }
  if (w >= BP_MD_MIN) { return 'md'; }
  return 'sm';
}

function normalizeDeviceType(value: string): string {
  const normalized: string = value.trim().toLowerCase();
  return normalized.length > 0 ? normalized : 'unknown';
}

function calcDeviceBreakpoint(width: number, deviceType: string): string {
  // The phone surface is intentionally isolated from tablet/2-in-1 layouts.
  // Width remains the source of truth for tablet, PC and 2-in-1 windows.
  return normalizeDeviceType(deviceType) === 'phone' ? 'sm' : calcBp(width);
}

function isWide(bp: string): boolean { return bp === 'lg' || bp === 'xl'; }
function isPc(bp: string): boolean { return bp === 'xl'; }

let gDesktopDevice: boolean = false;
function updateBp(width: number): void {
  if (!Number.isFinite(width) || width <= 0) { return; }
  gWidth = width;
  const bp: string = calcDeviceBreakpoint(width, gDeviceType);
  if (bp !== gBp) {
    hilog.info(DOMAIN, TAG, "断点变化: " + gBp + " -> " + bp + " (w=" + width.toString() + ")");
  }
  gBp = bp;
  AppStorage.setOrCreate<string>('currentBreakpoint', bp);
  AppStorage.setOrCreate<boolean>('isWideScreen', isWide(bp));
  AppStorage.setOrCreate<boolean>('isPC', isPc(bp));
  AppStorage.setOrCreate<boolean>('isDesktopDevice', gDesktopDevice);
  AppStorage.setOrCreate<string>('currentDeviceType', gDeviceType);
}

export class BreakpointUtil {
  static calcBreakpoint(width: number): string { return calcBp(width); }
  static calcDeviceBreakpoint(width: number, deviceType: string): string {
    return calcDeviceBreakpoint(width, deviceType);
  }
  static getBreakpoint(): string { return gBp; }
  static getWidth(): number { return gWidth; }
  static getDeviceType(): string { return gDeviceType; }
  static isWideScreen(): boolean { return isWide(gBp); }
  static isPC(): boolean { return isPc(gBp); }

  static pxToVp(win: window.Window, px: number): number { return windowPxToVp(win, px); }

  /** Density can change while the physical window size remains unchanged. */
  static refresh(win: window.Window): void {
    try {
      const props: window.WindowProperties = win.getWindowProperties();
      updateBp(windowPxToVp(win, props.windowRect.width));
      if (gLayoutChanged !== null) { gLayoutChanged(); }
    } catch (_e) { /* Window may be in teardown. */ }
  }

  static dispose(): void {
    const win: window.Window | null = gWindow;
    if (win !== null) {
      try {
        if (gSizeChange !== null) { win.off('windowSizeChange', gSizeChange); }
      } catch (_e) { /* The window may already be destroyed. */ }
      try {
        if (gDisplayChange !== null) { win.off('displayIdChange', gDisplayChange); }
      } catch (_e) { /* The window may already be destroyed. */ }
    }
    gWindow = null;
    gSizeChange = null;
    gDisplayChange = null;
    gLayoutChanged = null;
  }

  static init(win: window.Window, onLayoutChanged?: () => void): void {
    BreakpointUtil.dispose();
    gWindow = win;
    gLayoutChanged = onLayoutChanged ?? null;
    try {
      gDeviceType = normalizeDeviceType(deviceInfo.deviceType);
      gDesktopDevice = gDeviceType === 'pc' || gDeviceType === '2in1';
      hilog.info(DOMAIN, TAG, "设备类型: " + deviceInfo.deviceType + " desktop=" + gDesktopDevice.toString());
      BreakpointUtil.refresh(win);
      gSizeChange = (size: window.Size): void => {
        updateBp(windowPxToVp(win, size.width));
        if (gLayoutChanged !== null) { gLayoutChanged(); }
      };
      win.on('windowSizeChange', gSizeChange);
      gDisplayChange = (_displayId: number): void => { BreakpointUtil.refresh(win); };
      try { win.on('displayIdChange', gDisplayChange); } catch (_e) { /* Not available on every device. */ }
      hilog.info(DOMAIN, TAG, "断点系统已注册, 当前: " + gBp + " w=" + gWidth.toString() + "vp");
    } catch (err) {
      hilog.error(DOMAIN, TAG, "断点系统初始化失败: " + JSON.stringify(err));
      updateBp(360);
    }
  }
}
