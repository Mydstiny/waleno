/**
 * ProxyHttpPolicy.ets — 应用内代理请求路由策略。
 *
 * 开启加速后，本应用发出的所有公网 HTTP(S) 请求都走应用内代理（不影响系统和其他应用）；
 * 本机、局域网地址与后端控制面保持直连，带 userinfo 的 URL 一律不代理。
 */
import { connection } from '@kit.NetworkKit';
import { proxyConfigStore } from './ProxyConfigStore';

const OFFICIAL_STEAM_COMMUNITY_BASE_URL = 'https://steamcommunity.com';
const DEFAULT_STEAM_COMMUNITY_BASE_URL = 'https://steamcommunity.com';
// 这些域名只承载 Steam 登录、Workshop 元数据和预览资源。WebView 的
// ProxyController 也使用同一组规则，避免把应用内代理扩大成系统代理。
const STEAM_PROXY_HOSTS: string[] = [
  'steamcommunity.com',
  'steamusercontent.com',
  'steamuserimages-a.akamaihd.net',
  'steamstatic.com',
  'store.steampowered.com',
];
const STEAM_COMMUNITY_PROXY_PATHS: string[] = [
  '/workshop/',
  '/sharedfiles/',
  '/my/',
  '/profiles/',
  '/id/',
  '/openid/',
  '/login/',
];

export class ProxyHttpPolicy {
  static proxyForUrl(url: string): boolean | connection.HttpProxy {
    if (!ProxyHttpPolicy.shouldUseProxyForUrl(url)) {
      return false;
    }
    return {
      host: proxyConfigStore.getListenHost(),
      port: proxyConfigStore.getListenPort(),
      exclusionList: [],
    } as connection.HttpProxy;
  }

  static shouldUseProxyForUrl(url: string): boolean {
    const enabled = AppStorage.get<boolean>('proxyEnabled') === true;
    if (!enabled) {
      return false;
    }
    const normalizedUrl = url.trim().toLowerCase();
    if (normalizedUrl.length === 0 || !ProxyHttpPolicy.isHttpUrl(normalizedUrl)) {
      return false;
    }
    const hostname = ProxyHttpPolicy.hostnameOf(normalizedUrl);
    if (hostname.length === 0) {
      return false;
    }
    if (ProxyHttpPolicy.isLocalHost(hostname)) {
      return false;
    }
    // 后端是控制面（局域网或自建服务），不送入代理节点。
    const backendHost = ProxyHttpPolicy.hostFromBase((AppStorage.get<string>('apiBaseUrl') ?? '').toLowerCase());
    if (backendHost.length > 0 && hostname === backendHost) {
      return false;
    }
    return true;
  }

  /** 本机、局域网、链路本地与 .local 主机不走代理。 */
  static isLocalHost(hostname: string): boolean {
    if (hostname === 'localhost' || hostname === '::1' || hostname === '[::1]' || hostname.endsWith('.local')) {
      return true;
    }
    if (hostname.startsWith('127.') || hostname.startsWith('10.') || hostname.startsWith('192.168.') ||
      hostname.startsWith('169.254.')) {
      return true;
    }
    const match = hostname.match(/^172\.(\d{1,3})\./);
    if (match !== null) {
      const second = Number(match[1]);
      return second >= 16 && second <= 31;
    }
    return false;
  }

  /** 解析主机名；含 userinfo（@）的 URL 返回空串，调用方据此拒绝代理。 */
  private static hostnameOf(url: string): string {
    const schemeEnd = url.indexOf('://');
    if (schemeEnd < 0) {
      return '';
    }
    const authorityStart = schemeEnd + 3;
    let authorityEnd = url.length;
    const markers: string[] = ['/', '?', '#'];
    for (let i = 0; i < markers.length; i++) {
      const index = url.indexOf(markers[i], authorityStart);
      if (index >= 0) {
        authorityEnd = Math.min(authorityEnd, index);
      }
    }
    const authority = url.substring(authorityStart, authorityEnd);
    if (authority.indexOf('@') >= 0) {
      return '';
    }
    if (authority.startsWith('[')) {
      const close = authority.indexOf(']');
      return close > 0 ? authority.substring(0, close + 1) : '';
    }
    return authority.split(':')[0];
  }

  /** ArkWeb 直连规则：本机与局域网地址绕过代理，其余全部走应用内代理。 */
  static webBypassRules(): string[] {
    return ['<local>', 'localhost', '127.0.0.1', '[::1]', '10.*', '192.168.*', '172.16.*', '172.17.*',
      '172.18.*', '172.19.*', '172.20.*', '172.21.*', '172.22.*', '172.23.*', '172.24.*', '172.25.*',
      '172.26.*', '172.27.*', '172.28.*', '172.29.*', '172.30.*', '172.31.*', '169.254.*', '*.local'];
  }

  /** 返回应用设置中配置的 Workshop 访问源，不依赖 ApiClient，避免循环导入。 */
  static getConfiguredBaseUrl(): string {
    const stored: string | undefined = AppStorage.get<string>('steamCommunityBaseUrl');
    const raw = stored !== undefined && stored.trim().length > 0
      ? stored.trim()
      : DEFAULT_STEAM_COMMUNITY_BASE_URL;
    return ProxyHttpPolicy.trimTrailingSlash(raw);
  }

  /** 将允许的 Steam 域名转换为 ArkWeb 的反向 bypass 规则。 */
  static allowedWebProxyHosts(): string[] {
    const hosts: string[] = [];
    for (let i = 0; i < STEAM_PROXY_HOSTS.length; i++) {
      hosts.push(STEAM_PROXY_HOSTS[i]);
      hosts.push(`*.${STEAM_PROXY_HOSTS[i]}`);
    }
    const configuredHost = ProxyHttpPolicy.hostFromBase(ProxyHttpPolicy.getConfiguredBaseUrl());
    if (configuredHost.length > 0 && hosts.indexOf(configuredHost) < 0) {
      hosts.push(configuredHost);
      hosts.push(`*.${configuredHost}`);
    }
    return hosts;
  }

  private static startsWithBase(url: string, baseUrl: string): boolean {
    if (baseUrl.length === 0) {
      return false;
    }
    const normalizedBase = ProxyHttpPolicy.trimTrailingSlash(baseUrl);
    return url === normalizedBase || url.indexOf(normalizedBase + '/') === 0;
  }

  private static isAllowedSteamPath(url: string, baseUrl: string): boolean {
    const normalizedBase = ProxyHttpPolicy.trimTrailingSlash(baseUrl);
    if (!ProxyHttpPolicy.startsWithBase(url, normalizedBase)) {
      return false;
    }

    // 根地址可以用于 Workshop 首页；除此之外必须命中明确的产品路径。
    // 不能把 '/' 当作 startsWith 前缀，否则任意 Steam 社区路径都会被代理。
    const suffix = url.substring(normalizedBase.length);
    let pathEnd = suffix.length;
    const queryIndex = suffix.indexOf('?');
    const hashIndex = suffix.indexOf('#');
    if (queryIndex >= 0) {
      pathEnd = Math.min(pathEnd, queryIndex);
    }
    if (hashIndex >= 0) {
      pathEnd = Math.min(pathEnd, hashIndex);
    }
    const requestPath = suffix.substring(0, pathEnd);
    if (requestPath === '' || requestPath === '/') {
      return true;
    }
    return STEAM_COMMUNITY_PROXY_PATHS.some((allowedPath: string): boolean =>
      requestPath.indexOf(allowedPath) === 0);
  }

  private static matchesHost(url: string, host: string): boolean {
    const originPrefix = '://';
    const schemeEnd = url.indexOf(originPrefix);
    if (schemeEnd < 0) {
      return false;
    }
    const authorityStart = schemeEnd + originPrefix.length;
    let authorityEnd = url.length;
    const slash = url.indexOf('/', authorityStart);
    const query = url.indexOf('?', authorityStart);
    if (slash >= 0) {
      authorityEnd = Math.min(authorityEnd, slash);
    }
    if (query >= 0) {
      authorityEnd = Math.min(authorityEnd, query);
    }
    const authority = url.substring(authorityStart, authorityEnd);
    // 不接受 URL userinfo，避免把携带账号信息的地址误判为可信 Steam 主机，
    // 也避免应用内代理意外处理含凭据的 URL。
    if (authority.indexOf('@') >= 0) {
      return false;
    }
    const hostname = authority.split(':')[0];
    return hostname === host || hostname.endsWith(`.${host}`);
  }

  private static hostFromBase(baseUrl: string): string {
    const schemeEnd = baseUrl.indexOf('://');
    if (schemeEnd < 0) {
      return '';
    }
    const authorityStart = schemeEnd + 3;
    let authorityEnd = baseUrl.length;
    const slash = baseUrl.indexOf('/', authorityStart);
    if (slash >= 0) {
      authorityEnd = slash;
    }
    const authority = baseUrl.substring(authorityStart, authorityEnd).split('@').pop() ?? '';
    return authority.split(':')[0];
  }

  private static isHttpUrl(url: string): boolean {
    return url.indexOf('https://') === 0 || url.indexOf('http://') === 0;
  }

  private static trimTrailingSlash(value: string): string {
    let end = value.length;
    while (end > 0 && value.charAt(end - 1) === '/') {
      end--;
    }
    return value.substring(0, end);
  }
}
