import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const cache = readEtsSource(new URL('../../entry/src/main/ets/services/WorkshopBrowseCache.ets', import.meta.url),
  'utf8',
);
const search = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url),
  'utf8',
);

test('Workshop browse cache is bounded, query-isolated, and metadata-only', () => {
  assert.match(cache, /const STORE_NAME: string = 'workshop_browse_cache';/);
  assert.match(cache, /const MAX_CACHED_ITEMS: number = 30;/);
  assert.match(cache, /buildWorkshopBrowseCacheKey\(/);
  assert.match(cache, /saveWorkshopBrowseCacheSync\(/);
  assert.match(cache, /readWorkshopBrowseCache\(/);
  assert.match(cache, /nextCursor: ''/);
  assert.doesNotMatch(cache, /document\.documentElement|WebviewController/);
});

test('discover page labels cached fallback and never presents it as realtime', () => {
  assert.match(search, /@State isCachedSource: boolean = false;/);
  assert.match(search, /readWorkshopBrowseCache\(cacheKey\)/);
  assert.match(search, /this\.isCachedSource = true;/);
  assert.match(search, /本地缓存结果/);
  assert.match(search, /网络恢复后可刷新/);
  assert.match(search, /saveWorkshopBrowseCacheSync\(cacheKey, result\)/);
  assert.match(search, /saveWorkshopBrowseCacheSync\(cacheKey, \{[\s\S]*items: mergedItems/);
  assert.match(search, /currentCacheKey\(tags: string\[\] = this\.currentTags\(\)\)/);
});

const etsRoot = new URL('../../entry/src/main/ets/', import.meta.url);
const { Sha256Digest, bytesToHex } = await loadEtsModule(
  fileURLToPath(new URL('services/content/ContentDigest.ets', etsRoot)),
);

function cacheHarness() {
  const data = new Map();
  let pendingGet;
  let deferNextGet = false;
  const store = {
    putSync(key, value) { data.set(key, value); },
    getSync(key, fallback) { return data.get(key) ?? fallback; },
    clearSync() { data.clear(); }, deleteSync(key) { data.delete(key); }, flushSync() {},
    get(key, fallback) {
      const value = this.getSync(key, fallback);
      if (!deferNextGet) return Promise.resolve(value);
      deferNextGet = false;
      return new Promise(resolve => { pendingGet = () => resolve(value); });
    },
    async delete(key) { data.delete(key); },
    async put(key, value) { data.set(key, value); }, async flush() {},
  };
  const prefs = { getPreferencesSync: () => store, getPreferences: async () => store };
  const source = cache.replace(/^import .*;\n/gm, '').replace(/\bexport /g, '');
  const api = runInNewContext(stripTypeScriptTypes(source + '\n({buildWorkshopBrowseCacheKey,' +
    'saveWorkshopBrowseCacheSync,readWorkshopBrowseCache,setBrowseCacheEnabled,clearWorkshopBrowseCache});'), {
    preferences: prefs, getAppContext: () => ({}), parseWallpaperType: s => s,
    Sha256Digest, bytesToHex, util: { TextEncoder: class {
      encodeInto(s) { return new TextEncoder().encode(s); }
    }},
  });
  const keyCode = methodBody(search, 'private currentCacheKey(tags: string[] = this.currentTags()): string {');
  const state = { searchText: '', selectedSortIndex: 1, everyoneOnly: true,
    steamCommunityBaseUrl: 'https://mirror.invalid', apiBaseUrl: 'http://backend.invalid',
    currentTags: () => ['Video'], currentSort: () => ({ steam: 'totaluniquesubscribers' }) };
  const Page = runInNewContext(stripTypeScriptTypes('class Page {' + keyCode + '} Page'), {
    buildWorkshopBrowseCacheKey: api.buildWorkshopBrowseCacheKey,
    getSteamCommunityBaseUrl: () => state.steamCommunityBaseUrl,
    getBackendBaseUrl: () => state.apiBaseUrl,
  });
  const key = () => Object.assign(new Page(), state).currentCacheKey();
  const save = (id, cacheKey = key()) => api.saveWorkshopBrowseCacheSync(cacheKey, {
    items: id ? [{ workshopId: id, title: 'Fixture', tags: [] }] : [], nextCursor: '', total: id ? 1 : 0,
  });
  const read = (cacheKey = key()) => api.readWorkshopBrowseCache(cacheKey);
  return { api, data, state, key, save, read, startRead: k => { deferNextGet = true; return read(k); },
    resume: () => pendingGet?.() };
}

test('discover keys distinguish full queries, mirror paths, fallback servers and content ratings', () => {
  const { state, key } = cacheHarness();
  state.searchText = 'x'.repeat(96) + 'left';
  const first = key();
  state.searchText = 'x'.repeat(96) + 'right';
  assert.notEqual(first, key(), 'query suffix');
  const prefix = 'https://mirror.invalid/' + 'a'.repeat(80) + '/';
  state.steamCommunityBaseUrl = prefix + 'Catalog';
  const upper = key();
  state.steamCommunityBaseUrl = prefix + 'catalog';
  assert.notEqual(upper, key(), 'case-sensitive mirror path');
  const oldServer = key();
  state.apiBaseUrl += '/another';
  assert.notEqual(oldServer, key(), 'fallback server');
  const allAges = key();
  state.everyoneOnly = false;
  assert.notEqual(allAges, key());
  assert.ok(!key().includes('mirror') && !key().includes('right'));
});

test('a confirmed empty result replaces the prior offline list and stays distinguishable from a miss', async () => {
  const { key, save, read, data } = cacheHarness();
  save('42');
  assert.equal((await read()).items[0].workshopId, '42');
  save(null);
  assert.equal((await read()).items.length, 0);
  assert.equal((await read()).nextCursor, '');
  data.set(key(), JSON.stringify({ updatedAt: Date.now() }));
  assert.equal(await read(), null);
});

test('expired offline read cannot erase a newer write to the same key or its index', async () => {
  const { data, key, save, read, startRead, resume } = cacheHarness();
  save('41');
  const k = key();
  const stale = JSON.parse(data.get(k));
  stale.updatedAt -= 2 * 24 * 60 * 60 * 1000;
  data.set(k, JSON.stringify(stale));
  const pending = startRead(k);
  await new Promise(resolve => setImmediate(resolve));
  save('42', k);
  resume();
  await pending;
  assert.equal((await read(k))?.items[0].workshopId, '42');
  assert.ok(JSON.parse(data.get('__browse_index__')).some(entry => entry.key === k));
});

test('upgrading never reuses ambiguous legacy entries and still bounds the new index', async () => {
  const { data, state, key, save, read } = cacheHarness();
  const v1 = 'browse_a89f5e';
  const timestamp = Date.now();
  data.set(v1, JSON.stringify({ updatedAt: timestamp, items: [{ workshopId: '19' }] }));
  data.set('__browse_index__', JSON.stringify([{ key: v1, updatedAt: timestamp }]));
  const first = key();
  save('42');
  assert.equal(data.has(v1), false);
  for (let i = 0; i < 24; i++) {
    state.searchText = 'owned fixture ' + i;
    save('43');
  }
  assert.equal(await read(first), null);
  assert.equal(JSON.parse(data.get('__browse_index__')).length, 24);
  assert.equal(data.size, 25);
});

test('offline fallback can display a confirmed empty page and labels the cached empty state', async () => {
  const code = ['private async applyOfflineFallback(', 'private emptyMessage(): string {']
    .map(signature => methodBody(search, signature)).join('\n');
  const Page = runInNewContext(stripTypeScriptTypes('class Page {' + code + '} Page'), {
    readWorkshopBrowseCache: async () => ({ items: [], nextCursor: '', total: 0 }), SearchState: { ERROR: 'error' },
  });
  const page = Object.assign(new Page(), { requestSequence: 1, selectedTypeIndex: 0,
    applySearchResult(result) { this.seen = result; } });
  await page.applyOfflineFallback(1, 'key');
  assert.equal(page.seen?.items.length, 0);
  assert.equal(page.isCachedSource, true);
  assert.match(page.emptyMessage(), /上次联网/);
});

test('unrecognized direct HTML and malformed backend JSON fall through without reporting a successful empty page', async () => {
  const apiSource = readEtsSource(new URL('services/ApiClient.ets', etsRoot));
  const emptyParser = apiSource.slice(apiSource.indexOf('export function isExplicitEmptyWorkshopPage('),
    apiSource.indexOf('// ==================== 内部工具')).replace(/\bexport\s+/g, '');
  const direct = methodBody(apiSource, 'private static async fetchAndParse(');
  const backend = methodBody(apiSource, 'static async search(');
  let response;
  const Api = runInNewContext(stripTypeScriptTypes(emptyParser + '\nclass ApiClient {' +
    direct + '\n' + backend + '\n} ApiClient;'), {
    extractDirectWorkshopIds: () => [], ApiClientException: class extends Error {
      constructor(info) { super(info.message); this.code = info.code; }
    }, AppStorage: { get: () => false }, httpGet: async () => JSON.stringify(response),
    parseJsonObject: JSON.parse, DIRECT_NEXT_PAGE_THRESHOLD: 20, hilog: { info() {} }, DOMAIN: 0, TAG: '',
  });
  Api.fetchDirectHtmlWithRetry = async () => response;
  for (response of ['<html>Sign in</html>', '{"result":0,"current_page":1,"total_pages":0,"total_count":0,"results":[]}']) {
    await assert.rejects(Api.fetchAndParse('fixture', 2, 'unknown'), { code: 'STEAM_BROWSE_UNRECOGNIZED' });
  }
  for (response of ['<div class="workshopBrowseNoItems"></div>',
    JSON.stringify({result: 1, current_page: 1, total_pages: 0, total_count: 0, results: []}).replaceAll('"', '\\"')]) {
    assert.equal((await Api.fetchAndParse('fixture', 2, 'unknown')).items.length, 0);
  }
  response = { error: 'unavailable' };
  await assert.rejects(Api.search(), { code: 'INVALID_SEARCH_RESPONSE' });
  response = { items: [], total: 0 };
  assert.equal((await Api.search()).items.length, 0);
});

test('submitted Workshop references route only validated IDs and pasted URLs never start keyword requests', () => {
  const model = readEtsSource(new URL('model/WallpaperItem.ets', etsRoot));
  const parts = model.slice(model.indexOf('export function isValidWorkshopId('),
    model.indexOf('// ==================== 工具函数')).replace(/\bexport /g, '');
  const { isWorkshopLinkInput, workshopReferenceId } = runInNewContext(stripTypeScriptTypes(parts +
    '\n({isWorkshopLinkInput,workshopReferenceId});'));
  for (const [value, id] of [
    ['18446744073709551615', '18446744073709551615'], ['00042', '42'], ['0', ''],
    ['18446744073709551616', ''], ['https://steamcommunity.com/sharedfiles/filedetails/?x=y&id=42#notes','42'],
    ['steamcommunity.com/workshop/filedetails/?id=42','42'],
    ['https://steamcommunity.com.invalid/sharedfiles/filedetails/?id=42', ''],
    ['https://name@steamcommunity.com/sharedfiles/filedetails/?id=42', ''],
    ['https://steamcommunity.com/sharedfiles/filedetails/?id=42&id=41', ''],
    ['https://steamcommunity.com/app/431960/?id=42',''],
  ]) assert.equal(workshopReferenceId(value), id);
  const routes = [];
  const Page = runInNewContext(stripTypeScriptTypes('class Page {' +
    ['private onSearchTextChanged(', 'private showReference(): void {','private submitSearch(): void {']
      .map(sig => methodBody(search, sig)).join('\n') + '} Page'), {
    isWorkshopLinkInput, workshopReferenceId, SearchState: { REFERENCE: 9 }, clearTimeout() {},
    setTimeout() { throw Error('URL must stay on device'); },
    router: { pushUrl(v) { routes.push(v); return Promise.resolve(); } },
  });
  const p = Object.assign(new Page(), { debounceTimer: -1, requestSequence: 2, items: ['old'],
    searchText: 'https://steamcommunity.com/sharedfiles/filedetails/?id=42&extra=fixture-only' });
  p.onSearchTextChanged(p.searchText);
  assert.equal(p.state,9);
  assert.equal(p.items.length,0);
  p.submitSearch();
  assert.deepEqual(JSON.parse(JSON.stringify(routes)), [
    {url:'pages/DetailPage',params:{workshopId:'42',fromWorkshopReference:true}},
  ]);
  p.onSearchTextChanged('https://unrelated.invalid/details?id=7');
  assert.equal(routes.length,1);
});

test('official item action stays on Steam when the app is absent; mirror viewing is a separate action', async () => {
  const detailSource = readEtsSource(new URL('pages/DetailPage.ets', etsRoot));
  const method = methodBody(detailSource, 'private async openSteamLink(');
  const opened = [];
  const context = { async startAbility(want) {
    opened.push(want.uri);
    if (want.uri.startsWith('steam:')) throw new Error('No handler');
  } };
  const Page = runInNewContext(stripTypeScriptTypes('class Page {' + method + '} Page'), {
    getContext: () => context, isValidWorkshopId: value => value === '42',
    buildSteamOfficialCommunityUrl: path => 'https://steamcommunity.com' + path,
    buildSteamCommunityUrl: path => 'https://mirror.invalid' + path,
    hilog: { info() {}, warn() {} }, DOMAIN: 0, TAG: '',
  });
  const p = Object.assign(new Page(), { workshopId: '42' });
  await p.openSteamLink();
  await p.openSteamLink(true);
  const official = 'https://steamcommunity.com/sharedfiles/filedetails/?id=42';
  assert.deepEqual(opened, ['steam://openurl/' + official, official, 'https://mirror.invalid/sharedfiles/filedetails/?id=42']);
});

test('typed official reference uses verified public details before HTML; custom browse sources keep precedence', async () => {
  const source = readEtsSource(new URL('services/ApiClient.ets', etsRoot));
  const method = methodBody(source, 'static async detailDirect(');
  let origin = 'https://steamcommunity.com';
  const calls = [];
  const Api = runInNewContext(stripTypeScriptTypes('class ApiClient {' + method + '} ApiClient'), {
    isValidWorkshopId: id => id==='42', getSteamCommunityBaseUrl: () => origin,
    buildSteamCommunityUrl: path => origin + path, DEFAULT_STEAM_COMMUNITY_BASE_URL:'https://steamcommunity.com',
  });
  Api.tryPublishedDetail = async () => { calls.push('published');return {workshopId:'42',title:'Valve metadata'}; };
  Api.fetchDetailAndParse = async () => { calls.push('html');return {workshopId:'42',title:'Source metadata'}; };
  assert.equal((await Api.detailDirect('42',true)).title,'Valve metadata');
  origin='https://custom.invalid';
  assert.equal((await Api.detailDirect('42',true)).title,'Source metadata');
  assert.deepEqual(calls,['published','html']);
});

test('Workshop endpoint settings reject URL suffixes and remove them from older saved roots', () => {
  const settings = readEtsSource(new URL('pages/Index.ets', etsRoot));
  const Page = runInNewContext(stripTypeScriptTypes('class Settings {' +
    methodBody(settings, 'private validateHttpUrl(') + '} Settings;'));
  const p = new Page();
  for (const name of ['Workshop 访问源','后端地址']) {
    assert.equal(p.validateHttpUrl('https://fixture.invalid:8443/Case', name),'');
    assert.ok(p.validateHttpUrl('https://fixture.invalid/Case?view=cards',name));
    assert.ok(p.validateHttpUrl('https://fixture.invalid/Case#section',name));
  }
  const prefSource = readEtsSource(new URL('services/WorkshopEndpointPreferences.ets', etsRoot))
    .replace(/^import .*;\n/gm, '').replace(/\bexport /g,'');
  const readPreference = runInNewContext(stripTypeScriptTypes(prefSource + '\nreadWorkshopEndpointPreference;'));
  let value = 'https://fixture.invalid/Case?view=cards#section', flushes = 0;
  const store = {getSync:()=>value, putSync(_key,v){value=v;}, flushSync(){flushes++;}};
  assert.equal(readPreference(store,'apiBaseUrl',''), 'https://fixture.invalid/Case');
  assert.equal(value,'https://fixture.invalid/Case');
  assert.equal(readPreference(store,'apiBaseUrl',''), value);
  assert.equal(flushes,1);
  value='https://user@fixture.invalid/Case';
  assert.equal(readPreference(store,'steamCommunityBaseUrl','https://steamcommunity.com'), 'https://steamcommunity.com');
  value='https://fixture.invalid/Case#view';
  store.putSync=()=>{throw Error('temporary storage failure');};
  assert.equal(readPreference(store,'apiBaseUrl',''), 'https://fixture.invalid/Case');
});

test('disabling snapshots clears entries and stays disabled across clear and late writes',async()=>{
 const {api,save,read}=cacheHarness();
 save('11');
 assert.ok((await read()).cachedAt>0);
 assert.equal(api.setBrowseCacheEnabled(false),true);
 api.clearWorkshopBrowseCache();
 save('12');
 assert.equal(await read(),null);
 assert.equal(api.setBrowseCacheEnabled(true),true);
 assert.equal(await read(),null);
 save('13');
 assert.equal((await read()).items[0].workshopId,'13');
});

test('multibyte browse snapshots fit the byte budget and keep their front items', async()=>{
 const {api,key,read,data}=cacheHarness();
 const items=Array.from({length:30},(_,i)=>({workshopId:String(i+1),title:'云'.repeat(240),author:'海'.repeat(160),
   tags:Array.from({length:12},(_,i)=>String(i)+'山'.repeat(63)),previewUrl:'画'.repeat(1024)}));
 api.saveWorkshopBrowseCacheSync(key(),{items});
 assert.ok(Buffer.byteLength(data.get(key()))<=60000);
 const loaded=await read();
 assert.equal(loaded.items[0].workshopId,'1');
 assert.ok(loaded.items.length<30);
});
