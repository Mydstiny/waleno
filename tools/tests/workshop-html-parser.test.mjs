import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const apiSource = readEtsSource(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url),
  'utf8',
);
const detailSource = readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
  'utf8',
);
const modelSource = readEtsSource(new URL('../../entry/src/main/ets/model/WallpaperItem.ets', import.meta.url),
  'utf8',
);
const librarySource = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperLibraryService.ets', import.meta.url),
  'utf8',
);
const historySource = readEtsSource(new URL('../../entry/src/main/ets/services/WorkshopHistoryService.ets', import.meta.url),
  'utf8',
);
const recentPageSource = readEtsSource(new URL('../../entry/src/main/ets/pages/RecentWallpapersPage.ets', import.meta.url),
  'utf8',
);
// 列表卡片会把预览图改写为不补黑边的原比例缩略图（见 ApiClient.toUnpaddedWorkshopThumbnail）。
const UNPADDED_THUMBNAIL = '?imw=640&imh=640&ima=fit&impolicy=Letterbox&letterbox=false';
const functionStart = apiSource.indexOf('interface DirectWorkshopCardMetadata');
const functionEnd = apiSource.indexOf('/** 从公开标签和标题推断壁纸类型。 */', functionStart);
assert.ok(functionStart >= 0 && functionEnd > functionStart);
const parseDirectWorkshopCardMetadata = runInNewContext(
  stripTypeScriptTypes(
    apiSource.slice(functionStart, functionEnd) + '\nparseDirectWorkshopCardMetadata;',
  ),
  {},
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url)) },
);
const extractFunctionStart = apiSource.indexOf('export function extractDirectWorkshopIds');
const extractFunctionEnd = apiSource.indexOf('// ==================== 内部工具 ====================', extractFunctionStart);
assert.ok(extractFunctionStart >= 0 && extractFunctionEnd > extractFunctionStart);
const extractDirectWorkshopIds = runInNewContext(
  stripTypeScriptTypes(
    apiSource.slice(extractFunctionStart, extractFunctionEnd).replace(/\bexport\s+/g, '')
      + '\nextractDirectWorkshopIds;',
  ),
  {},
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url)) },
);
const typeFunctionStart = apiSource.indexOf('/** 从公开标签和标题推断壁纸类型。 */');
const typeFunctionEnd = apiSource.indexOf('/** 将 Steam 页面中的文件大小转换为字节。 */', typeFunctionStart);
assert.ok(typeFunctionStart >= 0 && typeFunctionEnd > typeFunctionStart);
const inferDirectWallpaperType = runInNewContext(
  stripTypeScriptTypes(
    apiSource.slice(typeFunctionStart, typeFunctionEnd) + '\ninferDirectWallpaperType;',
  ),
  { WallpaperType: { IMAGE: 'image', VIDEO: 'video', SCENE: 'scene', WEB: 'web', AUDIO: 'audio', UNKNOWN: 'unknown' } },
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url)) },
);

test('parses current SSR card title and preview from the same card', () => {
  const html = '<a href="https://steamcommunity.com/sharedfiles/filedetails/?id=123">'
    + '<img src="https://images.steamusercontent.com/ugc/123/A?x=1&amp;y=2" '
    + 'alt="Fish &amp; Chill" /></a>';
  const parsed = parseDirectWorkshopCardMetadata(html, '123');
  assert.equal(parsed.title, 'Fish & Chill');
  assert.equal(parsed.previewUrl, 'https://images.steamusercontent.com/ugc/123/A' + UNPADDED_THUMBNAIL);
});

test('keeps legacy workshop title fallback and safe missing-item fallback', () => {
  const legacyHtml = '<div class="workshopItemTitle">Legacy Scene</div>'
    + '<a href="/sharedfiles/filedetails/?id=456">open</a>'
    + '<img data-src="https://steamusercontent.com/ugc/456/preview" alt="" />';
  assert.equal(parseDirectWorkshopCardMetadata(legacyHtml, '456').title, 'Legacy Scene');
  const missing = parseDirectWorkshopCardMetadata('', '789');
  assert.equal(missing.title, 'Workshop 壁纸 789');
  assert.equal(missing.previewUrl, '');
});

test('parses the legacy Steam user-images CDN preview host', () => {
  const html = '<a href="/sharedfiles/filedetails/?id=987">'
    + '<img data-src="https://steamuserimages-a.akamaihd.net/ugc/987/preview.jpg" '
    + 'alt="Akamai Preview" /></a>';
  const parsed = parseDirectWorkshopCardMetadata(html, '987');
  assert.equal(parsed.title, 'Akamai Preview');
  assert.equal(parsed.previewUrl, 'https://steamuserimages-a.akamaihd.net/ugc/987/preview.jpg' + UNPADDED_THUMBNAIL);
});

test('parses responsive srcset and protocol-relative Workshop previews', () => {
  const html = '<a href="/sharedfiles/filedetails/?id=654">open</a>'
    + '<img srcset="//images.steamusercontent.com/ugc/654/small.jpg 1x, '
    + 'https://images.steamusercontent.com/ugc/654/large.jpg 2x" '
    + 'data-original="https://images.steamusercontent.com/ugc/654/original.jpg" '
    + 'alt="Responsive Preview" />';
  const parsed = parseDirectWorkshopCardMetadata(html, '654');
  assert.equal(parsed.title, 'Responsive Preview');
  assert.equal(parsed.previewUrl, 'https://images.steamusercontent.com/ugc/654/small.jpg' + UNPADDED_THUMBNAIL);
});

test('parses CSS background Workshop previews from official CDN hosts', () => {
  const html = '<a href="/sharedfiles/filedetails/?id=321">open</a>'
    + '<div style="background-image:url(\'https://images.steamusercontent.com/ugc/321/css-preview.jpg\')">'
    + 'CSS Preview</div>';
  const parsed = parseDirectWorkshopCardMetadata(html, '321');
  assert.equal(parsed.previewUrl, 'https://images.steamusercontent.com/ugc/321/css-preview.jpg' + UNPADDED_THUMBNAIL);
});

test('does not classify a static 4K wallpaper as video', () => {
  assert.equal(inferDirectWallpaperType([], '4K Aurora'), 'unknown');
  assert.equal(inferDirectWallpaperType(['Video'], 'Aurora'), 'video');
  assert.doesNotMatch(apiSource, /joined\.indexOf\('4k'\)/);
});

test('Workshop list ID extraction rejects explicitly unrelated appids', () => {
  const html = '<div data-appid="431960"><a href="/sharedfiles/filedetails/?id=100">Wallpaper</a></div>'
    + '<div>' + '<span>'.repeat(500) + '</div>'
    + '<div data-appid="570"><a href="/sharedfiles/filedetails/?id=200">Game item</a></div>'
    + '<div>' + '<span>'.repeat(500) + '</div>'
    + '<div><a href="/sharedfiles/filedetails/?id=300">Unannotated mirror card</a></div>';
  assert.deepEqual(JSON.parse(JSON.stringify(extractDirectWorkshopIds(html))), ['100', '300']);
  assert.deepEqual(JSON.parse(JSON.stringify(extractDirectWorkshopIds(html, 1))), ['100']);
});

test('detail browser fallback honors the configured Steam community source', () => {
  assert.match(detailSource, /import \{ ApiClient, getBackendBaseUrl, buildSteamCommunityUrl, buildSteamOfficialCommunityUrl \}/);
  assert.match(detailSource, /const officialUrl: string = buildSteamOfficialCommunityUrl\(path\)/);
  assert.match(detailSource, /publicSource \? buildSteamCommunityUrl\(path\) : officialUrl/);
  assert.match(detailSource, /uri: 'steam:\/\/openurl\/' \+ officialUrl/);
  assert.match(detailSource, /label: '在当前浏览源查看'[\s\S]*this\.openSteamLink\(true\)/);
});

test('backend search fallback keeps the public content-rating filter', () => {
  assert.match(apiSource, /const backendTags: string\[\] = tags\.slice\(\);/);
  assert.match(apiSource, /const everyoneOnly: boolean = AppStorage\.get<boolean>\('contentEveryoneOnly'\) \?\? true;/);
  assert.match(apiSource, /backendTags\.push\(EVERYONE_RATING_TAG\)/);
  assert.match(apiSource, /tags=\$\{encodeURIComponent\(backendTags\.join\(','\)\)\}/);
});

test('backend items receive a readable title when metadata is empty', () => {
  assert.match(modelSource, /const rawTitle: string = \(raw\['title'\] as string\) \?\? '';/);
  assert.match(modelSource, /rawTitle\.length > 0 \? rawTitle : `Workshop 壁纸 \$\{workshopId\}`/);
});

test('Steam library detail failures keep the localized workshop fallback', () => {
  assert.match(librarySource, /title: `Workshop 壁纸 \$\{id\}`/);
  assert.doesNotMatch(librarySource, /Workshop Item/);
});

test('Workshop history shares the application context across pages', () => {
  assert.match(historySource, /export function initializeWorkshopHistoryContext\(context: Context\): void/);
  assert.match(historySource, /preferences\.getPreferencesSync\(getContextInternal\(\), \{ name: STORE_NAME \}\)/);
  assert.match(historySource, /let cachedContext: Context \| null = null/);
});

test('recent Workshop history refreshes resident pages after detail or clear actions', () => {
  assert.match(historySource, /const HISTORY_DATA_VERSION: string = 'workshopHistoryVersion';/);
  assert.match(historySource, /notifyWorkshopHistoryChanged\(\);/);
  assert.match(recentPageSource, /@StorageLink\('workshopHistoryVersion'\) @Watch\('onHistoryVersionChange'\)/);
  assert.match(recentPageSource, /private onHistoryVersionChange\(\): void/);
  assert.match(recentPageSource, /this\.isActive = true;[\s\S]*this\.clearError = '';[\s\S]*this\.loadItems\(\);/);
  assert.match(recentPageSource, /aboutToDisappear\(\): void[\s\S]*this\.isActive = false;/);
});

test('recent Workshop history freezes navigation actions in the background', () => {
  assert.match(recentPageSource, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(recentPageSource, /private backgroundPaused: boolean = false;/);
  assert.match(recentPageSource, /private onAppBackgroundChange\(\): void/);
  assert.match(recentPageSource, /this\.showClearSheet = false;[\s\S]*this\.loadItems\(\);/);
  assert.match(recentPageSource, /private loadItems\(\): void \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(recentPageSource, /if \(!this\.isActive \|\| this\.appInBackground\)/);
});

test('public Valve batch admits only requested Wallpaper Engine IDs and CDN previews', () => {
  const code = apiSource.slice(apiSource.indexOf('export function parsePublishedWorkshopDetails('),
    apiSource.indexOf('// ==================== 内部工具')).replace('export ', '');
  const parse = runInNewContext(stripTypeScriptTypes(code + '\nparsePublishedWorkshopDetails;'), {
    parseJsonObject: JSON.parse, toUnpaddedWorkshopThumbnail: s => s.split('?')[0],
    WORKSHOP_PREVIEW_URL_PATTERN: /https:\/\/(?:[a-z0-9-]+\.)*steamusercontent\.com\/ugc\/[^'"\s<>]+/i,
    inferDirectWallpaperType: () => 'image', WallpaperResourceSource: { PUBLIC_PREVIEW:'public-preview' },
  });
  const row = {publishedfileid:'42', consumer_app_id:431960, result:1, title:'Public fixture',
    preview_url:'https://images.steamusercontent.com/ugc/42/example.jpg', tags:[{tag:'Image'}]};
  const payload = { response:{publishedfiledetails:[row, {...row}, {...row,publishedfileid:'43',consumer_app_id:570},
    {...row,publishedfileid:'44',result:9}, {...row,publishedfileid:'45'},
    {...row,publishedfileid:'46',preview_url:'https://outside.invalid/?url='+row.preview_url}]} };
  const values = parse(JSON.stringify(payload), ['42','43','44','46']);
  assert.deepEqual(Array.from(values, i => i.workshopId), ['42','46']);
  assert.equal(values[0].title, 'Public fixture');
  assert.equal(values[1].previewUrl, '');
});
