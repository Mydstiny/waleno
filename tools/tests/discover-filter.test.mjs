import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const pagePath = 'entry/src/main/ets/pages/SearchPage.ets';
const page = readEtsSource(pagePath, 'utf8');

test('discover page keeps type filters without presenting a second tab bar', () => {
  assert.match(page, /@State showTypeFilterSheet: boolean = false;/);
  assert.match(page, /\.bindSheet\(\$\$this\.showTypeFilterSheet, this\.typeFilterSheet\(\)/);
  // 类型筛选是搜索框右侧的紧凑胶囊（漏斗图标 + 当前类型），不是第二组横向导航。
  assert.match(page, /SymbolGlyph\(\$r\('sys\.symbol\.funnel'\)\)[\s\S]*?Text\(this\.filterPillLabel\(\)\)/);
  assert.match(page, /ForEach\(TYPE_FILTERS, \(filter: TypeFilter, index: number\)/);
  assert.match(page, /当前排序：\$\{this\.currentSort\(\)\.label\}，类型：\$\{this\.selectedTypeLabel\(\)\}，点击打开筛选/);
  assert.match(page, /\.accessibilityText\(`当前排序：\$\{this\.currentSort\(\)\.label\}，类型：\$\{this\.selectedTypeLabel\(\)\}，点击打开筛选`\)[\s\S]*?\.onClick\(\(\) => \{\s*this\.showTypeFilterSheet = true;/);
  assert.match(page, /private selectedTypeDescription\(\): string \{[\s\S]*保留全部壁纸类型[\s\S]*按“\$\{this\.selectedTypeLabel\(\)\}”标签筛选/);
  // 平板与手机都在轮播下方提供类型快捷标签；它与筛选弹窗共用同一份类型列表，不是另一组页面导航。
  assert.match(page, /discoverHeader\(\): void \{/);
  assert.deepEqual(
    [...page.matchAll(/\{ label: '([^']+)', value:/g)].map((match) => match[1]),
    ['全部', '视频', '音频', '场景', 'Web', '图片'],
  );
});

test('discover page clears end-of-list timers when it leaves', () => {
  assert.match(page, /private endHintTimer: number = -1;/);
  assert.match(page, /if \(this\.endHintTimer !== -1\) \{[\s\S]*clearTimeout\(this\.endHintTimer\);[\s\S]*this\.endHintTimer = -1;/);
  assert.match(page, /aboutToDisappear\(\): void \{[\s\S]*this\.clearTimers\(\);/);
});

test('discover page fences Workshop requests across app background', () => {
  assert.match(page, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(page, /private backgroundPaused: boolean = false;/);
  assert.match(page, /private onAppBackgroundChange\(\): void/);
  // 后台只记录暂停：不取消进行中的请求，也不清空已显示的结果。
  const background = methodBody(page, 'private onAppBackgroundChange(): void {');
  assert.match(background, /if \(this\.appInBackground\) \{\s*this\.backgroundPaused = true;\s*return;\s*\}/);
  assert.doesNotMatch(background, /requestSequence|clearTimers|loadingMore|isRefreshing/);
  assert.match(page, /this\.state === SearchState\.IDLE[\s\S]*this\.loadTrending\(\);[\s\S]*this\.state === SearchState\.ERROR[\s\S]*this\.refreshCurrent\(\);/);
  assert.match(page, /private async loadTrending\(\): Promise<void> \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(page, /private async doSearch\(\): Promise<void> \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(page, /private async loadMore\(\): Promise<void> \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(page, /private async refreshCurrent\(\): Promise<void> \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
});

test('discover result replacement clears stale pagination and error state', () => {
  assert.match(page, /private applySearchResult\(result: SearchResult, cacheKey: string\): void \{[\s\S]*this\.errorMessage = '';[\s\S]*this\.loadingMore = false;[\s\S]*this\.footerState = FooterState\.NONE;[\s\S]*this\.nextCursor = this\.isCachedSource \? '' : result\.nextCursor;/);
  assert.match(page, /this\.nextCursor = this\.isCachedSource \? '' : result\.nextCursor;[\s\S]*if \(result\.items\.length === 0\) \{[\s\S]*this\.state = SearchState\.EMPTY;/);
});

test('discover empty state explains the active type filter', () => {
  assert.match(page, /private emptyTitle\(\): string \{[\s\S]*没有找到\$\{this\.selectedTypeLabel\(\)\}壁纸/);
  assert.match(page, /private emptyMessage\(\): string \{[\s\S]*当前筛选“\$\{this\.selectedTypeLabel\(\)\}”/);
  assert.match(page, /title: this\.emptyTitle\(\),[\s\S]*message: this\.emptyMessage\(\),/);
});

test('discover end-of-list controls expose the current retry state', () => {
  assert.match(page, /Text\(this\.footerText\(\)\)/);
  assert.match(page, /\.accessibilityText\(this\.footerText\(\)\)/);
});

test('discover search clear action keeps a full touch target', () => {
  assert.match(page, /\.width\(44\)[\s\S]*\.height\(44\)[\s\S]*\.accessibilityText\('清除搜索内容'\)[\s\S]*\.onClick\(\(\) => \{/);
});

test('discover header uses the official HDS navigation title bar material', () => {
  // 大标题 + 标题下方搜索行，滚动时由系统沉浸渐变模糊处理，不再手写半透明渐变和 backdropBlur。
  assert.match(page, /HdsNavigation\(\) \{/);
  assert.match(page, /scrollEffectType: ScrollEffectType\.IMMERSIVE_GRADIENT_BLUR/);
  assert.match(page, /materialType: hdsMaterial\.MaterialType\.IMMERSIVE/);
  assert.match(page, /stackBuilder: this\.searchHeaderRow/);
  assert.match(page, /\.bindToScrollable\(\[this\.gridScroller\]\)/);
  assert.match(page, /@LocalBuilder\s+searchHeaderRow\(\): void/);
  assert.doesNotMatch(page, /backdropBlur\(28\)/);
});

test('pull to refresh really refetches and reports the outcome', () => {
  // Refresh 的 $$ 绑定会先把 isRefreshing 置 true，防重入必须用独立标记，否则刷新永远不发请求。
  assert.match(page, /private async refreshCurrent\(\): Promise<void> \{[\s\S]*?this\.refreshInFlight\)/);
  assert.doesNotMatch(page, /this\.appInBackground \|\| this\.isRefreshing\) \{/);
  assert.match(page, /this\.refreshInFlight = false;/);
  assert.match(page, /已是最新 · \$\{this\.currentSort\(\)\.label\}榜单暂无变化/);
  assert.match(page, /Refresh\(\{ refreshing: \$\$this\.isRefreshing, builder: this\.refreshIndicator\(\) \}\)/);
  assert.match(page, /\{ label: '最新', steam: 'mostrecent', backend: 'recent' \}/);
  const api = readEtsSource('entry/src/main/ets/services/ApiClient.ets', 'utf8');
  assert.match(api, /usingCache: false/);
  assert.match(api, /'browsesort=' \+ safeSort/);
});

test('offline discover state skips requests and offers local next steps', () => {
  // 离线时不发请求（避免直连和后端兜底各等一次超时），直接显示缓存或离线页。
  assert.match(page, /if \(!isNetworkAvailable\(\)\) \{\s*await this\.applyOfflineFallback\(requestSequence, cacheKey\);/);
  assert.match(page, /this\.networkWatcher\.start\(/);
  assert.match(page, /this\.networkWatcher\.stop\(\);/);
  assert.match(page, /'网络未连接'/);
  assert.match(page, /this\.isOffline \? '重新检查网络' : '一步步配置网络加速'/);
  assert.match(page, /联网后会自动刷新/);
});
