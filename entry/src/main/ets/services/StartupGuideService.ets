/**
 * StartupGuideService.ets — 启动引导的“已看过”记录：上次看过的新功能版本。
 *
 * 保存在应用偏好 WallpaperEngineStartup，覆盖安装与升级保留；与设备能力记录分开存放。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'StartupGuide';
const PREFS_NAME: string = 'WallpaperEngineStartup';
const KEY_RELEASE: string = 'lastSeenRelease';

let storedContext: Context | null = null;
let lastSeenRelease: string = '';

export function loadStartupGuide(context: Context): void {
  storedContext = context;
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: PREFS_NAME });
    lastSeenRelease = prefs.getSync(KEY_RELEASE, '') as string;
  } catch (_error) {
    lastSeenRelease = '';
  }
}

export function startupLastSeenRelease(): string { return lastSeenRelease; }

function persist(key: string, value: string): void {
  if (storedContext === null) { return; }
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(storedContext, { name: PREFS_NAME });
    prefs.putSync(key, value);
    prefs.flushSync();
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, 'persist failed');
  }
}

/** 新功能列表显示（或全新安装跳过）即记录，每个版本只弹一次。 */
export function markReleaseNotesSeen(version: string): void {
  if (lastSeenRelease === version) { return; }
  lastSeenRelease = version;
  persist(KEY_RELEASE, version);
}
