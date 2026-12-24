/** ImageCapabilityProbe.ets — 分阶段设备能力探测与画像持久化。 */
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { getAppContext } from './AppContext';
import { ensureDirectory } from './FileDirectory';
import { readAnimatedInfo, AnimatedInfo } from './FrameCaptureService';
import { CapabilityEntry, CapabilityProfile, createUnknownCapabilityProfile } from '../model/CapabilityProfile';
import { sniffImageSource, ImageContainer, ImageSourceSignature } from '../model/ImageSourceFormat';

const SAMPLE_HEAD_BYTES: number = 64 * 1024;

function readSampleHead(path: string): Uint8Array {
  let source: fileIo.File | null = null;
  try {
    source = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const buffer: ArrayBuffer = new ArrayBuffer(SAMPLE_HEAD_BYTES);
    const count: number = fileIo.readSync(source.fd, buffer, { offset: 0, length: SAMPLE_HEAD_BYTES });
    return new Uint8Array(buffer, 0, Math.max(0, Math.min(SAMPLE_HEAD_BYTES, count)));
  } catch (_error) {
    return new Uint8Array(0);
  } finally {
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 关闭失败不影响探测结论。
      }
    }
  }
}

function verified(supported: boolean, reason: string): CapabilityEntry {
  return {
    supported,
    state: supported ? 'verified' : 'unsupported',
    lastVerifiedAt: new Date().toISOString(),
    failureReason: supported ? '' : reason,
  };
}

function writeProfile(ctx: common.Context, profile: CapabilityProfile): void {
  const path: string = `${ctx.cacheDir}/image-export/capability-profile.json`;
  let file: fileIo.File | null = null;
  try {
    ensureDirectory(`${ctx.cacheDir}/image-export`);
    file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    fileIo.writeSync(file.fd, JSON.stringify(profile, null, 2));
  } catch (_error) {
    // 画像落盘失败不影响本次探测结果。
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

export async function probeImageCapabilities(samplePath: string = '', context?: common.Context): Promise<CapabilityProfile> {
  const ctx: common.Context = context ?? getAppContext();
  const profile: CapabilityProfile = createUnknownCapabilityProfile(
    deviceInfo.brand || 'Unknown', deviceInfo.productModel, deviceInfo.osFullName, deviceInfo.sdkApiVersion);
  const lower: string = samplePath.toLowerCase();
  const signature: ImageSourceSignature = samplePath.length > 0 ? sniffImageSource(readSampleHead(samplePath)) :
    { container: 'unknown' as ImageContainer, isImage: false, animatedLikely: false };
  const sampledContainer: ImageContainer = signature.container;
  const extensionFallback: boolean = /\.(gif|webp|apng|mng|avis)$/i.test(samplePath);
  const shouldProbeAnimated: boolean = signature.animatedLikely ||
    (sampledContainer === 'unknown' && extensionFallback);
  if (samplePath.length > 0 && shouldProbeAnimated) {
    const info: AnimatedInfo = await readAnimatedInfo(samplePath);
    const success: boolean = info.frameCount > 1 && info.width > 0 && info.height > 0;
    if (sampledContainer === 'gif' || (sampledContainer === 'unknown' && lower.endsWith('.gif'))) {
      profile.gifDecode = verified(success, 'GIF 动画帧无法重新解码');
      if (success) {
        profile.recentFormat = 'gif';
        profile.recentParameters = `${info.width}x${info.height},${info.frameCount} frames`;
        profile.recentSuccessAt = new Date().toISOString();
      }
    } else if (sampledContainer === 'webp' || (sampledContainer === 'unknown' && lower.endsWith('.webp'))) {
      profile.animatedWebpDecode = verified(success, 'Animated WebP 动画帧无法重新解码');
      if (success) {
        profile.recentFormat = 'animated_webp';
        profile.recentParameters = `${info.width}x${info.height},${info.frameCount} frames`;
        profile.recentSuccessAt = new Date().toISOString();
      }
    } else if (sampledContainer === 'apng') {
      profile.apng = verified(success, 'APNG 动画帧无法重新解码；当前设备可能只支持 PNG 静态帧');
    } else if (sampledContainer === 'heif' || sampledContainer === 'avif') {
      profile.heifSequence = verified(success, 'HEIF/AVIF 序列无法重新解码；公开编码与系统入口仍未确认');
    }
  }
  profile.movingPhoto = { supported: null, state: 'partial', lastVerifiedAt: '', failureReason: '媒体库创建链路已实现，需样本逐项验证' };
  profile.movingPhotoLockscreen = { supported: null, state: 'unknown', lastVerifiedAt: '', failureReason: '锁屏入口必须由用户在系统图库确认' };
  profile.updatedAt = new Date().toISOString();
  writeProfile(ctx, profile);
  return profile;
}
