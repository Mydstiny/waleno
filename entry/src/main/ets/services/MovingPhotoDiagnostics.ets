/**
 * MovingPhotoDiagnostics.ets — 动态照片对比诊断（开发用）。
 *
 * 用户在系统选择器中选择若干张动态照片（例如相机拍的与本应用导出的），本工具对每一张：
 * 1. 读取媒体库字段（子类型、封面位置、动态范围、宽高、时长、方向、大小、后缀、比例、拍摄时间）；
 * 2. 用 MediaAssetManager.requestMovingPhoto 取出原始图片与视频，写入 files/mpdiag/<序号>.jpg/.mp4；
 * 3. 汇总为 files/mpdiag/report.json，供 hdc 拉取后与 ffprobe / EXIF 对比。
 * 只读取用户通过选择器授权的资产，不申请图库读取权限，不修改图库。
 *
 * ArkTS strict mode: 禁止 any
 */
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { dataSharePredicates } from '@kit.ArkData';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';

const DOMAIN = 0x0013;
const TAG = 'MovingPhotoDiag';
/** 异步资源回调必须有超时和取消边界。 */
const MOVING_PHOTO_CALLBACK_TIMEOUT_MS: number = 20000;
/** 直接资源接口是诊断回退，不让单个资源再次长时间阻塞选择流程。 */
const DIRECT_RESOURCE_TIMEOUT_MS: number = 10000;

const COLUMNS: string[] = [
  photoAccessHelper.PhotoKeys.DISPLAY_NAME, photoAccessHelper.PhotoKeys.PHOTO_SUBTYPE,
  photoAccessHelper.PhotoKeys.COVER_POSITION, photoAccessHelper.PhotoKeys.DYNAMIC_RANGE_TYPE,
  photoAccessHelper.PhotoKeys.WIDTH, photoAccessHelper.PhotoKeys.HEIGHT, photoAccessHelper.PhotoKeys.DURATION,
  photoAccessHelper.PhotoKeys.ORIENTATION, photoAccessHelper.PhotoKeys.SIZE, photoAccessHelper.PhotoKeys.MEDIA_SUFFIX,
  photoAccessHelper.PhotoKeys.ASPECT_RATIO, photoAccessHelper.PhotoKeys.DATE_TAKEN_MS,
  photoAccessHelper.PhotoKeys.TITLE,
];

class MovingDataHandler implements photoAccessHelper.MediaAssetDataHandler<photoAccessHelper.MovingPhoto> {
  resolve: (photo: photoAccessHelper.MovingPhoto | null) => void = (_p: photoAccessHelper.MovingPhoto | null): void => {};

  // 平台可以分离调用此函数；使用词法绑定保留当前请求的resolve。
  onDataPrepared: (data: photoAccessHelper.MovingPhoto) => Promise<void> = async (data: photoAccessHelper.MovingPhoto): Promise<void> => {
    this.resolve(data === undefined ? null : data);
  };
}

interface MovingPhotoRequestResult {
  photo: photoAccessHelper.MovingPhoto | null;
  outcome: 'ok' | 'failed' | 'timeout';
}

interface BufferRequestResult {
  data: ArrayBuffer | null;
  outcome: 'ok' | 'failed' | 'timeout';
}

interface BooleanRequestResult {
  written: boolean;
  outcome: 'ok' | 'failed' | 'timeout';
}

class BufferDataHandler implements photoAccessHelper.MediaAssetDataHandler<ArrayBuffer> {
  resolve: (data: ArrayBuffer | null) => void = (_data: ArrayBuffer | null): void => {};

  onDataPrepared: (data: ArrayBuffer) => void = (data: ArrayBuffer): void => {
    this.resolve(data === undefined ? null : data);
  };
}

class BooleanDataHandler implements photoAccessHelper.MediaAssetDataHandler<boolean> {
  resolve: (written: boolean) => void = (_written: boolean): void => {};

  onDataPrepared: (data: boolean) => void = (data: boolean): void => {
    this.resolve(data === true);
  };
}

function requestMoving(ctx: common.UIAbilityContext, asset: photoAccessHelper.PhotoAsset): Promise<MovingPhotoRequestResult> {
  return new Promise<MovingPhotoRequestResult>((resolve: (result: MovingPhotoRequestResult) => void): void => {
    const handler: MovingDataHandler = new MovingDataHandler();
    let settled: boolean = false;
    let timer: number = -1;
    let requestId: string = '';
    const finish = (photo: photoAccessHelper.MovingPhoto | null, outcome: 'ok' | 'failed' | 'timeout'): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (timer >= 0) {
        clearTimeout(timer);
      }
      if (outcome === 'timeout' && requestId.length > 0) {
        photoAccessHelper.MediaAssetManager.cancelRequest(ctx, requestId).catch((): void => {});
      }
      resolve({ photo, outcome });
    };
    handler.resolve = (photo: photoAccessHelper.MovingPhoto | null): void => {
      finish(photo, photo === null ? 'failed' : 'ok');
    };
    const options: photoAccessHelper.RequestOptions = {
      deliveryMode: photoAccessHelper.DeliveryMode.HIGH_QUALITY_MODE,
    };
    timer = setTimeout((): void => {
      hilog.warn(DOMAIN, TAG, 'requestMovingPhoto callback timed out');
      finish(null, 'timeout');
    }, MOVING_PHOTO_CALLBACK_TIMEOUT_MS);
    try {
      photoAccessHelper.MediaAssetManager.requestMovingPhoto(ctx, asset, options, handler).then((id: string): void => {
        requestId = id;
        if (settled && id.length > 0) {
          photoAccessHelper.MediaAssetManager.cancelRequest(ctx, id).catch((): void => {});
        }
      }).catch((): void => {
        finish(null, 'failed');
      });
    } catch (_error) {
      finish(null, 'failed');
    }
  });
}

function requestImageData(ctx: common.UIAbilityContext, asset: photoAccessHelper.PhotoAsset,
  options: photoAccessHelper.RequestOptions): Promise<BufferRequestResult> {
  return new Promise<BufferRequestResult>((resolve: (result: BufferRequestResult) => void): void => {
    const handler: BufferDataHandler = new BufferDataHandler();
    let settled: boolean = false;
    let timer: number = -1;
    let requestId: string = '';
    const finish = (data: ArrayBuffer | null, outcome: 'ok' | 'failed' | 'timeout'): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (timer >= 0) {
        clearTimeout(timer);
      }
      if (outcome === 'timeout' && requestId.length > 0) {
        photoAccessHelper.MediaAssetManager.cancelRequest(ctx, requestId).catch((): void => {});
      }
      resolve({ data, outcome });
    };
    handler.resolve = (data: ArrayBuffer | null): void => {
      finish(data, data === null ? 'failed' : 'ok');
    };
    timer = setTimeout((): void => {
      finish(null, 'timeout');
    }, DIRECT_RESOURCE_TIMEOUT_MS);
    try {
      photoAccessHelper.MediaAssetManager.requestImageData(ctx, asset, options, handler).then((id: string): void => {
        requestId = id;
        if (settled && id.length > 0) {
          photoAccessHelper.MediaAssetManager.cancelRequest(ctx, id).catch((): void => {});
        }
      }).catch((): void => {
        finish(null, 'failed');
      });
    } catch (_error) {
      finish(null, 'failed');
    }
  });
}

function requestVideoFile(ctx: common.UIAbilityContext, asset: photoAccessHelper.PhotoAsset,
  options: photoAccessHelper.RequestOptions, outputPath: string): Promise<BooleanRequestResult> {
  return new Promise<BooleanRequestResult>((resolve: (result: BooleanRequestResult) => void): void => {
    const handler: BooleanDataHandler = new BooleanDataHandler();
    let settled: boolean = false;
    let timer: number = -1;
    let requestId: string = '';
    const finish = (written: boolean, outcome: 'ok' | 'failed' | 'timeout'): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (timer >= 0) {
        clearTimeout(timer);
      }
      if (outcome === 'timeout' && requestId.length > 0) {
        photoAccessHelper.MediaAssetManager.cancelRequest(ctx, requestId).catch((): void => {});
      }
      resolve({ written, outcome });
    };
    handler.resolve = (written: boolean): void => {
      finish(written, written ? 'ok' : 'failed');
    };
    timer = setTimeout((): void => {
      finish(false, 'timeout');
    }, DIRECT_RESOURCE_TIMEOUT_MS);
    try {
      photoAccessHelper.MediaAssetManager.requestVideoFile(ctx, asset, options, fileUri.getUriFromPath(outputPath), handler)
        .then((id: string): void => {
          requestId = id;
          if (settled && id.length > 0) {
            photoAccessHelper.MediaAssetManager.cancelRequest(ctx, id).catch((): void => {});
          }
        }).catch((): void => {
          finish(false, 'failed');
        });
    } catch (_error) {
      finish(false, 'failed');
    }
  });
}

function memberText(asset: photoAccessHelper.PhotoAsset, key: string): string {
  try {
    const value: photoAccessHelper.MemberType = asset.get(key);
    return String(value);
  } catch (error) {
    return `ERR(${(error as BusinessError).code})`;
  }
}

function writeExact(fd: number, data: ArrayBuffer): void {
  let offset: number = 0;
  while (offset < data.byteLength) {
    const written: number = fileIo.writeSync(fd, offset === 0 ? data : data.slice(offset));
    if (!Number.isInteger(written) || written <= 0 || written > data.byteLength - offset) {
      throw new Error('诊断文件写入不完整');
    }
    offset += written;
  }
}

function writeFile(path: string, data: ArrayBuffer): void {
  let f: fileIo.File | null = null;
  try {
    f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    writeExact(f.fd, data);
  } finally {
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

function writeTextFile(path: string, text: string): void {
  const bytes: Uint8Array = new util.TextEncoder().encodeInto(text);
  const buffer: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  writeFile(path, buffer);
}

function withTimeout(task: Promise<ArrayBuffer>): Promise<ArrayBuffer> {
  return new Promise<ArrayBuffer>((resolve: (v: ArrayBuffer) => void, reject: (e: Error) => void): void => {
    const timer: number = setTimeout((): void => {
      reject(new Error('requestContent timeout'));
    }, 20000);
    task.then((v: ArrayBuffer): void => {
      clearTimeout(timer);
      resolve(v);
    }).catch((e: Error): void => {
      clearTimeout(timer);
      reject(e);
    });
  });
}

/** 让用户选择动态照片并导出诊断材料；返回报告摘要文本。 */
export async function runMovingPhotoDiagnostics(ctx: common.UIAbilityContext): Promise<string> {
  const pickerOptions: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
  pickerOptions.MIMEType = photoAccessHelper.PhotoViewMIMETypes.MOVING_PHOTO_IMAGE_TYPE;
  pickerOptions.maxSelectNumber = 4;
  const picked: photoAccessHelper.PhotoSelectResult = await new photoAccessHelper.PhotoViewPicker().select(pickerOptions);
  if (picked.photoUris.length === 0) {
    return '未选择照片';
  }
  const dir: string = `${ctx.filesDir}/mpdiag`;
  try {
    fileIo.mkdirSync(dir, true);
  } catch (_error) {
    // 已存在。
  }
  const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
  const lines: string[] = [];
  const report: Record<string, string>[] = [];
  for (let i: number = 0; i < picked.photoUris.length; i++) {
    const uri: string = picked.photoUris[i];
    const entry: Record<string, string> = { 'index': `${i}`, 'uri': uri };
    try {
      const predicates: dataSharePredicates.DataSharePredicates = new dataSharePredicates.DataSharePredicates();
      predicates.equalTo(photoAccessHelper.PhotoKeys.URI, uri);
      let result: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset> | null = null;
      let asset: photoAccessHelper.PhotoAsset;
      try {
        result = await helper.getAssets({ fetchColumns: COLUMNS, predicates: predicates });
        asset = await result.getFirstObject();
      } finally {
        if (result !== null) {
          try {
            result.close();
          } catch (_error) {
            // 忽略关闭失败。
          }
        }
      }
      for (let k: number = 0; k < COLUMNS.length; k++) {
        entry[COLUMNS[k]] = memberText(asset, COLUMNS[k]);
      }
      const movingResult: MovingPhotoRequestResult = await requestMoving(ctx, asset);
      if (movingResult.photo !== null) {
        const img: string = `${dir}/${i}.jpg`;
        const vid: string = `${dir}/${i}.mp4`;
        // requestContent(ResourceType) 直接返回数据，自行写文件（写 URI 的重载在部分版本上不回调）。
        const imgData: ArrayBuffer = await withTimeout(movingResult.photo.requestContent(photoAccessHelper.ResourceType.IMAGE_RESOURCE));
        writeFile(img, imgData);
        const vidData: ArrayBuffer = await withTimeout(movingResult.photo.requestContent(photoAccessHelper.ResourceType.VIDEO_RESOURCE));
        writeFile(vid, vidData);
        entry['exportedImage'] = img;
        entry['exportedVideo'] = vid;
      } else {
        entry['exported'] = movingResult.outcome === 'timeout'
          ? 'requestMovingPhoto timeout'
          : 'requestMovingPhoto failed';
        // 部分系统版本只回调 requestImageData/requestVideoFile，直接资源接口作为兜底。
        const requestOptions: photoAccessHelper.RequestOptions = {
          deliveryMode: photoAccessHelper.DeliveryMode.HIGH_QUALITY_MODE,
        };
        const imageResult: BufferRequestResult = await requestImageData(ctx, asset, requestOptions);
        if (imageResult.data !== null) {
          writeFile(`${dir}/${i}.jpg`, imageResult.data);
          entry['exportedImage'] = `${dir}/${i}.jpg`;
        }
        const videoResult: BooleanRequestResult = await requestVideoFile(ctx, asset, requestOptions, `${dir}/${i}.mp4`);
        if (videoResult.written) {
          entry['exportedVideo'] = `${dir}/${i}.mp4`;
        }
        entry['fallback'] = `requestImageData:${imageResult.outcome};requestVideoFile:${videoResult.outcome}`;
        if (imageResult.data !== null || videoResult.written) {
          entry['exported'] = 'direct resource fallback';
        }
      }
    } catch (error) {
      entry['error'] = `${(error as BusinessError).code} ${(error as BusinessError).message}`;
    }
    report.push(entry);
    lines.push(`#${i} ${entry['display_name'] ?? ''} subtype=${entry['subtype'] ?? '?'} cover=${entry['cover_position'] ?? '?'} ` +
      `${entry['width'] ?? '?'}x${entry['height'] ?? '?'} dur=${entry['duration'] ?? '?'} ${entry['error'] ?? entry['exported'] ?? 'ok'}`);
  }
  writeTextFile(`${dir}/report.json`, JSON.stringify(report, null, 2));
  hilog.info(DOMAIN, TAG, 'diagnostics written: %{public}d items', report.length);
  return lines.join('\n');
}
