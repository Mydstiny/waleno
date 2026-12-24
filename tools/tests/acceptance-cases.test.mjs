// 可在主机完整执行的验收用例，标题以编号开头。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody } from './ets-source.mjs';
import { loadEtsModule } from './ets-module.mjs';

const root = new URL('../../entry/src/main/ets/', import.meta.url);
const read = path => readFileSync(new URL(path, root), 'utf8');
const model = path => loadEtsModule(new URL(path, root).pathname);

function component(path, methods, globals = {}) {
  const source = read(path);
  const body = methods.map(key => {
    const text = methodBody(source, `  private ${key}(`);
    assert.ok(text, key);
    return text.replace('  private ', '  ');
  }).join('\n');
  return runInNewContext(stripTypeScriptTypes(`class Host {${body}} new Host()`), globals);
}

function capability() {
  const code = [read('model/MotionCapability.ets'),
    read('services/MotionCapabilityService.ets').replace(/import\s*\{[^}]+\}\s*from[^;]+;/g, ''),
    '({ loadMotionCapability, runAutoMotionDetection, recordManualMotionResult, recordMotionObservation, motionCapabilitySnapshot, setMotionCapabilityForced, pendingMotionOnboarding })']
    .join('\n').replace(/^export /gm, '');
  const values = new Map(), device = { productModel: 'fixture', deviceType: 'phone', displayVersion: 'v1' };
  const state = { failWrite: false, writes: 0, camera: null };
  const disk = { putSync: (k, v) => { values.set(k, v); }, getSync: (k, v) => values.has(k) ? values.get(k) : v,
    flushSync() { state.writes++; if (state.failWrite) throw new Error('disk'); } };
  const api = runInNewContext(stripTypeScriptTypes(code), { preferences: { getPreferencesSync: () => disk }, deviceInfo: device,
    AppStorage: { setOrCreate() {} }, hilog: { info() {}, warn() {} },
    APP_RELEASE_VERSION: 'test' });
  api.loadMotionCapability({});
  return { api, values, device, state };
}

test('U01-4 forcing long motion only allows trying it and turns off cleanly', async () => {
  const { api } = capability();
  await api.runAutoMotionDetection({}, 'supported');
  api.setMotionCapabilityForced(true);
  api.loadMotionCapability({});
  let access = api.motionCapabilitySnapshot().access;
  assert.deepEqual([access.advancedMotion, access.supported], [true, false]);
  assert.equal(api.motionCapabilitySnapshot().observations.desktop, 'unknown');
  api.setMotionCapabilityForced(false);
  api.loadMotionCapability({});
  access = api.motionCapabilitySnapshot().access;
  assert.deepEqual([access.advancedMotion, access.forced], [false, false]);
});

test('U02-3 an old "it moved" record is not read as repeating, and "not sure" writes nothing', async () => {
  const { api, values, state } = capability();
  await api.recordManualMotionResult({}, true, 'lockScreen', 1, true);
  const key = [...values.keys()].find(name => String(values.get(name)).includes('lockRepeated'));
  const old = JSON.parse(values.get(key));
  delete old.lockRepeated;
  delete old.lockTrigger;
  values.set(key, JSON.stringify(old));
  api.loadMotionCapability({});
  const seen = api.motionCapabilitySnapshot().observations;
  assert.deepEqual([seen.lockScreen, seen.lockRepeated, seen.lockTrigger], ['passed', false, 0]);
  const writes = state.writes;
  // “没看清”只关闭面板。
  assert.match(read('components/MotionCapabilityPanel.ets'), /没看清，保留上次结果'\)\)[\s\S]{0,80}\.onClick\(\(\): void => \{ this\.onDone\(\); \}\)/);
  assert.equal(state.writes, writes);
});

test('U02-4 repeated confirmation records once; a failed write restores the previous result', async () => {
  const reply = Promise.withResolvers();
  let calls = 0;
  const panel = component('components/MotionCapabilityPanel.ets', ['async confirm'], { getContext: () => ({}),
    recordManualMotionResult: () => { calls++; return reply.promise; }, recordMotionObservation() {} });
  Object.assign(panel, { confirming: false, result: '', targetIndex: 2, triggerIndex: 0, active: true, tr: text => text });
  const first = panel.confirm(true);
  await panel.confirm(false);
  // 离开页面后迟到的结果不再写界面。
  panel.active = false;
  reply.resolve({ observations: { lockScreen: 'unknown', desktop: 'passed' } });
  await first;
  assert.equal(calls, 1);
  assert.equal(panel.result, '');

  const { api, state } = capability();
  await api.recordManualMotionResult({}, false, 'desktop', 1, false);
  state.failWrite = true;
  await assert.rejects(api.recordManualMotionResult({}, true, 'desktop', 2, true));
  assert.equal(api.motionCapabilitySnapshot().observations.desktop, 'failed');
});

test('U05-2 a page that arrives after a refresh is dropped without leftovers', async () => {
  const page = Promise.withResolvers(), fresh = Promise.withResolvers(), writes = [];
  const host = component('pages/SearchPage.ets', ['async loadMore', 'async refreshCurrent', 'applySearchResult'], {
    SearchState: { RESULT: 2, LOADING: 1 }, FooterState: { NONE: 0, LOADING: 1, FAILED: 2 },
    ApiClient: { searchDirect: (_q, index) => index === 1 ? fresh.promise : page.promise },
    isNetworkAvailable: () => true, isWorkshopLinkInput: () => false, saveWorkshopBrowseCacheSync: key => writes.push(key),
    readWorkshopBrowseCache: async () => null, hilog: { warn() {} }, DOMAIN: 0, TAG: '',
  });
  Object.assign(host, { isActive: true, state: 2, searchText: 'A', filter: 'all', nextCursor: '2', isDirectSource: true,
    resultCacheKey: 'A|all', requestSequence: 4, items: [{ workshopId: '1' }], currentSort: () => ({ steam: '', label: '' }),
    currentTags: () => [], currentCacheKey() { return `${this.searchText}|${this.filter}`; }, revealItems() {},
    leadingIds: () => '', showRefreshHint() {} });
  const more = host.loadMore();
  assert.equal(host.footerState, 1);
  host.filter = 'video';
  const refresh = host.refreshCurrent();
  assert.deepEqual([host.loadingMore, host.footerState], [false, 0]);
  fresh.resolve({ items: [{ workshopId: '9' }], nextCursor: '2' });
  await refresh;
  page.resolve({ items: [{ workshopId: '1' }, { workshopId: '2' }], nextCursor: '3' });
  await more;
  assert.deepEqual(Array.from(host.items, item => item.workshopId), ['9']);
  assert.deepEqual([host.nextCursor, host.footerState, host.loadingMore], ['2', 0, false]);
  assert.deepEqual(writes, ['A|video']);
});

test('U07-1 U07-2 imported files never count towards the cache limit', () => {
  const MiB = 1024 ** 2;
  const source = { LOCAL_IMPORT: 'local', PUBLIC_PREVIEW: 'preview' };
  const host = component('pages/MyWallpapersPage.ets', ['quotaUsedBytes', 'totalBytes', 'isStorageOverLimit'], { WallpaperResourceSource: source });
  Object.assign(host, { limitBytes: 100 * MiB, items: [
    { resourceSource: 'local', fileSizeBytes: 300 * MiB }, { resourceSource: 'preview', fileSizeBytes: 50 * MiB }] });
  assert.deepEqual([host.totalBytes() / MiB, host.quotaUsedBytes() / MiB, host.isStorageOverLimit()], [350, 50, false]);
  host.items = host.items.slice(0, 1);
  for (const limit of [100, 20]) {
    host.limitBytes = limit * MiB;
    assert.deepEqual([host.quotaUsedBytes(), host.totalBytes() / MiB, host.isStorageOverLimit()], [0, 300, false]);
  }
});

test('U15-2 equal names and sizes keep one stable order through repeated sorting', () => {
  const kinds = { All: 0, Image: 1, Animated: 2, Pending: 5 };
  const host = component('pages/MyWallpapersPage.ets', ['visibleItems', 'matchesTypeFilter'], { LocalTypeFilter: kinds,
    LocalSortMode: { Recent: 0, Name: 1, Size: 2 } });
  const items = [3, 1, 2].map(id => ({ id, fileName: 'same.jpg', tags: '', fileSizeBytes: 5, lastAccessedAt: 1, importedAt: 1 }));
  Object.assign(host, { items, searchText: '', typeFilter: 0, sortMode: 1, selectedIds: [2] });
  const order = mode => { host.sortMode = mode; return Array.from(host.visibleItems(), item => item.id).join(); };
  const first = [order(1), order(2), order(0)];
  assert.deepEqual([order(1), order(2), order(0)], first);
  assert.equal(order(1), '1,2,3');
  assert.deepEqual([...host.selectedIds], [2]);
});

test('U15-3 batch delete says how many selected items are filtered out and reports failures exactly', async () => {
  const deleted = [], notices = [];
  const host = component('pages/MyWallpapersPage.ets', ['batchDeleteMessage', 'async deleteSelectedItems'], {
    deleteWallpaper: async id => { if (id === 2) return false; if (id === 3) throw new Error('busy'); deleted.push(id); return true; },
    hilog: { warn() {} }, DOMAIN: 0, TAG: '' });
  Object.assign(host, { visibleItems: () => [{ id: 1 }], deleteIds: [1, 2, 3, 4], operationSequence: 0,
    isCurrentOperation(sequence) { return sequence === this.operationSequence; }, cancelSelection() {}, loadItems() {},
    openNotice: (_title, text) => notices.push(text) });
  assert.match(host.batchDeleteMessage(), /选中的 4 张壁纸吗？其中 3 张不在当前筛选结果中/);
  await host.deleteSelectedItems();
  assert.deepEqual(deleted, [1, 4]);
  assert.deepEqual(notices, ['2 张壁纸未能删除，请稍后重试']);
  host.deleteIds = [1];
  assert.doesNotMatch(host.batchDeleteMessage(), /不在当前筛选/);
});

test('U17-1 the compatibility tier always plans 60 frames for 2, 5, 10 and 30 seconds', async () => {
  const { planMotionTimeline } = await model('model/MotionTimeline.ets');
  for (const [seconds, fps] of [[2, 30], [5, 12], [10, 6], [30, 2]]) {
    const plan = planMotionTimeline({ sourceDurationMs: 60000, mode: 'duration', repeatCount: 1,
      totalDurationMs: seconds * 1000, seam: 'cut', transitionMs: 0 });
    assert.deepEqual([plan.frameCount, plan.fps, plan.durationMs], [60, fps, seconds * 1000]);
  }
});

function diagnostics() {
  const code = read('services/DiagnosticsService.ets').replace(/import\s*\{[^}]+\}\s*from[^;]+;/g, '').replace(/^export /gm, '');
  const logs = [];
  const api = runInNewContext(stripTypeScriptTypes(code) + '\n({ beginMediaDiagnostics, updateMediaDiagnostics, recordMediaHandoff, mediaFailureStage, trackBackendResponse, trackApiError, trackApiRequest, sanitizedLog, currentDiagnosticsText })',
    { hilog: { info: (...args) => logs.push(args.join(' ')) }, APP_RELEASE_VERSION: '1.0.4',
      bundleManager: { BundleFlag: {}, getBundleInfoForSelfSync: () => ({ versionName: '1.0.4' }) } });
  return { ...api, logs, media: () => JSON.parse(api.currentDiagnosticsText()).media };
}

test('U29-1 each outcome keeps its own failure stage and unverified targets stay unknown', () => {
  const d = diagnostics();
  let run = d.beginMediaDiagnostics(1080, 1920, 30);
  d.updateMediaDiagnostics(run, 'ready', 1080, 1920, 30);
  assert.deepEqual([d.media().stage, d.media().handoff, d.media().recognition], ['ready', 'pending', undefined]);
  d.recordMediaHandoff(run, 'saveFailed');
  assert.equal(d.media().handoff, 'saveFailed');
  run = d.beginMediaDiagnostics(1080, 1920, 30);
  d.updateMediaDiagnostics(run, 'ready');
  d.recordMediaHandoff(run, 'saved', 'nonsense', 0);
  d.recordMediaHandoff(run, 'galleryOpenFailed');
  assert.deepEqual([d.media().handoff, d.media().recognition, d.media().destination], ['galleryOpenFailed', 'unknown', 'home']);
  // 旧任务迟到的结果不能改写新任务。
  d.beginMediaDiagnostics(720, 1280, 30);
  d.recordMediaHandoff(run, 'saved');
  assert.deepEqual([d.media().stage, d.media().handoff], ['encoding', 'pending']);
});

test('U29-2 synthetic private markers never reach logs or the report', () => {
  const d = diagnostics(), marker = 'PRIVATE_MARKER';
  const inputs = [`${marker} query`, `/data/storage/${marker}.mp4`, `http://192.168.1.9/${marker}`, `steamLoginSecure=${marker}`];
  for (const text of inputs) {
    d.sanitizedLog(text);
    d.trackApiError(text);
    d.trackApiRequest(text);
    d.trackBackendResponse(text, false);
    const run = d.beginMediaDiagnostics(1, 1, 1);
    d.updateMediaDiagnostics(run, d.mediaFailureStage(text));
    d.recordMediaHandoff(run, 'saved', text, 2);
  }
  const output = d.logs.join('\n') + d.currentDiagnosticsText();
  assert.equal(output.split(marker).length - 1, 0);
  assert.doesNotMatch(output, /192\.168|\/data\/storage|steamLogin/);
  assert.equal(JSON.parse(d.currentDiagnosticsText()).errorCount, inputs.length * 2);
});
