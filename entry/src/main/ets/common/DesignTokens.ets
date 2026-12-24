/**
 * DesignTokens.ets — Wallpaper Engine UI 统一设计出口
 *
 * 这里包装现有 Theme.ets，避免页面继续散落硬编码颜色、间距和断点判断。
 */
import { AppTheme, Palette, currentPalette, getAccentColor } from './Theme';

export enum WpButtonKind {
  Primary = 'primary',
  Secondary = 'secondary',
  Danger = 'danger',
  Ghost = 'ghost',
}

export enum WpStateKind {
  Loading = 'loading',
  Empty = 'empty',
  Error = 'error',
  LoginRequired = 'loginRequired',
}

export function wpColor(): Palette {
  return currentPalette();
}

export function wpAccent(): string {
  return getAccentColor();
}

export function wpBreakpoint(): string {
  return AppStorage.get<string>('currentBreakpoint') ?? 'sm';
}

/** Physical device family, kept separate from the responsive window width. */
export function wpDeviceType(): string {
  return AppStorage.get<string>('currentDeviceType') ?? 'unknown';
}

export function wpIsPhone(): boolean {
  return wpDeviceType().toLowerCase() === 'phone';
}

export function wpIsWide(): boolean {
  const bp: string = wpBreakpoint();
  return bp === 'lg' || bp === 'xl';
}

export function wpGridColumns(): string {
  const bp: string = wpBreakpoint();
  if (bp === 'xl') {
    return '1fr 1fr 1fr 1fr 1fr';
  }
  if (bp === 'lg') {
    return '1fr 1fr 1fr 1fr';
  }
  if (bp === 'md') {
    return '1fr 1fr 1fr';
  }
  return '1fr 1fr';
}

export function wpPageHorizontalPadding(bp: string = wpBreakpoint()): number {
  if (bp === 'xl') {
    return 32;
  }
  if (bp === 'lg') {
    return 28;
  }
  return AppTheme.spacing.md;
}

export function wpBottomContentPadding(): number {
  return AppTheme.layout.bottomSafe + wpBottomSafePadding();
}

export function wpTopSafePadding(): number {
  return AppStorage.get<number>('topRectHeight') ?? 0;
}

export function wpBottomSafePadding(): number {
  return AppStorage.get<number>('bottomRectHeight') ?? 0;
}

export const WpSpacing = AppTheme.spacing;
export const WpRadius = AppTheme.radius;
export const WpFont = AppTheme.fontSize;
export const WpLayout = AppTheme.layout;

/** 弹窗形态：手机底部弹出，平板/宽屏居中卡片，避免内容和按钮横跨整屏。 */
export function wpSheetType(): SheetType {
  return wpIsWide() || wpBreakpoint() === 'md' ? SheetType.CENTER : SheetType.BOTTOM;
}

/** 居中弹窗的宽度上限；手机返回 undefined 沿用系统全宽底部弹窗。 */
export function wpSheetWidth(): number | undefined {
  return wpIsWide() || wpBreakpoint() === 'md' ? 520 : undefined;
}
