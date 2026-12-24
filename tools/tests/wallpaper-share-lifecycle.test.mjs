import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';
import { methodBody } from './ets-source.mjs';
import { loadEtsModule } from './ets-module.mjs';

const base = new URL('../../entry/src/main/ets/', import.meta.url);
const shareModel = await loadEtsModule(new URL('model/WallpaperShareManifest.ets', base).pathname);
const bridgeSource = readFileSync(new URL('services/WallpaperShareBridge.ets', base), 'utf8');
const tick = () => new Promise(resolve => setImmediate(resolve));
const deferred = () => { let resolve;const promise = new Promise(r => { resolve = r; });return { promise, resolve }; };
function fixture() {
  let active = true, ids = [1], available = true;
  const events = [], panels = [], busy = [], ready = [], errors = [], prepared = [];
  let getWindow = async () => ({ getWindowProperties: () => ({ id: 7 }) });
  let prepare = async (selected, context, cancelled) => { prepared.push({ selected, context, cancelled });return { path: '/own/cache/Wallpaper-Share.zip' }; };
  class SharedData { constructor(record) { this.record = record; } }
  class ShareController {
    constructor(data) { this.data = data;panels.push(this); }
    on(name, callback) { events.push(['panelOn',name,callback]);this.callback = callback; }
    off(name, callback) { events.push(['panelOff',name,callback]);assert.equal(callback, this.callback); }
    async show(context, options) { this.options = options; }
  }
  const application = { filesDir: '/own/files', cacheDir: '/own/cache' };
  const sandbox = vm.createContext({ ...shareModel,
    canIUse: () => available, window: { getLastWindow: () => getWindow() },
    fileUri: { getUriFromPath: path => `file://own${path}` },
    utd: { UniformDataType: { ARCHIVE: 'archive' }, getUniformDataTypeByFilenameExtension: extension => { assert.equal(extension, '.zip');return 'general.zip-archive'; } },
    systemShare: { SharedData, ShareController, SelectionMode: { SINGLE: 1 }, SharePreviewMode: { DETAIL: 2 } },
    harmonyShare: { on: (...args) => events.push(['on', ...args]), off: (...args) => events.push(['off', ...args]),
      SharableErrorCode: { NO_CONTENT_ERROR: 1, DOWNLOAD_ERROR: 2 } },
    prepareWallpaperShare: (...args) => prepare(...args),
  });
  const code = stripTypeScriptTypes(bridgeSource.replace(/^import[\s\S]*?from '[^']+';\s*/gm, '').replace(/\bexport\s+/g, ''));
  const Bridge = vm.runInContext(`${code}\nWallpaperShareBridge`, sandbox);
  const bridge = new Bridge({ getApplicationContext: () => application }, { active: () => active, selectedIds: () => ids.slice(),
    busy: value => busy.push(value), ready: value => ready.push(value), error: message => errors.push(message) });
  return { bridge, events, panels, busy, ready, errors, prepared, application,
    setActive: value => { active = value; }, setIds: value => { ids = value; },
    setAvailable: value => { available = value; }, setWindow: fn => { getWindow = fn; }, setPrepare: fn => { prepare = fn; } };
}

test('knock listener uses own window and exact callback, unregisters on leaving and disposal', async () => {
  const f = fixture();f.bridge.refresh();await tick();const on = f.events.find(e => e[0] === 'on');
  assert.equal(on[1], 'knockShare');assert.equal(on[2].windowId, 7);assert.equal(on[2].sendOnly, true);
  f.setActive(false);f.bridge.refresh();const off = f.events.find(e => e[0] === 'off');
  assert.equal(off[3], on[3]);assert.equal(f.ready.at(-1), false);
  f.setActive(true);f.bridge.refresh();await tick();f.bridge.dispose();
  assert.equal(f.events.filter(e => e[0] === 'on').length, 2);assert.equal(f.events.filter(e => e[0] === 'off').length, 2);
});

test('late window resolution and unavailable capability never register a stale listener', async () => {
  const f = fixture(), gate = deferred();f.setWindow(() => gate.promise);
  f.bridge.refresh();f.setActive(false);f.bridge.refresh();gate.resolve({ getWindowProperties: () => ({ id: 9 }) });await tick();
  assert.equal(f.events.length, 0);f.setActive(true);f.setAvailable(false);f.bridge.refresh();await tick();assert.equal(f.events.length, 0);
});

test('system panel receives one typed ZIP with Pad anchor and dismiss only releases its listener', async () => {
  const f = fixture();await f.bridge.showPanel();assert.equal(f.panels.length, 1);
  const panel = f.panels[0];assert.equal(panel.data.record.utd, shareModel.WALLPAPER_SHARE_UTD);
  assert.equal(panel.options.anchor, 'wallpaperShareAction');assert.equal(f.prepared[0].context, f.application);
  panel.callback();assert.equal(f.events.filter(e => e[0] === 'panelOff').length, 1);
  assert.equal(f.errors.length, 0);assert.deepEqual(f.busy, [true,false]);
});

test('detail share anchors the system panel to the explicit detail action', async () => {
  const f = fixture();await f.bridge.showPanel('wallpaperDetailShareAction');
  assert.equal(f.panels[0].options.anchor, 'wallpaperDetailShareAction');
});

test('selection change or background during package preparation prevents sharing stale contents', async () => {
  const f = fixture(), gate = deferred();let cancelled;
  f.setPrepare(async (_ids, _ctx, cancel) => { cancelled = cancel;return gate.promise; });
  const pending = f.bridge.showPanel();f.setIds([2]);f.bridge.refresh();assert.equal(cancelled(), true);
  gate.resolve({ path: '/own/cache/stale.zip' });await pending;assert.equal(f.panels.length, 0);assert.equal(f.errors.length, 0);
  f.setActive(false);await f.bridge.showPanel();assert.equal(f.panels.length, 0);
});

test('knock hands current selection to target and rejects concurrent or stale preparation', async () => {
  const f = fixture();f.bridge.refresh();await tick();const knock = f.events.find(e => e[0] === 'on')[3];
  const sent = [], rejected = [], target = { share: async data => sent.push(data), reject: async code => rejected.push(code) };
  knock(target);await tick();assert.equal(sent.length, 1);assert.equal(rejected.length, 0);
  const gate = deferred();f.setPrepare(() => gate.promise);knock(target);knock(target);await tick();assert.equal(rejected.at(-1), 1);
  f.setActive(false);f.bridge.refresh();gate.resolve({ path: '/own/stale.zip' });await tick();
  assert.equal(sent.length, 1);assert.equal(rejected.at(-1), 2);assert.equal(f.busy.at(-1), false);
});

const pageSource = readFileSync(new URL('pages/MyWallpapersPage.ets', base), 'utf8');
function selection() {
  const storage = new Map(), notices = [], details = [];let refreshes = 0;
  const signatures = ['private cancelPreviewPreparation(): void {', 'private onShareVisibilityChange(): void {', 'private cancelSelection(): void {',
    'private toggleSelection(item: LocalWallpaper): void {', 'private selectVisible(): void {', 'private selectedDetails(): void {'];
  const methods = signatures.map(signature => methodBody(pageSource, signature)).join('\n');
  const Page = vm.runInNewContext(stripTypeScriptTypes(`class Page { ${methods} }\nPage`), {
    SHARE_MAX_ITEMS: 20, AppStorage: { setOrCreate: (key, value) => storage.set(key, value) },
  });
  const page = Object.assign(new Page(), { isActive: true, appInBackground: false, isImporting: false, isRemoving: false,
    sharePreparing: false, selectedIds: [], selectionMode: false, tabVisible: true, items: [], preparingLocalId: 0, previewPreparationSequence: 0,
    shareBridge: { refresh: () => { refreshes++; } }, openNotice: (...args) => notices.push(args),
    visibleItems: () => page.items, openDetails: item => details.push(item) });
  return { page, storage, notices, details, refreshes: () => refreshes };
}

test('selection toggles items, preserves selection mode at zero, and clears on tab leave', () => {
  const f = selection();f.page.toggleSelection({ id: 1 });f.page.toggleSelection({ id: 2 });
  assert.equal(f.page.selectedIds.join(','), '1,2');assert.equal(f.storage.get('wallpaperSelectionActive'), true);
  f.page.toggleSelection({ id: 1 });f.page.toggleSelection({ id: 2 });assert.equal(f.page.selectedIds.length, 0);assert.equal(f.page.selectionMode, true);
  f.page.tabVisible = false;f.page.onShareVisibilityChange();assert.equal(f.page.selectionMode, false);assert.equal(f.storage.get('wallpaperSelectionActive'), false);
});

test('selection cap is atomic, select-all toggles visible rows and busy/background reject mutations', () => {
  const f = selection();f.page.items = Array.from({ length: 21 }, (_, id) => ({ id }));f.page.selectVisible();
  assert.equal(f.page.selectedIds.length, 0);assert.equal(f.notices.length, 1);
  f.page.items = f.page.items.slice(0,20);f.page.selectVisible();assert.equal(f.page.selectedIds.length, 20);
  f.page.toggleSelection({ id: 99 });assert.equal(f.page.selectedIds.length, 20);
  f.page.sharePreparing = true;f.page.toggleSelection({ id: 0 });f.page.selectVisible();assert.equal(f.page.selectedIds.length, 20);
  f.page.sharePreparing = false;f.page.selectVisible();assert.equal(f.page.selectedIds.length, 0);
  f.page.appInBackground = true;f.page.toggleSelection({ id: 1 });assert.equal(f.page.selectedIds.length, 0);
});

test('details action opens only a single current selected record', () => {
  const f = selection();f.page.items = [{ id: 1 }, { id: 2 }];f.page.selectedIds = [1];f.page.selectedDetails();
  assert.equal(f.details.length, 1);f.page.selectedIds = [1,2];f.page.selectedDetails();assert.equal(f.details.length, 1);
});

const receiverSource = readFileSync(new URL('pages/WallpaperReceivePage.ets', base), 'utf8');
function receiverFixture() {
  const disposed = [], parsed = [], storage = new Map();let inspect;
  const signatures = ['onPageShow(): void {', 'onPageHide(): void {', 'private clearReceived(): void {',
    'private onIncomingWant(): void {', 'private async readIncoming(): Promise<void> {', 'private async openLibrary(): Promise<void> {'];
  const methods = signatures.map(signature => methodBody(receiverSource, signature)).join('\n');
  const Page = vm.runInNewContext(stripTypeScriptTypes(`class Page { ${methods} }\nPage`), {
    getAppContext: () => ({}), disposeReceivedWallpaperShare: data => disposed.push(data),
    systemShare: { getSharedData: async want => { parsed.push(want);return { getRecords: () => [{ uri: 'file://owned/incoming.zip' }] }; } },
    inspectReceivedWallpaperShare: (...args) => inspect(...args), AppStorage: { setOrCreate: (k,v) => storage.set(k,v) },
  });
  const page = Object.assign(new Page(), { active: true, visible: true, generation: 0, needsRead: false, received: null,
    importing: false, preparing: false, incomingWant: {}, canImport: false, names: [], completed: false,
    ctx: () => ({ abilityInfo: { bundleName: 'own' }, startAbility: async () => {}, terminateSelf: async () => {} }) });
  inspect = async () => ({ root: 'own-job', items: [{ fileName: 'Owned.gif' }] });
  return { page, disposed, parsed, storage, setInspect: fn => { inspect = fn; } };
}

test('receiver accepts legitimate Share Kit Want without action or uri and waits for user confirmation', async () => {
  const f = receiverFixture();f.page.incomingWant = { parameters: { ownOpaqueShareData: true } };
  await f.page.readIncoming();assert.equal(f.parsed.length, 1);assert.equal(f.page.canImport, true);
  assert.equal(f.page.names.join(','), 'Owned.gif');assert.equal(f.page.completed, false);assert.equal(f.page.preparing, false);
});

test('receiver cancels hidden inspection, disposes late result and rechecks on return', async () => {
  const f = receiverFixture(), gate = deferred();f.setInspect(() => gate.promise);
  const pending = f.page.readIncoming();await tick();f.page.onPageHide();gate.resolve({ root: 'late', items: [] });await pending;
  assert.equal(f.page.canImport, false);assert.equal(f.page.preparing, false);assert.equal(f.disposed.length, 1);
  f.setInspect(async () => ({ root: 'current', items: [{ fileName: 'Returned.gif' }] }));f.page.onPageShow();await tick();
  assert.equal(f.page.canImport, true);assert.equal(f.page.names.join(','), 'Returned.gif');
});

test('receiver queues hidden new Wants and library navigation requests the existing downloads tab', async () => {
  const f = receiverFixture();f.page.visible = false;f.page.onIncomingWant();assert.equal(f.page.needsRead, true);
  assert.equal(f.parsed.length, 0);f.page.onPageShow();await tick();assert.equal(f.page.canImport, true);
  await f.page.openLibrary();assert.equal(f.storage.get('requestedMainTab'), 1);
});

test('multiple Ability foreground events cannot let retiring receiver mark active main window as background', () => {
  const values = [], main = {}, receive = {};
  const source = readFileSync(new URL('services/AbilityForegroundState.ets', base), 'utf8');
  const update = vm.runInNewContext(stripTypeScriptTypes(source.replace(/\bexport\s+/g, '')) + '\nsetAbilityForeground',
    { AppStorage: { setOrCreate: (_key, value) => values.push(value) } });
  update(main, true);update(receive, true);update(main, false);assert.equal(values.at(-1), false);
  update(main, true);update(receive, false);update(receive, false);assert.equal(values.at(-1), false);
  update(main, false);assert.equal(values.at(-1), true);
  update(main, true);update(main, false);update(receive, true);assert.equal(values.at(-1), false);
  update(receive, false);assert.equal(values.at(-1), true);
});
