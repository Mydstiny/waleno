/**
 * SteamAuthService.ets — Steam OpenID 登录服务
 *
 * 通过 WebView 内嵌 Steam 官方登录页完成 OpenID 认证。
 * WebView 登录态由 ArkWeb CookieManager 管理; 本服务持久化已验证的 SteamID 和展示信息。
 *
 * 流程:
 *   1. 调用 getLoginUrl() 生成 Steam OpenID 登录 URL
 *   2. WebView 加载该 URL, 用户在 Steam 官方页面登录
 *   3. WebView 拦截回调 URL, 提取 SteamID64
 *   4. 保存 SteamID 到 Preferences, 不保存 Cookie/Token
 *
 * ArkTS strict mode: 禁止 any
 */
import { preferences } from '@kit.ArkData';
import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ProxyHttpPolicy } from './proxy/ProxyHttpPolicy';
import { clearSteamLibraryCache } from './SteamLibraryCache';

const DOMAIN = 0x000C;
const TAG = 'SteamAuthService';

/** Preferences store 名称 */
const STORE_NAME: string = 'steam_auth';

/** 存储 key */
const KEY_STEAM_ID: string = 'steam_id';
const KEY_STEAM_NAME: string = 'steam_name';
const KEY_STEAM_AVATAR: string = 'steam_avatar';
const KEY_STEAM_LEVEL: string = 'steam_level';
const KEY_STEAM_BADGE_COUNT: string = 'steam_badge_count';
const KEY_STEAM_AVATAR_FRAME: string = 'steam_avatar_frame';
const KEY_IS_LOGGED_IN: string = 'is_logged_in';
/**
 * 单条身份快照。旧字段仍会写入，便于从已经发布的版本迁移；读取时优先
 * 使用快照，避免多个异步键在进程被系统回收时出现半写入状态。
 */
const KEY_IDENTITY_SNAPSHOT: string = 'steam_identity_snapshot';
const APP_AUTH_VERSION: string = 'steamAuthVersion';
const PROFILE_REFRESH_INTERVAL_MS: number = 10 * 60 * 1000;

/** Steam OpenID 参数 */
const STEAM_OPENID_URL: string = 'https://steamcommunity.com/openid/login';
const DEFAULT_STEAM_COMMUNITY_BASE_URL: string = 'https://steamcommunity.com';
const OPENID_NS: string = 'http://specs.openid.net/auth/2.0';
const RETURN_URL: string = 'https://steamcommunity.com/'; // 登录成功后的回调
const STEAM_SESSION_EXPIRED_MESSAGE: string = 'Steam 登录已失效，请重新登录';
const STEAM_ID_PATTERN: RegExp = /^\d{17}$/;
const STEAM_ASSET_URL_PATTERN: RegExp =
  /^https:\/\/(?:(?:[a-z0-9-]+\.)*steamstatic\.com|(?:images\.)?steamusercontent\.com|steamuserimages-a\.akamaihd\.net|steamcdn-a\.akamaihd\.net)(?:\/|$)/i;

/** 最近游玩的游戏（公开资料“最新动态”）。 */
export interface SteamRecentGame {
  name: string;
  capsuleUrl: string;
  /** 例如“总时数 17.9 小时”。 */
  totalText: string;
  /** 例如“最后运行日期：9 月 28 日”或“过去 2 周 6.6 小时”。 */
  lastText: string;
}

/** 公开资料计数（游戏、好友、徽章、评测、截图等），标签保持 Steam 返回的本地化文案。 */
export interface SteamProfileCount {
  label: string;
  value: string;
}

/** 公开资料扩展信息：只来自公开 profile 页面与 ?xml=1，不含任何会话或凭据。 */
export interface SteamProfileExtras {
  /** online | offline | in-game */
  onlineState: string;
  statusText: string;
  inGameName: string;
  memberSince: string;
  location: string;
  realName: string;
  summary: string;
  vacBanned: boolean;
  tradeBanned: boolean;
  limitedAccount: boolean;
  counts: SteamProfileCount[];
  recentPlaytime: string;
  recentGames: SteamRecentGame[];
  /** 静态背景图（动态背景时为海报帧），用于头卡与回退显示。 */
  backgroundUrl: string;
  /** 动态背景视频（mp4）；账号面板沉浸底图开启时循环播放，截取铺满。 */
  backgroundVideoUrl: string;
}

export function emptySteamProfileExtras(): SteamProfileExtras {
  return {
    onlineState: '', statusText: '', inGameName: '', memberSince: '', location: '', realName: '', summary: '',
    vacBanned: false, tradeBanned: false, limitedAccount: false, counts: [], recentPlaytime: '',
    recentGames: [], backgroundUrl: '', backgroundVideoUrl: '',
  };
}

/** 用户信息 */
export interface SteamUserInfo {
  steamId: string;    // SteamID64
  displayName: string;
  avatarUrl: string;
  profileLevel: number;
  badgeCount: number;
  badges: SteamBadgeInfo[];
  avatarFrameUrl: string;
  profileUrl: string;
  extras?: SteamProfileExtras;
}

/** 公开 Steam 徽章摘要；只保存公开图片地址和展示名称。 */
export interface SteamBadgeInfo {
  imageUrl: string;
  title: string;
}

export interface SteamPublicProfileInfo {
  displayName: string;
  avatarUrl: string;
  profileLevel: number;
  badgeCount: number;
  badges: SteamBadgeInfo[];
  avatarFrameUrl: string;
  extras?: SteamProfileExtras;
  /** 内部刷新标记：公开资料请求成功时，即使徽章列表为空也应视为权威结果。 */
  authoritative?: boolean;
}

interface SteamIdentitySnapshot {
  steamId: string;
  displayName: string;
  avatarUrl: string;
  profileLevel: number;
  badgeCount: number;
  badges: SteamBadgeInfo[];
  avatarFrameUrl: string;
  extras?: SteamProfileExtras;
}

/** SteamID64 使用标准的 17 位十进制形式。 */
export function isValidSteamId(steamId: string): boolean {
  return STEAM_ID_PATTERN.test(steamId.trim());
}

/** 从持久化身份快照中安全读取 SteamID，兼容旧版本和部分写入状态。 */
function parsePersistedSteamId(rawSnapshot: string): string {
  if (rawSnapshot.length === 0) {
    return '';
  }
  try {
    const parsed: Record<string, Object> = JSON.parse(rawSnapshot) as Record<string, Object>;
    const steamId: string = ((parsed['steamId'] as string) ?? '').trim();
    return isValidSteamId(steamId) ? steamId : '';
  } catch (_error) {
    return '';
  }
}

/**
 * 生成 Steam OpenID 登录 URL。
 * 用户在 WebView 中打开此 URL 完成登录。
 */
export function getLoginUrl(): string {
  const params: string[] = [
    'openid.ns=' + encodeURIComponent(OPENID_NS),
    'openid.mode=checkid_setup',
    'openid.return_to=' + encodeURIComponent(RETURN_URL),
    'openid.realm=' + encodeURIComponent(RETURN_URL),
    'openid.identity=' + encodeURIComponent(OPENID_NS + '/identifier_select'),
    'openid.claimed_id=' + encodeURIComponent(OPENID_NS + '/identifier_select'),
  ];
  return STEAM_OPENID_URL + '?' + params.join('&');
}

/**
 * 公开资料请求跟随 Workshop 访问源；OpenID 验签仍固定使用官方端点。
 * 这样用户配置镜像/自建反代时，头像、名称和挂件刷新不会绕过同一访问源。
 */
function configuredSteamCommunityBaseUrl(): string {
  const stored: string | undefined = AppStorage.get<string>('steamCommunityBaseUrl');
  const raw: string = stored !== undefined && stored.trim().length > 0
    ? stored.trim()
    : DEFAULT_STEAM_COMMUNITY_BASE_URL;
  let end: number = raw.length;
  while (end > 0 && raw.charAt(end - 1) === '/') {
    end--;
  }
  return raw.substring(0, end);
}

function configuredSteamProfileUrl(steamId: string, xml: boolean = false): string {
  return `${configuredSteamCommunityBaseUrl()}/profiles/${steamId}${xml ? '?xml=1' : ''}`;
}

/** 判断用户库 WebView 是否报告了已失效的 Steam 会话。 */
export function isSteamSessionExpiredMessage(message: string): boolean {
  return message.trim() === STEAM_SESSION_EXPIRED_MESSAGE;
}

/**
 * 从回调 URL 中提取 SteamID64。
 *
 * Steam OpenID 登录成功后回调 URL 包含:
 *   openid.claimed_id=https://steamcommunity.com/openid/id/7656119XXXXXXXXXX
 */
export function extractSteamId(callbackUrl: string): string {
  const claimedId: string = queryValue(callbackUrl, 'openid.claimed_id');
  const match: RegExpMatchArray | null =
    claimedId.match(/^https?:\/\/steamcommunity\.com\/openid\/id\/(\d{17})$/i);
  if (match !== null && match.length >= 2 && isValidSteamId(match[1])) {
    return match[1];
  }
  return '';
}

/**
 * 判断回调 URL 是否为 Steam 登录成功回调。
 */
export function isSteamCallback(url: string): boolean {
  const endpoint: string = queryValue(url, 'openid.op_endpoint');
  return isSteamReturnUrl(url) &&
    queryValue(url, 'openid.mode') === 'id_res' &&
    extractSteamId(url).length > 0 &&
    (endpoint === STEAM_OPENID_URL || endpoint === `${STEAM_OPENID_URL}/`);
}

/** 验证 Steam OpenID 签名回调后才建立本地登录状态。 */
export async function verifySteamCallback(callbackUrl: string): Promise<SteamUserInfo | null> {
  if (!isSteamCallback(callbackUrl)) {
    return null;
  }

  const steamId: string = extractSteamId(callbackUrl);
  const params: Map<string, string> = parseQuery(callbackUrl);
  const identity: string = params.get('openid.identity') ?? '';
  const claimedId: string = params.get('openid.claimed_id') ?? '';
  const returnTo: string = params.get('openid.return_to') ?? '';
  if (identity !== claimedId || returnTo !== RETURN_URL || steamId.length === 0) {
    return null;
  }

  const bodyParts: string[] = [];
  params.forEach((value: string, key: string): void => {
    if (key !== 'openid.mode') {
      bodyParts.push(`${encodeURIComponent(key)}=${encodeURIComponent(value)}`);
    }
  });
  bodyParts.push('openid.mode=check_authentication');

  const request: http.HttpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await request.request(STEAM_OPENID_URL, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Accept': 'text/plain',
      },
      extraData: bodyParts.join('&'),
      expectDataType: http.HttpDataType.STRING,
      readTimeout: 15000,
      connectTimeout: 10000,
      usingProxy: ProxyHttpPolicy.proxyForUrl(STEAM_OPENID_URL),
    });
    const responseBody: string = (response.result as string) ?? '';
    if (response.responseCode >= 400 || !/^is_valid\s*:\s*true/im.test(responseBody)) {
      hilog.warn(DOMAIN, TAG, `Steam OpenID verification rejected: HTTP ${response.responseCode}`);
      return null;
    }
    const publicProfile: SteamPublicProfileInfo = await fetchPublicProfile(steamId);
    return {
      steamId: steamId,
      displayName: publicProfile.displayName,
      avatarUrl: publicProfile.avatarUrl,
      profileLevel: publicProfile.profileLevel,
      badgeCount: publicProfile.badgeCount,
      badges: publicProfile.badges,
      avatarFrameUrl: publicProfile.avatarFrameUrl,
      profileUrl: `https://steamcommunity.com/profiles/${steamId}`,
      extras: publicProfile.extras,
    };
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, 'Steam OpenID verification failed');
    return null;
  } finally {
    request.destroy();
  }
}

/** 抓取并解析公开 Steam 资料 HTML；失败时返回空对象以便回退到 XML 资料。 */
async function fetchHtmlProfile(steamId: string): Promise<SteamPublicProfileInfo | null> {
  const request: http.HttpRequest = http.createHttp();
  try {
    const profileUrl: string = configuredSteamProfileUrl(steamId);
    const response: http.HttpResponse = await request.request(
      profileUrl,
      {
        method: http.RequestMethod.GET,
        header: {
          'Accept': 'text/html',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'User-Agent': 'WallpaperEngineHarmony/0.1',
        },
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 5000,
        connectTimeout: 5000,
        usingProxy: ProxyHttpPolicy.proxyForUrl(profileUrl),
      },
    );
    if (response.responseCode >= 400) {
      return null;
    }
    const html: string = (response.result as string) ?? '';
    // 诊断：只记录状态码、长度与动态背景/挂件标记是否存在，不记录页面内容或账号信息。
    hilog.info(DOMAIN, TAG, `profile html code=${response.responseCode} len=${html.length} animatedBg=${html.indexOf('profile_animated_background') >= 0} avatarFrame=${html.indexOf('profile_avatar_frame') >= 0} mp4=${html.indexOf('.mp4') >= 0}`);
    if (html.length === 0) {
      return null;
    }
    return parseSteamPublicProfileHtml(html);
  } catch (error) {
    // 诊断：只记录错误码与异常类别，不记录地址或响应内容。
    const code: string = String((error as BusinessError).code);
    hilog.warn(DOMAIN, TAG, `profile request failed code=${code}`);
    return null;
  } finally {
    request.destroy();
  }
}

/**
 * 读取公开 Steam 个人资料中的昵称和头像。
 * 只请求公开 HTML 与 ?xml=1，不读取 Cookie、Token 或页面中的登录表单内容。
 * HTML 与 XML 并行抓取；HTML 失败时仍可回退到 XML 公开资料。
 */
async function fetchPublicProfile(steamId: string): Promise<SteamPublicProfileInfo> {
  const fallback: SteamPublicProfileInfo = {
    // 网络不可用时不伪造昵称；调用方会显示诚实的“Steam 用户”占位。
    displayName: '',
    avatarUrl: '',
    profileLevel: 0,
    badgeCount: 0,
    badges: [],
    avatarFrameUrl: '',
  };
  const xmlRequest: http.HttpRequest = http.createHttp();
  let parsedProfile: SteamPublicProfileInfo | null = null;
  let xmlProfile: SteamPublicProfileInfo = fallback;
  try {
    const results: [SteamPublicProfileInfo | null, SteamPublicProfileInfo] = await Promise.all([
      fetchHtmlProfile(steamId),
      fetchXmlProfile(xmlRequest, steamId),
    ]);
    parsedProfile = results[0];
    xmlProfile = results[1];
  } finally {
    xmlRequest.destroy();
  }

  const htmlAvailable: boolean = parsedProfile !== null;
  const htmlProfile: SteamPublicProfileInfo = parsedProfile ?? fallback;
  const htmlAuthoritative: boolean = htmlAvailable && hasPublicProfileData(htmlProfile);
  const xmlAuthoritative: boolean = hasPublicProfileData(xmlProfile);
  if (!htmlAuthoritative && !xmlAuthoritative) {
    return fallback;
  }

  let resolvedName: string = htmlProfile.displayName;
  let resolvedAvatar: string = htmlProfile.avatarUrl;
  let resolvedLevel: number = htmlProfile.profileLevel;
  let resolvedBadgeCount: number = htmlProfile.badgeCount;
  let resolvedFrame: string = htmlProfile.avatarFrameUrl;
  const extras: SteamProfileExtras = mergeProfileExtras(
    htmlProfile.extras ?? emptySteamProfileExtras(),
    xmlProfile.extras ?? emptySteamProfileExtras(),
  );
  if (resolvedName.length === 0) {
    resolvedName = xmlProfile.displayName;
  }
  if (resolvedAvatar.length === 0) {
    resolvedAvatar = xmlProfile.avatarUrl;
  }
  if (resolvedLevel === 0) {
    resolvedLevel = xmlProfile.profileLevel;
  }
  if (resolvedBadgeCount === 0) {
    resolvedBadgeCount = xmlProfile.badgeCount;
  }
  if (resolvedFrame.length === 0) {
    resolvedFrame = xmlProfile.avatarFrameUrl;
  }
  // 只有拿到 HTML 权威数据时才允许清空旧徽章/挂件；仅 XML 回退时保留现有徽章和挂件。
  const authoritative: boolean = htmlAuthoritative;
  return {
    displayName: resolvedName.length > 0 ? resolvedName : fallback.displayName,
    avatarUrl: resolvedAvatar,
    profileLevel: resolvedLevel,
    badgeCount: resolvedBadgeCount,
    badges: htmlProfile.badges,
    avatarFrameUrl: resolvedFrame,
    extras: extras,
    authoritative: authoritative,
  };
}

function hasPublicProfileData(profile: SteamPublicProfileInfo): boolean {
  return profile.displayName.length > 0 || profile.avatarUrl.length > 0 ||
    profile.profileLevel > 0 || profile.badgeCount > 0 || profile.badges.length > 0 ||
    profile.avatarFrameUrl.length > 0;
}

/** 纯 HTML 解析器；不发起网络请求，供运行时和 fixture 回归共同使用。 */
export function parseSteamPublicProfileHtml(html: string): SteamPublicProfileInfo {
  const fallback: SteamPublicProfileInfo = {
    displayName: '',
    avatarUrl: '',
    profileLevel: 0,
    badgeCount: 0,
    badges: [],
    avatarFrameUrl: '',
  };
  if (html.length === 0) {
    return fallback;
  }
  const nameMatch: RegExpMatchArray | null = html.match(
    /<span[^>]*class=["'][^"']*actual_persona_name[^"']*["'][^>]*>([\s\S]*?)<\/span>/i,
  );
  const titleMatch: RegExpMatchArray | null = html.match(/<title>\s*([^<]+?)\s*::\s*Steam Community/i);
  const personaJsonMatch: RegExpMatchArray | null = html.match(
    /["']personaName["']\s*:\s*["']([^"']+)["']/i,
  );
  const avatarSrcsetMatch: RegExpMatchArray | null = html.match(
    /playerAvatar[\s\S]{0,1600}?<img[^>]+srcset=["']([^"']+)["']/i,
  );
  const avatarMatch: RegExpMatchArray | null = html.match(
    /playerAvatar[\s\S]{0,1600}?<img[^>]+src=["'](https?:\/\/[^"']+(?:_full|avatarfull)[^"']*)["']/i,
  );
  const avatarJsonMatch: RegExpMatchArray | null = html.match(
    /["']avatar(?:full|Full)["']\s*:\s*["']([^"']+)["']/i,
  );
  const ogTitleMatch: RegExpMatchArray | null = html.match(
    /<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']/i,
  );
  const ogImageMatch: RegExpMatchArray | null = html.match(
    /<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']/i,
  );
  const levelMatch: RegExpMatchArray | null = html.match(
    /(?:friendPlayerLevelNum|persona_level)[^>]*>\s*(\d+)\s*</i,
  );
  const badgeMatches: RegExpMatchArray | null = html.match(/profile_badges_badge(?!_title)/g);
  const profileBadges: SteamBadgeInfo[] = parseProfileBadges(html);
  const avatarFrameSectionMatch: RegExpMatchArray | null = html.match(
    /profile_avatar_frame[\s\S]{0,1400}/i,
  );
  const nameSource: string = nameMatch !== null && nameMatch.length > 1
    ? nameMatch[1]
    : (personaJsonMatch !== null && personaJsonMatch.length > 1
      ? personaJsonMatch[1]
      : (ogTitleMatch !== null && ogTitleMatch.length > 1
        ? ogTitleMatch[1]
        : (titleMatch !== null && titleMatch.length > 1 ? titleMatch[1] : '')));
  const displayName: string = stripHtml(nameSource).trim();
  const rawAvatar: string = avatarSrcsetMatch !== null && avatarSrcsetMatch.length > 1
    ? selectSteamAvatarFromSrcset(avatarSrcsetMatch[1])
    : (avatarMatch !== null && avatarMatch.length > 1
      ? avatarMatch[1]
    : (avatarJsonMatch !== null && avatarJsonMatch.length > 1
      ? avatarJsonMatch[1]
      : (ogImageMatch !== null && ogImageMatch.length > 1 &&
        ogImageMatch[1].indexOf('steam_share_image') < 0 ? ogImageMatch[1] : '')));
  let profileLevel: number = levelMatch !== null && levelMatch.length > 1
    ? Number.parseInt(levelMatch[1], 10) : 0;
  if (!Number.isFinite(profileLevel) || profileLevel < 0) {
    profileLevel = 0;
  }
  return {
    displayName: displayName.length > 0 ? decodeHtml(displayName) : '',
    avatarUrl: normalizeSteamAssetUrl(rawAvatar),
    profileLevel: profileLevel,
    badgeCount: badgeMatches === null ? 0 : badgeMatches.length,
    badges: profileBadges,
    avatarFrameUrl: avatarFrameSectionMatch !== null && avatarFrameSectionMatch.length > 0
      ? findSteamAssetInSegment(avatarFrameSectionMatch[0]) : '',
    extras: parseProfileExtrasHtml(html),
  };
}

function cleanText(value: string): string {
  return decodeHtml(stripHtml(value)).replace(/&nbsp;/g, ' ').trim();
}

/** 解析公开资料 HTML 中的状态、计数、最近游玩与背景图。 */
export function parseProfileExtrasHtml(html: string): SteamProfileExtras {
  const extras: SteamProfileExtras = emptySteamProfileExtras();
  const statusMatch: RegExpMatchArray | null = html.match(/class=["']profile_in_game_header["'][^>]*>([\s\S]*?)<\/div>/i);
  if (statusMatch !== null) {
    extras.statusText = cleanText(statusMatch[1]);
  }
  const gameMatch: RegExpMatchArray | null = html.match(/class=["']profile_in_game_name["'][^>]*>([\s\S]*?)<\/div>/i);
  if (gameMatch !== null) {
    extras.inGameName = cleanText(gameMatch[1]);
  }
  const stateMatch: RegExpMatchArray | null = html.match(/profile_in_game\s+persona\s+([a-z_-]+)/i);
  if (stateMatch !== null) {
    extras.onlineState = stateMatch[1].toLowerCase();
  }
  const realNameMatch: RegExpMatchArray | null = html.match(/header_real_name[^>]*>\s*<bdi>([\s\S]*?)<\/bdi>/i);
  if (realNameMatch !== null) {
    extras.realName = cleanText(realNameMatch[1]);
  }
  const countPattern: RegExp =
    /class=["']count_link_label["'][^>]*>([^<]*)<\/span>[\s\S]{0,120}?class=["']profile_count_link_total["'][^>]*>\s*([^<]*?)\s*<\/span>/gi;
  let countMatch: RegExpExecArray | null = countPattern.exec(html);
  while (countMatch !== null && extras.counts.length < 8) {
    const label: string = cleanText(countMatch[1]);
    const value: string = cleanText(countMatch[2]);
    if (label.length > 0 && value.length > 0 && extras.counts.every((c: SteamProfileCount): boolean => c.label !== label)) {
      extras.counts.push({ label: label, value: value });
    }
    countMatch = countPattern.exec(html);
  }
  const playtimeMatch: RegExpMatchArray | null = html.match(/recentgame_recentplaytime[^>]*>\s*<div>([\s\S]*?)<\/div>/i);
  if (playtimeMatch !== null) {
    extras.recentPlaytime = cleanText(playtimeMatch[1]);
  }
  const gamePattern: RegExp =
    /<div class=["']recent_game["']>[\s\S]*?game_capsule["'][^>]*src=["']([^"']+)["'][\s\S]*?game_info_details["'][^>]*>([\s\S]*?)<\/div>[\s\S]*?class=["']game_name["'][^>]*>([\s\S]*?)<\/div>/gi;
  let recentMatch: RegExpExecArray | null = gamePattern.exec(html);
  while (recentMatch !== null && extras.recentGames.length < 5) {
    const details: string[] = recentMatch[2].split(/<br\s*\/?>/i).map((part: string): string => cleanText(part))
      .filter((part: string): boolean => part.length > 0);
    const name: string = cleanText(recentMatch[3]);
    if (name.length > 0) {
      extras.recentGames.push({
        name: name,
        capsuleUrl: normalizeSteamAssetUrl(recentMatch[1]),
        totalText: details.length > 0 ? details[0] : '',
        lastText: details.length > 1 ? details[1] : '',
      });
    }
    recentMatch = gamePattern.exec(html);
  }
  // 动态背景取海报帧，静态背景取 background-image；都经过官方 CDN 白名单。
  const posterMatch: RegExpMatchArray | null = html.match(/profile_animated_background[\s\S]{0,200}?poster=["']([^"']+)["']/i);
  const staticBgMatch: RegExpMatchArray | null = html.match(/has_profile_background[^>]*style=["'][^"']*url\(\s*'?([^')\s]+)'?\s*\)/i);
  const backgroundRaw: string = posterMatch !== null ? posterMatch[1] : (staticBgMatch !== null ? staticBgMatch[1] : '');
  extras.backgroundUrl = normalizeSteamAssetUrl(backgroundRaw);
  // 动态背景的视频源（mp4）；只取 <source type="video/mp4">，不接受其它格式。
  const videoMatch: RegExpMatchArray | null = html.match(/profile_animated_background[\s\S]{0,1200}?<source[^>]+src=["']([^"']+\.mp4)["']/i);
  extras.backgroundVideoUrl = videoMatch !== null ? normalizeSteamAssetUrl(videoMatch[1]) : '';
  return extras;
}

const XML_MONTHS: string[] = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august',
  'september', 'october', 'november', 'december'];

/** “September 22, 2018” → “2018 年 9 月 22 日”；无法识别时原样返回。 */
function localizeMemberSince(value: string): string {
  const match: RegExpMatchArray | null = value.trim().match(/^([A-Za-z]+)\s+(\d{1,2}),\s*(\d{4})$/);
  if (match === null) {
    return value.trim();
  }
  const month: number = XML_MONTHS.indexOf(match[1].toLowerCase());
  return month < 0 ? value.trim() : `${match[3]} 年 ${month + 1} 月 ${Number(match[2])} 日`;
}

function xmlField(xml: string, tag: string): string {
  const match: RegExpMatchArray | null = xml.match(new RegExp(`<${tag}>(?:<!\\[CDATA\\[)?([\\s\\S]*?)(?:\\]\\]>)?<\/${tag}>`, 'i'));
  return match !== null ? cleanText(match[1]) : '';
}

/** 解析 ?xml=1 的扩展字段。 */
export function parseProfileExtrasXml(xml: string): SteamProfileExtras {
  const extras: SteamProfileExtras = emptySteamProfileExtras();
  extras.onlineState = xmlField(xml, 'onlineState').toLowerCase();
  extras.memberSince = localizeMemberSince(xmlField(xml, 'memberSince'));
  extras.location = xmlField(xml, 'location');
  extras.realName = xmlField(xml, 'realname');
  extras.summary = xmlField(xml, 'summary');
  extras.vacBanned = xmlField(xml, 'vacBanned') === '1';
  const trade: string = xmlField(xml, 'tradeBanState');
  extras.tradeBanned = trade.length > 0 && trade.toLowerCase() !== 'none';
  extras.limitedAccount = xmlField(xml, 'isLimitedAccount') === '1';
  const gamePattern: RegExp = /<mostPlayedGame>([\s\S]*?)<\/mostPlayedGame>/gi;
  let match: RegExpExecArray | null = gamePattern.exec(xml);
  while (match !== null && extras.recentGames.length < 5) {
    const block: string = match[1];
    const name: string = xmlField(block, 'gameName');
    if (name.length > 0) {
      const recent: string = xmlField(block, 'hoursPlayed');
      const total: string = xmlField(block, 'hoursOnRecord');
      extras.recentGames.push({
        name: name,
        capsuleUrl: normalizeSteamAssetUrl(xmlField(block, 'gameLogo')),
        totalText: total.length > 0 ? `总时数 ${total} 小时` : '',
        lastText: recent.length > 0 ? `过去 2 周 ${recent} 小时` : '',
      });
    }
    match = gamePattern.exec(xml);
  }
  return extras;
}

/** HTML 优先（本地化、含计数与背景），XML 补齐注册时间、地区与封禁状态。 */
function mergeProfileExtras(html: SteamProfileExtras, xml: SteamProfileExtras): SteamProfileExtras {
  return {
    onlineState: html.onlineState.length > 0 ? html.onlineState : xml.onlineState,
    statusText: html.statusText,
    inGameName: html.inGameName,
    memberSince: xml.memberSince,
    location: xml.location,
    realName: html.realName.length > 0 ? html.realName : xml.realName,
    summary: xml.summary,
    vacBanned: xml.vacBanned,
    tradeBanned: xml.tradeBanned,
    limitedAccount: xml.limitedAccount,
    counts: html.counts,
    recentPlaytime: html.recentPlaytime,
    recentGames: html.recentGames.length > 0 ? html.recentGames : xml.recentGames,
    backgroundUrl: html.backgroundUrl,
    backgroundVideoUrl: html.backgroundVideoUrl,
  };
}

async function fetchXmlProfile(request: http.HttpRequest, steamId: string): Promise<SteamPublicProfileInfo> {
  try {
    const profileUrl: string = configuredSteamProfileUrl(steamId, true);
    const response: http.HttpResponse = await request.request(
      profileUrl,
      {
        method: http.RequestMethod.GET,
        header: {
          'Accept': 'application/xml, text/xml',
          'User-Agent': 'WallpaperEngineHarmony/0.1',
        },
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 5000,
        connectTimeout: 5000,
        usingProxy: ProxyHttpPolicy.proxyForUrl(profileUrl),
      },
    );
    if (response.responseCode >= 400) {
      return { displayName: '', avatarUrl: '', profileLevel: 0, badgeCount: 0, badges: [], avatarFrameUrl: '' };
    }
    const xml: string = (response.result as string) ?? '';
    const xmlExtras: SteamProfileExtras = parseProfileExtrasXml(xml);
    const nameMatch: RegExpMatchArray | null = xml.match(/<steamID><!\[CDATA\[([\s\S]*?)\]\]><\/steamID>/i);
    const avatarMatch: RegExpMatchArray | null = xml.match(/<(?:avatarFull|avatarMedium|avatarIcon)><!\[CDATA\[(https?:\/\/[^\]]+)\]\]>/i);
    return {
      displayName: nameMatch !== null && nameMatch.length > 1 ? nameMatch[1].trim() : '',
      avatarUrl: avatarMatch !== null && avatarMatch.length > 1 ? normalizeSteamAssetUrl(avatarMatch[1]) : '',
      profileLevel: 0,
      badgeCount: 0,
      badges: [],
      avatarFrameUrl: '',
      extras: xmlExtras,
    };
  } catch (_error) {
    return { displayName: '', avatarUrl: '', profileLevel: 0, badgeCount: 0, badges: [], avatarFrameUrl: '' };
  }
}

/** 从公开 profile HTML 中提取少量徽章图标，避免把整页 HTML 或登录态落盘。 */
function parseProfileBadges(html: string): SteamBadgeInfo[] {
  const badges: SteamBadgeInfo[] = [];
  const marker: string = 'profile_badges_badge';
  let cursor: number = 0;
  while (badges.length < 6) {
    const markerIndex: number = html.indexOf(marker, cursor);
    if (markerIndex < 0) {
      break;
    }
    const markerSuffix: string = html.substring(
      markerIndex + marker.length,
      Math.min(html.length, markerIndex + marker.length + 6),
    );
    if (markerSuffix.indexOf('_title') === 0) {
      cursor = markerIndex + marker.length;
      continue;
    }
    const segment: string = html.substring(markerIndex, Math.min(html.length, markerIndex + 4500));
    const imageUrl: string = findSteamAssetInSegment(segment);
    if (imageUrl.length > 0) {
      if (badges.every((badge: SteamBadgeInfo): boolean => badge.imageUrl !== imageUrl)) {
        const titleMatch: RegExpMatchArray | null = segment.match(
          /profile_badges_badge_title[\s\S]{0,500}?>([\s\S]*?)<\//i,
        );
        const title: string = titleMatch !== null && titleMatch.length > 1
          ? decodeHtml(stripHtml(titleMatch[1])).trim()
          : 'Steam 徽章';
        badges.push({ imageUrl: imageUrl, title: title.length > 0 ? title : 'Steam 徽章' });
      }
    }
    cursor = markerIndex + marker.length;
  }
  return badges;
}

/** 在公开资料片段中读取 src/srcset/data-src，并继续经过官方 CDN 白名单。 */
function findSteamAssetInSegment(segment: string): string {
  const attributePattern: RegExp = /(?:src|data-src|data-original|srcset)=["']([^"']+)["']/gi;
  let match: RegExpExecArray | null = attributePattern.exec(segment);
  while (match !== null) {
    const candidates: string[] = match[1].split(',');
    for (let i: number = 0; i < candidates.length; i++) {
      const urlMatch: RegExpMatchArray | null = candidates[i].match(/(?:https?:)?\/\/[^\s]+/i);
      if (urlMatch === null || urlMatch.length === 0) {
        continue;
      }
      const normalized: string = normalizeSteamAssetUrl(urlMatch[0]);
      if (normalized.length > 0) {
        return normalized;
      }
    }
    match = attributePattern.exec(segment);
  }
  // Steam 的头像挂件有时由 profile_avatar_frame 的 CSS 背景图渲染，
  // 不一定存在 img/srcset 属性；仍然必须经过同一份官方 CDN 白名单。
  const backgroundPattern: RegExp = /url\(\s*["']?([^"')\s]+)["']?\s*\)/gi;
  match = backgroundPattern.exec(segment);
  while (match !== null) {
    const normalized: string = normalizeSteamAssetUrl(match[1]);
    if (normalized.length > 0) {
      return normalized;
    }
    match = backgroundPattern.exec(segment);
  }
  return '';
}

function parsePersistedBadges(raw: Object | undefined): SteamBadgeInfo[] {
  if (raw === undefined || !Array.isArray(raw)) {
    return [];
  }
  const values: Object[] = raw as Object[];
  const badges: SteamBadgeInfo[] = [];
  for (let i: number = 0; i < values.length && badges.length < 6; i++) {
    const record: Record<string, Object> = values[i] as Record<string, Object>;
    const imageUrl: string = normalizeSteamAssetUrl((record['imageUrl'] as string) ?? '');
    if (imageUrl.length === 0 || badges.some((badge: SteamBadgeInfo): boolean => badge.imageUrl === imageUrl)) {
      continue;
    }
    const title: string = ((record['title'] as string) ?? '').trim();
    badges.push({ imageUrl: imageUrl, title: title.length > 0 ? title : 'Steam 徽章' });
  }
  return badges;
}

function persistedString(record: Record<string, Object>, key: string, maxLength: number): string {
  const value: Object | undefined = record[key];
  return typeof value === 'string' ? (value as string).substring(0, maxLength) : '';
}

/** 读取持久化的扩展资料；字段缺失或类型不符时回退为空，图片地址重新过白名单。 */
function parsePersistedExtras(raw: Object | undefined): SteamProfileExtras | undefined {
  if (raw === undefined || raw === null || typeof raw !== 'object') {
    return undefined;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  const extras: SteamProfileExtras = emptySteamProfileExtras();
  extras.onlineState = persistedString(record, 'onlineState', 20);
  extras.statusText = persistedString(record, 'statusText', 60);
  extras.inGameName = persistedString(record, 'inGameName', 120);
  extras.memberSince = persistedString(record, 'memberSince', 40);
  extras.location = persistedString(record, 'location', 120);
  extras.realName = persistedString(record, 'realName', 120);
  extras.summary = persistedString(record, 'summary', 600);
  extras.vacBanned = record['vacBanned'] === true;
  extras.tradeBanned = record['tradeBanned'] === true;
  extras.limitedAccount = record['limitedAccount'] === true;
  extras.recentPlaytime = persistedString(record, 'recentPlaytime', 60);
  extras.backgroundUrl = normalizeSteamAssetUrl(persistedString(record, 'backgroundUrl', 500));
  extras.backgroundVideoUrl = normalizeSteamAssetUrl(persistedString(record, 'backgroundVideoUrl', 500));
  const counts: Object | undefined = record['counts'];
  if (Array.isArray(counts)) {
    const items: Object[] = counts as Object[];
    for (let i: number = 0; i < items.length && extras.counts.length < 8; i++) {
      const item: Record<string, Object> = items[i] as Record<string, Object>;
      const label: string = persistedString(item, 'label', 20);
      const value: string = persistedString(item, 'value', 20);
      if (label.length > 0 && value.length > 0) {
        extras.counts.push({ label: label, value: value });
      }
    }
  }
  const games: Object | undefined = record['recentGames'];
  if (Array.isArray(games)) {
    const items: Object[] = games as Object[];
    for (let i: number = 0; i < items.length && extras.recentGames.length < 5; i++) {
      const item: Record<string, Object> = items[i] as Record<string, Object>;
      const name: string = persistedString(item, 'name', 120);
      if (name.length > 0) {
        extras.recentGames.push({
          name: name,
          capsuleUrl: normalizeSteamAssetUrl(persistedString(item, 'capsuleUrl', 500)),
          totalText: persistedString(item, 'totalText', 60),
          lastText: persistedString(item, 'lastText', 60),
        });
      }
    }
  }
  return extras;
}

function stripHtml(value: string): string {
  return value.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ');
}

function decodeHtml(value: string): string {
  let decoded: string = value.replace(/&amp;/g, '&');
  decoded = decoded.replace(/&#(x[0-9a-f]+|[0-9]+);/gi, (entity: string, code: string): string => {
    const isHex: boolean = code.charAt(0) === 'x' || code.charAt(0) === 'X';
    const codePoint: number = isHex ? parseInt(code.substring(1), 16) : parseInt(code, 10);
    if (isNaN(codePoint) || codePoint <= 0 || codePoint > 0x10FFFF) {
      return entity;
    }
    return String.fromCodePoint(codePoint);
  });
  return decoded
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ');
}

function normalizeSteamAssetUrl(value: string): string {
  let normalized: string = value
    .replace(/\\\//g, '/')
    .replace(/\\u0026/gi, '&')
    .replace(/&amp;/g, '&')
    .trim();
  if (normalized.indexOf('//') === 0) {
    normalized = 'https:' + normalized;
  }
  return STEAM_ASSET_URL_PATTERN.test(normalized) ? normalized : '';
}

function selectSteamAvatarFromSrcset(value: string): string {
  const candidates: string[] = value.split(',');
  let fallback: string = '';
  for (let i: number = 0; i < candidates.length; i++) {
    const match: RegExpMatchArray | null = candidates[i].match(/https?:\/\/[^\s]+/i);
    if (match === null || match.length === 0) {
      continue;
    }
    const url: string = match[0];
    if (fallback.length === 0) {
      fallback = url;
    }
    if (url.indexOf('_full') >= 0 || url.indexOf('avatarfull') >= 0) {
      return url;
    }
  }
  return fallback;
}

function isSteamReturnUrl(url: string): boolean {
  const normalized: string = url.trim().toLowerCase();
  const origin: string = 'https://steamcommunity.com';
  if (normalized !== origin && normalized.indexOf(origin + '/') !== 0) {
    return false;
  }
  const pathStart: number = origin.length;
  const queryIndex: number = normalized.indexOf('?', pathStart);
  const hashIndex: number = normalized.indexOf('#', pathStart);
  let pathEnd: number = normalized.length;
  if (queryIndex >= 0) {
    pathEnd = Math.min(pathEnd, queryIndex);
  }
  if (hashIndex >= 0) {
    pathEnd = Math.min(pathEnd, hashIndex);
  }
  const path: string = normalized.substring(pathStart, pathEnd);
  // Steam normally redirects to RETURN_URL ("/"). Some ArkWeb builds expose
  // the provider path while preserving the verified OpenID query, so accept
  // that equivalent callback form as well.
  return path === '' || path === '/' || path === '/openid/login' || path === '/openid/login/';
}

function queryValue(url: string, key: string): string {
  return parseQuery(url).get(key) ?? '';
}

function parseQuery(url: string): Map<string, string> {
  const params: Map<string, string> = new Map<string, string>();
  const queryStart: number = url.indexOf('?');
  if (queryStart < 0) {
    return params;
  }
  const query: string = url.substring(queryStart + 1).split('#')[0];
  const pairs: string[] = query.split('&');
  for (let i: number = 0; i < pairs.length; i++) {
    const separator: number = pairs[i].indexOf('=');
    if (separator <= 0) {
      continue;
    }
    const key: string = decodeQueryPart(pairs[i].substring(0, separator));
    const value: string = decodeQueryPart(pairs[i].substring(separator + 1));
    params.set(key, value);
  }
  return params;
}

function decodeQueryPart(value: string): string {
  try {
    return decodeURIComponent(value.replace(/\+/g, ' '));
  } catch (_error) {
    return value;
  }
}

// ==================== Preferences 持久化 ====================

let cachedContext: Context | null = null;
let profileRefreshAt: number = 0;
let profileRefreshPromise: Promise<SteamUserInfo | null> | null = null;
let authGeneration: number = 0;

function getContextInternal(): Context {
  if (cachedContext === null) {
    cachedContext = getContext();
  }
  return cachedContext;
}

/**
 * Preferences 必须始终绑定到 UIAbility 的应用 Context。
 * 登录 WebView、账号页和设置页可能分别提供不同的组件 Context；在服务层
 * 固定应用 Context，确保它们读写同一个 preferences/steam_auth 文件。
 */
export function initializeSteamAuthContext(context: Context): void {
  try {
    cachedContext = context.getApplicationContext();
  } catch (_error) {
    cachedContext = context;
  }
}

function getStoreSync(): preferences.Preferences {
  return preferences.getPreferencesSync(getContextInternal(), { name: STORE_NAME });
}

/**
 * 使所有已经发出的公开资料请求失效。
 *
 * 资料请求跨越网络 await，退出、换账号或同一账号重新授权时都必须让
 * 旧请求失效；否则旧响应可能在新身份写入后再次覆盖 Preferences。
 */
function invalidateProfileRefreshState(): number {
  authGeneration += 1;
  profileRefreshAt = 0;
  profileRefreshPromise = null;
  return authGeneration;
}

/** 保存登录状态 */
export async function saveLoginState(user: SteamUserInfo): Promise<void> {
  saveLoginStateSync(user);
  hilog.info(DOMAIN, TAG, 'Steam login state saved locally');
}

/** 同步保存登录状态, 避免登录后立刻杀后台导致状态丢失。 */
export function saveLoginStateSync(user: SteamUserInfo): void {
  if (!isValidSteamId(user.steamId)) {
    throw new Error('invalid SteamID64');
  }
  invalidateProfileRefreshState();
  persistLoginStateSync(user);
}

/** 写入已验证身份或公开资料，不使当前资料请求失效。 */
function persistLoginStateSync(user: SteamUserInfo): void {
  const store: preferences.Preferences = getStoreSync();
  const snapshot: SteamIdentitySnapshot = {
    steamId: user.steamId,
    displayName: user.displayName,
    avatarUrl: user.avatarUrl,
    profileLevel: user.profileLevel,
    badgeCount: user.badgeCount,
    badges: user.badges.slice(0, 6),
    avatarFrameUrl: user.avatarFrameUrl,
    extras: user.extras,
  };
  store.putSync(KEY_IDENTITY_SNAPSHOT, JSON.stringify(snapshot));
  store.putSync(KEY_STEAM_ID, user.steamId);
  store.putSync(KEY_STEAM_NAME, user.displayName);
  store.putSync(KEY_STEAM_AVATAR, user.avatarUrl);
  store.putSync(KEY_STEAM_LEVEL, user.profileLevel);
  store.putSync(KEY_STEAM_BADGE_COUNT, user.badgeCount);
  store.putSync(KEY_STEAM_AVATAR_FRAME, user.avatarFrameUrl);
  store.putSync(KEY_IS_LOGGED_IN, true);
  store.flushSync();
  notifyAuthStateChanged();
}

/** 通知已挂载的 Tab 重新读取账号卡，避免各页面各自缓存旧状态。 */
function notifyAuthStateChanged(): void {
  const current: number = AppStorage.get<number>(APP_AUTH_VERSION) ?? 0;
  AppStorage.setOrCreate<number>(APP_AUTH_VERSION, current + 1);
}

function parseIdentitySnapshot(rawSnapshot: string): SteamIdentitySnapshot | null {
  if (rawSnapshot.length === 0) {
    return null;
  }
  try {
    const parsed: Record<string, Object> = JSON.parse(rawSnapshot) as Record<string, Object>;
    const parsedId: string = ((parsed['steamId'] as string) ?? '').trim();
    if (!isValidSteamId(parsedId)) {
      return null;
    }
    return {
      steamId: parsedId,
      displayName: (parsed['displayName'] as string) ?? '',
      avatarUrl: normalizeSteamAssetUrl((parsed['avatarUrl'] as string) ?? ''),
      profileLevel: (parsed['profileLevel'] as number) ?? 0,
      badgeCount: (parsed['badgeCount'] as number) ?? 0,
      badges: parsePersistedBadges(parsed['badges']),
      avatarFrameUrl: normalizeSteamAssetUrl((parsed['avatarFrameUrl'] as string) ?? ''),
      extras: parsePersistedExtras(parsed['extras']),
    };
  } catch (_error) {
    return null;
  }
}

/** 同步读取一份身份快照，避免异步逐字段读取混入两个账号。 */
function readLoginStateSync(): SteamUserInfo | null {
  const store: preferences.Preferences = getStoreSync();
  const isLoggedIn: boolean = store.getSync(KEY_IS_LOGGED_IN, false) as boolean;
  // OpenID 回调已经由 Steam 验签，身份信息保存在本地偏好后，账号卡可以
  // 跨重启恢复；受保护内容由后续本地 WebView 页面自行确认会话，不读取 Cookie 文本。
  const rawSnapshot: string = store.getSync(KEY_IDENTITY_SNAPSHOT, '') as string;
  const snapshot: SteamIdentitySnapshot | null = parseIdentitySnapshot(rawSnapshot);
  const storedSteamId: string = (store.getSync(KEY_STEAM_ID, '') as string).trim();
  const steamId: string = snapshot !== null
    ? snapshot.steamId
    : (isValidSteamId(storedSteamId) ? storedSteamId : '');
  if (!isLoggedIn && steamId.length === 0) {
    return null;
  }
  if (steamId.length === 0) {
    return null;
  }
  // 兼容旧版本可能已经写入 Steam ID、但在写入登录标记前被系统中断的情况。
  // 正常退出会先删除 Steam ID，因此不会把主动退出误恢复为已登录。
  if (!isLoggedIn) {
    store.putSync(KEY_IS_LOGGED_IN, true);
    store.flushSync();
  }
  return {
    steamId: steamId,
    displayName: snapshot !== null ? snapshot.displayName : store.getSync(KEY_STEAM_NAME, '') as string,
    avatarUrl: snapshot !== null
      ? snapshot.avatarUrl
      : normalizeSteamAssetUrl(store.getSync(KEY_STEAM_AVATAR, '') as string),
    profileLevel: snapshot !== null ? snapshot.profileLevel : store.getSync(KEY_STEAM_LEVEL, 0) as number,
    badgeCount: snapshot !== null ? snapshot.badgeCount : store.getSync(KEY_STEAM_BADGE_COUNT, 0) as number,
    badges: snapshot !== null ? snapshot.badges : [],
    avatarFrameUrl: snapshot !== null
      ? snapshot.avatarFrameUrl
      : normalizeSteamAssetUrl(store.getSync(KEY_STEAM_AVATAR_FRAME, '') as string),
    profileUrl: `https://steamcommunity.com/profiles/${steamId}`,
    extras: snapshot !== null ? snapshot.extras : undefined,
  };
}

/** 读取登录状态；保留异步接口供页面生命周期使用。 */
export async function getLoginState(): Promise<SteamUserInfo | null> {
  return readLoginStateSync();
}

/**
 * 启动或切回账号页时刷新公开资料。
 * OpenID 验签只负责确认身份，昵称、头像和徽章属于可变的公开资料，不能只在首次登录时读取一次。
 * 资料请求失败时保留已有本地资料，不影响已验证登录状态。
 */
export async function refreshLoginProfile(force: boolean = false): Promise<SteamUserInfo | null> {
  const current: SteamUserInfo | null = readLoginStateSync();
  if (current === null) {
    return null;
  }
  if (profileRefreshPromise !== null) {
    return profileRefreshPromise;
  }
  const now: number = Date.now();
  if (!force && now - profileRefreshAt < PROFILE_REFRESH_INTERVAL_MS &&
    current.displayName.length > 0 && current.avatarUrl.length > 0) {
    return current;
  }
  const generation: number = authGeneration;
  const refreshPromise: Promise<SteamUserInfo | null> = refreshProfileForUser(current, generation);
  profileRefreshPromise = refreshPromise;
  try {
    return await refreshPromise;
  } finally {
    if (profileRefreshPromise === refreshPromise && authGeneration === generation) {
      profileRefreshPromise = null;
    }
  }
}

async function refreshProfileForUser(current: SteamUserInfo, generation: number): Promise<SteamUserInfo | null> {
  const profile: SteamPublicProfileInfo = await fetchPublicProfile(current.steamId);
  const authoritative: boolean = profile.authoritative === true;
  if (generation !== authGeneration) {
    return null;
  }
  const latest: SteamUserInfo | null = readLoginStateSync();
  if (latest === null || latest.steamId !== current.steamId) {
    return null;
  }
  // 只有拿到权威或有效公开资料时才推进刷新时间戳，避免失败后被节流 10 分钟。
  if (authoritative || hasPublicProfileData(profile)) {
    profileRefreshAt = Date.now();
  }
  const refreshed: SteamUserInfo = {
    steamId: latest.steamId,
    displayName: profile.displayName.length > 0 ? profile.displayName : latest.displayName,
    avatarUrl: profile.avatarUrl.length > 0 ? profile.avatarUrl : latest.avatarUrl,
    profileLevel: profile.profileLevel > 0 ? profile.profileLevel : latest.profileLevel,
    badgeCount: authoritative ? profile.badgeCount : latest.badgeCount,
    badges: authoritative ? profile.badges : latest.badges,
    avatarFrameUrl: authoritative ? profile.avatarFrameUrl : latest.avatarFrameUrl,
    profileUrl: latest.profileUrl,
    extras: (authoritative || hasPublicProfileData(profile)) && profile.extras !== undefined
      ? profile.extras
      : latest.extras,
  };
  try {
    persistLoginStateSync(refreshed);
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, 'Steam public profile persistence failed');
  }
  return refreshed;
}

/** 清除登录状态 (登出) */
export async function clearLoginState(): Promise<void> {
  const logoutGeneration: number = invalidateProfileRefreshState();
  const store: preferences.Preferences = getStoreSync();
  // 快照与旧版分散字段可能在一次进程中断后短暂不一致；退出时清理两者
  // 对应的缓存，避免账号切换后残留旧账号的订阅/收藏数据。
  const rawSnapshot: string = store.getSync(KEY_IDENTITY_SNAPSHOT, '') as string;
  const snapshotSteamId: string = parsePersistedSteamId(rawSnapshot);
  const legacySteamId: string = store.getSync(KEY_STEAM_ID, '') as string;
  const steamIdsToClear: string[] = [];
  if (isValidSteamId(snapshotSteamId)) {
    steamIdsToClear.push(snapshotSteamId);
  }
  if (isValidSteamId(legacySteamId) && steamIdsToClear.indexOf(legacySteamId) < 0) {
    steamIdsToClear.push(legacySteamId);
  }
  // 先同步清空身份，再处理可能较慢的账号库缓存；这样旧请求和缓存清理
  // 都不能把新登录重新清掉，进程此刻退出也不会留下半个旧身份。
  store.putSync(KEY_IDENTITY_SNAPSHOT, '');
  store.putSync(KEY_STEAM_ID, '');
  store.putSync(KEY_STEAM_NAME, '');
  store.putSync(KEY_STEAM_AVATAR, '');
  store.putSync(KEY_STEAM_LEVEL, 0);
  store.putSync(KEY_STEAM_BADGE_COUNT, 0);
  store.putSync(KEY_STEAM_AVATAR_FRAME, '');
  store.putSync(KEY_IS_LOGGED_IN, false);
  store.flushSync();
  notifyAuthStateChanged();
  try {
    webview.WebCookieManager.clearAllCookiesSync(false);
    try {
      webview.WebCookieManager.saveCookieSync();
    } catch (_saveError) {
      // Cookie 持久化落盘不可用时忽略，内存清理已经生效。
    }
  } catch (_error) {
    // Preferences are still cleared if the WebView cookie store is unavailable.
  }
  for (const steamId of steamIdsToClear) {
    if (authGeneration !== logoutGeneration) {
      break;
    }
    try {
      await clearSteamLibraryCache(steamId);
    } catch (_error) {
      // 身份状态已经清除；缓存清理失败不会阻止用户退出。
    }
  }
  hilog.info(DOMAIN, TAG, '登录状态已清除');
}

/** 检查是否已登录 */
export async function isLoggedIn(): Promise<boolean> {
  // 以已验证并持久化的 Steam ID 作为账号状态唯一依据，避免旧版本留下
  // is_logged_in=true 但身份字段已被清除时，订阅/收藏页误显示为已登录。
  const user: SteamUserInfo | null = await getLoginState();
  return user !== null;
}
