import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const policy = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyHttpPolicy.ets', import.meta.url),
  'utf8',
);
const runtime = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeService.ets', import.meta.url),
  'utf8',
);
const lifecycle = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyLifecycleService.ets', import.meta.url),
  'utf8',
);
const proxyContext = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyAppContext.ets', import.meta.url),
  'utf8',
);
const proxyConfigStore = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyConfigStore.ets', import.meta.url),
  'utf8',
);
const proxySubscription = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url),
  'utf8',
);
const proxySecretStore = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets', import.meta.url),
  'utf8',
);
const proxyProbe = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyConnectivityProbe.ets', import.meta.url),
  'utf8',
);
const apiClient = readEtsSource(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url),
  'utf8',
);
const proxyUiSources = [
  readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8'),
  readEtsSource(new URL('../../entry/src/main/ets/components/ProxyNodeSheet.ets', import.meta.url), 'utf8'),
  readEtsSource(new URL('../../entry/src/main/ets/components/ProxySubscriptionSheet.ets', import.meta.url), 'utf8'),
];
const policyStart = policy.indexOf('const OFFICIAL_STEAM_COMMUNITY_BASE_URL');
assert.ok(policyStart >= 0);
const { ProxyHttpPolicy } = runInNewContext(
  stripTypeScriptTypes(
    policy.slice(policyStart).replace(/\bexport\s+/g, '')
      + '\n({ ProxyHttpPolicy });',
  ),
  {
    AppStorage: {
      get: (key) => key === 'proxyEnabled' ? true : undefined,
    },
    connection: {},
    proxyConfigStore: {
      getListenHost: () => '127.0.0.1',
      getListenPort: () => 7897,
    },
  },
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/services/proxy/ProxyHttpPolicy.ets', import.meta.url)) },
);

test('app proxy keeps Steam allowlist and rejects URL userinfo', () => {
  assert.match(policy, /const STEAM_PROXY_HOSTS: string\[\] = \[/);
  assert.match(policy, /'steamcommunity\.com'/);
  assert.match(policy, /'steamusercontent\.com'/);
  assert.match(policy, /'store\.steampowered\.com'/);
  assert.match(policy, /if \(authority\.indexOf\('@'\) >= 0\) \{\s*return false;/);
  assert.match(policy, /const STEAM_COMMUNITY_PROXY_PATHS: string\[\] = \[/);
  assert.match(policy, /'\/workshop\/'/);
  assert.match(policy, /'\/openid\/'/);
});

test('proxy runtime applies and clears app-local proxy overrides', () => {
  assert.match(runtime, /connection\.setAppHttpProxy\(/);
  assert.match(runtime, /webview\.ProxyController\.applyProxyOverride/);
  assert.match(runtime, /webview\.ProxyController\.removeProxyOverride/);
  assert.match(runtime, /host: ''[\s\S]*port: 0/);
  assert.match(runtime, /proxy runtime probe failed and runtime was rolled back/);
  assert.match(runtime, /async restartSelectedNode\(\): Promise<ProxyRuntimeSnapshot>/);
});

test('selecting a node rebuilds the running app-local proxy before reporting success', () => {
  assert.match(proxySubscription, /async applySelectedNode\(runtimeNodeName: string\): Promise<ProxyRuntimeSnapshot>/);
  assert.match(proxySubscription, /return await proxyRuntimeService\.restartSelectedNode\(\);/);
  assert.match(proxyUiSources[0], /const runtimeSnapshot: ProxyRuntimeSnapshot = await proxySubscriptionService\.applySelectedNode\(/);
  assert.match(proxyUiSources[0], /if \(runtimeSnapshot\.status === ProxyRuntimeStatus\.Failed\) \{[\s\S]*setUserEnabledIntent\(false\)/);
});

test('changing the Workshop source rebuilds a running app-local proxy', () => {
  const index = proxyUiSources[0];
  assert.match(index, /private async saveSteamCommunityBaseUrl\(\): Promise<void>/);
  assert.match(index, /const runtimeSnapshot: ProxyRuntimeSnapshot = proxyRuntimeService\.getSnapshot\(\);/);
  assert.match(index, /if \(this\.proxyEnabled \|\| runtimeSnapshot\.status === ProxyRuntimeStatus\.Running\) \{[\s\S]*refreshProxyAfterSteamSourceChange\(\);/);
  assert.match(index, /private async refreshProxyAfterSteamSourceChange\(\): Promise<void>/);
  assert.match(index, /const snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService\.restartSelectedNode\(\);/);
  assert.match(index, /访问源已保存，但加速重启失败，请检查节点/);
});

test('proxy connectivity probe follows the configured Workshop source', () => {
  assert.match(proxyProbe, /import \{ ProxyHttpPolicy \} from '\.\/ProxyHttpPolicy';/);
  assert.match(proxyProbe, /httpRequest\.request\(this\.workshopProbeUrl\(\)/);
  assert.match(proxyProbe, /private workshopProbeUrl\(\): string \{[\s\S]*ProxyHttpPolicy\.getConfiguredBaseUrl\(\)/);
  assert.doesNotMatch(proxyProbe, /const WORKSHOP_PROBE_URL = 'https:\/\/steamcommunity\.com/);
});

test('proxy enable control stays disabled until a subscription and node are ready', () => {
  const index = proxyUiSources[0];
  assert.match(index, /\.enabled\(!this\.proxyChanging && \(this\.proxyEnabled \|\|[\s\S]*this\.proxySubscriptionCount > 0[\s\S]*this\.proxyNodeName !== '未选择'\)\)\)/);
  assert.match(index, /仅加速本应用的全部请求，不改变系统或其他应用的网络/);
  assert.match(index, /网络加速仅作用于本应用的全部请求，不改变系统或其他应用的网络/);
  // 主卡不再展示本地监听地址，开关与状态合并在同一张卡内。
  assert.doesNotMatch(index, /Text\(this\.proxyEnabled \? this\.proxyRuntimeEndpoint : '未运行'\)/);
  assert.match(index, /@Builder proxyConnectionInlineStatusCard\(\): void \{[\s\S]*?Toggle\(\{ type: ToggleType\.Switch, isOn: this\.proxyEnabled \}\)/);
  assert.match(index, /@StorageProp\('proxyEnabled'\) @Watch\('onProxyEnabledStorageChange'\)/);
});

test('proxy subscription action cards keep icon, title and subtitle inside a stable touch card', () => {
  const index = proxyUiSources[0];
  // 展开高度取实测值；首次展开前的上限仍能容纳代理面板。
  assert.match(index, /section === SETTINGS_SECTION_PROXY\) \{\s*return 460;/);
  assert.match(index, /@Builder proxySubscriptionActionGrid\(\): void \{[\s\S]*\.height\(124\)/);
  assert.match(index, /@Builder proxySubscriptionActionCard\(title: string, subtitle: string, icon: Resource, action: \(\) => void\): void \{[\s\S]*\.height\(28\)[\s\S]*Text\(title\)[\s\S]*Text\(subtitle\)[\s\S]*\.height\(106\)/);
  assert.match(index, /\.accessibilityText\(`\$\{title\}，\$\{subtitle\}`\)/);
});

test('proxy selection marks use API 23-safe shape styling', () => {
  for (const source of proxyUiSources) {
    assert.doesNotMatch(source, /Circle\(\)[\s\S]{0,240}\.(?:fill|stroke)\(/);
    assert.match(source, /\.backgroundColor\(/);
    assert.match(source, /\.border\(\{/);
  }
});

test('proxy node filters stay usable on narrow screens and explain empty filters', () => {
  const nodeSheet = proxyUiSources[1];
  // 四段等宽，滑动、44vp 热区和朗读由统一分段组件提供（liquid-controls.test.mjs 覆盖）。
  assert.match(nodeSheet, /@Builder nodeFilterChips\(\): void \{[\s\S]*?WpSegmented\(\{\s*labels: NODE_FILTERS,[\s\S]*?this\.activeFilter = NODE_FILTERS\[index\];/);
  assert.match(nodeSheet, /if \(this\.filteredNodes\(\)\.length === 0\) \{[\s\S]*this\.filteredEmptyView\(\)/);
  assert.match(nodeSheet, /Text\('当前筛选没有节点'\)/);
  assert.match(nodeSheet, /Button\('显示全部'\)/);
  assert.match(nodeSheet, /Button\('显示全部'\)[\s\S]*\.height\(44\)[\s\S]*accessibilityText\('显示全部代理节点'\)/);
  assert.match(nodeSheet, /accessibilityText\(`\$\{item\.name\}，\$\{item\.type\.toUpperCase\(\)\}/);
  assert.match(nodeSheet, /accessibilityText\(this\.isLoading \? '正在加载代理节点' : '重新加载代理节点（本地缓存）'\)/);
  assert.match(nodeSheet, /const NODE_FILTERS: string\[\] = \['全部', '可用', '异常', '当前订阅'\];/);
  assert.match(nodeSheet, /Text\(this\.isLoading \? '加载中…' : '重新加载'\)[\s\S]*\.height\(44\)[\s\S]*accessibilityText\(this\.isLoading \? '正在加载代理节点' : '重新加载代理节点（本地缓存）'\)/);
  assert.match(nodeSheet, /\.height\(this\.showTitle \? 54 : 44\)/);
});

test('proxy subscription actions keep 44vp touch targets', () => {
  const subscriptionSheet = proxyUiSources[2];
  assert.match(subscriptionSheet, /@Builder toolbarAction\(label: string, color: string, action: \(\) => void\): void \{[\s\S]*\.height\(44\)/);
  assert.match(subscriptionSheet, /selectedSubscriptionIds\.length === this\.subscriptions\.length \? '取消全选' : '全选'[\s\S]*\.height\(44\)/);
  assert.match(subscriptionSheet, /Text\('删除所选'\)[\s\S]*\.height\(44\)/);
  assert.match(subscriptionSheet, /@Builder inlineAction\(label: string, color: string, action: \(\) => void\): void \{[\s\S]*\.height\(44\)/);
});

test('proxy subscription inputs expose dynamic labels without speaking secrets', () => {
  const subscriptionSheet = proxyUiSources[2];
  assert.match(subscriptionSheet, /TextInput\(\{ text: this\.name, placeholder: '我的订阅' \}\)[\s\S]*accessibilityText\(this\.name\.length > 0 \? '配置名，已填写' : '配置名，输入订阅显示名称'\)/);
  assert.match(subscriptionSheet, /TextInput\(\{ text: this\.url, placeholder: '粘贴订阅链接 https:\/\/…' \}\)[\s\S]*accessibilityText\(this\.url\.length > 0 \? '订阅 URL，已填写，内容已隐藏' : '订阅 URL，输入订阅链接'\)/);
  // 安全粘贴控件：无需剪贴板权限，只接受 http(s) 链接。
  assert.match(subscriptionSheet, /PasteButton\(\{ text: PasteDescription\.PASTE, buttonType: ButtonType\.Capsule \}\)/);
  assert.match(subscriptionSheet, /剪贴板里没有 http\/https 订阅链接/);
  assert.doesNotMatch(subscriptionSheet, /accessibilityText\([^\n]*this\.url[^\n]*\+|accessibilityText\([^\n]*subscriptionUrl/);
});

test('proxy sheets clear stale selection and expose a real initial loading state', () => {
  const nodeSheet = proxyUiSources[1];
  const subscriptionSheet = proxyUiSources[2];
  assert.match(nodeSheet, /private resetRouteState\(\): void/);
  assert.match(nodeSheet, /this\.nodes = \[\];[\s\S]*this\.isLoading = true;[\s\S]*this\.selectedNodeId = '';[\s\S]*this\.latencyMessage = '';/);
  assert.match(nodeSheet, /this\.isActive = true;[\s\S]*this\.resetRouteState\(\);[\s\S]*this\.loadNodes\(\);/);
  assert.match(subscriptionSheet, /@State isLoading: boolean = true;/);
  assert.match(subscriptionSheet, /this\.isLoading && this\.subscriptions\.length === 0/);
  assert.match(subscriptionSheet, /Text\('正在读取订阅配置…'\)/);
  assert.match(subscriptionSheet, /this\.isLoading = true;[\s\S]*await proxySubscriptionService\.getSubscriptions\(\)/);
  assert.match(subscriptionSheet, /this\.secureUrlIds = secureUrlIds;[\s\S]*this\.isLoading = false;/);
});

test('proxy node latency fallback always converges after a second state-read failure', () => {
  const nodeSheet = proxyUiSources[1];
  const measureStart = nodeSheet.indexOf('private async measureAllNodeDelays');
  const measureEnd = nodeSheet.indexOf('private safeSubscriptionName', measureStart);
  assert.ok(measureStart >= 0 && measureEnd > measureStart);
  const measure = nodeSheet.slice(measureStart, measureEnd);
  assert.match(measure, /catch \(_e\) \{/);
  assert.match(measure, /try \{[\s\S]*proxyConfigStore\.getNodes\(\)[\s\S]*catch \(_fallbackError\)/);
  assert.match(measure, /测速失败，节点状态暂时无法读取，请稍后重试/);
  assert.match(measure, /this\.isMeasuring = false;/);
});

test('foreground proxy restore keeps the auto-start intent after a transient failure', () => {
  // 用户开启过加速，下次进入应自动开启；启动时临时失败（网络未就绪）不能永久撤销意图。
  assert.match(lifecycle, /ProxyRuntimeStatus\.Failed/);
  const restore = lifecycle.slice(lifecycle.indexOf('async restoreOnForeground'), lifecycle.indexOf('async stopForBackground'));
  assert.doesNotMatch(restore, /setUserEnabledIntent\(false\)/);
  assert.match(restore, /app-local proxy auto restore failed, intent kept/);
});

test('proxy state-read failures stay distinct from an intentionally disabled runtime', () => {
  assert.match(runtime, /ProxyErrorCode\.StateReadFailed/);
  assert.match(proxyUiSources[0], /snapshot\.lastErrorCode === ProxyErrorCode\.StateReadFailed \? '状态读取失败' : '启动失败'/);
  assert.match(proxyUiSources[0], /lastErrorMessage: '代理状态无法读取，请稍后重试'/);
});

test('proxy lifecycle serializes foreground restore and background cleanup', () => {
  assert.match(lifecycle, /private lifecycleQueue: Promise<void> = Promise\.resolve\(undefined\)/);
  assert.match(lifecycle, /const next: Promise<ProxyRuntimeSnapshot> = this\.lifecycleQueue\.then\(operation, operation\)/);
  assert.match(lifecycle, /this\.lifecycleQueue = next\.then\([\s\S]*_error: Object/);
  assert.equal((lifecycle.match(/return await this\.enqueueLifecycleOperation\(/g) ?? []).length, 2);
});

test('proxy persistence and runtime paths share the application context', () => {
  assert.match(proxyContext, /export function initializeProxyContext\(context: Context\): void/);
  assert.match(proxyContext, /export function getProxyContext\(\): Context/);
  assert.match(lifecycle, /preferences\.getPreferences\(getProxyContext\(\),/);
  assert.match(proxyConfigStore, /preferences\.getPreferences\(getProxyContext\(\),/);
  assert.match(proxySubscription, /preferences\.getPreferences\(getProxyContext\(\),/);
  assert.match(proxySubscription, /getProxyContext\(\)\.cacheDir/);
  assert.doesNotMatch(proxyConfigStore, /preferences\.getPreferences\(getContext\(\),/);
  assert.doesNotMatch(proxySubscription, /preferences\.getPreferences\(getContext\(\),/);
});

test('proxy URL policy routes all public app traffic but keeps local and credential URLs direct', () => {
  const allowed = [
    'https://steamcommunity.com/workshop/browse/?appid=431960',
    'https://steamcommunity.com/openid/login',
    'https://images.steamusercontent.com/ugc/preview.jpg',
    'https://steamuserimages-a.akamaihd.net/ugc/avatar.jpg',
    'https://steamcommunity.com/account/',
    'https://example.com/workshop/browse/',
  ];
  for (const url of allowed) {
    assert.equal(ProxyHttpPolicy.shouldUseProxyForUrl(url), true, url);
  }
  const blocked = [
    'https://user:password@steamcommunity.com/workshop/browse/',
    'http://127.0.0.1:9090/version',
    'http://localhost:8000/api',
    'http://192.168.31.10:8000/api',
    'http://10.0.2.2:8000/api/v1/workshop/search',
    'http://172.20.1.1/',
  ];
  for (const url of blocked) {
    assert.equal(ProxyHttpPolicy.shouldUseProxyForUrl(url), false, url);
  }
});

test('backend control and package requests explicitly bypass the Steam app proxy', () => {
  const backendGet = apiClient.slice(apiClient.indexOf('async function httpGet'));
  const backendPost = apiClient.slice(apiClient.indexOf('async function httpPost'));
  const backendDelete = apiClient.slice(apiClient.indexOf('async function httpDelete'));
  assert.match(backendGet.slice(0, backendGet.indexOf('async function httpPost')), /usingProxy: false/);
  assert.match(backendPost.slice(0, backendPost.indexOf('/** 接口日志使用固定白名单')), /usingProxy: false/);
  assert.match(backendDelete.slice(0, backendDelete.indexOf('// ==================== 异常类 ====================')), /usingProxy: false/);
  assert.match(apiClient, /httpRequest\.requestInStream\(resolveBackendUrl\(pathOrUrl\)[\s\S]*?usingCache: false, usingProxy: false/);
});

test('subscription import copy stays localized and explains local storage', () => {
  const addSheet = proxyUiSources[2];
  assert.match(addSheet, /Text\('本机安全保存'\)/);
  assert.doesNotMatch(addSheet, /Text\('Asset Store'\)/);
  assert.match(addSheet, /accessibilityText\(this\.isImporting \? '正在解析订阅，请稍候' : '导入并解析订阅'\)/);
  assert.match(addSheet, /accessibilityText\(label\)/);
});

test('subscription editing controls keep 44vp input and choice targets', () => {
  const subscriptionSheet = proxyUiSources[2];
  assert.match(subscriptionSheet, /refreshIntervalChip\(label: string, value: number\): void \{[\s\S]*\.textAlign\(TextAlign\.Center\)[\s\S]*\.responseRegion\(\{ x: 0, y: -4, width: '100%', height: 44 \}\)[\s\S]*\.accessibilityText/);
  assert.match(subscriptionSheet, /TextInput\(\{ text: this\.editingName, placeholder: sub\.name \}\)[\s\S]*\.height\(44\)/);
  assert.match(subscriptionSheet, /TextInput\(\{ text: this\.refreshUrlDraft, placeholder: '重新粘贴订阅链接' \}\)[\s\S]*\.height\(44\)/);
});

test('subscription secrets use Asset Store and never plain Preferences', () => {
  assert.match(proxySecretStore, /import \{ asset \} from '@kit\.AssetStoreKit';/);
  assert.match(proxySecretStore, /asset\.Tag\.SECRET/);
  assert.match(proxySecretStore, /asset\.Tag\.ALIAS/);
  assert.match(proxySecretStore, /asset\.Tag\.ACCESSIBILITY/);
  assert.match(proxySecretStore, /await asset\.add\(attr\)/);
  assert.match(proxySecretStore, /await asset\.query\(query\)/);
  assert.match(proxySecretStore, /await asset\.remove\(query\)/);
  assert.doesNotMatch(proxySecretStore, /@kit\.ArkData|preferences\./);
  assert.doesNotMatch(proxySecretStore, /hilog\.|console\./);
  assert.match(proxySubscription, /proxySubscriptionSecretStore\.saveSubscriptionUrl\(id, url\)/);
  assert.match(proxySubscription, /proxySubscriptionSecretStore\.getSubscriptionUrl\(id\)/);
  assert.match(proxySubscription, /订阅链接未能安全保存/);
});

test('subscription import ignores late results after the add sheet disappears', () => {
  const addSheet = proxyUiSources[2];
  assert.match(addSheet, /private importSequence: number = 0;/);
  assert.match(addSheet, /aboutToDisappear\(\): void \{[\s\S]*this\.importSequence \+= 1;/);
  assert.match(addSheet, /const operationSequence: number = this\.importSequence \+ 1;/);
  assert.match(addSheet, /if \(!this\.isActive \|\| operationSequence !== this\.importSequence\) \{/);
  assert.match(addSheet, /finally \{[\s\S]*this\.isImporting = false;/);
});

test('subscription sheets render live status instead of by-value builder params', () => {
  const subscriptionSheet = proxyUiSources[2];
  // @Builder 按值传参不会随 @State 刷新，导入中/失败提示曾永远不显示，用户以为“没法添加”。
  assert.doesNotMatch(subscriptionSheet, /messageBar\(this\.importMessage/);
  assert.doesNotMatch(subscriptionSheet, /messageBar\(this\.actionMessage/);
  assert.match(subscriptionSheet, /if \(this\.isImporting \|\| this\.importMessage\.length > 0\) \{/);
  assert.match(subscriptionSheet, /@Builder messageBar\(\): void \{\s*if \(this\.actionMessage\.length > 0 \|\| this\.isBusy\(\)\)/);
  // 键盘弹起时按钮仍可滚动到达。
  assert.match(subscriptionSheet, /Scroll\(\) \{\s*Column\(\) \{\s*this\.clashAddConfigHeader\(\)/);
  const service = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url), 'utf8');
  assert.match(service, /'User-Agent': 'clash\.meta'/);
  assert.match(service, /订阅服务器返回 \$\{statusCode\}/);
  assert.match(service, /message: this\.lastFetchFailure\.length > 0 \? this\.lastFetchFailure : '订阅下载失败，请检查链接或网络'/);
});

test('subscription import creates nested runtime dirs and logs the failing step', () => {
  const service = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url), 'utf8');
  // 首次导入时 cache/proxy 不存在，非递归 mkdir 会让 subscriptions 目录创建失败、写文件抛错。
  assert.match(service, /this\.ensureDirectory\(this\.runtimeWorkDir\(\)\);\s*this\.ensureDirectory\(this\.subscriptionRuntimeDir\(\)\);/);
  assert.match(service, /proxy subscription import step failed step=\$\{step\}, code=\$\{code\}/);
  assert.match(service, /导入失败（步骤 \$\{step\}，错误 \$\{code\}）/);
  const sheet = proxyUiSources[2];
  assert.match(sheet, /TextPicker\(\{ range: REFRESH_MINUTE_OPTIONS, selected: this\.refreshPickerIndex\(\) \}\)/);
  assert.match(sheet, /Text\('mins'\)/);
});

test('proxy node sheet adapts its height and explains each failure', () => {
  const nodeSheet = proxyUiSources[1];
  // 不再固定 82% 高度：列表按内容增长，到上限后滚动。
  assert.doesNotMatch(nodeSheet, /\.height\('82%'\)/);
  assert.match(nodeSheet, /@Prop listMaxHeight: number = NODE_LIST_MAX_HEIGHT;/);
  assert.match(nodeSheet, /\.constraintSize\(\{ maxHeight: this\.listMaxHeight \}\)/);
  // Pad/PC 居中弹窗较矮：宿主按可视高度收紧列表；测速在标题行，点选节点即保存。
  const index = proxyUiSources[0];
  assert.match(index, /listMaxHeight: Math\.max\(180, Math\.min\(430, this\.settingsViewportHeight \* 0\.85 - 300\)\)/);
  assert.match(nodeSheet, /headerBar\(\): void \{[\s\S]*?this\.measureAllNodeDelays\(\);/);
  assert.match(nodeSheet, /this\.selectedNodeId = item\.id;[\s\S]*?this\.onSelect\(item\);/);
  assert.doesNotMatch(nodeSheet, /使用此节点|onConfirm/);
  assert.match(nodeSheet, /if \(delay === -3\) \{\s*return 'DNS 失败';/);
  assert.match(nodeSheet, /private sortedFilteredNodes\(\): ProxyNodePublic\[\]/);
  const latency = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyLatencyService.ets', import.meta.url), 'utf8');
  // 测速只需内核与控制器，不因选中节点连通性探测失败而整体回滚。
  assert.match(latency, /return proxyRuntimeService\.startSelectedNode\(true\);/);
  const runtime = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeService.ets', import.meta.url), 'utf8');
  assert.match(runtime, /if \(measurementOnly\) \{[\s\S]*proxy runtime started for latency measurement only/);
  assert.match(runtime, /await this\.prefetchRuntimeHosts\(this\.collectRuntimeHosts\(lines\), resolvedCache, failedCache, stats\);/);
  const subSheet = proxyUiSources[2];
  assert.doesNotMatch(subSheet, /\.height\(390\)/);
  const service = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url), 'utf8');
  assert.match(service, /if \(createIfMissing\) \{[\s\S]*?await this\.deleteSubscriptions\(\[id\]\);/);
});

test('proxy cold start reuses DNS results, uses a tiny probe and reports its phase', () => {
  const runtimeSrc = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeService.ets', import.meta.url), 'utf8');
  const cache = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyDnsCache.ets', import.meta.url), 'utf8');
  const probe = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyConnectivityProbe.ets', import.meta.url), 'utf8');
  const life = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyLifecycleService.ets', import.meta.url), 'utf8');
  const search = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url), 'utf8');
  // 解析结果（含失败）缓存 6 小时，冷启动不再固定等待超时。
  assert.match(cache, /const DNS_CACHE_TTL_MS = 6 \* 60 \* 60 \* 1000;/);
  assert.match(runtimeSrc, /const cached: string \| undefined = proxyDnsCache\.lookup\(hosts\[i\]\);/);
  assert.match(runtimeSrc, /proxyDnsCache\.save\(toCache\);/);
  // 探测改用 robots.txt，任何 2xx–4xx 都视为线路已通。
  assert.match(probe, /\/robots\.txt`/);
  assert.match(probe, /if \(code >= 200 && code < 500\) \{/);
  // 订阅到期刷新放到启动之后。
  const restore = life.slice(life.indexOf('async restoreOnForeground'), life.indexOf('async stopForBackground'));
  assert.ok(restore.indexOf('startSelectedNode') < restore.indexOf('refreshDueSubscriptions'));
  // 启动阶段驱动发现页胶囊与对勾动画。
  assert.match(runtimeSrc, /AppStorage\.setOrCreate<string>\('proxyStartPhase', 'starting'\);/);
  assert.match(search, /@StorageProp\('proxyStartPhase'\) @Watch\('onProxyStartPhaseChange'\)/);
  assert.match(search, /private playCheckAnimation\(\): void \{[\s\S]*curves\.springMotion[\s\S]*this\.checkProgress = 1 - Math\.pow\(1 - t, 3\);/);
  assert.match(search, /\.strokeDashOffset\(this\.checkPathLength\(\) \* \(1 - this\.checkProgress\)\)/);
});

test('proxy start phase is not published as failed while an automatic retry is pending', () => {
  const runtimeSrc = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeService.ets', import.meta.url), 'utf8');
  const life = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyLifecycleService.ets', import.meta.url), 'utf8');
  assert.match(runtimeSrc, /async startSelectedNode\(measurementOnly: boolean = false, deferFailurePhase: boolean = false\)/);
  assert.match(runtimeSrc, /else if \(!deferFailurePhase\) \{\s*AppStorage\.setOrCreate<string>\('proxyStartPhase', 'failed'\);/);
  assert.match(life, /startSelectedNode\(false, true\)/);
  assert.match(life, /this\.stopForBackground\(generation\)\.catch\(/);
});
