import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const service = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperLibraryService.ets', import.meta.url),
  'utf8',
);
const subscriptions = readEtsSource(new URL('../../entry/src/main/ets/pages/SubscriptionsPage.ets', import.meta.url),
  'utf8',
);
const favorites = readEtsSource(new URL('../../entry/src/main/ets/pages/FavoritesPage.ets', import.meta.url),
  'utf8',
);
const recent = readEtsSource(new URL('../../entry/src/main/ets/pages/RecentWallpapersPage.ets', import.meta.url),
  'utf8',
);
const search = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url),
  'utf8',
);
const bridge = readEtsSource(new URL('../../entry/src/main/ets/components/SteamLibraryBridge.ets', import.meta.url),
  'utf8',
);
const detail = readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
  'utf8',
);

test('Steam library bridge does not grant remote pages local file access', () => {
  assert.match(bridge, /\.databaseAccess\(false\)/);
  assert.match(bridge, /\.fileAccess\(false\)/);
  assert.doesNotMatch(bridge, /\.fileAccess\(true\)/);
});

test('library detail resolution exposes bounded batch progress', () => {
  assert.match(service, /export type WallpaperLibraryProgress/);
  assert.match(service, /onBatch\?: WallpaperLibraryProgress/);
  assert.match(service, /fallbackItems: WallpaperItem\[\] = \[\]/);
  assert.match(service, /findFallbackItem\(id, fallbackItems\)/);
  assert.match(service, /resolveOne\(uniqueIds\[i\], fallbackItems\)/);
  assert.match(service, /onBatch\(resolved, items\.length, uniqueIds\.length\)/);
  assert.match(service, /MAX_LIBRARY_ITEMS: number = 200/);
  assert.match(service, /Library progress callback failed/);
});

test('Workshop cards pass cached metadata into offline-capable detail routes', () => {
  for (const page of [subscriptions, favorites]) {
    assert.match(page, /author: clickedItem\.author/);
    assert.match(page, /previewUrl: clickedItem\.previewUrl/);
    assert.match(page, /fileSizeBytes: clickedItem\.fileSizeBytes/);
    assert.match(page, /wallpaperType: clickedItem\.wallpaperType/);
    assert.match(page, /resourceSource: clickedItem\.resourceSource \?\? 'public-preview'/);
  }
  for (const page of [recent, search]) {
    assert.match(page, /author: item\.author/);
    assert.match(page, /previewUrl: item\.previewUrl/);
    assert.match(page, /fileSizeBytes: item\.fileSizeBytes/);
    assert.match(page, /wallpaperType: item\.wallpaperType/);
    assert.match(page, /resourceSource: item\.resourceSource \?\? 'public-preview'/);
  }
  assert.match(detail, /parseWallpaperType/);
  assert.match(detail, /parseWallpaperResourceSource/);
  assert.match(detail, /const passedPreviewUrl: string/);
  assert.match(detail, /const passedAuthor: string/);
  assert.match(detail, /this\.detail = \{[\s\S]*previewUrl: passedPreviewUrl/);
  assert.match(detail, /网络暂时不可用，当前显示已保存的本地预览/);
});

test('Steam library bridge exposes page progress without leaking page contents', () => {
  assert.match(bridge, /onProgress\?: \(pageNumber: number, collectedCount: number\)/);
  assert.match(bridge, /onResumed\?: \(operation: string\)/);
  assert.match(bridge, /this\.onResumed\(operation\)/);
  assert.match(bridge, /this\.notifyProgress\(\);/);
  assert.match(bridge, /private notifyProgress\(\): void/);
  assert.doesNotMatch(bridge, /onProgress[^\n]*Cookie|onProgress[^\n]*Token/);
  assert.match(subscriptions, /onProgress: \(pageNumber: number, collectedCount: number\)/);
  assert.match(favorites, /onProgress: \(pageNumber: number, collectedCount: number\)/);
  assert.match(subscriptions, /正在读取订阅 · 第 \$\{pageNumber\} 页/);
  assert.match(favorites, /正在读取收藏 · 第 \$\{pageNumber\} 页/);
});

test('Steam library bridge stops the WebView on cancellation and failure', () => {
  assert.match(bridge, /private stopWebView\(\): void/);
  assert.match(bridge, /private stopWebView\(\): void[\s\S]*this\.webController\.stop\(\)/);
  const cancelStart = bridge.indexOf('cancelLoad(): void');
  const cancelEnd = bridge.indexOf('/**\n   * 延迟执行提取', cancelStart);
  assert.ok(cancelStart >= 0 && cancelEnd > cancelStart);
  const cancelBlock = bridge.slice(cancelStart, cancelEnd);
  assert.match(cancelBlock, /this\.stopWebView\(\);/);
  const errorStart = bridge.indexOf('private finishError(message: string): void');
  const errorEnd = bridge.indexOf('private stopWebView(): void', errorStart);
  assert.ok(errorStart >= 0 && errorEnd > errorStart);
  assert.match(bridge.slice(errorStart, errorEnd), /this\.stopWebView\(\);/);
  const backgroundStart = bridge.indexOf('private onAppBackgroundChange(): void');
  const backgroundEnd = bridge.indexOf('\n  build()', backgroundStart);
  assert.ok(backgroundStart >= 0 && backgroundEnd > backgroundStart);
  assert.doesNotMatch(bridge.slice(backgroundStart, backgroundEnd), /this\.webController\.stop\(\)/);
});

test('user library pages keep ArkWeb in an offscreen real viewport', () => {
  assert.match(bridge, /STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT: number = 320/);
  for (const page of [subscriptions, favorites]) {
    assert.match(page, /STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT/);
    assert.match(page, /\.position\(\{ x: 0, y: -STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT \/ 2 \}\)/);
    assert.match(page, /\.opacity\(0\.01\)/);
    assert.match(page, /\.hitTestBehavior\(HitTestMode\.None\)/);
    assert.doesNotMatch(page, /height\([^\n]*\? 0 : 1\)/);
  }
});

test('user library refresh keeps the bridge viewport while old cards remain visible', () => {
  for (const page of [subscriptions, favorites]) {
    assert.match(page, /\.height\(this\.needsLogin \? 0 : \(this\.isLoading \? STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT : 0\)\)/);
    assert.doesNotMatch(page, /\.height\(this\.needsLogin \|\| this\.items\.length > 0 \? 0 : STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT\)/);
  }
});

for (const [name, source] of [['subscriptions', subscriptions], ['favorites', favorites]]) {
  test(`${name} page keeps session expiry local to the current library`, () => {
    assert.doesNotMatch(source, /clearLoginState/);
    assert.match(source, /@State loginTitle: string = '需要登录 Steam';/);
    assert.match(source, /@State loginMessage: string/);
    assert.match(source, /title: this\.loginTitle/);
    assert.match(source, /message: this\.loginMessage/);
    assert.match(source, /this\.loginTitle = '需要重新授权 Steam';/);
    assert.match(source, /仅当前用户库页回到重新授权态，不清理全局会话/);
  });

  test(`${name} page fences background library work and resumes its timeout guard`, () => {
    assert.match(source, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
    assert.match(source, /private backgroundPaused: boolean = false/);
    assert.match(source, /private onAppBackgroundChange\(\): void/);
    assert.match(source, /this\.loadSequence \+= 1;[\s\S]*this\.clearBridgeLoadTimeout\(\);[\s\S]*this\.clearResolveLoadTimeout\(\);/);
    assert.match(source, /!this\.backgroundPaused \|\| !this\.isLoading/);
    assert.match(source, /!this\.bridgeRef\.isBusy/);
    assert.match(source, /onResumed: \(_operation: string\)/);
    assert.match(source, /private onLibraryBridgeResumed\(\): void/);
    assert.match(source, /if \(this\.appInBackground\) \{[\s\S]*this\.backgroundPaused = true/);
    assert.match(source, /if \(!this\.isActive \|\| this\.appInBackground\)/);
  });
}

for (const [name, source] of [['subscriptions', subscriptions], ['favorites', favorites]]) {
  test(`${name} page clears previous account data before checking a new session`, () => {
    assert.match(source, /private resetRouteState\(\): void/);
    assert.match(source, /this\.accessSequence \+= 1;[\s\S]*this\.loadSequence \+= 1;/);
    assert.match(source, /this\.items = \[\];[\s\S]*this\.visibleItemCount = 0;[\s\S]*this\.isLoading = true;/);
    assert.match(source, /this\.needsLogin = false;[\s\S]*this\.hasSession = false;[\s\S]*this\.steamId = '';/);
    assert.match(source, /this\.showLoginSheet = false;[\s\S]*this\.renderedSequence = -1;/);
    assert.match(source, /this\.isActive = true;[\s\S]*this\.resetRouteState\(\);[\s\S]*const accessSequence/);
    assert.match(source, /this\.bridgeRef\.cancelLoad\(\);[\s\S]*this\.bridgeRef = null;/);
  });

  test(`${name} page preserves matching cached card metadata before online refresh`, () => {
    assert.match(source, /private async on(?:Subscriptions|Favorites)Extracted\(ids: string\[\], ownerId: string, continuation: SteamLibraryCursor \| null\): Promise<void>/);
    assert.match(source, /await readSteamLibraryCache\(currentSteamId, '(?:subscriptions|favorites)'\)/);
    assert.match(source, /cachedItems = cached\.items\.filter\(/);
    assert.match(source, /saveSteamLibraryCacheSync\(currentSteamId, '(?:subscriptions|favorites)', ids, cachedItems\)/);
  });

  test(`${name} page treats an explicit empty extraction as current empty state`, () => {
    const extractMethodName = name === 'subscriptions'
      ? 'private async onSubscriptionsExtracted'
      : 'private async onFavoritesExtracted';
    const extractStart = source.indexOf(extractMethodName);
    const extractEnd = source.indexOf('private onLibraryProgress', extractStart);
    assert.ok(extractStart >= 0 && extractEnd > extractStart);
    const extractMethod = source.slice(extractStart, extractEnd);
    assert.match(extractMethod, /if \(ids\.length === 0\) \{[\s\S]*this\.items = \[\];[\s\S]*this\.isLoading = false;/);
    assert.match(extractMethod, new RegExp(`saveSteamLibraryCacheSync\\(ownerId, '${name}', \\[\\], \\[\\]\\)`));
    assert.doesNotMatch(extractMethod, /ids\.length === 0\) \{[\s\S]*loadCached(?:Subscriptions|Favorites)\(requestSequence/);
  });

  test(`${name} page renders resolved batches without losing request fencing`, () => {
    assert.match(source, /resolveLibraryItems\([^\n]+\)/);
    assert.match(source, /this\.items = this\.items\.concat\(batch\)/);
    assert.match(source, /requestSequence !== this\.loadSequence/);
    assert.match(source, /private renderedSequence: number = -1/);
    assert.match(source, /this\.renderedSequence !== requestSequence/);
    assert.match(source, /this\.renderedSequence = requestSequence/);
    assert.match(source, /@State isShowingCachedItems: boolean = false/);
    assert.match(source, /cached\.items\.length > 0/);
    assert.match(source, /this\.isShowingCachedItems = true;[\s\S]*this\.loadError = ''/);
    assert.match(source, /本地缓存 · \$\{this\.items\.length\} 项/);
    assert.match(source, /重试刷新/);
    assert.match(source, /当前显示上次同步的公开列表/);
    assert.match(source, /this\.isLoading && this\.items\.length === 0/);
    assert.match(source, /已加载 \$\{this\.items\.length\}\/\$\{totalCount\} 项/);
    assert.match(source, /resolveLibraryItems\(ids,[\s\S]*\}, cachedItems\)/);
  });

  test(`${name} page can retry a local Steam access-state failure`, () => {
    assert.match(source, /private retryAccess\(\): void/);
    assert.match(source, /无法读取 Steam 登录状态，请重试/);
    assert.match(source, /getLoginState\(\)[\s\S]*catch \(_error\)/);
    assert.match(source, /!this\.hasSession && !this\.needsLogin[\s\S]*retryAccess\(\)/);
  });
}

test('subscriptions empty state routes an authenticated empty account to Discover', () => {
  assert.match(subscriptions, /title: '暂无订阅'/);
  assert.match(subscriptions, /订阅列表为空。在 Steam Workshop 订阅 Wallpaper Engine 壁纸后/);
  assert.match(subscriptions, /actionLabel: this\.hasSession \? '前往发现' : '前往登录'/);
  assert.match(subscriptions, /MistStage\.replace\(\{ url: 'pages\/Index', params: \{ initialTab: 0 \} \}\)/);
  assert.doesNotMatch(subscriptions, /actionLabel: this\.hasSession \? '重新提取' : '前往登录'/);
});

test('user library timeout state points to the app-local network accelerator', () => {
  assert.match(subscriptions, /Steam 社区响应超时，请检查网络加速后重试/);
  assert.match(favorites, /Steam 社区响应超时，请检查网络加速后重试/);
  for (const page of [subscriptions, favorites]) {
    assert.match(page, /private isNetworkLibraryError\(\): boolean/);
    assert.match(page, /actionLabel: this\.isNetworkLibraryError\(\) \? '打开网络加速' : '重试'/);
    assert.match(page, /MistStage\.replace\(\{ url: 'pages\/Index', params: \{ initialTab: 3 \} \}\)/);
  }
});

function methodBody(source, signature, nextSignature) {
  const start = source.indexOf(signature);
  const end = source.indexOf(nextSignature, start + signature.length);
  assert.ok(start >= 0 && end > start, `missing method ${signature}`);
  return source.slice(start, end);
}

test('user library bridge bounds every page script and never stalls silently', () => {
  assert.match(bridge, /const PAGE_SCRIPT_TIMEOUT_MS: number = 6000;/);
  assert.match(bridge, /const MAX_PAGE_SCRIPT_FAILURES: number = 2;/);
  assert.match(bridge, /private runPageScript\(script: string\): Promise<string>/);
  assert.match(bridge, /reject\(new Error\('page script timeout'\)\)/);
  assert.match(bridge, /private retryAfterScriptFailure\(operationSequence: number, message: string\): void/);
  assert.match(bridge, /this\.pageScriptFailures > MAX_PAGE_SCRIPT_FAILURES[\s\S]*?this\.finishError\(message\)/);
  assert.match(bridge, /this\.runPageScript\(EXTRACT_SCRIPT\)/);
  assert.match(bridge, /this\.runPageScript\(PAGE_STATUS_SCRIPT\)/);
  assert.doesNotMatch(bridge, /this\.webController\.runJavaScript\((?:EXTRACT_SCRIPT|PAGE_STATUS_SCRIPT)\)/);
  assert.doesNotMatch(bridge, /DIAG_SCRIPT|library diag/);
});

test('user library bridge shares one subscription and favorites pagination path', () => {
  assert.match(bridge, /loadSubscriptions\(steamId: string, cursor: SteamLibraryCursor = firstLibraryCursor\(\)\): void \{\s*this\.startLibraryOperation\('subscriptions', steamId, cursor\);/);
  assert.match(bridge, /loadFavorites\(steamId: string, cursor: SteamLibraryCursor = firstLibraryCursor\(\)\): void \{\s*this\.startLibraryOperation\('favorites', steamId, cursor\);/);
  assert.match(bridge, /this\.targetUrl = this\.libraryPageUrl\(this\.pageNumber\);/);
  assert.doesNotMatch(bridge, /this\.currentOp === 'subscriptions'\s*\?\s*subscriptionsUrl/);
});

test('user library timeouts are inactivity guards refreshed by progress', () => {
  for (const [name, page] of [['subscriptions', subscriptions], ['favorites', favorites]]) {
    assert.match(page, /BRIDGE_LOAD_TIMEOUT_MS: number = 20000;/, name);
    const progress = methodBody(page, 'private onLibraryProgress(', 'private appendResolvedBatch(');
    assert.match(progress, /this\.bridgeRef\.isBusy/, name);
    assert.match(progress, /this\.armBridgeLoadTimeout\(this\.loadSequence\);/, name);
    assert.match(
      page,
      /message: this\.loadProgressText\.length > 0 \? this\.loadProgressText : '正在同步 Steam Workshop (?:订阅|收藏)'/,
      name,
    );
  }
});
