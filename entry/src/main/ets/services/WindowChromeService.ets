/**
 * WindowChromeService.ets — 页面级沉浸系统栏外观。
 *
 * 详情页使用壁纸作为全屏背景，必须暂时使用亮色系统栏内容，
 * 离开页面后再恢复应用主题，避免黑色状态栏图标落在深色预览图上。
 */
import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

const TRANSPARENT: string = '#00000000';
const LIGHT_CONTENT: string = '#F8F9FF';
const DARK_CONTENT: string = '#1C1C1C';

export async function setImmersivePageChrome(context: common.UIAbilityContext, isDarkBackground: boolean): Promise<void> {
  await setSystemBars(context, isDarkBackground ? LIGHT_CONTENT : DARK_CONTENT);
}

export async function restoreThemedChrome(context: common.UIAbilityContext): Promise<void> {
  const theme: string = AppStorage.get<string>('currentTheme') ?? 'light';
  await setSystemBars(context, theme === 'dark' ? LIGHT_CONTENT : DARK_CONTENT);
}

async function setSystemBars(context: common.UIAbilityContext, contentColor: string): Promise<void> {
  try {
    const mainWindow: window.Window = await window.getLastWindow(context);
    await mainWindow.setWindowSystemBarProperties({
      statusBarColor: TRANSPARENT,
      navigationBarColor: TRANSPARENT,
      statusBarContentColor: contentColor,
      navigationBarContentColor: contentColor,
    });
  } catch (_error) {
    // 页面销毁或窗口正在切换时系统栏更新可能失败，不阻断页面访问。
  }
}
