import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const read = file => readEtsSource(new URL('../../entry/src/main/ets/' + file, import.meta.url));
const delay = () => new Promise(resolve => setImmediate(resolve));
const deferred = () => {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
};
const methods = (source, ...signatures) => signatures.map(signature => {
  const method = methodBody(source, signature);
  assert.ok(method, signature);
  return method;
}).join('\n');

function receiver() {
  const handlers = new Map(), status = deferred();
  let destroyed = false, cancel = null;
  const source = read('services/ApiClient.ets');
  const start = source.indexOf('  static async streamDownload(');
  const end = source.indexOf('\n  /**', start);
  assert.ok(start >= 0 && end > start);
  const api = runInNewContext(stripTypeScriptTypes(
    'class Api { ' + source.slice(start, end) + ' } Api;'
  ), {
    REQUEST_TIMEOUT_MS: 500,
    resolveBackendUrl: url => url, getBackendBaseUrl: () => '', withBackendAuth: (_url, headers) => headers ?? {},
    http: { RequestMethod: { GET: 0 }, createHttp: () => ({
      on: (name, cb) => handlers.set(name, cb), requestInStream: () => status.promise,
      destroy: () => { destroyed = true; },
    }) },
    ApiClientException: class extends Error { constructor(api) { super(api.message); this.code = api.code; } },
    setTimeout, clearTimeout,
  });
  return {
    start: (max, receive, check = () => {}) =>
      api.streamDownload('/test.zip', max, 2000, receive, check, value => { cancel = value; }),
    emit: (name, value) => handlers.get(name)(value),
    status: status.resolve, cancel: () => cancel(), destroyed: () => destroyed,
  };
}

test('normal package receiver writes a multi-megabyte response at exact incremental offsets', async t => {
  const folder = mkdtempSync(join(tmpdir(), 'waleno-stream-'));
  const out = join(folder, 'out.part');
  const fd = openSync(out, 'w');
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const transfer = receiver();
  const each = 64 * 1024, chunks = 128, total = each * chunks;
  let next = 0, maximum = 0;
  const digest = createHash('sha256');
  const receiving = transfer.start(total, (chunk, offset, declared) => {
    assert.equal(offset, next);
    assert.equal(declared, total);
    next += writeSync(fd, Buffer.from(chunk), 0, chunk.byteLength, offset);
    maximum = Math.max(maximum, chunk.byteLength);
  }, declared => assert.equal(declared, total));
  transfer.emit('headersReceive', { 'Content-Length': String(total) });
  transfer.status(200);
  for (let i = 0; i < chunks; i++) {
    const block = new Uint8Array(each).fill(i).buffer;
    digest.update(Buffer.from(block));
    transfer.emit('dataReceive', block);
  }
  transfer.emit('dataEnd');
  assert.equal(await receiving, total);
  closeSync(fd);
  assert.equal(maximum, each);
  assert.equal(digest.digest('hex'), createHash('sha256').update(readFileSync(out)).digest('hex'));
  assert.equal(transfer.destroyed(), true);
});

test('package receiver terminates cancellations, truncation and unsuccessful HTTP responses', async () => {
  for (const mode of ['cancel', 'short', 'tooLarge', 'http']) {
    const transfer = receiver();
    let written = 0;
    const receiving = transfer.start(100, chunk => { written += chunk.byteLength; });
    transfer.emit('headersReceive', { 'content-length': mode === 'tooLarge' ? '101' : '64' });
    transfer.emit('dataReceive', new ArrayBuffer(16));
    if (mode === 'cancel') transfer.cancel();
    transfer.emit('dataEnd');
    transfer.status(mode === 'http' ? 410 : 200);
    await assert.rejects(receiving);
    transfer.emit('dataReceive', new ArrayBuffer(64));
    assert.equal(written, mode === 'tooLarge' ? 0 : 16);
    assert.ok(transfer.destroyed());
  }
});

test('a reply from page 17 cannot append while refresh is pending or to the refreshed list', async () => {
  const first = deferred(), older = deferred(), calls = [];
  const source = read('pages/SearchPage.ets');
  const code = methods(source, 'private async loadMore(): Promise<void> {', 'private async refreshCurrent(): Promise<void> {',
    'private applySearchResult(result: SearchResult, cacheKey: string): void {');
  const SearchState = { RESULT: 3, EMPTY: 1, ERROR: 2, LOADING: 0 };
  const Page = runInNewContext(stripTypeScriptTypes('class Page { ' + code + ' } Page;'), {
    SearchState, FooterState: { NONE: 0, LOADING: 1, FAILED: 2 }, isNetworkAvailable: () => true,
    isWorkshopLinkInput: () => false, saveWorkshopBrowseCacheSync() {}, readWorkshopBrowseCache: async () => null,
    ApiClient: { searchDirect(query, page, tags, sort) {
      calls.push([query, page, tags, sort]); return page === 17 ? older.promise : first.promise;
    } },
  });
  const page = Object.assign(new Page(), {
    isActive: true, appInBackground: false, loadingMore: false, refreshInFlight: false, isOffline: false,
    isCachedSource: false, isDirectSource: true, state: SearchState.RESULT, resultCacheKey: 'one',
    requestSequence: 8, nextCursor: '17', searchText: 'portrait', items: [{ workshopId: 'old' }],
    currentSort: () => ({ steam: 'mostrecent', backend: 'new' }), currentTags: () => ['Video'],
    currentCacheKey: () => 'one', revealItems() {}, leadingIds: () => '', showRefreshHint() {},
  });
  const old = page.loadMore();
  const refresh = page.refreshCurrent();
  await page.loadMore();
  assert.equal(calls.length, 2);
  first.resolve({ items: [{ workshopId: 'fresh' }], nextCursor: '2' });
  await refresh;
  older.resolve({ items: [{ workshopId: 'stale' }], nextCursor: '18' });
  await old;
  assert.deepEqual(page.items.map(item => item.workshopId), ['fresh']);
  assert.equal(page.nextCursor, '2');
  assert.deepEqual(calls.map(call => [call[1], call[3]]), [[17, 'mostrecent'], [1, 'mostrecent']]);
});

test('returning to the foreground invalidates a delayed background stop already in the proxy queue', async () => {
  const script = read('services/proxy/ProxyLifecycleService.ets')
    .replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport\s+/g, '');
  const store = new Map([['appInBackground', true], ['proxyEnabled', true]]);
  const events = [];
  let timer;
  const service = runInNewContext(stripTypeScriptTypes(script + '\nproxyLifecycleService;'), {
    AppStorage: { get: key => store.get(key), setOrCreate: (key, value) => store.set(key, value) },
    ProxyRuntimeStatus: { Running: 'running', Failed: 'failed' },
    proxyRuntimeService: { getSnapshot: () => ({ status: 'running' }), stop: async () => { events.push('stop'); } },
    setTimeout: next => { timer = next; return 1; }, clearTimeout() {},
  });
  const blocked = deferred();
  service.lifecycleQueue = blocked.promise;
  service.scheduleBackgroundStop();
  timer();
  store.set('appInBackground', false);
  const resume = service.restoreOnForeground();
  blocked.resolve();
  await resume;
  assert.deepEqual(events, []);
});

test('the Steam bridge refuses an authenticated but different account before emitting IDs', async () => {
  const code = methods(read('components/SteamLibraryBridge.ets'), 'private extractIdsFromPage(operationSequence: number): void {');
  const klass = runInNewContext(stripTypeScriptTypes('class Bridge { ' + code + ' } Bridge;'), {
    EXTRACT_SCRIPT: '', hilog: { info() {} }, DOMAIN: 0, TAG: '',
    MAX_LIBRARY_IDS: 100, MAX_LIBRARY_PAGES: 1,
    readLibraryWindowPage: (_existing, ids) => ({ids, followingPage:false, continuation:null, error:''}),
  });
  const messages = [], bulk = [];
  const bridge = Object.assign(new klass(), {
    expectedSteamId: '76561197960265728', collectedIds: [], pageNumber: 1,
    isCurrentOperation: () => true, isCurrentTargetPage: () => true, notifyProgress() {},
    finishError: message => messages.push(message), onIdsExtracted: (ids, ownId) => bulk.push([ids, ownId]),
  });
  bridge.runPageScript = async () => JSON.stringify({ steamId: '76561197960265729', url: 'official', ids: ['21'] });
  bridge.extractIdsFromPage(1);
  await delay();
  assert.equal(messages.length, 1);
  assert.equal(bulk.length, 0);
  bridge.runPageScript = async () => JSON.stringify({ steamId: bridge.expectedSteamId, url: 'official', ids: ['22'] });
  bridge.extractIdsFromPage(1);
  await delay();
  assert.equal(bulk.length, 1);
  assert.equal(bulk[0][0][0], '22');
  assert.equal(bulk[0][1], bridge.expectedSteamId);
});

test('diagnostics whitelist fields and ignore an older conversion or untrusted request ID', () => {
  const source = read('services/DiagnosticsService.ets')
    .replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport\s+/g, '');
  const log = [];
  const api = runInNewContext(stripTypeScriptTypes(source + '\n({trackBackendResponse, beginMediaDiagnostics, ' +
    'updateMediaDiagnostics, recordMediaHandoff, currentDiagnosticsText});'), {
    bundleManager: { BundleFlag: { GET_BUNDLE_INFO_DEFAULT: 0 }, getBundleInfoForSelfSync: () => ({ versionName: '1.0.2' }) },
    APP_RELEASE_VERSION: '1.0.2', hilog: { info: (...args) => log.push(args) },
  });
  api.trackBackendResponse('https://private.host/A?token=secret', false);
  const first = api.beginMediaDiagnostics(1920, 1080, 30);
  const second = api.beginMediaDiagnostics(3840, 2160, 60);
  api.updateMediaDiagnostics(first, 'ready', 10, 10, 3);
  api.updateMediaDiagnostics(second, 'ready', 1440, 810, 30, true);
  api.recordMediaHandoff(second, 'galleryOpened');
  assert.ok(!JSON.stringify(log).includes('private.host'));
  const output = api.currentDiagnosticsText();
  assert.ok(!output.includes('secret'));
  const report = JSON.parse(output);
  assert.equal(report.requestId, '');
  assert.equal(report.appVersion, '1.0.2');
  assert.deepEqual(report.media, {
    sourceWidth: 3840, sourceHeight: 2160, sourceFps: 60,
    outputWidth: 1440, outputHeight: 810, outputFps: 30, stage: 'ready', hdrToSdr: true, handoff: 'galleryOpened',
  });
  api.trackBackendResponse('a98f76dc5b10', true);
  assert.equal(JSON.parse(api.currentDiagnosticsText()).requestId, 'a98f76dc5b10');
});

test('an unconfirmed empty Steam library page never overwrites the last confirmed library', async () => {
  const code = methods(read('components/SteamLibraryBridge.ets'), 'private extractIdsFromPage(operationSequence: number): void {');
  const Bridge = runInNewContext(stripTypeScriptTypes('class Bridge {' + code + '} Bridge'), {
    EXTRACT_SCRIPT: '', hilog: {info() {}}, DOMAIN: 0, TAG: '', MAX_LIBRARY_IDS: 200, MAX_LIBRARY_PAGES: 20,
    readLibraryWindowPage: ids => ({ids, followingPage:false, continuation:null, error:''}),
  });
  const errors = [], finished = [];
  const bridge = Object.assign(new Bridge(), {
    isCurrentOperation: () => true, isCurrentTargetPage: () => true, notifyProgress() {},
    expectedSteamId: '76561197960265728', extractAttempt: 5, maxExtractAttempts: 5,
    collectedIds: [], currentOp: 'favorites', pageNumber: 1, lastPageExplicitEmpty: false,
    finishError: reason => errors.push(reason), onIdsExtracted: ids => finished.push(ids),
    runPageScript: async () => JSON.stringify({steamId:'76561197960265728',url:'official',ids:[]}),
  });
  bridge.extractIdsFromPage(1);
  await delay();
  assert.equal(errors.length,1);
  assert.equal(finished.length,0);
  bridge.lastPageExplicitEmpty = true;
  bridge.extractIdsFromPage(2);
  await delay();
  assert.equal(finished.length,1);
  assert.equal(finished[0].length,0);
});


for (const [page, kind] of [['Subscriptions','subscriptions'],['Favorites','favorites']]) {
  test(page + ' later window keeps the first offline snapshot and the old list until resolution', async () => {
    const model = read('pages/' + page + 'Page.ets');
    const code = methods(model, 'private async on' + page + 'Extracted(', 'private loadCached' + page + '(');
    const completed = deferred(), writes = [];
    let reads=0, resolveCalls=0;
    const Controller=runInNewContext(stripTypeScriptTypes('class Page {' + code + '} Page;'), {
      hilog:{info(){}},DOMAIN:0,TAG:'',
      readSteamLibraryCache: async () => {reads++;return {items:[{workshopId:'1'}]};},
      saveSteamLibraryCacheSync: (...args) => writes.push(args),
      resolveLibraryItems(ids,onBatch) {resolveCalls++;onBatch([{workshopId:'201'}],1,ids.length);return completed.promise;},
    });
    const original=[{workshopId:'1'}], cursor={page:21,after:'',previousIds:['1']};
    const c=Object.assign(new Controller(),{isActive:true,isLoading:true,steamId:'fixture-owner',loadSequence:3,
      items:original,visibleItemCount:1,requestedCursor:cursor,displayedCursor:{page:1,after:'',previousIds:[]},
      continuation:cursor,laterWindow:false,clearBridgeLoadTimeout(){},clearResolveLoadTimeout(){},armResolveLoadTimeout(){},
      appendResolvedBatch(){assert.fail('partial later metadata must not replace the visible window');}});
    const extract=(ids,owner,next)=>c['on'+page+'Extracted'](ids,owner,next);
    await extract(['201'],'other',null);assert.equal(reads,0);
    await extract(['201'],'fixture-owner',null);
    assert.equal(resolveCalls,1);assert.equal(c.items,original);assert.equal(writes.length,0);
    completed.resolve([{workshopId:'201'}]);await delay();
    assert.equal(c.items[0].workshopId,'201');assert.equal(c.laterWindow,true);assert.equal(writes.length,0);
    c.isLoading=true;c.requestedCursor={page:22,after:'',previousIds:['201']};
    await extract([],'fixture-owner',null);
    assert.equal(c.items[0].workshopId,'201');assert.equal(c.isLoading,false);assert.equal(writes.length,0);
    c.isLoading=true;c.requestedCursor=cursor;
    c['loadCached'+page](3,'fixture offline',true);
    assert.equal(c.items[0].workshopId,'201');assert.equal(c.loadError,'fixture offline');assert.equal(reads,1);
  });
}
