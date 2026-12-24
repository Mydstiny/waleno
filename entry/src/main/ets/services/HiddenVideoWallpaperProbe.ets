/**
 * Experimental probe for the documented-but-system-only wallpaper.setVideo API.
 *
 * The current public ArkTS declarations intentionally omit this method.  Keep
 * the probe isolated and user-triggered: it must never run during startup and
 * it must report the runtime error instead of treating a hidden method as
 * supported.  This is evidence gathering, not a promise that third-party HAPs
 * can use the system API.
 */
import { BusinessError, wallpaper } from '@kit.BasicServicesKit';
import movingnapi from 'libmovingphoto.so';

export interface HiddenVideoWallpaperProbeResult {
  availableAtRuntime: boolean;
  ok: boolean;
  errorCode: number;
  errorMessage: string;
}

export function hasInternalVideoProbe(): boolean {
  return typeof movingnapi.probeHiddenSetVideo === 'function';
}

export async function probeHiddenVideoWallpaper(
  source: string,
  wallpaperType: wallpaper.WallpaperType,
): Promise<HiddenVideoWallpaperProbeResult> {
  try {
    // The native bridge loads @ohos.wallpaper and looks up setVideo at runtime;
    // the stable ArkTS declaration intentionally remains system-SDK accurate.
    await movingnapi.probeHiddenSetVideo(source, wallpaperType as number);
    return {
      availableAtRuntime: true,
      ok: true,
      errorCode: 0,
      errorMessage: '',
    };
  } catch (error) {
    const businessError: BusinessError = error as BusinessError;
    const message: string = typeof businessError.message === 'string'
      ? businessError.message : JSON.stringify(error);
    const errorCode: number = typeof businessError.code === 'number' ? businessError.code : -1;
    return {
      availableAtRuntime: errorCode !== 404,
      ok: false,
      errorCode,
      errorMessage: message,
    };
  }
}
