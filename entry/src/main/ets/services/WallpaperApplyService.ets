/**
 * WallpaperApplyService.ets — 壁纸 API 探针服务
 *
 * 封装 wallpaper 模块调用, 捕获 exact BusinessError code/message。
 * 不依赖 UI 层。
 *
 * === 编译 SDK 类型声明中的 wallpaper 方法 ===
 *
 * 运行时的 SDK 版本与设备类型由 deviceInfo 读取并写入探测结果，不在文案中写死版本号。
 * 以下清单于 2026-10-10 对照本机 DevEco SDK（HarmonyOS 26.0.0.105，ets/api/@ohos.wallpaper.d.ts）核对；
 * 应用 target/compatible API 以运行时 bundleManager 读取的 BundleInfo 为准（当前工程配置为 6.1.1(24)）。
 * 能力按五层分别记录（见 deriveWallpaperChannelCapabilities）：编译 SDK / 设备系统能力 / 应用身份与权限 /
 * 本应用后端 / 本次操作结果，任何一层未知都不推导为“支持”。
 *
 * 可用 (均在类型声明中, 但标记 deprecated 或 system api):
 *   - setWallpaper(source, type, callback) / Promise
 *   - reset(type, callback) / Promise           (需 SET_WALLPAPER)
 *   - getFile(type, callback) / Promise         (需 GET_WALLPAPER)
 *   - getId(type, callback) / Promise
 *   - getMinHeight(callback) / Promise
 *   - getMinWidth(callback) / Promise
 *   - getColors(type, callback) / Promise
 *   - isChangePermitted(callback) / Promise
 *   - isOperationAllowed(callback) / Promise
 *   - on('colorChange', callback) / off('colorChange', callback)
 *
 * 不在编译 SDK 类型声明中 (无法编译调用):
 *   - setImage / setVideo / setCustomWallpaper
 *   - getColorsSync / getMinHeightSync / getMinWidthSync
 *   - getIdSync / getFileSync
 *   - restore
 *
 * === 背景 ===
 * 从 API 9 开始, wallpaper 模块接口调整为系统 API (changelog 确认)。
 * 本次探针只测试编译时类型声明中存在的 API:
 * setWallpaper (旧名), reset (需 SET_WALLPAPER), getFile (需 GET_WALLPAPER),
 * getMinHeight/getMinWidth/getColors, isChangePermitted/isOperationAllowed。
 */
import { deviceInfo, wallpaper } from '@kit.BasicServicesKit';
import { bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getAppContext } from './AppContext';
import { calculateWallpaperCrop, WallpaperCropPlan } from './WallpaperCropService';
import { mapOrientedRectToSource, normalizeExifOrientation, orientedImageSize, sourceDecodeSize } from './WallpaperExifService';
import { ExifSize } from './WallpaperExifService';

const DOMAIN = 0x0001;
const TAG = 'WallpaperApplyService';
/** 系统权限回调异常时的上限，避免预览页永久停留在检查中。 */
const WALLPAPER_CALLBACK_TIMEOUT_MS: number = 5000;

/** 壁纸操作结果 */
export interface WallpaperApplyResult {
  ok: boolean;
  operation: string;
  errorCode: number;        // BusinessError.code, 0 if ok
  errorMessage: string;     // BusinessError.message, '' if ok
  rawError: string;         // JSON.stringify(error)
  /** 系统已接受的目标；双目标部分成功必须与整体失败区分。 */
  appliedTargets?: WallpaperApplyTarget[];
}

/** 静态壁纸构图参数；未提供时使用中心焦点。 */
export interface WallpaperApplyOptions {
  focusX?: number;
  focusY?: number;
  /** 预览中在 Cover 基础上的额外放大倍数（≥1），与预览页 imageScale 同一定义。 */
  zoom?: number;
}

/** 系统壁纸设置目标；视频不在公开 setWallpaper 能力范围内。 */
export enum WallpaperApplyTarget {
  SYSTEM = 'system',
  LOCKSCREEN = 'lockscreen',
  BOTH = 'both',
}

/** 系统提交无法取消，跨路由也只允许一个请求在途。 */
let activeWallpaperApply: Promise<WallpaperApplyResult> | null = null;

/** 壁纸能力探测汇总 */
export interface WallpaperApplyCapability {
  // API 编译时可用性 (来自类型声明)
  setWallpaperInTypes: boolean;
  resetInTypes: boolean;
  getFileInTypes: boolean;
  // setImage/setVideo/setCustomWallpaper 在当前编译 SDK 类型声明中不存在
  setImageInTypes: boolean;
  setVideoInTypes: boolean;
  setCustomWallpaperInTypes: boolean;
  /** 由分层能力推导：只有视频/实时通道达到 available 才为 true；当前不存在把它直接写成 true 的路径。 */
  dynamicWallpaperSupported: boolean;
  dynamicWallpaperReason: string;
  /** 运行时设备的 SDK API 版本（deviceInfo.sdkApiVersion），与编译 SDK 不是同一个概念。 */
  sdkApiVersion: number;
  /** 运行时设备类型，如 phone / tablet / 2in1，用于区分能力差异。 */
  deviceType: string;
  /** 运行时读取的应用 targetVersion 原值（BundleInfo.targetVersion）；读取失败为 0。 */
  appTargetVersion: number;
  /** 应用签名类型（debug / release）；读取失败为空串。 */
  appProvisionType: string;
  /** canIUse('SystemCapability.MiscServices.Wallpaper') 的结果：yes / no / unknown。 */
  wallpaperSyscap: string;
  /** 桌面/锁屏/视频/实时场景各自的分层能力；一个可用不推导其它可用。 */
  channels: WallpaperChannelCapability[];
  // 探测结果
  results: WallpaperApplyResult[];
  // 结论
  summary: string;
}

/** 轻量写权限探测结果；不调用 setWallpaper，也不会改变系统壁纸。 */
export interface WallpaperWritePermission {
  restricted: boolean;
  errorCode: number;
  errorMessage: string;
}

// ==== 分层能力模型 BEGIN（纯函数：Node 测试按此标记截取执行，块内不要引用 enum 或平台 API） ====

/** 分层能力的输入证据；每一项都来自运行时读取或可追溯的源码事实。 */
export interface WallpaperCapabilityEvidence {
  /** 设备层：canIUse('SystemCapability.MiscServices.Wallpaper') → yes / no / unknown。 */
  wallpaperSyscap: string;
  /** 身份层：isChangePermitted / isOperationAllowed 汇总 → permitted / denied / unknown。 */
  writePermission: string;
  /** 身份层细节（错误码或超时说明），用于界面展示。 */
  writePermissionDetail: string;
  /** 身份层：签名类型 debug / release；未知为空串。 */
  appProvisionType: string;
  /** 运行时设备 SDK API 版本；未知为 0。 */
  deviceSdkApi: number;
}

/** 单个系统壁纸通道的分层能力。state 不会是“guaranteed supported”：没有平台确认时最多是 verificationPending。 */
export interface WallpaperChannelCapability {
  /** static-system / static-lockscreen / video / live-scene */
  channel: string;
  label: string;
  /** verificationPending / permissionRequired / unavailableCapability / notImplemented / unknown */
  state: string;
  sdkLayer: string;
  deviceLayer: string;
  identityLayer: string;
  backendLayer: string;
  operationLayer: string;
  reason: string;
}

/** 由五层证据推导各通道状态；顺序：编译 SDK → 本应用后端 → 设备能力 → 应用身份 → 本次操作。 */
export function deriveWallpaperChannelCapabilities(evidence: WallpaperCapabilityEvidence): WallpaperChannelCapability[] {
  const deviceLayer: string = evidence.wallpaperSyscap === 'yes'
    ? `设备声明 SystemCapability.MiscServices.Wallpaper（API ${evidence.deviceSdkApi > 0 ? evidence.deviceSdkApi : '未知'}）`
    : evidence.wallpaperSyscap === 'no'
      ? '设备未声明 SystemCapability.MiscServices.Wallpaper'
      : '设备系统能力查询失败，结果未知';
  const signature: string = evidence.appProvisionType.length > 0 ? `签名类型 ${evidence.appProvisionType}` : '签名类型未知';
  const identityLayer: string = evidence.writePermission === 'permitted'
    ? `系统允许修改壁纸（isChangePermitted/isOperationAllowed 均通过），${signature}`
    : evidence.writePermission === 'denied'
      ? `系统拒绝修改壁纸：${evidence.writePermissionDetail}，${signature}`
      : `写入许可未能确认：${evidence.writePermissionDetail}，${signature}`;
  const staticOperation: string = '探测不调用 setWallpaper；每次设置按目标分别记录“系统已接受/失败”，没有平台回调时不标记桌面已确认';
  const channels: WallpaperChannelCapability[] = [];
  const staticTargets: string[][] = [['static-system', '静态桌面壁纸'], ['static-lockscreen', '静态锁屏壁纸']];
  for (let i: number = 0; i < staticTargets.length; i++) {
    let state: string = 'verificationPending';
    let reason: string = '前置条件满足，实际效果以用户点击设置后的系统返回为准';
    if (evidence.wallpaperSyscap === 'no') {
      state = 'unavailableCapability';
      reason = '设备不具备壁纸系统能力';
    } else if (evidence.writePermission === 'denied') {
      state = 'permissionRequired';
      reason = '当前应用身份/权限不被系统允许修改壁纸';
    } else if (evidence.wallpaperSyscap !== 'yes' || evidence.writePermission !== 'permitted') {
      state = 'unknown';
      reason = '设备能力或写入许可未能确认，不推定可用';
    }
    channels.push({
      channel: staticTargets[i][0],
      label: staticTargets[i][1],
      state: state,
      sdkLayer: '编译 SDK 提供 wallpaper.setWallpaper（路径 / PixelMap）',
      deviceLayer: deviceLayer,
      identityLayer: identityLayer,
      backendLayer: '已实现：setWallpaperFromOwnedFile（EXIF 方向、Cover 裁剪、GIF/WebP 首帧）',
      operationLayer: staticOperation,
      reason: reason,
    });
  }
  channels.push({
    channel: 'video',
    label: '视频动态壁纸',
    state: 'unavailableCapability',
    sdkLayer: '编译 SDK 的 @ohos.wallpaper 没有 setVideo / setCustomWallpaper 等公开接口',
    deviceLayer: deviceLayer,
    identityLayer: identityLayer,
    backendLayer: '未实现：本应用没有接入系统视频壁纸后端，仅保留应用内视频预览与保存原文件',
    operationLayer: '不发起系统请求',
    reason: '编译 SDK 无公开接口且本应用未接入后端；保存到相册不等于设为动态壁纸',
  });
  channels.push({
    channel: 'live-scene',
    label: '实时场景壁纸',
    state: 'unavailableCapability',
    sdkLayer: 'WallpaperExtensionAbility 在 SDK 中标注为仅系统应用可用',
    deviceLayer: deviceLayer,
    identityLayer: identityLayer,
    backendLayer: '未实现：场景只有应用内基础预览，没有系统宿主',
    operationLayer: '不发起系统请求',
    reason: '普通应用无法托管系统实时壁纸；不使用常驻/悬浮窗伪装',
  });
  return channels;
}

/** 汇总 isChangePermitted / isOperationAllowed 的结果：两项均通过才是 permitted；201/202/系统拒绝为 denied。 */
export function summarizeWritePermission(results: WallpaperApplyResult[]): string {
  let checked: number = 0;
  let permitted: number = 0;
  for (let i: number = 0; i < results.length; i++) {
    const result: WallpaperApplyResult = results[i];
    if (result.operation !== 'isChangePermitted' && result.operation !== 'isOperationAllowed') {
      continue;
    }
    checked += 1;
    if (result.ok) {
      permitted += 1;
      continue;
    }
    if (result.errorCode === 201 || result.errorCode === 202 || result.errorMessage.indexOf('不允许') >= 0) {
      return 'denied';
    }
  }
  return checked > 0 && permitted === checked ? 'permitted' : 'unknown';
}

// ==== 分层能力模型 END ====

/**
 * 安全调用 wallpaper 同步回调 API, 捕获 BusinessError。
 * 注意: 异步回调的 API (isChangePermitted 等) 的同步调用不抛异常,
 * 真正的错误在回调中返回。这里同步 try/catch 只捕获参数校验异常。
 */
function safeCallSync(fn: () => void, operation: string): WallpaperApplyResult {
  try {
    fn();
    return {
      ok: true,
      operation: operation,
      errorCode: 0,
      errorMessage: '',
      rawError: ''
    };
  } catch (error) {
    const bizErr: BusinessError = error as BusinessError;
    return {
      ok: false,
      operation: operation,
      errorCode: typeof bizErr.code === 'number' ? bizErr.code : -1,
      errorMessage: typeof bizErr.message === 'string' ? bizErr.message : '',
      rawError: JSON.stringify(error)
    };
  }
}

/**
 * 构造一个 Promise-based 的 async 安全调用。
 * 用于 setWallpaper/reset/getFile/getId/getMinHeight/getMinWidth/getColors。
 */
function safeCallAsync(
  promiseFn: () => Promise<Object | void>,
  operation: string
): Promise<WallpaperApplyResult> {
  try {
    return promiseFn().then((): WallpaperApplyResult => {
      hilog.info(DOMAIN, TAG, `${operation} resolved OK`);
      return {
        ok: true,
        operation: operation,
        errorCode: 0,
        errorMessage: '',
        rawError: ''
      };
    }).catch((error: BusinessError): WallpaperApplyResult => {
      hilog.error(DOMAIN, TAG, `${operation} rejected: code=${error.code}`);
      return {
        ok: false,
        operation: operation,
        errorCode: typeof error.code === 'number' ? error.code : -1,
        errorMessage: typeof error.message === 'string' ? error.message : '',
        rawError: JSON.stringify(error)
      };
    });
  } catch (error) {
    const syncError: BusinessError = error as BusinessError;
    const result: WallpaperApplyResult = {
      ok: false,
      operation: operation,
      errorCode: typeof syncError.code === 'number' ? syncError.code : -1,
      errorMessage: typeof syncError.message === 'string' ? syncError.message : '',
      rawError: JSON.stringify(error)
    };
    return Promise.resolve(result);
  }
}

/**
 * 收集回调 API 的结果 (isChangePermitted / isOperationAllowed)。
 * 这些 API 的同步调用不抛异常; 结果在回调中返回。
 */
function collectCallbackResult(
  fn: (cb: (error: BusinessError, data: Object | boolean | number) => void) => void,
  operation: string
): Promise<WallpaperApplyResult> {
  return new Promise<WallpaperApplyResult>((resolve: (value: WallpaperApplyResult) => void) => {
    let settled: boolean = false;
    let timeoutId: number = -1;
    const finish = (result: WallpaperApplyResult): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (timeoutId !== -1) {
        clearTimeout(timeoutId);
        timeoutId = -1;
      }
      resolve(result);
    };
    timeoutId = setTimeout((): void => {
      hilog.warn(DOMAIN, TAG, `${operation} callback timed out`);
      finish({
        ok: false,
        operation: operation,
        errorCode: -1,
        errorMessage: '系统权限查询超时',
        rawError: '',
      });
    }, WALLPAPER_CALLBACK_TIMEOUT_MS);
    try {
      fn((error: BusinessError, data: Object | boolean | number) => {
        if (error) {
          hilog.error(DOMAIN, TAG, `${operation} callback error: code=${error.code}`);
          finish({
            ok: false,
            operation: operation,
            errorCode: typeof error.code === 'number' ? error.code : -1,
            errorMessage: typeof error.message === 'string' ? error.message : '',
            rawError: JSON.stringify(error)
          });
        } else if (typeof data === 'boolean' && !data) {
          // callback 无 error 不代表系统允许修改；第三方应用在设备上常会
          // 通过 false 表示权限/系统应用限制，不能把它显示成 OK。
          hilog.warn(DOMAIN, TAG, `${operation} callback returned not permitted`);
          finish({
            ok: false,
            operation: operation,
            errorCode: -1,
            errorMessage: '系统返回不允许当前操作',
            rawError: ''
          });
        } else {
          hilog.info(DOMAIN, TAG, `${operation} callback success`);
          finish({
            ok: true,
            operation: operation,
            errorCode: 0,
            errorMessage: '',
            rawError: ''
          });
        }
      });
    } catch (error) {
      const callbackError: BusinessError = error as BusinessError;
      finish({
        ok: false,
        operation: operation,
        errorCode: typeof callbackError.code === 'number' ? callbackError.code : -1,
        errorMessage: typeof callbackError.message === 'string'
          ? callbackError.message : '系统权限查询失败',
        rawError: JSON.stringify(error),
      });
    }
  });
}

/**
 * 探测壁纸应用能力 — async 版。
 *
 * 测试顺序:
 *   1. getFile (Promise) — 获取壁纸文件并立即关闭 FD
 *   2. getMinHeight (Promise) — 获取最小高度
 *   3. getMinWidth (Promise) — 获取最小宽度
 *   4. getColors (Promise) — 获取颜色
 *   5. getId (Promise) — 获取壁纸 ID
 *   6. isChangePermitted (callback) — 是否允许修改
 *   7. isOperationAllowed (callback) — 是否允许操作
 *
 * 探针只调用读取/权限查询接口。setWallpaper 需要用户明确点击“设为系统壁纸”后
 * 才执行；reset 会移除现有系统壁纸，因此不能在诊断按钮中调用。
 *
 * @returns Promise<WallpaperApplyCapability>
 */
export async function probeWallpaperApplyCapability(): Promise<WallpaperApplyCapability> {
  hilog.info(DOMAIN, TAG, 'probeWallpaperApplyCapability: starting');

  // 编译 SDK 层：以下是源码可追溯的类型声明事实（能否编译调用），不是运行时检测结果；
  // 不存在的接口不能在 ArkTS 中引用，因此只能如实记录为 false，并由分层模型标为不可用。
  const setWallpaperInTypes = true;   // 在编译 SDK 类型声明中存在 (deprecated)
  const resetInTypes = true;          // 在编译 SDK 类型声明中存在 (deprecated, system)
  const getFileInTypes = true;        // 在编译 SDK 类型声明中存在 (deprecated)
  const setImageInTypes = false;      // 不在编译 SDK 类型声明中
  const setVideoInTypes = false;      // 不在编译 SDK 类型声明中
  const setCustomWallpaperInTypes = false; // 不在编译 SDK 类型声明中
  // 运行时证据：设备 SDK 版本与设备类型，和编译 SDK 分开记录。
  const sdkApiVersion: number = deviceInfo.sdkApiVersion;
  const deviceType: string = deviceInfo.deviceType;
  // 设备层：系统能力查询；异常时记为 unknown，不推定。
  let wallpaperSyscap: string = 'unknown';
  try {
    wallpaperSyscap = canIUse('SystemCapability.MiscServices.Wallpaper') ? 'yes' : 'no';
  } catch (_error) {
    wallpaperSyscap = 'unknown';
  }
  // 身份层：应用实际 target 版本与签名类型（运行时读取，不写死 API 版本）。
  let appTargetVersion: number = 0;
  let appProvisionType: string = '';
  try {
    const bundleInfo: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    appTargetVersion = bundleInfo.targetVersion;
    appProvisionType = bundleInfo.appInfo.appProvisionType;
  } catch (_error) {
    // 读取失败时保持未知，界面如实显示。
  }

  const results: WallpaperApplyResult[] = [];

  // 1. getFile — 需要 GET_WALLPAPER；系统返回的 FD 必须由调用方关闭。
  results.push(await safeCallAsync((): Promise<void> => {
    return wallpaper.getFile(wallpaper.WallpaperType.WALLPAPER_SYSTEM).then((fd: number): void => {
      if (fd >= 0) {
        fileIo.closeSync(fd);
      }
    });
  }, 'getFile'));

  // 2. getMinHeight
  results.push(await safeCallAsync((): Promise<number> => {
    return wallpaper.getMinHeight();
  }, 'getMinHeight'));

  // 3. getMinWidth
  results.push(await safeCallAsync((): Promise<number> => {
    return wallpaper.getMinWidth();
  }, 'getMinWidth'));

  // 4. getColors
  results.push(await safeCallAsync((): Promise<Array<wallpaper.RgbaColor>> => {
    return wallpaper.getColors(wallpaper.WallpaperType.WALLPAPER_SYSTEM);
  }, 'getColors'));

  // 5. getId
  results.push(await safeCallAsync((): Promise<number> => {
    return wallpaper.getId(wallpaper.WallpaperType.WALLPAPER_SYSTEM);
  }, 'getId'));

  // 6. isChangePermitted (callback)
  results.push(await collectCallbackResult(
    (cb: (error: BusinessError, data: boolean) => void): void => {
      wallpaper.isChangePermitted(cb);
    },
    'isChangePermitted'
  ));

  // 7. isOperationAllowed (callback)
  results.push(await collectCallbackResult(
    (cb: (error: BusinessError, data: boolean) => void): void => {
      wallpaper.isOperationAllowed(cb);
    },
    'isOperationAllowed'
  ));

  // 分层能力：由证据推导；动态壁纸是否支持来自视频/实时通道的推导结果，而不是固定常量。
  const writePermission: string = summarizeWritePermission(results);
  const permissionDetails: string[] = [];
  for (let i: number = 0; i < results.length; i++) {
    const item: WallpaperApplyResult = results[i];
    if ((item.operation === 'isChangePermitted' || item.operation === 'isOperationAllowed') && !item.ok) {
      permissionDetails.push(`${item.operation} code=${item.errorCode}${item.errorMessage.length > 0 ? ` ${item.errorMessage}` : ''}`);
    }
  }
  const channels: WallpaperChannelCapability[] = deriveWallpaperChannelCapabilities({
    wallpaperSyscap: wallpaperSyscap,
    writePermission: writePermission,
    writePermissionDetail: permissionDetails.length > 0 ? permissionDetails.join('；') : '无错误',
    appProvisionType: appProvisionType,
    deviceSdkApi: sdkApiVersion,
  });
  const dynamicChannels: WallpaperChannelCapability[] = channels.filter((c: WallpaperChannelCapability): boolean => {
    return c.channel === 'video' || c.channel === 'live-scene';
  });
  const dynamicWallpaperSupported: boolean = dynamicChannels.some((c: WallpaperChannelCapability): boolean => {
    return c.state === 'available';
  });
  const dynamicWallpaperReason: string = dynamicChannels.map((c: WallpaperChannelCapability): string => {
    return `${c.label}：${c.reason}`;
  }).join('；');

  // 生成结论
  const allOk: number = results.filter((r: WallpaperApplyResult): boolean => r.ok).length;
  const totalApi: number = results.length;
  let summary: string =
    `探针完成: ${allOk}/${totalApi} 项检查通过. `;

  const errors201: number = results.filter(
    (r: WallpaperApplyResult): boolean => r.errorCode === 201
  ).length;
  const errors202: number = results.filter(
    (r: WallpaperApplyResult): boolean => r.errorCode === 202
  ).length;

  if (errors202 > 0) {
    summary += `${errors202} API 返回 error 202 (非系统应用). `;
  }
  if (errors201 > 0) {
    summary += `${errors201} API 返回 error 201 (权限拒绝). `;
  }

  // 运行时证据：本次探测所在设备的 SDK 版本与设备类型、应用身份
  summary += `运行时 SDK API ${sdkApiVersion}，设备类型 ${deviceType}. `;
  summary += `应用 targetVersion ${appTargetVersion > 0 ? appTargetVersion : '未知'}，` +
    `签名类型 ${appProvisionType.length > 0 ? appProvisionType : '未知'}. `;
  // 编译时结论
  summary += `setImage/setVideo/setCustomWallpaper 在当前编译 SDK 类型声明中不可用. `;
  summary += `动态壁纸：${dynamicWallpaperReason}.`;

  return {
    setWallpaperInTypes: setWallpaperInTypes,
    resetInTypes: resetInTypes,
    getFileInTypes: getFileInTypes,
    setImageInTypes: setImageInTypes,
    setVideoInTypes: setVideoInTypes,
    setCustomWallpaperInTypes: setCustomWallpaperInTypes,
    dynamicWallpaperSupported: dynamicWallpaperSupported,
    dynamicWallpaperReason: dynamicWallpaperReason,
    sdkApiVersion: sdkApiVersion,
    deviceType: deviceType,
    appTargetVersion: appTargetVersion,
    appProvisionType: appProvisionType,
    wallpaperSyscap: wallpaperSyscap,
    channels: channels,
    results: results,
    summary: summary
  };
}

/**
 * 预览页使用的轻量权限探测。
 * 诊断页的完整探针还会读取当前壁纸文件、尺寸、颜色和 ID；进入三级预览时
 * 不应重复执行这些读取操作，这里只查询两个明确的写入许可回调。
 */
export async function probeWallpaperWritePermission(): Promise<WallpaperWritePermission> {
  const results: WallpaperApplyResult[] = await Promise.all([
    collectCallbackResult(
      (cb: (error: BusinessError, data: boolean) => void): void => {
        wallpaper.isChangePermitted(cb);
      },
      'isChangePermitted',
    ),
    collectCallbackResult(
      (cb: (error: BusinessError, data: boolean) => void): void => {
        wallpaper.isOperationAllowed(cb);
      },
      'isOperationAllowed',
    ),
  ]);
  for (let i: number = 0; i < results.length; i++) {
    const result: WallpaperApplyResult = results[i];
    const message: string = result.errorMessage;
    if (!result.ok && (result.errorCode === 201 || result.errorCode === 202 ||
      message.indexOf('不允许') >= 0 || message.toLowerCase().indexOf('not permitted') >= 0)) {
      return {
        restricted: true,
        errorCode: result.errorCode,
        errorMessage: message,
      };
    }
  }
  return { restricted: false, errorCode: 0, errorMessage: '' };
}

/**
 * 将本地静态图片提交给系统壁纸服务。
 *
 * 鸿蒙公开 SDK 对第三方应用可能返回 201/202, 调用方应把结果展示给用户；
 * 这里保留真实错误码，避免把“已设置”误报为成功。JPEG/PNG 直接使用沙箱路径；
 * GIF/WebP 通过 ImageKit 解码首帧为 PixelMap 后提交，视频仍由预览页明确禁用此操作。
 */
export function applyLocalWallpaper(
  filePath: string,
  target: WallpaperApplyTarget = WallpaperApplyTarget.SYSTEM,
  options: WallpaperApplyOptions = {},
): Promise<WallpaperApplyResult> {
  if (activeWallpaperApply !== null) {
    return Promise.resolve({
      ok: false,
      operation: 'setWallpaper(local)',
      errorCode: -1,
      errorMessage: '上一条系统壁纸请求仍在处理中，请等待完成后再试',
      rawError: '',
      appliedTargets: [],
    } as WallpaperApplyResult);
  }
  const validationMessage: string = validateStaticWallpaperPath(filePath);
  if (validationMessage.length > 0) {
    const validationResult: WallpaperApplyResult = {
      ok: false,
      operation: 'setWallpaper(local)',
      errorCode: -1,
      errorMessage: validationMessage,
      rawError: '',
    };
    return Promise.resolve(validationResult);
  }
  const normalizedPath: string = filePath.trim();
  const operationPromise: Promise<WallpaperApplyResult> = target === WallpaperApplyTarget.BOTH
    ? applyWallpaperToBothTargets(normalizedPath, options)
    : applyWallpaperToTarget(normalizedPath, target, options);
  const trackedPromise: Promise<WallpaperApplyResult> = operationPromise.then(
    (result: WallpaperApplyResult): WallpaperApplyResult => {
      activeWallpaperApply = null;
      return result;
    },
    (_error: Object): WallpaperApplyResult => {
      activeWallpaperApply = null;
      return {
        ok: false,
        operation: 'setWallpaper(local)',
        errorCode: -1,
        errorMessage: '系统壁纸请求未能完成，请稍后重试',
        rawError: '',
        appliedTargets: [],
      };
    },
  );
  activeWallpaperApply = trackedPromise;
  return trackedPromise;
}

/** 单目标提交后记录系统已接受的目标，不据此推断设备视觉结果。 */
function applyWallpaperToTarget(
  filePath: string,
  target: WallpaperApplyTarget,
  options: WallpaperApplyOptions,
): Promise<WallpaperApplyResult> {
  const wallpaperType: wallpaper.WallpaperType = target === WallpaperApplyTarget.LOCKSCREEN
    ? wallpaper.WallpaperType.WALLPAPER_LOCKSCREEN
    : wallpaper.WallpaperType.WALLPAPER_SYSTEM;
  const operation: string = target === WallpaperApplyTarget.LOCKSCREEN
    ? 'setWallpaper(local,lockscreen)' : 'setWallpaper(local,system)';
  return safeCallAsync((): Promise<void> => {
    return setWallpaperFromOwnedFile(filePath, wallpaperType, options);
  }, operation).then((result: WallpaperApplyResult): WallpaperApplyResult => {
    result.appliedTargets = result.ok ? [target] : [];
    return result;
  });
}

/**
 * 提交应用壁纸目录中的静态图片。
 *
 * setWallpaper 的路径重载只接受 JPEG/PNG；ImageKit 的 PixelMap 重载可以承接
 * GIF/WebP 的首帧。PixelMap 和 ImageSource 必须在系统请求完成后释放，避免重复
 * 设置或进入后台时积累 native 图像内存。带 EXIF 方向的图片先按用户可见方向
 * 计算 Cover 矩形，再将输出 PixelMap 旋转/翻转为正向像素。
 */
async function setWallpaperFromOwnedFile(
  filePath: string,
  wallpaperType: wallpaper.WallpaperType,
  options: WallpaperApplyOptions = {},
): Promise<void> {
  const croppedPixelMap: image.PixelMap | null = await createCoverPixelMap(filePath, options);
  if (croppedPixelMap !== null) {
    try {
      await wallpaper.setWallpaper(croppedPixelMap, wallpaperType);
      return;
    } finally {
      try {
        await croppedPixelMap.release();
      } catch (_error) {
        // 释放失败不应覆盖系统壁纸请求的真实结果。
      }
    }
  }

  const lowerPath: string = filePath.toLowerCase();
  if (lowerPath.endsWith('.jpg') || lowerPath.endsWith('.jpeg') || lowerPath.endsWith('.png')) {
    await wallpaper.setWallpaper(filePath, wallpaperType);
    return;
  }

  const source: image.ImageSource = image.createImageSource(filePath);
  let pixelMap: image.PixelMap | null = null;
  try {
    pixelMap = await source.createPixelMap();
    await wallpaper.setWallpaper(pixelMap, wallpaperType);
  } finally {
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (_error) {
        // 释放失败不应覆盖系统壁纸请求的真实结果。
      }
    }
    try {
      await source.release();
    } catch (_error) {
      // 释放失败不应覆盖系统壁纸请求的真实结果。
    }
  }
}

/**
 * 按系统最小壁纸尺寸生成等比例 Cover PixelMap。
 * 任何尺寸读取、解码或裁切失败都返回 null，让调用方回退到原始静态路径。
 */
async function createCoverPixelMap(
  filePath: string,
  options: WallpaperApplyOptions = {},
): Promise<image.PixelMap | null> {
  let source: image.ImageSource | null = null;
  let pixelMap: image.PixelMap | null = null;
  try {
    const targetWidth: number = await wallpaper.getMinWidth();
    const targetHeight: number = await wallpaper.getMinHeight();
    if (!Number.isFinite(targetWidth) || !Number.isFinite(targetHeight) ||
      targetWidth <= 0 || targetHeight <= 0) {
      return null;
    }
    source = image.createImageSource(filePath);
    const orientation: number = await readExifOrientation(source);
    const info: image.ImageInfo = await source.getImageInfo();
    const orientedSize: ExifSize = orientedImageSize(
      info.size.width,
      info.size.height,
      orientation,
    );
    const plan: WallpaperCropPlan | null = calculateWallpaperCrop(
      orientedSize.width,
      orientedSize.height,
      targetWidth,
      targetHeight,
      options.focusX ?? 0.5,
      options.focusY ?? 0.5,
      options.zoom ?? 1,
    );
    if (plan === null) {
      return null;
    }
    const sourceRect = mapOrientedRectToSource(
      plan.rect,
      info.size.width,
      info.size.height,
      orientation,
    );
    const decodeSize: ExifSize = sourceDecodeSize(plan.targetWidth, plan.targetHeight, orientation);
    pixelMap = await source.createPixelMap({
      desiredSize: { width: decodeSize.width, height: decodeSize.height },
      desiredRegion: {
        x: sourceRect.x,
        y: sourceRect.y,
        size: { width: sourceRect.width, height: sourceRect.height },
      },
      cropAndScaleStrategy: image.CropAndScaleStrategy.CROP_FIRST,
    });
    await applyExifOrientation(pixelMap, orientation);
    const ready: image.PixelMap = pixelMap;
    pixelMap = null;
    return ready;
  } catch (_error) {
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (_releaseError) {
        // 释放失败不应阻止静态壁纸回退路径。
      }
      pixelMap = null;
    }
    return null;
  } finally {
    if (source !== null) {
      try {
        await source.release();
      } catch (_error) {
        // 释放失败不应阻止静态壁纸回退路径。
      }
    }
  }
}

/** EXIF 元数据读取失败时回到无方向，不能阻断普通 Workshop 图片提交。 */
async function readExifOrientation(source: image.ImageSource): Promise<number> {
  try {
    const rawValue: string = await source.getImageProperty(image.PropertyKey.ORIENTATION);
    return normalizeExifOrientation(rawValue);
  } catch (_error) {
    return 1;
  }
}

/** 在 PixelMap 上落实 EXIF 的镜像/旋转，确保提交给系统的是正向像素。 */
async function applyExifOrientation(pixelMap: image.PixelMap, orientation: number): Promise<void> {
  switch (orientation) {
    case 2:
      await pixelMap.flip(true, false);
      break;
    case 3:
      await pixelMap.rotate(180);
      break;
    case 4:
      await pixelMap.flip(false, true);
      break;
    case 5:
      await pixelMap.flip(true, false);
      await pixelMap.rotate(270);
      break;
    case 6:
      await pixelMap.rotate(90);
      break;
    case 7:
      await pixelMap.flip(true, false);
      await pixelMap.rotate(90);
      break;
    case 8:
      await pixelMap.rotate(270);
      break;
    default:
      break;
  }
}

/** 桌面+锁屏按顺序提交；第二步失败时保留第一步已返回的真实成功状态。 */
async function applyWallpaperToBothTargets(
  filePath: string,
  options: WallpaperApplyOptions,
): Promise<WallpaperApplyResult> {
  const systemResult: WallpaperApplyResult = await safeCallAsync((): Promise<void> => {
    return setWallpaperFromOwnedFile(filePath, wallpaper.WallpaperType.WALLPAPER_SYSTEM, options);
  }, 'setWallpaper(local,both:system)');
  if (!systemResult.ok) {
    systemResult.appliedTargets = [];
    return systemResult;
  }
  const lockscreenResult: WallpaperApplyResult = await safeCallAsync((): Promise<void> => {
    return setWallpaperFromOwnedFile(filePath, wallpaper.WallpaperType.WALLPAPER_LOCKSCREEN, options);
  }, 'setWallpaper(local,both:lockscreen)');
  if (!lockscreenResult.ok) {
    return {
      ok: false,
      operation: 'setWallpaper(local,both)',
      errorCode: lockscreenResult.errorCode,
      errorMessage: `桌面已设置；锁屏设置失败${lockscreenResult.errorMessage.length > 0
        ? `：${lockscreenResult.errorMessage}` : ''}`,
      rawError: lockscreenResult.rawError,
      appliedTargets: [WallpaperApplyTarget.SYSTEM],
    };
  }
  return {
    ok: true,
    operation: 'setWallpaper(local,both)',
    errorCode: 0,
    errorMessage: '',
    rawError: '',
    appliedTargets: [WallpaperApplyTarget.SYSTEM, WallpaperApplyTarget.LOCKSCREEN],
  };
}

/**
 * 系统壁纸 API 只接受应用已导入的静态图片副本；GIF/WebP 会先转换为首帧 PixelMap。
 * 服务层再次校验路由传入的路径，避免 UI 参数被绕过后读取外部文件或视频。
 */
function validateStaticWallpaperPath(filePath: string): string {
  const normalizedPath: string = filePath.trim();
  if (normalizedPath.length === 0 || normalizedPath.indexOf('..') >= 0 ||
    normalizedPath.indexOf('file://') === 0) {
    return '壁纸文件路径无效，请从“下载”页重新打开';
  }

  try {
    const context: Context = getAppContext();
    const filesDir: string = context.filesDir.replace(/\/+$/, '');
    const wallpaperRoot: string = `${filesDir}/wallpapers/`;
    if (normalizedPath.indexOf(wallpaperRoot) !== 0) {
      return '仅支持应用内已导入的壁纸文件';
    }
    const lowerPath: string = normalizedPath.toLowerCase();
    if (!(lowerPath.endsWith('.jpg') || lowerPath.endsWith('.jpeg') || lowerPath.endsWith('.png') ||
      lowerPath.endsWith('.apng') || lowerPath.endsWith('.gif') || lowerPath.endsWith('.webp') ||
      lowerPath.endsWith('.avif') || lowerPath.endsWith('.avis') || lowerPath.endsWith('.heic') ||
      lowerPath.endsWith('.heif') || lowerPath.endsWith('.heifs') || lowerPath.endsWith('.bmp') ||
      lowerPath.endsWith('.tif') || lowerPath.endsWith('.tiff') || lowerPath.endsWith('.jxl') ||
      lowerPath.endsWith('.mng'))) {
      return '系统壁纸会按设备 ImageSource 能力处理 JPEG、PNG、GIF、WebP、APNG、AVIF、HEIF 等图片；未知容器会被拒绝';
    }
    const stat: fileIo.Stat = fileIo.statSync(normalizedPath);
    if (stat.size <= 0) {
      return '壁纸文件为空，请重新导入';
    }
  } catch (_error) {
    return '壁纸文件不可读取，请重新导入';
  }
  return '';
}
