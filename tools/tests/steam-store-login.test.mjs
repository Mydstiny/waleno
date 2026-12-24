import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const storeSheet = readEtsSource(new URL('../../entry/src/main/ets/components/SteamStoreLoginSheet.ets', import.meta.url),
  'utf8',
);
const purchased = readEtsSource(new URL('../../entry/src/main/ets/pages/PurchasedPage.ets', import.meta.url),
  'utf8',
);

test('purchase store login uses the official store login page and returns to licenses', () => {
  assert.match(
    storeSheet,
    /export const STEAM_STORE_LOGIN_URL: string = 'https:\/\/store\.steampowered\.com\/login\/\?redir=account%2Flicenses%2F';/,
  );
  assert.match(storeSheet, /Web\(\{ src: STEAM_STORE_LOGIN_URL, controller: this\.webController \}\)/);
  // 只允许商店账户域下的非登录页面触发“会话可用”，社区域名和登录页都不能误判为成功。
  assert.match(storeSheet, /normalized\.indexOf\('https:\/\/store\.steampowered\.com\/account'\) !== 0/);
  assert.match(storeSheet, /return normalized\.indexOf\('\/login'\) < 0;/);
  assert.doesNotMatch(storeSheet, /steamcommunity\.com\/openid|getLoginUrl|openid\.claimed_id/);
});

test('store login sheet never reads or stores credentials and reports the session once', () => {
  // 只检查代码，不检查注释：注释里会写明“不读取 Cookie”。
  const codeOnly = storeSheet.split('\n').filter((line) => !line.trim().startsWith('*') && !line.trim().startsWith('//')).join('\n');
  assert.doesNotMatch(codeOnly, /CookieManager|document\.cookie|getCookie|setCookie|runJavaScript|input\[type="password"\]/);
  assert.match(storeSheet, /private sessionReported: boolean = false;/);
  assert.match(storeSheet, /if \(this\.sessionReported \|\| !isSteamStoreSessionPage\(event\.url\)\)/);
  assert.match(storeSheet, /this\.sessionReported = true;/);
  assert.match(storeSheet, /\.databaseAccess\(false\)/);
  assert.match(storeSheet, /\.fileAccess\(false\)/);
});

test('purchased page routes store-session expiry to the store login sheet, not community login', () => {
  assert.match(purchased, /import \{ SteamStoreLoginSheet \} from '\.\.\/components\/SteamStoreLoginSheet';/);
  assert.match(purchased, /private storeSessionExpired: boolean = false;/);
  assert.match(purchased, /this\.storeSessionExpired = true;/);
  assert.match(purchased, /if \(this\.storeSessionExpired\) \{\s*this\.showStoreLoginSheet = true;\s*\} else \{\s*this\.showLoginSheet = true;\s*\}/);
  assert.match(purchased, /\.bindSheet\(\$\$this\.showStoreLoginSheet, this\.storeLoginPanel\(\)/);
  assert.match(purchased, /onSessionReady: \(\) => \{[\s\S]*?this\.restorePurchaseHistoryAfterLogin\(\);/);
  assert.match(purchased, /private restorePurchaseHistoryAfterLogin\(\): void/);
});

test('purchase diagnostics log only route category and counts, never page text', () => {
  assert.match(purchased, /hilog\.info\(DOMAIN, TAG, `Store page route=\$\{route\} status=\$\{result\}`\);/);
  assert.match(purchased, /bodyLen: body \? \(body\.innerText \|\| ''\)\.length : 0/);
  assert.doesNotMatch(purchased, /text: body|innerText: |body\.innerText\.substring/);
});
