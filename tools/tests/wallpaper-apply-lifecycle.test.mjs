import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const serviceSource = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url), 'utf8',
);
const cropSource = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperCropService.ets', import.meta.url), 'utf8',
);
const exifSource = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperExifService.ets', import.meta.url), 'utf8',
);
const pageSource = readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets', import.meta.url), 'utf8',
);
const probePageSource = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperProbePage.ets', import.meta.url), 'utf8',
);
// Execute the production service. Only system APIs/filesystem are replaced;
// this proves request ordering and result state, not device wallpaper support.
const serviceExecutable = stripTypeScriptTypes(
  serviceSource
    .replace(/const WALLPAPER_CALLBACK_TIMEOUT_MS: number = 5000;/,
      'const WALLPAPER_CALLBACK_TIMEOUT_MS: number = 5;')
    .replace(/^import[^\n]*;\r?\n/gm, '').replace(/\bexport\s+/g, '')
    .replace(/enum WallpaperApplyTarget \{([\s\S]*?)\n\}/,
      (_match, members) => `const WallpaperApplyTarget = {${members.replace(/(\b[A-Z_]+)\s*=/g, '$1:')}};`)
    + '\n({ applyLocalWallpaper, WallpaperApplyTarget, probeWallpaperWritePermission });',
);
const cropExecutable = stripTypeScriptTypes(
  cropSource.replace(/\bexport\s+/g, '') + '\n({ calculateWallpaperCrop });',
);
const cropApi = runInNewContext(cropExecutable, {});
const exifExecutable = stripTypeScriptTypes(
  exifSource.replace(/^import[^\n]*;\r?\n/gm, '').replace(/\bexport\s+/g, '') +
    '\n({mapOrientedRectToSource, normalizeExifOrientation, orientedImageSize, sourceDecodeSize});',
);
const exifApi = runInNewContext(exifExecutable, {});

function pageMethod(name) {
  const match = pageSource.match(new RegExp(
    `^  (?:private )?${name}\\([^\\n]*\\)[^\\n]*\\{[\\s\\S]*?^  \\}`, 'm',
  ));
  assert.ok(match, `production page method ${name} is present`);
  return match[0];
}

// ArkUI builders/decorators cannot run in Node. Extract actual controller
// methods without duplicating their implementation in the harness.
const pageExecutable = stripTypeScriptTypes(`class PreviewHarness {
${[
  'applyToSystem', 'discardPreparedWallpaper', 'onWallpaperSheetVisibilityChange', 'finishWallpaperSheet', 'savePreparedWallpaper', 'onAppBackgroundChange', 'openNotice',
  'wallpaperTargetLabel', 'aboutToDisappear', 'onVideoPrepared',
].map(pageMethod).join('\n')}
}\nnew PreviewHarness();`);
const TARGET = { SYSTEM: 'system', LOCKSCREEN: 'lockscreen', BOTH: 'both' };
const FILE = '/app/files/wallpapers/test.png';

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => { resolve = done; reject = fail; });
  return { promise, resolve, reject };
}

const settle = () => new Promise(setImmediate);

function createService(options = {}) {
  const calls = [];
  const releasedSources = [];
  const decodedOptions = [];
  const transforms = [];
  const orientation = options.orientation ?? '1';
  const api = runInNewContext(serviceExecutable, {
    calculateWallpaperCrop: cropApi.calculateWallpaperCrop,
    mapOrientedRectToSource: exifApi.mapOrientedRectToSource,
    normalizeExifOrientation: exifApi.normalizeExifOrientation,
    orientedImageSize: exifApi.orientedImageSize,
    sourceDecodeSize: exifApi.sourceDecodeSize,
    wallpaper: {
      WallpaperType: { WALLPAPER_SYSTEM: 0, WALLPAPER_LOCKSCREEN: 1 },
      setWallpaper: (path, target) => {
        const result = deferred();
        calls.push({ path, target, result });
        return result.promise;
      },
      getMinWidth: () => Promise.resolve(1080),
      getMinHeight: () => Promise.resolve(1920),
      isChangePermitted: () => {},
      isOperationAllowed: () => {},
    },
    image: {
      CropAndScaleStrategy: { CROP_FIRST: 2 },
      PropertyKey: { ORIENTATION: 'Orientation' },
      createImageSource: (path) => {
        const source = {
          path,
      getImageInfo: () => Promise.resolve({ size: { width: 1920, height: 1080 } }),
          getImageProperty: () => Promise.resolve(orientation),
          createPixelMap: (decodeOptions) => {
            decodedOptions.push(decodeOptions);
            return Promise.resolve({
              flip: (horizontal, vertical) => {
                transforms.push({ type: 'flip', horizontal, vertical });
                return Promise.resolve();
              },
              rotate: (angle) => {
                transforms.push({ type: 'rotate', angle });
                return Promise.resolve();
              },
              release: () => Promise.resolve(),
            });
          },
          release: () => {
            releasedSources.push(path);
            return Promise.resolve();
          },
        };
        return source;
      },
    },
    fileIo: { statSync: () => ({ size: 4096 }) },
    getAppContext: () => ({ filesDir: '/app/files' }),
    hilog: { info: () => {}, warn: () => {}, error: () => {} },
    setTimeout,
    clearTimeout,
  });
  return { api, calls, releasedSources, decodedOptions, transforms };
}

function createPage() {
  const requests = [];
  const saves = [];
  const removed = [];
  let starts = 0;
  let pauses = 0;
  const page = runInNewContext(pageExecutable, {
    WallpaperApplyTarget: TARGET,
    setTimeout, WALLPAPER_SHEET_CLOSE_FALLBACK_MS: 360,
    prepareStaticWallpaper: (context, path, options, isCancelled) => {
      const result = deferred();
      requests.push({ path, options: structuredClone(options), isCancelled, result });
      return result.promise;
    },
    probeWallpaperWritePermission: () => Promise.resolve({
      restricted: false, errorCode: 0, errorMessage: '',
    }),
    getContext: () => ({}), getAppContext: () => ({}),
    removePreparedWallpaper: (_ctx,path) => removed.push(path),
    saveMediaFile: (...args) => {const result=deferred();saves.push({args,result});return result.promise;},
    restoreThemedChrome: () => Promise.resolve(),
  });
  Object.assign(page, {
    isActive: true, appInBackground: false, isApplying: false, isExportingMedia:false,
    showWallpaperSaveSheet:false,wallpaperSheetPresented:false,preparedWallpaperPath:'',preparedWallpaperTitle:'',
    displayTitle:()=> 'Owned image',stageWidth:900,stageHeight:1600,cropFocusX:0.5,cropFocusY:0.5,
    operationSequence: 0, chromeSequence: 0, pendingNotice: false,
    showNoticeSheet: false, noticeTitle: '提示', noticeMessage: '',
    filePath: FILE, isStaticSupported: true, wallpaperTarget: TARGET.SYSTEM,
    isVideo: false, isVideoReady: false, isVideoPlaying: false,
    videoWasPlayingBeforeBackground: false, mediaError: '', imageScale: 1,
    videoController: {
      start: () => { starts++; },
      pause: () => { pauses++; },
      stop: () => {},
    },
  });
  return { page, requests, saves, removed, starts: () => starts, pauses: () => pauses };
}

function background(page, value) {
  page.appInBackground = value;
  page.onAppBackgroundChange();
}

test('wallpaper service rejects cross-route overlap until the original request settles', async () => {
  const { api, calls } = createService();
  const first = api.applyLocalWallpaper(FILE, TARGET.SYSTEM);
  await settle();
  const duplicate = await api.applyLocalWallpaper(FILE, TARGET.LOCKSCREEN);
  assert.equal(duplicate.ok, false);
  assert.match(duplicate.errorMessage, /仍在处理中/);
  assert.equal(calls.length, 1);
  calls[0].result.resolve();
  assert.deepEqual(Array.from((await first).appliedTargets), [TARGET.SYSTEM]);
  const next = api.applyLocalWallpaper(FILE, TARGET.LOCKSCREEN);
  await settle();
  assert.equal(calls.length, 2);
  calls[1].result.resolve();
  assert.equal((await next).ok, true);
});

test('wallpaper service releases its in-flight guard after a system rejection', async () => {
  const { api, calls } = createService();
  const first = api.applyLocalWallpaper(FILE);
  await settle();
  calls[0].result.reject({ code: 201, message: 'Permission denied' });
  const failed = await first;
  assert.equal(failed.errorCode, 201);
  assert.deepEqual(Array.from(failed.appliedTargets), []);
  const retry = api.applyLocalWallpaper(FILE);
  await settle();
  assert.equal(calls.length, 2);
  calls[1].result.resolve();
  assert.equal((await retry).ok, true);
});

test('permission probe converges when a system callback never returns', async () => {
  const { api } = createService();
  const startedAt = Date.now();
  const result = await api.probeWallpaperWritePermission();
  assert.equal(result.restricted, false);
  assert.ok(Date.now() - startedAt < 1000);
});

test('dual-target apply stops before lockscreen when the desktop request fails', async () => {
  const { api, calls } = createService();
  const pending = api.applyLocalWallpaper(FILE, TARGET.BOTH);
  await settle();
  assert.equal(calls[0].target, 0);
  calls[0].result.reject({ code: 202, message: 'Not a system application' });
  const result = await pending;
  assert.equal(result.ok, false);
  assert.equal(result.errorCode, 202);
  assert.deepEqual(Array.from(result.appliedTargets), []);
  assert.equal(calls.length, 1);
});

test('dual-target apply preserves desktop acceptance when lockscreen is rejected', async () => {
  const { api, calls } = createService();
  const pending = api.applyLocalWallpaper(FILE, TARGET.BOTH);
  await settle();
  calls[0].result.resolve();
  await settle();
  assert.equal(calls.length, 2);
  assert.equal(calls[1].target, 1);
  calls[1].result.reject({ code: 201, message: 'Permission denied' });
  const result = await pending;
  assert.equal(result.ok, false);
  assert.equal(result.errorCode, 201);
  assert.deepEqual(Array.from(result.appliedTargets), [TARGET.SYSTEM]);
});

test('dual-target apply records both accepted targets only after both resolve', async () => {
  const { api, calls } = createService();
  const pending = api.applyLocalWallpaper(FILE, TARGET.BOTH);
  await settle();
  calls[0].result.resolve();
  await settle();
  const overlap = await api.applyLocalWallpaper(FILE);
  assert.equal(overlap.ok, false);
  assert.equal(calls.length, 2);
  calls[1].result.resolve();
  const result = await pending;
  assert.equal(result.ok, true);
  assert.deepEqual(Array.from(result.appliedTargets), [TARGET.SYSTEM, TARGET.LOCKSCREEN]);
});

test('wallpaper service normalizes the validated path and rejects unsupported sources', async () => {
  const { api, calls } = createService();
  for (const path of ['file://' + FILE, '/other/test.png', FILE + '/../test.png',
    '/app/files/other.png', '/app/files/test.mp4']) {
    assert.equal((await api.applyLocalWallpaper(path)).ok, false);
  }
  assert.equal(calls.length, 0);
  const pending = api.applyLocalWallpaper(` ${FILE} `);
  await settle();
  assert.equal(typeof calls[0].path, 'object');
  calls[0].result.resolve();
  await pending;
});

test('wallpaper service decodes GIF/WebP through ImageKit and releases native sources', async () => {
  const { api, calls, releasedSources } = createService();
  const path = '/app/files/wallpapers/animated.webp';
  const pending = api.applyLocalWallpaper(path, TARGET.SYSTEM);
  await settle();
  assert.equal(calls.length, 1);
  assert.equal(typeof calls[0].path, 'object');
  calls[0].result.resolve();
  const result = await pending;
  assert.equal(result.ok, true);
  assert.deepEqual(Array.from(result.appliedTargets), [TARGET.SYSTEM]);
  assert.deepEqual(Array.from(releasedSources), [path]);
});

test('wallpaper service applies EXIF quarter-turn orientation to the decoded target', async () => {
  const { api, calls, decodedOptions, transforms } = createService({ orientation: '6' });
  const pending = api.applyLocalWallpaper(FILE, TARGET.SYSTEM);
  await settle();
  assert.equal(decodedOptions.length, 1);
  assert.equal(decodedOptions[0].desiredSize.width, 1920);
  assert.equal(decodedOptions[0].desiredSize.height, 1080);
  assert.equal(decodedOptions[0].desiredRegion.size.width, 1920);
  assert.equal(decodedOptions[0].desiredRegion.size.height, 1080);
  assert.deepEqual(JSON.parse(JSON.stringify(transforms)), [{ type: 'rotate', angle: 90 }]);
  assert.equal(calls.length, 1);
  calls[0].result.resolve();
  const result = await pending;
  assert.equal(result.ok, true);
});

test('preparing wallpaper snapshots composition and never calls the system setter', async () => {
  const h=createPage();h.page.cropFocusX=0.8;h.page.imageScale=2;
  h.page.applyToSystem();h.page.applyToSystem();
  assert.equal(h.requests.length,1);assert.equal(h.saves.length,0);
  assert.deepEqual(h.requests[0].options,{viewportWidth:900,viewportHeight:1600,focusX:0.8,focusY:0.5,zoom:2});
  h.requests[0].result.resolve({ok:true,path:'/cache/ready.png'});await settle();
  assert.equal(h.page.showWallpaperSaveSheet,true);assert.equal(h.page.preparedWallpaperPath,'/cache/ready.png');
  assert.equal(h.page.showNoticeSheet,false);assert.equal(h.saves.length,0);
  h.page.applyToSystem();assert.equal(h.requests.length,1,'open or closing save sheets block a replacement');
});

test('closed save sheet releases the preparation even when onDisappear never fires', async () => {
  const h=createPage();h.page.applyToSystem();
  h.requests[0].result.resolve({ok:true,path:'/cache/ready.png'});await settle();
  h.page.showWallpaperSaveSheet=false;h.page.onWallpaperSheetVisibilityChange();
  h.page.applyToSystem();assert.equal(h.requests.length,1,'still closing');
  await new Promise((done)=>setTimeout(done,400));
  assert.equal(h.page.wallpaperSheetPresented,false);assert.equal(h.page.preparedWallpaperPath,'');
  h.page.applyToSystem();assert.equal(h.requests.length,2);
});

test('deprecated permission results do not block image preparation and Gallery handoff',()=>{
  const h=createPage();h.page.isCapabilityChecking=true;h.page.capabilityRestricted=true;
  h.page.applyToSystem();assert.equal(h.requests.length,1);assert.equal(h.saves.length,0);
});

test('background cancels preparation and cleans a late ready image without opening a sheet',async()=>{
  const h=createPage();h.page.applyToSystem();background(h.page,true);
  assert.equal(h.requests[0].isCancelled(),true);assert.equal(h.page.isApplying,false);
  h.requests[0].result.resolve({ok:true,path:'/cache/late.png'});await settle();background(h.page,false);
  assert.equal(h.page.showWallpaperSaveSheet,false);assert.deepEqual(h.removed,['/cache/late.png']);
});

test('save starts immediately, retains its cache until completion, and reports only the saved asset',async()=>{
  const h=createPage();h.page.showWallpaperSaveSheet=true;h.page.preparedWallpaperPath='/cache/ready.png';
  h.page.savePreparedWallpaper();h.page.savePreparedWallpaper();
  assert.equal(h.saves.length,1);assert.equal(h.saves[0].args[1],'/cache/ready.png');assert.equal(h.saves[0].args[3],false);
  h.page.discardPreparedWallpaper();assert.equal(h.removed.length,0,'sheet closing cannot unlink a pending save');
  background(h.page,true);h.saves[0].result.resolve({ok:true,uri:'file://media/Photo/42/ready.png'});await settle();
  assert.equal(h.page.isExportingMedia,false);assert.equal(h.page.noticeGalleryUri,'file://media/Photo/42/ready.png');
  assert.equal(h.page.noticeGalleryMime,'image/png');assert.equal(h.page.noticeTitle,'壁纸图片已保存');
  assert.doesNotMatch(h.page.noticeMessage,/系统已接受|已设置成功/);assert.match(h.page.noticeMessage,/图库/);
  assert.deepEqual(h.removed,['/cache/ready.png']);
});

test('failed or malformed save receipts cannot produce an open-image action',async()=>{
  for(const receipt of [{ok:false,errorCode:201},{ok:true,uri:'file:///other/unknown.png'}]){
    const h=createPage();h.page.showWallpaperSaveSheet=true;h.page.preparedWallpaperPath='/cache/ready.png';
    h.page.savePreparedWallpaper();h.saves[0].result.resolve(receipt);await settle();
    assert.equal(h.page.noticeGalleryUri,'');assert.equal(h.page.isExportingMedia,false);
    assert.equal(h.removed.length,1);
  }
});

test('departure discards late preparation and save completion while still cleaning its output',async()=>{
  for(const mode of ['prepare','save']){
    const h=createPage();
    if(mode==='prepare')h.page.applyToSystem();
    else {h.page.showWallpaperSaveSheet=true;h.page.preparedWallpaperPath='/cache/ready.png';h.page.savePreparedWallpaper();}
    h.page.aboutToDisappear();
    if(mode==='prepare')h.requests[0].result.resolve({ok:true,path:'/cache/ready.png'});
    else h.saves[0].result.resolve({ok:true,uri:'file://media/Photo/42/ready.png'});
    await settle();assert.equal(h.page.showNoticeSheet,false);assert.equal(h.page.showWallpaperSaveSheet,false);
    assert.deepEqual(h.removed,['/cache/ready.png']);
  }
});

test('late video preparation pauses in background and resumes only while the page is active', () => {
  const { page, starts, pauses } = createPage();
  page.isVideo = true;
  background(page, true);
  page.onVideoPrepared();
  assert.equal(page.isVideoReady, true);
  assert.equal(starts(), 0);
  assert.ok(pauses() > 0);
  background(page, false);
  assert.equal(starts(), 1);
  page.aboutToDisappear();
  page.onVideoPrepared();
  assert.equal(starts(), 1);
});

test('manually paused video stays paused across background and foreground', () => {
  const { page, starts, pauses } = createPage();
  page.isVideo = true;
  page.isVideoReady = true;
  page.isVideoPlaying = false;
  background(page, true);
  background(page, false);
  assert.equal(starts(), 0);
  assert.ok(pauses() > 0);
});

test('invalid preview media and background pages never submit system wallpaper requests', () => {
  const { page, requests } = createPage();
  page.mediaError = 'decode failed';
  page.applyToSystem();
  page.mediaError = '';
  background(page, true);
  page.applyToSystem();
  assert.equal(requests.length, 0);
});

test('diagnostic permission probing remains separate from the consumer Gallery flow',()=>{
  assert.match(serviceSource,/export async function probeWallpaperWritePermission/);
  assert.match(probePageSource,/probeWallpaperApplyCapability\(\)/);
  assert.doesNotMatch(pageSource,/applyLocalWallpaper\(|probeWallpaperWritePermission\(|系统已接受.*设置请求/);
});
