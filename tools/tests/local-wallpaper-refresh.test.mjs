import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const store = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
  'utf8',
);
const page = readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url),
  'utf8',
);
const ability = readEtsSource(new URL('../../entry/src/main/ets/entryability/EntryAbility.ets', import.meta.url),
  'utf8',
);

test('local wallpaper writes publish a refresh version for resident tabs', () => {
  assert.match(store, /const LOCAL_WALLPAPER_DATA_VERSION = 'localWallpaperDataVersion';/);
  assert.match(store, /notifyLocalWallpaperDataChanged\(\);/);
  assert.match(store, /AppStorage\.setOrCreate<number>\(LOCAL_WALLPAPER_DATA_VERSION, current \+ 1\)/);
  assert.match(page, /@StorageLink\('localWallpaperDataVersion'\) @Watch\('onLocalWallpaperDataVersionChange'\)/);
  assert.match(page, /this\.loadItems\(\);[\s\S]*this\.loadPackages\(\);/);
  assert.match(ability, /AppStorage\.setOrCreate<number>\('localWallpaperDataVersion', 0\)/);
  assert.match(ability, /AppStorage\.setOrCreate<boolean>\('appInBackground', false\)/);
  assert.match(ability, /onForeground\(\): void \{\n    setAbilityForeground\(this, true\)/);
  assert.match(ability, /onBackground\(\): void \{\n    setAbilityForeground\(this, false\)/);
  assert.match(page, /case WallpaperType\.WEB:[\s\S]*return 'Web';/);
  assert.match(page, /case WallpaperType\.SCENE:[\s\S]*return '场景';/);
  assert.match(page, /case WallpaperType\.AUDIO:[\s\S]*return '音频';/);
  assert.match(page, /case WallpaperType\.WEB:[\s\S]*return wpColor\(\)\.typeWeb;/);
  assert.match(page, /case WallpaperType\.SCENE:[\s\S]*return wpColor\(\)\.typeScene;/);
  assert.match(store, /const staleIds: number\[\] = \[\];/);
  assert.match(store, /fileIo\.statSync\(item\.filePath\)/);
  assert.match(store, /清理失效壁纸索引/);
});
