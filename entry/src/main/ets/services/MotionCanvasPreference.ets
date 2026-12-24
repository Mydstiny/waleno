/**
 * MotionCanvasPreference.ets — 动态壁纸画布方向的本机偏好（自动 / 竖向 / 横向）。
 *
 * 两个编辑页共用同一个选择：用户在折叠屏上选过横向后，下次打开仍然是横向。
 * 输出画质（近无损 / 一般压缩）同样两页共用。
 */
import { preferences } from '@kit.ArkData';
import { MotionCanvasOrientation, MotionOutputQuality, parseMotionCanvasOrientation,
  parseMotionOutputQuality } from '../model/MotionExportPolicy';

const PREFS_NAME: string = 'WallpaperEngineMotionCanvas';
const KEY_ORIENTATION: string = 'orientation';
const KEY_QUALITY: string = 'outputQuality';

export function loadMotionCanvasOrientation(context: Context): MotionCanvasOrientation {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: PREFS_NAME });
    return parseMotionCanvasOrientation(prefs.getSync(KEY_ORIENTATION, 'auto') as string);
  } catch (_error) {
    return 'auto';
  }
}

export function saveMotionCanvasOrientation(context: Context, orientation: MotionCanvasOrientation): void {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: PREFS_NAME });
    prefs.putSync(KEY_ORIENTATION, orientation);
    prefs.flushSync();
  } catch (_error) {
    // 保存失败只影响下次打开时的默认值。
  }
}

export function loadMotionOutputQuality(context: Context): MotionOutputQuality {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: PREFS_NAME });
    return parseMotionOutputQuality(prefs.getSync(KEY_QUALITY, 'lossless') as string);
  } catch (_error) {
    return 'lossless';
  }
}

export function saveMotionOutputQuality(context: Context, quality: MotionOutputQuality): void {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: PREFS_NAME });
    prefs.putSync(KEY_QUALITY, quality);
    prefs.flushSync();
  } catch (_error) {
    // 保存失败只影响下次打开时的默认值。
  }
}
