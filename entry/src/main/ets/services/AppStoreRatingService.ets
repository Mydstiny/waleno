/**
 * AppStoreRatingService.ets — 「去应用市场评分」：优先拉起应用市场的应用内评分弹窗，不可用时打开应用详情页。
 *
 * 评分弹窗要求用户登录华为账号且本版本未评价过；这些情况给出提示，不再跳转详情页打扰用户。
 * 不读取、不保存任何账号信息。
 */
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { commentManager, productViewManager } from '@kit.AppGalleryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'AppStoreRating';
export const APP_BUNDLE_NAME: string = 'com.wallpaperengine.probe';

export type AppStoreRatingOutcome = 'dialog' | 'details' | 'already-rated' | 'sign-in' | 'failed';

/** 评分弹窗错误码 → 结果；只有“已评价”和“未登录”不再回退详情页。 */
export function ratingOutcomeForCode(code: number): AppStoreRatingOutcome {
  if (code === 1021500007 || code === 1021500008 || code === 1021500009) { return 'already-rated'; }
  if (code === 1021500006) { return 'sign-in'; }
  return 'failed';
}

/** 结果对应的提示（中文原文，界面经翻译表输出）；拉起成功时不提示。 */
export function ratingOutcomeMessage(outcome: AppStoreRatingOutcome): string {
  if (outcome === 'already-rated') { return '你已经评价过当前版本，感谢支持'; }
  if (outcome === 'sign-in') { return '登录华为账号后即可在应用市场评分'; }
  if (outcome === 'failed') { return '暂时无法打开应用市场，请稍后重试'; }
  return '';
}

function errorCode(error: Object): number {
  const code: number | undefined = (error as BusinessError).code;
  return typeof code === 'number' ? code : -1;
}

const DETAILS_SETTLE_MS: number = 450;

function openDetails(context: common.UIAbilityContext): Promise<boolean> {
  return new Promise<boolean>((resolve: (value: boolean) => void): void => {
    let settled: boolean = false;
    let settleTimer: number = -1;
    const finish = (ok: boolean): void => {
      if (settled) { return; }
      settled = true;
      if (settleTimer !== -1) {
        clearTimeout(settleTimer);
        settleTimer = -1;
      }
      resolve(ok);
    };
    try {
      // 给异步 onError 留出短暂结算窗口，避免立即 resolve(true) 吞掉拉起失败。
      settleTimer = setTimeout((): void => {
        settleTimer = -1;
        finish(true);
      }, DETAILS_SETTLE_MS);
      productViewManager.loadProduct(context, { parameters: { bundleName: APP_BUNDLE_NAME } }, {
        onError: (error: BusinessError): void => {
          hilog.warn(DOMAIN, TAG, 'details failed code=%{public}d', error.code);
          finish(false);
        },
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'details threw code=%{public}d', errorCode(error as Object));
      finish(false);
    }
  });
}

/** 先试应用内评分弹窗，系统或应用市场不支持时打开应用市场详情页。 */
export async function openAppStoreRating(context: common.UIAbilityContext): Promise<AppStoreRatingOutcome> {
  try {
    await commentManager.showCommentDialog(context);
    return 'dialog';
  } catch (error) {
    const code: number = errorCode(error as Object);
    hilog.info(DOMAIN, TAG, 'comment dialog code=%{public}d', code);
    const outcome: AppStoreRatingOutcome = ratingOutcomeForCode(code);
    if (outcome !== 'failed') { return outcome; }
  }
  return (await openDetails(context)) ? 'details' : 'failed';
}
