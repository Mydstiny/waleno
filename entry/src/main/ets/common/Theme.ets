/**
 * Theme.ets — 全局主题系统 (移植自 RemoteDesktop v5)
 *
 * HarmonyOS Sans + Pantone 色系 + 壁纸亮度检测 + 光晕色。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

const PREFS_NAME: string = 'WallpaperEnginePrefs';
// ==================== 主题色预设 ====================
export interface ColorPreset {
  name: string; cnName: string; hex: string; pantone: string;
}
/**
 * 精选主题色预设。
 *
 * 保留自定义 HSV/灰阶选择器，因此收敛此处只影响入口面板的默认选项，不会让
 * 已保存的十六进制颜色失效；浅色近白色不作为主色预设，避免按钮和选中态失去辨识度。
 */
export const COLOR_PRESETS: ColorPreset[] = [
  { name: 'HarmonyOS Blue', cnName: '鸿蒙蓝', hex: '#007DFF', pantone: 'PMS 285 C' },
  { name: 'Teal', cnName: '天青', hex: '#5AC8FA', pantone: 'PMS 298 C' },
  { name: 'Mint', cnName: '薄荷', hex: '#00C7BE', pantone: 'PMS 326 C' },
  { name: 'Emerald', cnName: '翡翠', hex: '#34C759', pantone: 'PMS 354 C' },
  { name: 'Tangerine', cnName: '橘橙', hex: '#FF9500', pantone: 'PMS 144 C' },
  { name: 'Scarlet', cnName: '绯红', hex: '#FF3B30', pantone: 'PMS 185 C' },
  { name: 'Coral', cnName: '珊瑚', hex: '#FF6B6B', pantone: 'PMS 178 C' },
  { name: 'Amethyst', cnName: '紫晶', hex: '#AF52DE', pantone: 'PMS 265 C' },
  { name: 'Amethyst (Muted)', cnName: '藕紫', hex: '#9E82BE', pantone: 'PMS 265 C 50%' },
  { name: 'Blue (Muted)', cnName: '雾蓝', hex: '#6699CC', pantone: 'PMS 285 C 50%' },
  { name: 'Mint (Muted)', cnName: '青瓷', hex: '#5EADA8', pantone: 'PMS 326 C 50%' },
  { name: 'Graphite', cnName: '石墨', hex: '#6E6E73', pantone: 'PMS 424 C' },
];

// ==================== 主题色可读性 ====================
const DEFAULT_ACCENT: string = '#007DFF';
const ON_COLOR_LIGHT: string = '#FFFFFF';
const ON_COLOR_DARK: string = '#1C1C1C';
/** 主按钮允许使用鸿蒙蓝白字的最低对比度；浅色预设自动切换为深色字。 */
const ON_COLOR_WHITE_MIN_RATIO: number = 3.0;
/** 主题色作为链接/标签文字时的正文对比度目标。 */
const TEXT_MIN_RATIO: number = 4.5;
const HEX6_PATTERN: RegExp = /^#[0-9A-Fa-f]{6}$/;

export function normalizeHex(hex: string): string {
  return HEX6_PATTERN.test(hex) ? hex.toUpperCase() : DEFAULT_ACCENT;
}

function channelToLinear(value: number): number {
  const channel: number = value / 255;
  return channel <= 0.04045
    ? channel / 12.92
    : Math.pow((channel + 0.055) / 1.055, 2.4);
}

/** WCAG 相对亮度与对比度工具，供主题和静态测试共用。 */
export function relativeLuminance(hex: string): number {
  const safe: string = normalizeHex(hex);
  const red: number = parseInt(safe.substring(1, 3), 16);
  const green: number = parseInt(safe.substring(3, 5), 16);
  const blue: number = parseInt(safe.substring(5, 7), 16);
  return 0.2126 * channelToLinear(red) +
    0.7152 * channelToLinear(green) +
    0.0722 * channelToLinear(blue);
}

export function contrastRatio(first: string, second: string): number {
  const firstLuminance: number = relativeLuminance(first);
  const secondLuminance: number = relativeLuminance(second);
  return (Math.max(firstLuminance, secondLuminance) + 0.05) /
    (Math.min(firstLuminance, secondLuminance) + 0.05);
}

/** 为实色按钮背景挑选可读前景色，保留默认鸿蒙蓝的白字观感。 */
export function pickOnColor(background: string): string {
  const whiteRatio: number = contrastRatio(ON_COLOR_LIGHT, background);
  if (whiteRatio >= ON_COLOR_WHITE_MIN_RATIO) {
    return ON_COLOR_LIGHT;
  }
  return whiteRatio >= contrastRatio(ON_COLOR_DARK, background)
    ? ON_COLOR_LIGHT
    : ON_COLOR_DARK;
}

function toHex2(value: number): string {
  const clamped: number = Math.max(0, Math.min(255, Math.round(value)));
  const result: string = clamped.toString(16).toUpperCase();
  return result.length < 2 ? '0' + result : result;
}

export function mixHex(first: string, second: string, amount: number): string {
  const left: string = normalizeHex(first);
  const right: string = normalizeHex(second);
  const mixChannel = (offset: number): string => {
    const leftValue: number = parseInt(left.substring(offset, offset + 2), 16);
    const rightValue: number = parseInt(right.substring(offset, offset + 2), 16);
    return toHex2(leftValue * (1 - amount) + rightValue * amount);
  };
  return '#' + mixChannel(1) + mixChannel(3) + mixChannel(5);
}

/** 主题色用于正文文字时逐步调整到浅/深背景上可读。 */
export function ensureContrast(foreground: string, background: string, target: number): string {
  const normalized: string = normalizeHex(foreground);
  if (contrastRatio(normalized, background) >= target) {
    return normalized;
  }
  const towards: string = relativeLuminance(background) > 0.5 ? '#000000' : '#FFFFFF';
  for (let step: number = 1; step <= 10; step++) {
    const candidate: string = mixHex(normalized, towards, step / 10);
    if (contrastRatio(candidate, background) >= target) {
      return candidate;
    }
  }
  return towards;
}

// ==================== Palette 接口 ====================
export interface Palette {
  bg: string; card: string; cardBorder: string; surface: string; divider: string;
  /** 不透明的表面色（surface 在深色模式下是半透明的），用于毛玻璃控件的底色。 */
  surfaceSolid: string;
  text: string; text2: string; text3: string;
  searchBg: string; searchBorder: string;
  floatBg: string; floatBorder: string;
  primary: string; onPrimary: string; accentText: string; success: string; danger: string; editColor: string;
  overlayText: string; overlayText2: string; overlayTagBg: string; overlayTagText: string;
  fabGlow: string; fabShadow: string;
  tabGradientMask: string; tabGradientMaskDark: string;
  tabLightColor: string;
  lockOverlay: string; lockCardBg: string;
  typeVideo: string; typeScene: string; typeWeb: string; typeAudio: string;
  score: string; tagBg: string; tagText: string;
  badgeBg: string; badgeText: string;
}

// ==================== 壁纸亮度检测 ====================
export function colorLuminance(hex: string): number {
  const safe: string = normalizeHex(hex);
  const r: number = parseInt(safe.substring(1, 3), 16);
  const g: number = parseInt(safe.substring(3, 5), 16);
  const b: number = parseInt(safe.substring(5, 7), 16);
  return 0.299 * r + 0.587 * g + 0.114 * b;
}
export function isWallpaperDark(): boolean {
  const c: string = AppStorage.get<string>('wallpaperColor') ?? '#1A1A2E';
  return colorLuminance(c) < 128;
}

// ==================== 获取当前主题色 ====================
export function getAccentColor(): string {
  return AppStorage.get<string>('accentColor') ?? '#007DFF';
}
export function getAccentAlpha(alpha: number): string {
  const hex: string = normalizeHex(getAccentColor());
  const r: number = parseInt(hex.substring(1, 3), 16);
  const g: number = parseInt(hex.substring(3, 5), 16);
  const b: number = parseInt(hex.substring(5, 7), 16);
  return `rgba(${r},${g},${b},${alpha})`;
}
export function hexToRgba(hex: string, alpha: number): string {
  const safe: string = normalizeHex(hex);
  const r: number = parseInt(safe.substring(1, 3), 16);
  const g: number = parseInt(safe.substring(3, 5), 16);
  const b: number = parseInt(safe.substring(5, 7), 16);
  return `rgba(${r},${g},${b},${alpha})`;
}

// 中性色朝主题色微调复用上方的 mixHex(first, second, amount)。
// ==================== 深色/浅色调色板 ====================
export function buildDark(rawAccent: string, rawHalo?: string): Palette {
  const accent: string = normalizeHex(rawAccent);
  const halo: string = rawHalo ?? (AppStorage.get<string>('haloColor') ?? '#FFFFFF');
  const accentText: string = ensureContrast(accent, '#000000', TEXT_MIN_RATIO);
  return {
    // 深色背景带极少量主题色，表面与弹窗再略多一些，保持层次又统一色相。
    bg: mixHex('#000000', accent, 0.05), card: 'rgba(255,255,255,0.08)', cardBorder: 'rgba(255,255,255,0.10)',
    surface: 'rgba(255,255,255,0.12)', divider: 'rgba(255,255,255,0.10)',
    surfaceSolid: mixHex('#1C1C1E', accent, 0.10),
    text: '#E6E6E6', text2: 'rgba(230,230,230,0.75)', text3: 'rgba(230,230,230,0.58)',
    searchBg: 'rgba(255,255,255,0.10)', searchBorder: 'rgba(255,255,255,0.14)',
    // 弹窗宿主背景透明且关闭模糊，半透明底色会让下层页面文字透出来，所以这里必须不透明。
    floatBg: mixHex('#0E0E12', accent, 0.07), floatBorder: 'rgba(255,255,255,0.12)',
    primary: accent, onPrimary: pickOnColor(accent), accentText: accentText,
    success: ensureContrast('#66DD7A', '#000000', TEXT_MIN_RATIO),
    danger: ensureContrast('#FF8A80', '#000000', TEXT_MIN_RATIO),
    editColor: ensureContrast('#FFB366', '#000000', TEXT_MIN_RATIO),
    overlayText: 'rgba(255,255,255,0.95)', overlayText2: 'rgba(255,255,255,0.72)',
    overlayTagBg: 'rgba(255,255,255,0.14)', overlayTagText: 'rgba(255,255,255,0.85)',
    fabGlow: hexToRgba(accent, 0.35), fabShadow: 'rgba(0,0,0,0.40)',
    tabGradientMask: '#00FFFFFF', tabGradientMaskDark: '#AA000000',
    tabLightColor: halo,
    lockOverlay: 'rgba(0,0,0,0.72)', lockCardBg: 'rgba(20,20,24,0.96)',
    typeVideo: '#F59E0B', typeScene: '#8B5CF6', typeWeb: '#06B6D4', typeAudio: '#10B981',
    score: '#FBBF24', tagBg: hexToRgba(accent, 0.16), tagText: accentText,
    badgeBg: 'rgba(0,0,0,0.55)', badgeText: '#FFFFFF',
  };
}
export function buildLight(rawAccent: string, rawHalo?: string): Palette {
  const accent: string = normalizeHex(rawAccent);
  const halo: string = rawHalo ?? (AppStorage.get<string>('haloColor') ?? '#FFFFFF');
  const accentText: string = ensureContrast(accent, '#FFFFFF', TEXT_MIN_RATIO);
  return {
    // 浅色背景、表面、搜索框和弹窗都朝主题色微调，卡片保持纯白以便从背景中浮起。
    bg: mixHex('#FFFFFF', accent, 0.03), card: '#FFFFFF', cardBorder: 'rgba(0,0,0,0.06)',
    surface: mixHex('#F2F3F5', accent, 0.08), divider: 'rgba(0,0,0,0.06)',
    surfaceSolid: mixHex('#F2F3F5', accent, 0.08),
    text: '#1C1C1C', text2: 'rgba(0,0,0,0.68)', text3: 'rgba(0,0,0,0.56)',
    searchBg: mixHex('#F2F3F5', accent, 0.08), searchBorder: 'rgba(0,0,0,0.08)',
    // 同上：浅色弹窗底色保持不透明，视觉上接近原先 94% 白叠在遮罩上的效果。
    floatBg: mixHex('#FAFAFA', accent, 0.04), floatBorder: 'rgba(0,0,0,0.08)',
    primary: accent, onPrimary: pickOnColor(accent), accentText: accentText,
    success: ensureContrast('#34C759', '#FFFFFF', TEXT_MIN_RATIO),
    danger: ensureContrast('#FF3B30', '#FFFFFF', TEXT_MIN_RATIO),
    editColor: ensureContrast('#FF9500', '#FFFFFF', TEXT_MIN_RATIO),
    overlayText: 'rgba(255,255,255,0.95)', overlayText2: 'rgba(255,255,255,0.72)',
    overlayTagBg: 'rgba(255,255,255,0.14)', overlayTagText: 'rgba(255,255,255,0.85)',
    fabGlow: hexToRgba(accent, 0.25), fabShadow: 'rgba(0,0,0,0.12)',
    tabGradientMask: '#00FFFFFF', tabGradientMaskDark: '#99FFFFFF',
    tabLightColor: halo,
    lockOverlay: 'rgba(0,0,0,0.20)', lockCardBg: 'rgba(255,255,255,0.97)',
    typeVideo: '#F59E0B', typeScene: '#8B5CF6', typeWeb: '#06B6D4', typeAudio: '#10B981',
    score: '#FBBF24', tagBg: hexToRgba(accent, 0.12), tagText: accentText,
    badgeBg: 'rgba(0,0,0,0.55)', badgeText: '#FFFFFF',
  };
}

export function buildAdaptive(accent: string): Palette {
  return isWallpaperDark() ? buildDark(accent) : buildLight(accent);
}

export const DARK: Palette = buildDark('#007DFF', '#FFFFFF');
export const LIGHT: Palette = buildLight('#007DFF', '#FFFFFF');

// ==================== 光晕：浅色/深色各自保存 ====================
// 旧版只有一个 haloColor 偏好，切换深浅色后白色光晕会留在深色模式里；
// 现在按模式分别持久化，AppStorage 的 haloColor 始终是当前模式的生效值。
export const HALO_PREF_KEY_LIGHT: string = 'haloColorLight';
export const HALO_PREF_KEY_DARK: string = 'haloColorDark';
export const DEFAULT_HALO_LIGHT: string = '#FFFFFF';
export const DEFAULT_HALO_DARK: string = '#1A1A2E';

export function haloPrefKey(isDark: boolean): string {
  return isDark ? HALO_PREF_KEY_DARK : HALO_PREF_KEY_LIGHT;
}

export function defaultHalo(isDark: boolean): string {
  return isDark ? DEFAULT_HALO_DARK : DEFAULT_HALO_LIGHT;
}

export function getHaloColor(): string {
  return AppStorage.get<string>('haloColor') ?? '#FFFFFF';
}

const PALETTE_CACHE_MAX: number = 8;
const paletteCacheMap: Map<string, Palette> = new Map<string, Palette>();

/** 按显式传入的主题参数返回带缓存的调色板，供 ArkUI 组件绑定响应式依赖并避免逐帧重复计算对比度。 */
export function paletteFor(theme: string, rawAccent: string, rawHalo?: string): Palette {
  const isLight: boolean = theme === 'light';
  const accent: string = normalizeHex(rawAccent);
  const halo: string = rawHalo ?? (AppStorage.get<string>('haloColor') ?? '#FFFFFF');
  const key: string = (isLight ? 'light|' : 'dark|') + accent + '|' + halo;
  const cached: Palette | undefined = paletteCacheMap.get(key);
  if (cached !== undefined) {
    return cached;
  }
  const palette: Palette = isLight ? buildLight(accent, halo) : buildDark(accent, halo);
  if (paletteCacheMap.size >= PALETTE_CACHE_MAX) {
    paletteCacheMap.clear();
  }
  paletteCacheMap.set(key, palette);
  return palette;
}

export function currentPalette(): Palette {
  const accent: string = getAccentColor();
  const theme: string = AppStorage.get<string>('currentTheme') ?? 'light';
  const halo: string = AppStorage.get<string>('haloColor') ?? '#FFFFFF';
  return paletteFor(theme, accent, halo);
}

export function persistPref(key: string, value: string | boolean): void {
  try {
    const ctx: common.UIAbilityContext = getContext() as common.UIAbilityContext;
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
    prefs.putSync(key, value);
    prefs.flushSync();
  } catch (_e) {
    // ignore preference failures; theme still updates in memory
  }
}

export function applyTheme(isDark: boolean): void {
  AppStorage.setOrCreate<boolean>('followSystem', false);
  AppStorage.setOrCreate<string>('currentTheme', isDark ? 'dark' : 'light');
  persistPref('followSystem', false);
  persistPref('currentTheme', isDark ? 'dark' : 'light');
  try {
    const ctx: common.UIAbilityContext = getContext() as common.UIAbilityContext;
    ctx.getApplicationContext().setColorMode(
      isDark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
    );
  } catch (_e) {
    // ignore runtime context failures
  }
}

export function applyFollowSystem(follow: boolean): void {
  AppStorage.setOrCreate<boolean>('followSystem', follow);
  persistPref('followSystem', follow);
  try {
    const ctx: common.UIAbilityContext = getContext() as common.UIAbilityContext;
    if (follow) {
      ctx.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      return;
    }
    const isDark: boolean = (AppStorage.get<string>('currentTheme') ?? 'light') === 'dark';
    ctx.getApplicationContext().setColorMode(
      isDark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
    );
  } catch (_e) {
    // ignore runtime context failures
  }
}

// ==================== 尺寸系统 ====================
export interface SpacingMap { xs: number; sm: number; md: number; lg: number; xl: number; xxl: number }
export interface RadiusMap { xs: number; sm: number; md: number; lg: number; xl: number; xxl: number; full: number }
export interface FontMap { caption: number; body: number; bodyLarge: number; subtitle: number; title: number; headline: number; display: number }
export interface LayoutMap { navHeight: number; statusBarH: number; bottomSafe: number; cardMinH: number }

export class AppTheme {
  static readonly fontFamily: string = 'HarmonyOS Sans';
  static readonly spacing: SpacingMap = { xs: 4, sm: 8, md: 12, lg: 16, xl: 20, xxl: 32 };
  static readonly radius: RadiusMap = { xs: 4, sm: 8, md: 12, lg: 16, xl: 20, xxl: 24, full: 100 };
  static readonly fontSize: FontMap = { caption: 12, body: 15, bodyLarge: 17, subtitle: 19, title: 24, headline: 30, display: 34 };
  static readonly layout: LayoutMap = { navHeight: 56, statusBarH: 44, bottomSafe: 72, cardMinH: 160 };
  static readonly btnSm: number = 36;
  static readonly btnMd: number = 44;
  static readonly btnLg: number = 56;
  static readonly spinnerSm: number = 20;
  static readonly spinnerMd: number = 32;
  static readonly spinnerLg: number = 40;
}

export class AppMotion {
  static readonly fast: number = 100;
  static readonly normal: number = 300;
  static readonly slow: number = 500;
  /** 触摸反馈：短而明确，不拖慢连续浏览。 */
  static readonly press: number = 180;
  /** 网格内容进入：保留轻微位移和错峰，但不制造等待感。 */
  static readonly gridEnter: number = 360;
  /** 设置折叠展开：统一高度、透明度和图标旋转。 */
  static readonly accordion: number = 260;
  /** 代理状态卡变化：让状态文案和底色一起落位。 */
  static readonly status: number = 420;
  /** 骨架屏呼吸动画。 */
  static readonly skeleton: number = 900;
  static staggerDelay(index: number): number { return index * 30 + 100; }
}

export class AppConfig {
  static getColor(): string { return getAccentColor(); }
  static getColorWithAlpha(alpha: number): string { return getAccentAlpha(alpha); }
  static readonly fontFamily: string = 'HarmonyOS Sans';
}
