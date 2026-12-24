/**
 * SteamLibraryBridge.ets — Steam 用户库 JS 注入桥接
 *
 * 通过官方 Steam origin 的本地 WebView JS 注入读取订阅/收藏。
 * 合规边界:
 *   - 不获取、不记录、不传输 Cookie 文本
 *   - 仅从页面 DOM 提取 workshop ID 列表
 *   - 所有操作在设备本地 WebView 内完成
 */
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { buildSteamOfficialCommunityUrl } from '../services/ApiClient';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0011;
const TAG = 'SteamLibraryBridge';
const MAX_LIBRARY_PAGES: number = 20;
const MAX_LIBRARY_IDS: number = 200;
const BRIDGE_READY_FALLBACK_MS: number = 5000;
/** 单次页面脚本执行上限；ArkWeb 卡住时由本组件结束该次尝试，不能让提取链路无声挂起。 */
const PAGE_SCRIPT_TIMEOUT_MS: number = 6000;
/** 同一页面的脚本失败（超时或异常）允许的重试次数；耗尽后向宿主报告错误。 */
const MAX_PAGE_SCRIPT_FAILURES: number = 2;
/** 页面脚本反复失败时交给宿主的统一提示。 */
const PAGE_SCRIPT_FAILED_MESSAGE: string = 'Steam 社区页面响应超时，请检查网络加速后重试';
/**
 * ArkWeb 在 1~3px 的隐藏视口中可能只创建空白文档而不完成主框架加载。
 * 用户库桥接不需要可见，但需要一个真实渲染视口来执行页面 DOM/JS。
 */
export const STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT: number = 320;

/** 订阅页面 URL */
export function subscriptionsUrl(page: number = 1): string {
  const normalizedPage: number = Math.max(1, Math.floor(page));
  return buildSteamOfficialCommunityUrl(`/my/myworkshopfiles/?appid=431960&sort=score&browsefilter=mysubscriptions&view=imagewall&browsesort=mysubscriptions&p=${normalizedPage}`);
}
/** 收藏页面 URL */
export function favoritesUrl(page: number = 1): string {
  const normalizedPage: number = Math.max(1, Math.floor(page));
  return buildSteamOfficialCommunityUrl(`/my/myworkshopfiles/?appid=431960&sort=score&browsefilter=myfavorites&view=imagewall&browsesort=myfavorites&p=${normalizedPage}`);
}

interface SteamLibraryExtraction {
  steamId: string;
  url: string;
  ids: string[];
}

export interface SteamLibraryMergeResult {
  ids: string[];
  addedCount: number;
}

/**
 * 合并一页本地 WebView 提取结果。
 * 仅接受数字 Workshop ID，去重并限制总量，避免异常 DOM 或无限分页占满内存。
 */
export function mergeSteamLibraryIds(
  existingIds: string[],
  pageIds: string[],
  maxIds: number = MAX_LIBRARY_IDS,
): SteamLibraryMergeResult {
  const merged: string[] = existingIds.slice(0, Math.max(0, maxIds));
  const seen: Set<string> = new Set<string>(merged);
  let addedCount: number = 0;
  for (let i: number = 0; i < pageIds.length && merged.length < maxIds; i++) {
    if (typeof pageIds[i] !== 'string') { continue; }
    const id: string = pageIds[i].trim();
    if (!/^\d+$/.test(id) || seen.has(id)) {
      continue;
    }
    merged.push(id);
    seen.add(id);
    addedCount++;
  }
  return { ids: merged, addedCount: addedCount };
}

export interface SteamLibraryCursor {
  page: number;
  after: string;
  previousIds: string[];
}

export function firstLibraryCursor(): SteamLibraryCursor {
  return { page: 1, after: '', previousIds: [] };
}

interface LibraryWindowStep {
  ids: string[];
  followingPage: boolean;
  continuation: SteamLibraryCursor | null;
  error: string;
}

/** One bounded window. A full window may end inside a Steam page. Resume after the last consumed ID. */
export function readLibraryWindowPage(
  collected: string[], raw: string[], page: number, start: SteamLibraryCursor,
  itemLimit: number = MAX_LIBRARY_IDS, pageLimit: number = MAX_LIBRARY_PAGES,
): LibraryWindowStep {
  const ids: string[] = collected.slice();
  const result: LibraryWindowStep = { ids: ids, followingPage: false, continuation: null, error: '' };
  if (raw.length === 0) { return result; }
  const pageIds: string[] = mergeSteamLibraryIds([], raw, raw.length).ids;
  if (pageIds.length === 0) {
    result.error = '解析提取结果失败';
    return result;
  }
  let offset: number = 0;
  if (page === start.page && start.after.length > 0) {
    const boundary: number = pageIds.indexOf(start.after);
    if (boundary < 0) {
      result.error = 'Steam 列表顺序已改变，请返回开头重新读取';
      return result;
    }
    offset = boundary + 1;
  }
  const seen: Set<string> = new Set<string>(start.previousIds.concat(ids));
  let last: string = start.after;
  for (let i: number = offset; i < pageIds.length; i++) {
    const id: string = pageIds[i];
    if (seen.has(id)) { continue; }
    if (ids.length === itemLimit) {
      result.continuation = { page: page, after: last, previousIds: ids.slice() };
      return result;
    }
    ids.push(id);
    seen.add(id);
    last = id;
  }
  if (ids.length >= itemLimit || page - start.page + 1 >= pageLimit) {
    if (ids.length === 0) {
      result.error = 'Steam 分页没有前进，请返回开头重新读取';
    } else {
      result.continuation = { page: page + 1, after: '', previousIds: ids.slice() };
    }
  } else {
    result.followingPage = true;
  }
  return result;
}

/** 识别 Steam 登录重定向，兼容官方页面和用户配置的访问源。 */
export function isSteamLoginPageUrl(url: string): boolean {
  let route: string = url.trim().toLowerCase();
  const hashIndex: number = route.indexOf('#');
  if (hashIndex >= 0) {
    route = route.substring(0, hashIndex);
  }
  const queryIndex: number = route.indexOf('?');
  if (queryIndex >= 0) {
    route = route.substring(0, queryIndex);
  }
  const schemeIndex: number = route.indexOf('://');
  if (schemeIndex >= 0) {
    const pathIndex: number = route.indexOf('/', schemeIndex + 3);
    route = pathIndex >= 0 ? route.substring(pathIndex) : '/';
  }
  return /(?:^|\/)(?:login(?:\/home)?|openid\/login(?:form)?)\/?$/.test(route);
}

export type SteamLibraryPageStatus = 'ready' | 'login' | 'unavailable';

interface SteamLibraryPageStatusSnapshot {
  url: string;
  title: string;
  body: string;
  readyState: string;
  /** 页面顶部是否出现已登录账号入口（#account_pulldown）。 */
  signedIn: boolean;
  /** 页面是否出现登录入口链接；未登录的公开视图通常同时具备这两个特征。 */
  loginLink: boolean;
  anchors: number;
  /** 页面已显式渲染 Steam 空列表文案，无需继续空转滚动重试。 */
  explicitEmpty: boolean;
}

/** 只返回用户库路由的粗粒度类别，供诊断日志使用，不包含账号路径或查询参数。 */
function libraryRouteKind(url: string): string {
  const route: string = url.trim().toLowerCase();
  if (route.indexOf('/my/') >= 0) {
    return 'my';
  }
  if (route.indexOf('/profiles/') >= 0) {
    return 'profiles';
  }
  if (route.indexOf('/id/') >= 0) {
    return 'id';
  }
  return 'other';
}

/**
 * 把 WebView 页面状态归一化为用户库可处理的三种结果。
 * 受保护页面不能静默落入“空列表”，否则用户会误以为没有订阅/收藏。
 */
export function classifySteamLibraryPageStatus(
  url: string,
  title: string,
  body: string,
  configuredRoot: string = '',
): SteamLibraryPageStatus {
  if (isSteamLoginPageUrl(url)) {
    return 'login';
  }
  const statusText: string = `${title} ${body}`.trim().toLowerCase();
  const loginMarkers: string[] = [
    'please sign in to',
    'sign in to view',
    'log in to steam',
    'you must be logged in',
    'you need to be logged in',
    '请先登录',
    '登录后查看',
  ];
  for (let i: number = 0; i < loginMarkers.length; i++) {
    if (statusText.indexOf(loginMarkers[i]) >= 0) {
      return 'login';
    }
  }
  const unavailableMarkers: string[] = [
    'err_failed',
    'err_name_not_resolved',
    'err_internet_disconnected',
    'dns_probe',
    'net::err_',
    '无法访问此网站',
    'access denied',
    '403 forbidden',
    'too many requests',
    'rate limit',
    'temporarily unavailable',
    'service unavailable',
    'bad gateway',
    '连接被拒绝',
    '请求过于频繁',
    '服务不可用',
  ];
  for (let i: number = 0; i < unavailableMarkers.length; i++) {
    if (statusText.indexOf(unavailableMarkers[i]) >= 0) {
      return 'unavailable';
    }
  }
  const normalizedUrl: string = url.trim().toLowerCase();
  let normalizedRoot: string = configuredRoot.trim().toLowerCase();
  while (normalizedRoot.length > 0 && normalizedRoot.charAt(normalizedRoot.length - 1) === '/') {
    normalizedRoot = normalizedRoot.substring(0, normalizedRoot.length - 1);
  }
  const onConfiguredRoot: boolean = normalizedRoot.length > 0 &&
    (normalizedUrl === normalizedRoot || normalizedUrl.indexOf(normalizedRoot + '/') === 0);
  const onSteamRoot: boolean = normalizedUrl.indexOf('steamcommunity.com') >= 0;
  if (normalizedUrl === 'about:blank' ||
    (body.trim().length === 0 && (onConfiguredRoot || onSteamRoot))) {
    return 'unavailable';
  }
  return 'ready';
}

/**
 * 判断镜像与官方源之间的同一路由重定向。
 * 只允许用户配置源和官方 Steam Community，避免把任意外站当成当前页面。
 */
export function isEquivalentSteamLibraryUrl(
  currentUrl: string,
  targetUrl: string,
  configuredRoot: string,
): boolean {
  const current: string = normalizeSteamNavigationUrl(currentUrl);
  const target: string = normalizeSteamNavigationUrl(targetUrl);
  if (current === target) {
    return true;
  }
  const currentRoute: string = steamLibraryRoute(current, configuredRoot);
  const targetRoute: string = steamLibraryRoute(target, configuredRoot);
  if (currentRoute.length === 0 || targetRoute.length === 0) {
    return false;
  }
  if (currentRoute === targetRoute) {
    return true;
  }
  // Steam 可能在同一路由上补充语言、地区或默认分页参数；这些查询变化
  // 不应阻止当前用户库页面的 DOM 提取。路径与归一化页码仍必须一致。
  if (steamLibraryPath(currentRoute) === steamLibraryPath(targetRoute)) {
    const targetFilter: string = steamLibraryQueryValue(targetRoute, 'browsefilter');
    const currentFilter: string = steamLibraryQueryValue(currentRoute, 'browsefilter');
    if (targetFilter.length > 0 && currentFilter.length > 0 && targetFilter !== currentFilter) {
      return false;
    }
    if (steamLibraryNormalizedPage(currentRoute) !== steamLibraryNormalizedPage(targetRoute)) {
      return false;
    }
    return true;
  }
  return isSteamProfileLibraryAlias(currentRoute, targetRoute);
}

function normalizeSteamNavigationUrl(url: string): string {
  let normalized: string = url.trim().toLowerCase();
  const hashIndex: number = normalized.indexOf('#');
  if (hashIndex >= 0) {
    normalized = normalized.substring(0, hashIndex);
  }
  while (normalized.length > 0 && normalized.charAt(normalized.length - 1) === '/') {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

function steamLibraryRoute(url: string, configuredRoot: string): string {
  const normalizedConfiguredRoot: string = normalizeSteamNavigationUrl(configuredRoot);
  const officialRoot: string = 'https://steamcommunity.com';
  if (url === normalizedConfiguredRoot || url.indexOf(normalizedConfiguredRoot + '/') === 0) {
    return normalizeSteamLibraryRoute(url.substring(normalizedConfiguredRoot.length));
  }
  if (url === officialRoot || url.indexOf(officialRoot + '/') === 0) {
    return normalizeSteamLibraryRoute(url.substring(officialRoot.length));
  }
  return '';
}

/**
 * Steam 会把第一页的 p=1 省略，且可能重排查询参数；这些变化不代表离开了
 * 当前用户库路由。只归一化路由和分页参数，不读取或保存任何会话字段。
 */
function normalizeSteamLibraryRoute(route: string): string {
  const queryIndex: number = route.indexOf('?');
  if (queryIndex < 0) {
    return route;
  }
  const path: string = route.substring(0, queryIndex);
  const query: string = route.substring(queryIndex + 1);
  const parts: string[] = query.split('&').filter((part: string): boolean => {
    const normalizedPart: string = part.trim().toLowerCase();
    return normalizedPart.length > 0 && normalizedPart !== 'p=1';
  });
  parts.sort();
  return parts.length > 0 ? `${path}?${parts.join('&')}` : path;
}

function steamLibraryPath(route: string): string {
  const queryIndex: number = route.indexOf('?');
  return queryIndex >= 0 ? route.substring(0, queryIndex) : route;
}

function steamLibraryQueryValue(route: string, name: string): string {
  const queryIndex: number = route.indexOf('?');
  if (queryIndex < 0) {
    return '';
  }
  const query: string = route.substring(queryIndex + 1).split('#')[0].toLowerCase();
  const marker: string = `${name.toLowerCase()}=`;
  const parts: string[] = query.split('&');
  for (let i = 0; i < parts.length; i++) {
    if (parts[i].indexOf(marker) === 0) {
      return parts[i].substring(marker.length);
    }
  }
  return '';
}

function steamLibraryNormalizedPage(route: string): string {
  const rawPage: string = steamLibraryQueryValue(route, 'p');
  return rawPage.length === 0 || rawPage === '1' ? '1' : rawPage;
}

/**
 * 登录后的 Steam 可能把 /my/ 用户库重定向到 /id/<profile>/myworkshopfiles/。
 * 只接受明确的 Wallpaper Engine appid、当前库筛选器和归一化页码，拒绝其它个人资料页。
 */
function isSteamProfileLibraryAlias(currentRoute: string, targetRoute: string): boolean {
  const currentPath: string = trimRouteSlashes(steamLibraryPath(currentRoute));
  const targetPath: string = trimRouteSlashes(steamLibraryPath(targetRoute));
  const profileLibrarySuffix: string = '/myworkshopfiles';
  if (currentPath.length <= profileLibrarySuffix.length ||
    currentPath.substring(currentPath.length - profileLibrarySuffix.length) !== profileLibrarySuffix) {
    return false;
  }
  if (steamLibraryNormalizedPage(currentRoute) !== steamLibraryNormalizedPage(targetRoute)) {
    return false;
  }
  if (steamLibraryQueryValue(currentRoute, 'appid') !== '431960') {
    return false;
  }
  const filter: string = steamLibraryQueryValue(currentRoute, 'browsefilter');
  if (targetPath === '/my/subscriptions') {
    return filter === 'mysubscriptions';
  }
  if (targetPath === '/my/myworkshopfiles') {
    const targetFilter: string = steamLibraryQueryValue(targetRoute, 'browsefilter');
    return targetFilter.length > 0 && filter === targetFilter;
  }
  return false;
}

function trimRouteSlashes(route: string): string {
  let normalized: string = route;
  while (normalized.length > 1 && normalized.charAt(normalized.length - 1) === '/') {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/**
 * 从当前页面 DOM 提取 workshop ID 列表。
 *
 * Steam 社区订阅/收藏页面中, 每个壁纸项的链接格式为:
 *   /sharedfiles/filedetails/?id=XXXXXXXX
 * 正则匹配所有唯一 ID。
 */
const EXTRACT_SCRIPT: string = `
(function() {
  try {
    var anchors = document.querySelectorAll('a[href*="sharedfiles/filedetails"], [data-publishedfileid]');
    var ids = [];
    var seen = {};
    function appendId(candidate) {
      if (candidate && /^\\d+$/.test(candidate) && !seen[candidate]) {
        seen[candidate] = true;
        ids.push(candidate);
      }
    }
    function hasWallpaperEngineAppId(context) {
      return /(?:data-appid|appid)[^0-9]{0,32}431960/.test(context);
    }
    var pageIsWallpaperEngine = /(?:[?&])appid=431960(?:&|$)/i.test(window.location.search || '');
    for (var i = 0; i < anchors.length; i++) {
      var anchor = anchors[i];
      var href = anchor.getAttribute('href') || '';
      var dataId = anchor.getAttribute('data-publishedfileid') || '';
      var appid = anchor.getAttribute('data-appid') || '';
      if (!appid && anchor.closest('[data-appid]')) {
        appid = anchor.closest('[data-appid]').getAttribute('data-appid') || '';
      }
      if (appid !== '431960' && !(appid === '' && pageIsWallpaperEngine)) {
        continue;
      }
      var match = href.match(/[?&]id=(\\d+)/);
      if (!match && dataId.match(/^\\d+$/)) {
        match = [dataId, dataId];
      }
      if (!match) {
        continue;
      }
      appendId(match[1]);
    }
    // 某些新版 Steam 页面把卡片链接放入脚本/模板而不是 a 节点。
    // 已锁定 appid 的用户库 URL 可以安全接收无 data-appid 的新 DOM 卡片；其它页面
    // 仍必须在链接附近看到 Wallpaper Engine 的 appid，不能把整页其它 Workshop ID 带回来。
    var html = document.documentElement.innerHTML || '';
    var htmlPattern = /sharedfiles\\/filedetails\\/\\?id=(\\d+)/g;
    var htmlMatch;
    while ((htmlMatch = htmlPattern.exec(html)) !== null) {
      var contextStart = Math.max(0, htmlMatch.index - 768);
      var contextEnd = Math.min(html.length, htmlPattern.lastIndex + 768);
      if (pageIsWallpaperEngine || hasWallpaperEngineAppId(html.substring(contextStart, contextEnd))) {
        appendId(htmlMatch[1]);
      }
    }
    var steamId = typeof window.g_steamID === 'string' ? window.g_steamID : '';
    return JSON.stringify({ steamId: steamId, url: window.location.href || '', ids: ids });
  } catch (e) {
    return '{}';
  }
})()
`;

/** 判断 ArkWeb 是否落到了网络错误页，而不是 Steam 的真实空列表。 */
const PAGE_STATUS_SCRIPT: string = `
(function() {
  try {
    var bodyText = document.body && document.body.innerText ? document.body.innerText.substring(0, 1500) : '';
    var emptyBox = document.querySelector('#mainContents_sharedfiles #no_items .inventory_msg_content');
    var emptyText = emptyBox ? (emptyBox.textContent || '').trim() : '';
    var explicitEmpty = /^(?:no matching files were found(?: for |[.!])|未找到符合.{0,180}的文件[。.!！]?)/i.test(emptyText) ||
      !!document.querySelector('.workshopBrowseEmpty, .no_items_found, #no_items_message') ||
      /(?:you have no subscriptions|you do not have any favorite|no items matching your search|没有找到符合|您还没有订阅|您没有收藏|暂无订阅|暂无收藏)/i.test(bodyText);
    return JSON.stringify({
      url: window.location.href || '',
      title: document.title || '',
      body: bodyText.substring(0, 800),
      readyState: document.readyState || '',
      // 只返回布尔值和数量：区分“已登录”与“未登录的公开视图”，不返回账号信息。
      signedIn: !!document.querySelector('#account_pulldown'),
      loginLink: !!document.querySelector('a[href*="/login/"]'),
      anchors: document.querySelectorAll('a').length,
      explicitEmpty: explicitEmpty
    });
  } catch (e) {
    return '{}';
  }
})()
`;

/**
 * Steam Library Bridge 组件
 *
 * 在隐藏 WebView 中加载 Steam 社区页面,
 * 通过 JS 注入提取订阅/收藏 ID 列表。
 */
@Component
export struct SteamLibraryBridge {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** 桥接组件创建完成后回传实例，页面用它触发刷新。 */
  onReady?: (bridge: SteamLibraryBridge) => void;
  /** 提取完成的回调 */
  onIdsExtracted?: (ids: string[], steamId: string, continuation: SteamLibraryCursor | null) => void;
  /** 分页提取进度回调；只返回页码和数量，不返回页面文本或会话信息。 */
  onProgress?: (pageNumber: number, collectedCount: number) => void;
  /** 应用前台恢复后通知宿主重新武装本轮超时保护。 */
  onResumed?: (operation: string) => void;
  /** 错误回调 */
  onError?: (message: string) => void;
  /** 当前操作: 'subscriptions' | 'favorites' | 'none' */
  @State currentOp: string = 'none';
  /** 是否正在加载 */
  @State isBusy: boolean = false;
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  private webController: webview.WebviewController = new webview.WebviewController();
  private targetUrl: string = '';
  private extractTimer: number = -1;
  private extractAttempt: number = 0;
  private readonly maxExtractAttempts: number = 5;
  /** 当前页面连续出现的脚本失败次数（超时或异常），成功提取一次即清零。 */
  private pageScriptFailures: number = 0;
  private pageNumber: number = 1;
  private windowStart: SteamLibraryCursor = firstLibraryCursor();
  private previousPage: string = '';
  private collectedIds: string[] = [];
  /** 每轮用户库加载的代次；旧 WebView/JS 回调不得写入新一轮结果。 */
  private operationSequence: number = 0;
  private pausedOperation: string = 'none';
  private expectedSteamId: string = '';
  /** ArkWeb 初始 about:blank 完成后才允许宿主调用 loadSubscriptions/loadFavorites。 */
  private bridgeReadyNotified: boolean = false;
  private bridgeReadyTimer: number = -1;
  /** 追踪所有尚未结束的页面脚本超时定时器，便于取消或离场时统一释放。 */
  private activeScriptTimers: Set<number> = new Set<number>();
  /** 当前页是否已触发过一次 onPageEnd 提取，避免重复加载事件引发重叠提取。 */
  private pageExtractionArmed: boolean = false;
  private loadMilestone: number = 0;
  /** 最近一次状态检测是否命中 Steam 显式空列表标记。 */
  private lastPageExplicitEmpty: boolean = false;
  /** 宿主进度状态重绘时保持当前 Steam 页面，不回退到 about:blank。 */
  @State private webSource: string = 'about:blank';

  /** 应用后台暂停当前分页提取，前台按原始用户库类型恢复。 */
  private onAppBackgroundChange(): void {
    if (this.appInBackground) {
      if (this.isBusy && this.currentOp !== 'none') {
        this.pausedOperation = this.currentOp;
        this.pauseForBackground();
      }
      return;
    }
    const operation: string = this.pausedOperation;
    if (operation === 'subscriptions') {
      this.pausedOperation = 'none';
      this.loadSubscriptions(this.expectedSteamId, this.windowStart);
    } else if (operation === 'favorites') {
      this.pausedOperation = 'none';
      this.loadFavorites(this.expectedSteamId, this.windowStart);
    }
    if (operation !== 'none' && this.onResumed) {
      this.onResumed(operation);
    }
  }

  build() {
    Column() {
      Web({ src: this.webSource, controller: this.webController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        // 用户库只需要 DOM 存储读取受保护页面，不使用 Web SQL 持久化。
        .databaseAccess(false)
        // 用户库只读取 Steam 页面 DOM，不加载应用本地文件；关闭 file:// 访问，
        // 避免远程 Steam 页面获得不必要的应用文件读取能力。
        .fileAccess(false)
        .width('100%')
        .height('100%')
        .onPageBegin(() => {
          hilog.info(DOMAIN, TAG, 'Steam library page begin');
        })
        .onProgressChange((event) => {
          const milestone: number = Math.floor(event.newProgress / 25);
          if (this.isBusy && !this.appInBackground && this.pageExtractionArmed &&
            milestone > this.loadMilestone && this.isCurrentTargetPage()) {
            this.loadMilestone = milestone;
            this.notifyProgress();
          }
        })
        .onPageVisible((event) => {
          if (this.isBusy && !this.appInBackground && this.pageExtractionArmed && this.isCurrentTargetPage(event.url)) {
            this.pageExtractionArmed = false;
            this.notifyProgress();
            this.scheduleExtraction(this.operationSequence);
          }
        })
        .onPageEnd((event) => {
          if (!this.bridgeReadyNotified && !this.isBusy && this.currentOp === 'none') {
            this.notifyBridgeReady();
            return;
          }
          if (!this.isBusy || this.appInBackground) {
            return;
          }
          if (isSteamLoginPageUrl(event.url)) {
            this.finishError('Steam 登录已失效，请重新登录');
            return;
          }
          if (!this.isCurrentTargetPage(event.url)) {
            return;
          }
          if (!this.pageExtractionArmed) {
            return;
          }
          this.pageExtractionArmed = false;
          hilog.info(DOMAIN, TAG, 'Page end, scheduling extraction');
          this.scheduleExtraction(this.operationSequence);
        })
        .onErrorReceive((event) => {
          if (!this.isBusy || this.appInBackground) {
            return;
          }
          let isMainFrame: boolean = true;
          let errorCode: number = 0;
          let requestUrl: string = '';
          try {
            isMainFrame = event.request.isMainFrame();
            errorCode = event.error.getErrorCode();
            requestUrl = event.request.getRequestUrl();
          } catch (_error) {
            // 旧版 ArkWeb 事件字段不可用时保持主框架错误的保守处理。
          }
          if (!isMainFrame) {
            return;
          }
          // 旧分页页面的错误可能晚于下一页 loadUrl 回调到达；只有仍指向
          // 当前目标页时才允许结束本轮提取，避免把新一页误判为网络失败。
          if (!this.isCurrentTargetPage(requestUrl)) {
            return;
          }
          hilog.warn(DOMAIN, TAG, `Steam library main-frame load error: ${errorCode}`);
          this.cancelLoad();
          this.isBusy = false;
          if (this.onError) {
            this.onError('Steam 社区页面无法打开，请检查网络加速');
          }
        })
    }
    .width('100%')
    .height('100%')
  }

  aboutToAppear(): void {
    this.bridgeReadyNotified = false;
    if (this.bridgeReadyTimer !== -1) {
      clearTimeout(this.bridgeReadyTimer);
    }
    // 正常路径由 about:blank 的 onPageEnd 通知；保留一个有界兜底，兼容
    // 某些 ArkWeb 版本不回调初始空白页完成事件的情况。
    this.bridgeReadyTimer = setTimeout((): void => {
      this.bridgeReadyTimer = -1;
      this.notifyBridgeReady();
    }, BRIDGE_READY_FALLBACK_MS);
  }

  /**
   * 开始加载订阅页面并提取 ID。
   */
  loadSubscriptions(steamId: string, cursor: SteamLibraryCursor = firstLibraryCursor()): void {
    this.startLibraryOperation('subscriptions', steamId, cursor);
  }

  /**
   * 开始加载收藏页面并提取 ID。
   */
  loadFavorites(steamId: string, cursor: SteamLibraryCursor = firstLibraryCursor()): void {
    this.startLibraryOperation('favorites', steamId, cursor);
  }

  /** 订阅与收藏共用同一条分页提取流程；同一时刻只允许一轮提取。 */
  private startLibraryOperation(operation: string, steamId: string, cursor: SteamLibraryCursor): void {
    if (this.isBusy) { return; }
    if (!/^\d{17}$/.test(steamId)) {
      this.finishError('Steam 登录已失效，请重新登录');
      return;
    }
    this.expectedSteamId = steamId;
    this.pausedOperation = 'none';
    this.operationSequence += 1;
    this.isBusy = true;
    this.currentOp = operation;
    this.windowStart = cursor;
    this.pageNumber = cursor.page;
    this.previousPage = '';
    this.collectedIds = [];
    this.extractAttempt = 0;
    this.pageScriptFailures = 0;
    this.lastPageExplicitEmpty = false;
    this.pageExtractionArmed = true;
    this.loadMilestone = 0;
    this.targetUrl = this.libraryPageUrl(this.pageNumber);
    if (this.webSource !== this.targetUrl) {
      this.webSource = this.targetUrl;
    }
    this.notifyProgress();
    try {
      this.webController.loadUrl(this.targetUrl);
    } catch (_error) {
      this.finishError('Steam 社区页面无法打开');
    }
  }

  /** 按当前用户库类型生成第 page 页的地址。 */
  private libraryPageUrl(page: number): string {
    return this.currentOp === 'favorites' ? favoritesUrl(page) : subscriptionsUrl(page);
  }

  /** 让页面超时/离开时释放当前加载状态，并清除后台待恢复标记，保证下一次重试干净启动。 */
  cancelLoad(): void {
    this.windowStart = firstLibraryCursor();
    this.previousPage = '';
    this.pausedOperation = 'none';
    this.operationSequence += 1;
    this.stopWebView();
    this.clearPendingTimers();
    this.isBusy = false;
    this.currentOp = 'none';
    this.targetUrl = '';
    this.extractAttempt = 0;
    this.pageScriptFailures = 0;
    this.pageExtractionArmed = false;
    this.lastPageExplicitEmpty = false;
    this.pageNumber = 1;
    this.collectedIds = [];
  }

  /**
   * 延迟执行提取, 确保动态内容加载完成。
   */
  private scheduleExtraction(operationSequence: number): void {
    if (this.extractTimer !== -1) {
      clearTimeout(this.extractTimer);
    }
    this.extractTimer = setTimeout((): void => {
      this.extractTimer = -1;
      this.executeExtraction(operationSequence);
    }, 1600);
  }

  /**
   * 执行 JS 注入提取 ID。
   */
  private executeExtraction(operationSequence: number): void {
    if (!this.isCurrentOperation(operationSequence)) {
      return;
    }
    this.runPageScript(PAGE_STATUS_SCRIPT)
      .then((statusResult: string) => {
        if (!this.isCurrentOperation(operationSequence)) {
          return;
        }
        const pageStatus: SteamLibraryPageStatusSnapshot = this.parsePageStatus(statusResult);
        const pageClassification: SteamLibraryPageStatus = classifySteamLibraryPageStatus(
          pageStatus.url,
          pageStatus.title,
          pageStatus.body,
          buildSteamOfficialCommunityUrl('/'),
        );
        if (pageClassification === 'login') {
          this.finishError('Steam 登录已失效，请重新登录');
          return;
        }
        if (this.extractAttempt === 0) {
          // 每页只记录一次布尔值和路由类别，用于区分“真实空列表”和“未登录的公开视图”。
          hilog.info(DOMAIN, TAG, `Page status ${pageClassification} on ${this.currentOp} page ${this.pageNumber} route=${libraryRouteKind(pageStatus.url)} signedIn=${pageStatus.signedIn} loginLink=${pageStatus.loginLink} anchors=${pageStatus.anchors}`);
        }
        if (pageClassification === 'ready' && !pageStatus.signedIn && pageStatus.loginLink) {
          // 未登录时 Steam 返回公开视图，私密订阅/收藏会表现为空列表；必须报告重新授权，不能当作“没有内容”。
          this.finishError('Steam 登录已失效，请重新登录');
          return;
        }
        if (pageClassification === 'unavailable') {
          this.finishError('Steam 社区暂时无法访问，请检查网络加速');
          return;
        }
        if (!this.isCurrentTargetPage(pageStatus.url) || pageStatus.readyState === 'loading') {
          if (this.extractAttempt < this.maxExtractAttempts) {
            this.extractAttempt++;
            this.scheduleExtraction(operationSequence);
          } else {
            this.finishError('Steam 社区页面仍在加载，请稍后重试');
          }
          return;
        }
        this.lastPageExplicitEmpty = pageStatus.explicitEmpty;
        if (pageStatus.explicitEmpty) {
          hilog.info(DOMAIN, TAG, 'Steam library explicit empty page');
        }
        this.extractIdsFromPage(operationSequence);
      })
      .catch((_e: Error) => {
        // 状态检查超时或失败时不直接放弃：先按脚本失败预算重试，避免网络抖动误报。
        this.retryAfterScriptFailure(operationSequence, PAGE_SCRIPT_FAILED_MESSAGE);
      });
  }

  private extractIdsFromPage(operationSequence: number): void {
    if (!this.isCurrentOperation(operationSequence)) {
      return;
    }
    this.runPageScript(EXTRACT_SCRIPT)
      .then((result: string) => {
        if (!this.isCurrentOperation(operationSequence)) {
          return;
        }
        this.pageScriptFailures = 0;
        try {
          let json: string = result;
          if (json.length > 0 && json.charAt(0) === '"') {
            json = JSON.parse(json) as string;
          }
          const decoded: SteamLibraryExtraction = JSON.parse(json) as SteamLibraryExtraction;
          if (decoded.steamId !== this.expectedSteamId) {
            this.finishError('Steam 登录账户无法核对，请重新登录');
            return;
          }
          if (!Array.isArray(decoded.ids) || typeof decoded.url !== 'string' || !this.isCurrentTargetPage(decoded.url)) {
            this.finishError('解析提取结果失败');
            return;
          }
          const ids: string[] = decoded.ids;
          const pageKey: string = ids.join(',');
          const repeated: boolean = pageKey.length > 0 && pageKey === this.previousPage;
          const step: LibraryWindowStep = readLibraryWindowPage(this.collectedIds, ids, this.pageNumber, this.windowStart);
          if (repeated) {
            if (this.collectedIds.length === 0) {
              this.finishError('Steam 分页没有前进，请返回开头重新读取');
              return;
            }
            step.followingPage = false;
            step.continuation = { page: this.pageNumber, after: '', previousIds: this.collectedIds.slice() };
          }
          if (step.error.length > 0) {
            this.finishError(step.error);
            return;
          }
          this.collectedIds = step.ids;
          this.notifyProgress();
          hilog.info(DOMAIN, TAG, `Extracted ${ids.length} IDs from ${this.currentOp} page ${this.pageNumber}`);
          if (ids.length === 0 && !this.lastPageExplicitEmpty && this.extractAttempt < this.maxExtractAttempts) {
            this.extractAttempt++;
            this.webController.runJavaScript('window.scrollTo(0, document.body.scrollHeight);')
              .catch(() => {
                // 页面不允许滚动时仍继续下一次提取。
              });
            this.scheduleExtraction(operationSequence);
            return;
          }

          if (ids.length === 0 && !this.lastPageExplicitEmpty) {
            this.finishError('Steam 未确认此页为空，请稍后刷新用户库');
            return;
          }
          if (step.followingPage) {
            this.previousPage = pageKey;
            this.pageNumber++;
            this.extractAttempt = 0;
            this.lastPageExplicitEmpty = false;
            this.pageExtractionArmed = true;
            this.loadMilestone = 0;
            this.targetUrl = this.libraryPageUrl(this.pageNumber);
            if (this.webSource !== this.targetUrl) {
              this.webSource = this.targetUrl;
            }
            try {
              this.webController.loadUrl(this.targetUrl);
              return;
            } catch (_error) {
              this.finishError('Steam 社区下一页无法打开');
              return;
            }
          }
          this.isBusy = false;
          this.currentOp = 'none';
          this.targetUrl = '';
          this.pageExtractionArmed = false;
          this.lastPageExplicitEmpty = false;
          // 复制快照后再回调，随后断开内部引用，防止后续操作与回调方共享同一数组。
          this.collectedIds = this.collectedIds.slice();
          if (this.onIdsExtracted) {
            this.onIdsExtracted(this.collectedIds, this.expectedSteamId, step.continuation);
          }
          this.collectedIds = [];
        } catch (_e) {
          this.finishError('解析提取结果失败');
        }
      })
      .catch((_e: Error) => {
        this.retryAfterScriptFailure(operationSequence, PAGE_SCRIPT_FAILED_MESSAGE);
      });
  }

  private parsePageStatus(rawResult: string): SteamLibraryPageStatusSnapshot {
    const emptySnapshot: SteamLibraryPageStatusSnapshot = {
      url: '',
      title: '',
      body: '',
      readyState: '',
      signedIn: false,
      loginLink: false,
      anchors: 0,
      explicitEmpty: false,
    };
    let json: string = rawResult;
    if (json.length > 0 && json.charAt(0) === '"') {
      try {
        json = JSON.parse(json) as string;
      } catch (_error) {
        return emptySnapshot;
      }
    }
    try {
      const parsed: Record<string, Object> = JSON.parse(json) as Record<string, Object>;
      return {
        url: (parsed['url'] as string) ?? '',
        title: (parsed['title'] as string) ?? '',
        body: (parsed['body'] as string) ?? '',
        readyState: (parsed['readyState'] as string) ?? '',
        signedIn: (parsed['signedIn'] as boolean) ?? false,
        loginLink: (parsed['loginLink'] as boolean) ?? false,
        anchors: (parsed['anchors'] as number) ?? 0,
        explicitEmpty: (parsed['explicitEmpty'] as boolean) ?? false,
      };
    } catch (_error) {
      return emptySnapshot;
    }
  }

  private finishError(message: string): void {
    this.pausedOperation = 'none';
    this.operationSequence += 1;
    this.stopWebView();
    this.clearPendingTimers();
    this.isBusy = false;
    this.currentOp = 'none';
    this.targetUrl = '';
    this.pageExtractionArmed = false;
    this.lastPageExplicitEmpty = false;
    if (this.onError) {
      this.onError(message);
    }
  }

  /**
   * 执行页面脚本并设置上限。ArkWeb 页面卡住时 runJavaScript 可能永不返回，
   * 这里让调用方拿到明确的失败，由提取流程有限重试或报告错误，而不是无声挂起。
   */
  private runPageScript(script: string): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (reason?: Object) => void): void => {
      let settled: boolean = false;
      const timer: number = setTimeout((): void => {
        this.activeScriptTimers.delete(timer);
        if (!settled) {
          settled = true;
          reject(new Error('page script timeout'));
        }
      }, PAGE_SCRIPT_TIMEOUT_MS);
      this.activeScriptTimers.add(timer);
      this.webController.runJavaScript(script)
        .then((result: string): void => {
          this.activeScriptTimers.delete(timer);
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            resolve(result);
          }
        })
        .catch((error: Error): void => {
          this.activeScriptTimers.delete(timer);
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            reject(error);
          }
        });
    });
  }

  /** 清理提取延迟与在途脚本超时定时器，避免离场或取消后残留句柄。 */
  private clearPendingTimers(): void {
    if (this.extractTimer !== -1) {
      clearTimeout(this.extractTimer);
      this.extractTimer = -1;
    }
    this.activeScriptTimers.forEach((timerId: number): void => {
      clearTimeout(timerId);
    });
    this.activeScriptTimers.clear();
  }

  /** 后台暂停提取：停止当前加载但保留 pausedOperation 以便前台续接。 */
  private pauseForBackground(): void {
    this.operationSequence += 1;
    this.stopWebView();
    this.clearPendingTimers();
    this.isBusy = false;
    this.currentOp = 'none';
    this.targetUrl = '';
    this.extractAttempt = 0;
    this.pageScriptFailures = 0;
    this.pageExtractionArmed = false;
    this.lastPageExplicitEmpty = false;
    this.pageNumber = 1;
    this.collectedIds = [];
  }

  /** 页面脚本超时或失败：有限重试同一页面；耗尽后结束本轮并报告错误，不返回不完整结果。 */
  private retryAfterScriptFailure(operationSequence: number, message: string): void {
    if (!this.isCurrentOperation(operationSequence)) {
      return;
    }
    this.pageScriptFailures += 1;
    if (this.pageScriptFailures > MAX_PAGE_SCRIPT_FAILURES) {
      hilog.warn(DOMAIN, TAG, `Page script failed ${this.pageScriptFailures} times on page ${this.pageNumber}`);
      this.finishError(message);
      return;
    }
    hilog.warn(DOMAIN, TAG, `Page script failed on page ${this.pageNumber}, retrying`);
    this.scheduleExtraction(operationSequence);
  }

  /** 取消或离场时停止当前页面，避免 Steam 用户库在后台继续加载。 */
  private stopWebView(): void {
    try {
      this.webController.stop();
    } catch (_error) {
      // WebView 尚未挂载或正在释放时无需重复处理。
    }
  }

  private notifyProgress(): void {
    if (this.onProgress) {
      this.onProgress(this.pageNumber, this.collectedIds.length);
    }
  }

  private isCurrentOperation(operationSequence: number): boolean {
    return this.isBusy && operationSequence === this.operationSequence;
  }

  /** 页面结束回调可能晚于下一页 loadUrl；只处理当前目标页面。 */
  private isCurrentTargetPage(completedUrl: string = ''): boolean {
    if (this.targetUrl.length === 0) {
      return false;
    }
    try {
      const currentUrl: string = this.normalizePageUrl(completedUrl.length > 0
        ? completedUrl
        : this.webController.getUrl());
      if (isSteamLoginPageUrl(currentUrl)) {
        return true;
      }
      const equivalent: boolean = isEquivalentSteamLibraryUrl(
        currentUrl,
        this.normalizePageUrl(this.targetUrl),
        buildSteamOfficialCommunityUrl('/'),
      );
      return equivalent;
    } catch (_error) {
      return true;
    }
  }

  private normalizePageUrl(url: string): string {
    let normalized: string = url.trim().toLowerCase();
    const hashIndex: number = normalized.indexOf('#');
    if (hashIndex >= 0) {
      normalized = normalized.substring(0, hashIndex);
    }
    while (normalized.length > 0 && normalized.charAt(normalized.length - 1) === '/') {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  aboutToDisappear(): void {
    this.pausedOperation = 'none';
    if (this.bridgeReadyTimer !== -1) {
      clearTimeout(this.bridgeReadyTimer);
      this.bridgeReadyTimer = -1;
    }
    this.bridgeReadyNotified = false;
    this.cancelLoad();
  }

  private notifyBridgeReady(): void {
    if (this.bridgeReadyNotified || this.onReady === undefined) {
      return;
    }
    this.bridgeReadyNotified = true;
    if (this.bridgeReadyTimer !== -1) {
      clearTimeout(this.bridgeReadyTimer);
      this.bridgeReadyTimer = -1;
    }
    this.onReady(this);
  }
}
