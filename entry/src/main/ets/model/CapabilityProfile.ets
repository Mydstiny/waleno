/** CapabilityProfile.ets — 动态图片/Moving Photo 分层能力画像。 */

export type CapabilityState = 'verified' | 'partial' | 'unknown' | 'expired' | 'unsupported';

export interface CapabilityEntry {
  supported: boolean | null;
  state: CapabilityState;
  lastVerifiedAt: string;
  failureReason: string;
}

export interface CapabilityProfile {
  brand: string;
  model: string;
  harmonyVersion: string;
  sdkApiVersion: number;
  galleryVersion: string;
  wallpaperVersion: string;
  aodVersion: string;
  gifDecode: CapabilityEntry;
  gifAod: CapabilityEntry;
  animatedWebpDecode: CapabilityEntry;
  animatedWebpAod: CapabilityEntry;
  apng: CapabilityEntry;
  heifSequence: CapabilityEntry;
  movingPhoto: CapabilityEntry;
  movingPhotoLockscreen: CapabilityEntry;
  recentFormat: string;
  recentParameters: string;
  recentSuccessAt: string;
  invalidationKey: string;
  updatedAt: string;
}

export function unknownCapability(reason: string = '尚未完成真机验证'): CapabilityEntry {
  return { supported: null, state: 'unknown', lastVerifiedAt: '', failureReason: reason };
}

export function createUnknownCapabilityProfile(brand: string, model: string, harmonyVersion: string,
  sdkApiVersion: number): CapabilityProfile {
  const unknown: CapabilityEntry = unknownCapability();
  return {
    brand, model, harmonyVersion, sdkApiVersion,
    galleryVersion: '', wallpaperVersion: '', aodVersion: '',
    gifDecode: unknownCapability(), gifAod: unknownCapability(),
    animatedWebpDecode: unknownCapability(), animatedWebpAod: unknownCapability(),
    apng: unknownCapability(), heifSequence: unknownCapability(),
    movingPhoto: unknownCapability(), movingPhotoLockscreen: unknownCapability(),
    recentFormat: '', recentParameters: '', recentSuccessAt: '',
    invalidationKey: `${model}|${harmonyVersion}|${sdkApiVersion}`,
    updatedAt: new Date().toISOString(),
  };
}
