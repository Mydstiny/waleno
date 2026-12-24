import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const page = readEtsSource('entry/src/main/ets/components/SteamLoginSheet.ets', 'utf8');

test('Steam login waits for the sheet layout before mounting ArkWeb', () => {
  assert.match(page, /@State webMounted: boolean = false;/);
  assert.match(page, /\}, 500\);/);
  assert.match(page, /if \(this\.webMounted\) \{\s*Web\(\{ src: '', controller: this\.webController/);
  assert.match(page, /if \(!this\.webMounted \|\| this\.isLoading\)/);
  assert.match(page, /clearTimeout\(this\.webMountTimer\)/);
  assert.match(page, /accessibilityText\('关闭 Steam 登录'\)/);
  assert.match(page, /\.width\(44\)[\s\S]*\.height\(44\)[\s\S]*accessibilityText\('关闭 Steam 登录'\)/);
  assert.ok(page.includes(".height('100%')"));
  assert.match(page, /\.layoutWeight\(1\)/);
  assert.doesNotMatch(page, /\.height\(480\)/);
  assert.match(page, /this\.webMounted = true;[\s\S]*this\.webController\.loadUrl\(this\.loginUrl\);/);
  assert.match(page, /通过 Steam 官方页面登录；应用不读取或上传密码、Cookie、Token/);
});

test('Steam login WebView explicitly denies local file access', () => {
  assert.match(page, /\.databaseAccess\(false\)/);
  assert.match(page, /\.fileAccess\(false\)/);
  assert.match(page, /\.accessibilityText\('Steam 官方登录页面，登录凭据仅在 Steam 页面输入'\)/);
  assert.doesNotMatch(page, /\.fileAccess\(true\)/);
});

test('Steam login sheet clears stale error and WebView state on every presentation', () => {
  assert.match(page, /this\.callbackSequence \+= 1;[\s\S]*this\.callbackInFlight = false;/);
  assert.match(page, /this\.clearLoadTimeout\(\);[\s\S]*this\.isLoading = true;[\s\S]*this\.hasError = false;/);
  assert.match(page, /this\.isRetrying = false;[\s\S]*this\.webMounted = false;[\s\S]*this\.errorMessage = '无法加载 Steam 登录页';/);
  assert.match(page, /this\.webController\.stop\(\);/);
});

test('Steam login sheet releases and remounts ArkWeb across app background', () => {
  assert.match(page, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(page, /private backgroundPaused: boolean = false;/);
  assert.match(page, /private onAppBackgroundChange\(\): void/);
  assert.match(page, /this\.clearLoadTimeout\(\);[\s\S]*this\.webMounted = false;[\s\S]*this\.webController\.stop\(\);/);
  assert.match(page, /this\.callbackSequence \+= 1;[\s\S]*this\.callbackInFlight = false;[\s\S]*this\.clearLoadTimeout\(\);/);
  assert.match(page, /private scheduleWebMount\(\): void/);
  assert.match(page, /if \(this\.isActive && !this\.appInBackground\)/);
  assert.match(page, /!this\.isActive \|\| this\.appInBackground/);
  assert.match(page, /!this\.isActive \|\| this\.appInBackground \|\| this\.isRetrying/);
  assert.match(page, /accessibilityText\('重试 Steam 登录页'\)/);
});

test('Steam login only fails on main-frame errors and explains proxy state', () => {
  // 子资源（图片、统计脚本）被拦截不应让整页显示“加载失败”。
  assert.match(page, /if \(event !== undefined && event\.request !== undefined && !event\.request\.isMainFrame\(\)\) \{\s*return;/);
  assert.match(page, /Steam WebView main frame load error code=\$\{code\}/);
  assert.match(page, /Text\('Steam 登录页没有打开'\)/);
  assert.match(page, /应用内加速：已开启/);
  assert.match(page, /\.backgroundColor\(wpColor\(\)\.bg\)\s*\.javaScriptAccess\(true\)/);
});

test('Steam Guard confirmation survives switching to the Steam mobile app', () => {
  // 后台保留 WebView：不卸载、不 stop，只暂停超时计时。
  const bg = page.slice(page.indexOf('private onAppBackgroundChange'), page.indexOf('aboutToAppear(): void'));
  assert.doesNotMatch(bg, /this\.webMounted = false/);
  assert.doesNotMatch(bg, /this\.webController\.stop\(\)/);
  assert.match(bg, /if \(this\.hasError \|\| !this\.webMounted\) \{/);
  const index = readEtsSource('entry/src/main/ets/pages/Index.ets', 'utf8');
  const indexBg = index.slice(index.indexOf('private onAppBackgroundChange'), index.indexOf('aboutToDisappear(): void'));
  assert.doesNotMatch(indexBg, /this\.showSteamLoginSheet = false/);
  const lifecycle = readEtsSource('entry/src/main/ets/services/proxy/ProxyLifecycleService.ets', 'utf8');
  assert.match(lifecycle, /const BACKGROUND_STOP_GRACE_MS = 5 \* 60 \* 1000;/);
  assert.match(lifecycle, /async restoreOnForeground\(\): Promise<ProxyRuntimeSnapshot> \{\s*this\.clearBackgroundStopTimer\(\);/);
  const ability = readEtsSource('entry/src/main/ets/entryability/EntryAbility.ets', 'utf8');
  assert.match(ability, /onBackground\(\): void \{[\s\S]*?proxyLifecycleService\.scheduleBackgroundStop\(\);/);
});

test('programmatic toggle updates never restart a running proxy and login retries once', () => {
  const index = readEtsSource('entry/src/main/ets/pages/Index.ets', 'utf8');
  assert.match(index, /private async onProxyToggleChange\(enabled: boolean\): Promise<void> \{[\s\S]*?if \(enabled === running\) \{\s*return;/);
  assert.match(page, /if \(AppStorage\.get<boolean>\('proxyEnabled'\) === true && !this\.autoRetried\) \{\s*this\.autoRetried = true;\s*this\.retryLogin\(\);/);
});
