/**
 * FeedbackCommunityPolicy.ets — QQ 反馈群二维码的远端清单约束。
 *
 * 二维码不打包进 HAP。服务端只需要更新清单里的版本和图片地址，客户端
 * 会带上版本参数重新下载，避免旧图片被系统或 CDN 复用。
 */

export const FEEDBACK_QQ_MANIFEST_URL: string =
  'https://lijiong.online/feedback/chanlian.json';
export const FEEDBACK_QQ_ASSET_PREFIX: string =
  'https://lijiong.online/feedback/';
export const FEEDBACK_QQ_MAX_AGE_MS: number = 7 * 24 * 60 * 60 * 1000;
export const FEEDBACK_QQ_MAX_BYTES: number = 10 * 1024 * 1024;
export const FEEDBACK_QQ_CLOCK_SKEW_MS: number = 5 * 60 * 1000;
export const FEEDBACK_QQ_GROUP_NUMBER: string = '1080915572';

export interface FeedbackCommunityManifest {
  version: string;
  issuedAt: number;
  expiresAt: number;
  qrImageUrl: string;
  joinUrl: string;
  title: string;
  notice: string;
  groupNumber: string;
}

export interface FeedbackCommunityValidation {
  ok: boolean;
  message: string;
  manifest: FeedbackCommunityManifest | null;
}

function stringValue(value: Object | undefined): string {
  return typeof value === 'string' ? value as string : '';
}

function numberValue(value: Object | undefined): number {
  return typeof value === 'number' ? value as number : 0;
}

function isHttpsUrl(value: string): boolean {
  return value.indexOf('https://') === 0;
}

export function isFeedbackCommunityManifestUrl(value: string): boolean {
  if (value.indexOf(FEEDBACK_QQ_ASSET_PREFIX) !== 0) {
    return false;
  }
  const queryIndex: number = value.indexOf('?');
  const path: string = queryIndex >= 0 ? value.slice(0, queryIndex) : value;
  return path.endsWith('.json');
}

export function isFeedbackCommunityQrImageUrl(value: string): boolean {
  return value.indexOf(FEEDBACK_QQ_ASSET_PREFIX) === 0;
}

export function validateFeedbackCommunityManifest(
  payload: Object,
  now: number
): FeedbackCommunityValidation {
  if (payload === null || payload === undefined || typeof payload !== 'object' || Array.isArray(payload)) {
    return { ok: false, message: '云端二维码清单格式无效', manifest: null };
  }
  const raw: Record<string, Object> = payload as Record<string, Object>;
  const issuedAt: number = numberValue(raw['issuedAt']);
  const expiresAt: number = numberValue(raw['expiresAt']);
  const version: string = stringValue(raw['version']);
  const qrImageUrl: string = stringValue(raw['qrImageUrl']);
  const joinUrl: string = stringValue(raw['joinUrl']);
  if (issuedAt <= 0 || expiresAt <= issuedAt) {
    return { ok: false, message: '云端二维码时间戳无效', manifest: null };
  }
  if (expiresAt - issuedAt > FEEDBACK_QQ_MAX_AGE_MS) {
    return { ok: false, message: '云端二维码有效期超过 7 天', manifest: null };
  }
  if (issuedAt > now + FEEDBACK_QQ_CLOCK_SKEW_MS) {
    return { ok: false, message: '云端二维码发布时间异常', manifest: null };
  }
  if (expiresAt <= now) {
    return { ok: false, message: '二维码已过期，请刷新后重试', manifest: null };
  }
  if (!isFeedbackCommunityQrImageUrl(qrImageUrl)) {
    return { ok: false, message: '二维码地址必须来自受信任的反馈资源地址', manifest: null };
  }
  if (joinUrl !== '' && !isHttpsUrl(joinUrl)) {
    return { ok: false, message: 'QQ群跳转地址必须使用 HTTPS', manifest: null };
  }
  return {
    ok: true,
    message: '',
    manifest: {
      version: version || expiresAt.toString(),
      issuedAt: issuedAt,
      expiresAt: expiresAt,
      qrImageUrl: qrImageUrl,
      joinUrl: joinUrl,
      title: stringValue(raw['title']) || '加入 QQ 反馈群',
      notice: stringValue(raw['notice']) || '二维码由服务器维护，请使用 QQ 扫描。',
      groupNumber: stringValue(raw['groupNumber']) || FEEDBACK_QQ_GROUP_NUMBER,
    }
  };
}

export function feedbackCommunityImageUrl(manifest: FeedbackCommunityManifest): string {
  const separator: string = manifest.qrImageUrl.indexOf('?') >= 0 ? '&' : '?';
  return manifest.qrImageUrl + separator + 'v=' + encodeURIComponent(manifest.version);
}

export function feedbackCommunityRemainingText(expiresAt: number, now: number): string {
  const remainingMs: number = expiresAt - now;
  if (remainingMs <= 0) {
    return '已过期';
  }
  const remainingHours: number = Math.ceil(remainingMs / (60 * 60 * 1000));
  if (remainingHours < 24) {
    return '将在约 ' + remainingHours.toString() + ' 小时后更新';
  }
  return '将在约 ' + Math.ceil(remainingHours / 24).toString() + ' 天后更新';
}
