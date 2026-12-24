import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';
import { methodBody } from './ets-source.mjs';
const base = new URL('../../entry/src/main/ets/', import.meta.url);
const source = name => readFileSync(new URL(name, base), 'utf8');
const tick = () => new Promise(resolve => setImmediate(resolve));
const deferred = () => { let resolve;const promise = new Promise(r => { resolve = r; });return { promise, resolve }; };
function inboxFixture() {
  const storage = new Map();
  const text = source('services/WallpaperShareInbox.ets').replace(/^import .*;\s*/gm, '').replace(/\bexport\s+/g, '');
  const inbox = vm.runInNewContext(stripTypeScriptTypes(text) + '\n({offerWallpaperShare,hasPendingWallpaperShare,takeWallpaperShare,discardWallpaperShare})',
    { AppStorage: { setOrCreate: (k,v) => storage.set(k,v) } });
  return { ...inbox, storage };
}
test('inbox replaces only unclaimed requests, releases once, and ignores stale dismissals', () => {
  const f = inboxFixture(), releases = [];
  const first = f.offerWallpaperShare({ uri: 'owned-first' }, () => releases.push(1));
  const second = f.offerWallpaperShare({ uri: 'owned-second' }, () => releases.push(2));
  assert.deepEqual(releases, [1]);f.discardWallpaperShare(first);assert.equal(f.hasPendingWallpaperShare(), true);
  const claimed = f.takeWallpaperShare();assert.equal(claimed.revision, second);assert.equal(f.hasPendingWallpaperShare(), false);
  claimed.release();claimed.release();assert.deepEqual(releases, [1,2]);
  assert.equal(f.storage.get('requestedMainTab'), 1);assert.equal(f.storage.get('wallpaperShareRequest'), second);
});
function sheetFixture() {
  const f = inboxFixture(), disposed = [], released = [], parsed = [], imported = [], busy = [];
  let inspect = async () => ({ root: 'owned-stage', items: [{ fileName: 'Owned.png' }], expandedBytes: 100 });
  let performImport = async value => { imported.push(value);return { imported: 1, failed: 0, reason: '' }; };
  const src = source('components/WallpaperReceiveSheet.ets');
  const signatures = ['private statusDisplayText(): string {','aboutToDisappear(): void {','private clearReceived(): void {','private onIncomingShare(): void {',
    'private onVisibilityChange(): void {','private async readIncoming(): Promise<void> {','private async importFiles(): Promise<void> {'];
  const methods = signatures.map(s => { const body = methodBody(src,s);assert(body,s);return body; }).join('\n');
  const Sheet = vm.runInNewContext(stripTypeScriptTypes(`class Sheet { ${methods} }\nSheet`), {
    ...f, getAppContext: () => ({}), disposeReceivedWallpaperShare: value => disposed.push(value),
    inspectReceivedWallpaperShare: (...args) => inspect(...args), importReceivedWallpaperShare: (...args) => performImport(...args),
    systemShare: { getSharedData: async want => { parsed.push(want);return { getRecords: () => [{ uri: 'file://owned/shared.wpewall' }] }; } },
  });
  const sheet = Object.assign(new Sheet(), { active: true, visible: true, appInBackground: false, generation: 0,
    received: null, preparing: false, importing: false, completed: false, canImport: false, hasNewShare: false,
    names: [], totalBytes: 0, tr: value => value, onBusyChange: value => busy.push(value) });
  return { ...f, sheet, disposed, released, parsed, imported, busy,
    offer: (want = { action: 'ohos.want.action.viewData', uri: 'file://owned/fixture.wpewall' }) =>
      f.offerWallpaperShare(want, () => released.push(want)),
    setInspect: value => { inspect = value; }, setImport: value => { performImport = value; } };
}
test('sheet copies while URI lease is alive, releases after inspection and waits for confirmation', async () => {
  const f = sheetFixture(), gate = deferred();f.setInspect(() => gate.promise);f.offer();
  const pending = f.sheet.readIncoming();assert.equal(f.released.length,0);assert.equal(f.imported.length,0);
  gate.resolve({ root:'stage', items:[{fileName:'Owned.png'}], expandedBytes:100 });await pending;
  assert.equal(f.released.length,1);assert.equal(f.sheet.canImport,true);assert.equal(f.sheet.totalBytes,100);
  await f.sheet.importFiles();assert.equal(f.imported.length,1);assert.equal(f.sheet.completed,true);
  assert.equal(f.sheet.status,'已导入 1 项 · 未导入 0 项');assert.deepEqual(f.busy,[true,false]);assert.equal(f.disposed.length,1);
});
test('sheet accepts action-less Share Kit Wants and cannot import in background', async () => {
  const f = sheetFixture();f.offer({parameters:{opaque:true}});await f.sheet.readIncoming();assert.equal(f.parsed.length,1);
  f.sheet.appInBackground=true;await f.sheet.importFiles();assert.equal(f.imported.length,0);
  f.sheet.appInBackground=false;await f.sheet.importFiles();assert.equal(f.imported.length,1);
});
test('late inspection after dismissal disposes its private copy and releases URI grant', async () => {
  const f=sheetFixture(),gate=deferred();f.setInspect(() => gate.promise);f.offer();const pending=f.sheet.readIncoming();
  f.sheet.aboutToDisappear();gate.resolve({root:'late',items:[],expandedBytes:0});await pending;
  assert.equal(f.released.length,1);assert.equal(f.disposed.length,1);assert.equal(f.sheet.canImport,false);
});
test('background during private inspection does not strand loading or lose received bytes', async () => {
  const f=sheetFixture(),gate=deferred();f.setInspect(() => gate.promise);f.offer();const pending=f.sheet.readIncoming();
  f.sheet.appInBackground=true;f.sheet.onVisibilityChange();gate.resolve({root:'stage',items:[{fileName:'Owned.png'}],expandedBytes:100});await pending;
  assert.equal(f.sheet.preparing,false);assert.equal(f.sheet.canImport,true);assert.equal(f.released.length,1);
});
test('a second share during import remains queued until the first result is acknowledged', async () => {
  const f=sheetFixture(),gate=deferred();f.offer();await f.sheet.readIncoming();f.setImport(() => gate.promise);
  const pending=f.sheet.importFiles();f.offer({action:'ohos.want.action.viewData',uri:'file://owned/second.wpewall'});
  f.sheet.onIncomingShare();assert.equal(f.hasPendingWallpaperShare(),true);assert.equal(f.sheet.hasNewShare,true);
  gate.resolve({imported:1,failed:0,reason:''});await pending;assert.equal(f.sheet.status,'已导入 1 项 · 未导入 0 项');
  assert.equal(f.hasPendingWallpaperShare(),true);await f.sheet.readIncoming();assert.equal(f.hasPendingWallpaperShare(),false);
  assert.equal(f.released.length,2);assert.equal(f.sheet.canImport,true);
});
function mainWindowFixture() {
  const f = inboxFixture(), src = source('pages/Index.ets'), tabs = [], timers = new Map();
  let timerId = 0;
  let route = { name: 'MotionWallpaperPage', index: 3 };
  const methods = ['private rootModalIdle(): boolean {', 'private canOpenRootModal(): boolean {',
    'private resumeRootModals(): void {', 'private onWallpaperShareRequest(): void {',
    'private scheduleReceiveSheetOpen(delayMs: number, routeRechecks: number): void {',
    'private closeReceiveSheet(): void {', 'private onReceiveSheetDisappear(): void {']
    .map(signature => methodBody(src, signature)).filter(Boolean).join('\n');
  const constants = (src.match(/^const RECEIVE_ROUTE_.*;$/gm) ?? []).join('\n');
  const Main = vm.runInNewContext(stripTypeScriptTypes(`${constants}\nclass Main { ${methods} }\nMain`), {
    ...f, TAB_DOWNLOADS: 1,
    setTimeout: callback => { timers.set(++timerId, callback); return timerId; },
    clearTimeout: id => timers.delete(id),
  });
  const flush = () => {
    const first = timers.entries().next().value;
    if (first !== undefined) { timers.delete(first[0]); first[1](); }
  };
  const main = Object.assign(new Main(), {
    isActive: true, mainPageVisible: false, appInBackground: false, receiveDismissing: false,
    receiveBusy: false, shareRequest: 0, showReceiveSheet: false, showSettingsPanel: false,
    settingsSheetOpenTimer: -1, steamLoginOpenTimer: -1, receiveOpenTimer: -1, receiveDismissTimer: -1, onboardingTimer: -1,
    getUIContext: () => ({ getRouter: () => ({ getState: () => route }) }),
    scheduleStartTab: i => tabs.push(i), recordVisibleOnboardingStep() {}, scheduleMotionOnboarding() {},
  });
  return {
    ...f, main, timers, tabs, flush,
    setRoute: (name, index) => { route = { name, index }; },
    offer: (release = () => {}) => { main.shareRequest = f.offerWallpaperShare({}, release); return main.shareRequest; },
  };
}

test('main window waits for the visible idle root and preserves queued receipts across dismissal', () => {
  const f = mainWindowFixture(), { main, timers, tabs, flush } = f;
  main.showSettingsPanel = true;
  f.offer();
  main.onWallpaperShareRequest();
  assert.equal(timers.size, 0, 'another modal must remain open');
  f.setRoute('Index', 1);
  main.mainPageVisible = true;
  main.onWallpaperShareRequest();
  assert.equal(timers.size, 0, 'another modal must remain open');
  main.showSettingsPanel = false;
  main.resumeRootModals();
  flush();
  assert.equal(main.showReceiveSheet, true);
  assert.deepEqual(tabs, [1]);
  main.onReceiveSheetDisappear();
  assert.equal(f.hasPendingWallpaperShare(), true, 'system-driven hide must not discard the pending source');
  flush();
  main.closeReceiveSheet();
  main.shareRequest = f.offerWallpaperShare({}, () => {});
  main.onReceiveSheetDisappear();
  flush();
  assert.equal(main.showReceiveSheet, true);
  assert.equal(main.receiveSheetRevision, main.shareRequest);
  assert.equal(f.hasPendingWallpaperShare(), true);
});
test('an editor share verifies the returned root even when ArkUI omits onPageShow', () => {
  const f = mainWindowFixture(), { main, timers, flush } = f;
  const revision = f.offer();
  main.onWallpaperShareRequest();
  main.resumeRootModals();
  assert.equal(timers.size, 1, 'only one route check is in flight');
  flush();
  assert.equal(main.showReceiveSheet, false, 'still in the editor');
  assert.equal(f.hasPendingWallpaperShare(), true);
  assert.equal(timers.size, 1, 'navigation may still be in flight');
  f.setRoute('Index', 1);
  flush();
  assert.equal(main.mainPageVisible, true);
  assert.equal(main.showReceiveSheet, true);
  assert.equal(main.receiveSheetRevision, revision);
  assert.deepEqual(f.tabs, [1]);
  assert.equal(timers.size, 0);
});

test('a stale visible flag cannot open a share over an editor, and the route checks stop', () => {
  const f = mainWindowFixture(), { main, timers, flush } = f;
  main.mainPageVisible = true;
  f.offer();
  main.onWallpaperShareRequest();
  let checks = 0;
  while (timers.size > 0 && checks < 20) {
    flush();
    checks += 1;
  }
  assert.equal(timers.size, 0);
  assert.equal(main.showReceiveSheet, false);
  assert.equal(f.hasPendingWallpaperShare(), true);
  assert.deepEqual(f.tabs, []);
  f.setRoute('Index', 1);
  main.resumeRootModals();
  flush();
  assert.equal(main.showReceiveSheet, true);
});

test('a route check in the background leaves the latest share pending until foreground', () => {
  const f = mainWindowFixture(), { main, timers, flush } = f;
  const released = [];
  f.offer(() => released.push('first'));
  main.onWallpaperShareRequest();
  const revision = f.offer(() => released.push('second'));
  main.appInBackground = true;
  f.setRoute('Index', 1);
  flush();
  assert.equal(timers.size, 0);
  assert.equal(main.showReceiveSheet, false);
  assert.equal(f.hasPendingWallpaperShare(), true);
  assert.deepEqual(released, ['first']);
  main.appInBackground = false;
  main.resumeRootModals();
  flush();
  assert.equal(main.receiveSheetRevision, revision);
  assert.equal(main.showReceiveSheet, true);
});

function gatewayFixture(startAbility) {
  const f=inboxFixture(),terminated=[],fallback=[];const src=source('entryability/WallpaperReceiveAbility.ets');
  const methods=['private enqueue(want: Want): void {','private async openLibrary(stage: window.WindowStage): Promise<void> {'].map(s=>methodBody(src,s)).join('\n');
  const Gateway=vm.runInNewContext(stripTypeScriptTypes(`class Gateway { ${methods} }\nGateway`),f);
  const gateway=Object.assign(new Gateway(),{outstanding:0,forwarded:false,revision:0,pageStorage:{},context:{
    abilityInfo:{bundleName:'owned'},startAbility,terminateSelf:async()=>terminated.push(true)}});
  return {...f,gateway,terminated,stage:{loadContent:(...args)=>fallback.push(args)},fallback};
}
test('gateway opens existing main window and keeps original URI grant until private inspection releases it', async () => {
  const starts=[],f=gatewayFixture(async want=>starts.push(want));f.gateway.enqueue({uri:'owned'});
  await f.gateway.openLibrary(f.stage);assert.equal(starts[0].abilityName,'EntryAbility');assert.equal(starts[0].parameters.wallpaperShareReceive,true);
  assert.equal(f.terminated.length,0);const request=f.takeWallpaperShare();request.release();await tick();assert.equal(f.terminated.length,1);
  request.release();assert.equal(f.terminated.length,1);
});
test('gateway still terminates after forwarding when a fast inspection releases before startAbility resolves', async () => {
  const gate=deferred(),f=gatewayFixture(()=>gate.promise);f.gateway.enqueue({});const pending=f.gateway.openLibrary(f.stage);
  f.takeWallpaperShare().release();assert.equal(f.terminated.length,0);gate.resolve();await pending;assert.equal(f.terminated.length,1);
});
test('failed main-window launch leaves a visible fallback instead of silently discarding reception', async () => {
  const f=gatewayFixture(async()=>{throw new Error('unavailable');});f.gateway.enqueue({});await f.gateway.openLibrary(f.stage);
  assert.equal(f.fallback[0][0],'pages/WallpaperReceivePage');assert.equal(f.terminated.length,0);assert.equal(f.hasPendingWallpaperShare(),false);
});

test('share result displays both counts and the failure reason', () => {
  const {sheet} = sheetFixture();
  Object.assign(sheet, { importedCount: 1, failedCount: 1, importReason: '设备剩余空间不足，请清理后重试' });
  assert.equal(sheet.statusDisplayText(), '已导入 1 项 · 未导入 1 项\n设备剩余空间不足，请清理后重试');
  sheet.importReason = '';
  assert.equal(sheet.statusDisplayText(), '已导入 1 项 · 未导入 1 项');
});
