import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const appContext = readEtsSource(new URL('../../entry/src/main/ets/services/AppContext.ets', import.meta.url),
  'utf8',
);
const ability = readEtsSource(new URL('../../entry/src/main/ets/entryability/EntryAbility.ets', import.meta.url),
  'utf8',
);
const localStore = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
  'utf8',
);
const downloadService = readEtsSource(new URL('../../entry/src/main/ets/services/WorkshopDownloadService.ets', import.meta.url),
  'utf8',
);
const applyService = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url),
  'utf8',
);

test('local wallpaper persistence and apply paths share the application context', () => {
  assert.match(appContext, /export function initializeAppContext\(context: Context\): void/);
  assert.match(appContext, /export function getAppContext\(\): Context/);
  assert.match(appContext, /context\.getApplicationContext\(\)/);
  assert.match(ability, /initializeAppContext\(this\.context\.getApplicationContext\(\)\)/);
  for (const source of [localStore, downloadService, applyService]) {
    assert.match(source, /getAppContext\(\)/);
    assert.doesNotMatch(source, /\bgetContext\(\)/);
  }
});
