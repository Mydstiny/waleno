/**
 * BackendAccess.ets — 自建后端的访问令牌与连通性检查。
 *
 * 令牌只存系统安全存储（Asset Store），运行时留在内存，不写偏好、不进日志；
 * 只随发往所配置后端的请求携带。
 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { http } from '@kit.NetworkKit';

const ALIAS: string = 'waleno_backend_access_token';
const CHECK_TIMEOUT_MS: number = 9000;
/** 令牌对应的接口地址；换了地址后旧令牌不会发给新主机。 */
let current: string = '';
let owner: string = '';

export type BackendCheckId = 'reach' | 'token' | 'tool' | 'steam';
export type BackendCheckState = 'waiting' | 'running' | 'ok' | 'failed';

export interface BackendCheckResult {
  ok: boolean;
  /** 失败所在的检查项；成功时无意义。 */
  failed: BackendCheckId;
  message: string;
}

interface ConfigFields {
  download_enabled?: boolean;
  downloader_available?: boolean;
  steam_session_configured?: boolean;
}

function bytes(text: string): Uint8Array { return new util.TextEncoder().encodeInto(text); }

function root(url: string): string { return url.trim().replace(/\/+$/, '').toLowerCase(); }

/** 启动时读入；没有保存过或读取失败时按没有令牌处理。 */
export async function loadBackendToken(): Promise<void> {
  try {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, bytes(ALIAS));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    query.set(asset.Tag.RETURN_LIMIT, 1);
    const found: asset.AssetMap[] = await asset.query(query);
    const secret: Uint8Array | undefined = found.length > 0 ? found[0].get(asset.Tag.SECRET) as Uint8Array : undefined;
    if (secret === undefined) { return; }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(secret);
    const split: number = text.indexOf('\n');
    if (split > 0) { owner = text.substring(0, split); current = text.substring(split + 1); }
  } catch (_error) {
    // 没有保存过令牌。
  }
}

export async function saveBackendToken(url: string, token: string): Promise<boolean> {
  try {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, bytes(ALIAS));
    try { await asset.remove(query); } catch (_missing) {}
    if (token.length > 0) {
      const item: asset.AssetMap = new Map();
      item.set(asset.Tag.ALIAS, bytes(ALIAS));
      item.set(asset.Tag.SECRET, bytes(`${root(url)}\n${token}`));
      item.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      await asset.add(item);
    }
    owner = root(url);
    current = token;
    return true;
  } catch (_error) {
    return false;
  }
}

/** 给发往 baseUrl 的请求加上令牌；地址与令牌不匹配时不加。 */
export function withBackendAuth(baseUrl: string, headers: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  Object.keys(headers).forEach((key: string): void => { out[key] = headers[key]; });
  if (current.length > 0 && root(baseUrl) === owner) { out['Authorization'] = `Bearer ${current}`; }
  return out;
}

async function get(url: string, token: string): Promise<http.HttpResponse> {
  const request: http.HttpRequest = http.createHttp();
  try {
    const header: Record<string, string> = { 'Accept': 'application/json' };
    if (token.length > 0) { header['Authorization'] = `Bearer ${token}`; }
    return await request.request(url, { method: http.RequestMethod.GET, header, connectTimeout: CHECK_TIMEOUT_MS,
      readTimeout: CHECK_TIMEOUT_MS, usingCache: false, usingProxy: false });
  } finally {
    request.destroy();
  }
}

/** 依次检查能否连上、令牌是否有效、下载组件和 Steam 会话；onStep 在每项开始与通过时回调。 */
export async function checkBackend(url: string, token: string, onStep: (id: BackendCheckId, state: BackendCheckState) => void): Promise<BackendCheckResult> {
  const base: string = url.trim().replace(/\/+$/, '');
  const fail = (failed: BackendCheckId, message: string): BackendCheckResult => { onStep(failed, 'failed'); return { ok: false, failed, message }; };
  onStep('reach', 'running');
  try {
    const health: http.HttpResponse = await get(`${base}/api/v1/health`, '');
    if (health.responseCode !== 200 || String(health.result).indexOf('uptime_seconds') < 0) { return fail('reach', '这个地址有响应，但不是 Waleno 后端'); }
  } catch (_error) {
    return fail('reach', '连不上这个地址，请检查 80 和 443 端口是否放行、证书是否已生成');
  }
  onStep('reach', 'ok');
  onStep('token', 'running');
  let config: ConfigFields = {};
  try {
    const reply: http.HttpResponse = await get(`${base}/api/v1/config`, token);
    if (reply.responseCode === 401) { return fail('token', '访问令牌不对，请重新复制 AI 返回的两行'); }
    if (reply.responseCode !== 200) { return fail('token', '后端暂时无法响应，请稍后重试'); }
    config = JSON.parse(String(reply.result)) as ConfigFields;
  } catch (_error) {
    return fail('token', '后端暂时无法响应，请稍后重试');
  }
  onStep('token', 'ok');
  onStep('tool', 'running');
  if (config.download_enabled !== true || config.downloader_available !== true) { return fail('tool', '后端缺少下载组件，请让 AI 重新执行安装步骤'); }
  onStep('tool', 'ok');
  onStep('steam', 'running');
  if (config.steam_session_configured !== true) { return fail('steam', '还没有扫码登录 Steam，请返回上一步完成'); }
  onStep('steam', 'ok');
  return { ok: true, failed: 'steam', message: '' };
}
