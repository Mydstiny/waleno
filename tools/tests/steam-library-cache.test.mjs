import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/services/SteamLibraryCache.ets', import.meta.url),
  'utf8',
);

test('Steam library cache accepts only trimmed 17-digit SteamID64 keys', () => {
  assert.match(source, /const STEAM_ID_PATTERN: RegExp = \/\^\\d\{17\}\$\//);
  assert.match(source, /const normalizedSteamId: string = steamId\.trim\(\);/);
  assert.match(source, /if \(!STEAM_ID_PATTERN\.test\(normalizedSteamId\)\)/);
  assert.match(source, /cacheKey\(normalizedSteamId, kind\)/);
  assert.match(source, /cacheKey\(normalizedSteamId, 'subscriptions'\)/);
  assert.match(source, /cacheKey\(normalizedSteamId, 'favorites'\)/);
  assert.match(source, /items\?: WallpaperItem\[\]/);
  assert.match(source, /function normalizeItems\(rawItems: Object\): WallpaperItem\[\]/);
  assert.match(source, /items: normalizeItems\(rawItems\)/);

  const valid = /^\d{17}$/;
  assert.equal(valid.test('76561197960265728'), true);
  assert.equal(valid.test('1234567890123456'), false);
  assert.equal(valid.test('765611979602657280'), false);
  assert.equal(valid.test(' 76561197960265728 '), false, 'caller normalization is explicit in source');
});
