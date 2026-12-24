import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const apiClient = readEtsSource(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url), 'utf8');
const searchPage = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url), 'utf8');

test('backend GET does not retry after a netstack timeout', () => {
  assert.match(apiClient, /const NET_TIMEOUT_CODE: number = 2300028;/);
  const start = apiClient.indexOf('async function httpGet');
  const end = apiClient.indexOf('async function httpPost', start);
  const body = apiClient.slice(start, end);
  // 超时直接跳出重试循环；其他快速失败才允许第二次尝试。
  assert.match(body, /if \(bizErr\.code === NET_TIMEOUT_CODE\) \{\s*break;\s*\}\s*if \(attempt === 0\) \{\s*continue;/);
});

test('backend connect timeout stays short so the discover fallback fails fast', () => {
  assert.match(apiClient, /const BACKEND_CONNECT_TIMEOUT_MS: number = 5000;/);
  assert.match(apiClient, /const DIRECT_CONNECT_TIMEOUT_MS: number = 10000;/);
});

test('discover page falls back to the backend only after direct Steam fails', () => {
  assert.match(searchPage, /Direct Steam trending failed, falling back to backend/);
  assert.match(searchPage, /await ApiClient\.search\(''/);
});
