import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source = readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets', import.meta.url));
const mediaService = readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoService.ets', import.meta.url));
const { imageGalleryMime } = runInNewContext(stripTypeScriptTypes(
  mediaService.replace(/^import .*;\n/gm, '').replace(/^export /gm, '') + ';({imageGalleryMime});'));
function method(signature) {
  const body = methodBody(source, signature);
  assert.ok(body, `production method is present: ${signature}`);
  return body;
}

// Execute the actual bottom-panel conditions, button options and callbacks.
// Only ArkUI layout containers/modifiers are removed; this does not test layout.
const imagePanel = method('private imageBottomPanel(): void {')
  .replace(/\b(?:Column|Row)\(\) \{/g, '{')
  .replace(/^\s*\.(?!enabled\b|onClick\b)[^\n]+$/gm, '');
const executable = stripTypeScriptTypes(`class PreviewHarness {
${[
  'private canOpenImageExport(): boolean {',
  'private openImageExportFormatSheet(): void {',
  'private openImageExport(format: string): void {',
  'private isAnimatedImageSource(): boolean {',
  'private exportVideoToAlbum(): void {',
  'private applyToSystem(): void {',
  'private discardPreparedWallpaper(): void {',
  'aboutToAppear(): void {',
  'private isWideScreen(): boolean {',
  'aboutToDisappear(): void {',
].map(method).join('\n')}
${imagePanel}
}\nnew PreviewHarness();`);

function createPage(overrides = {}) {
  const buttons = [];
  const galleryButtons = [];
  const saves = [];
  const applies = [];
  const notices = [];
  const routes = [];
  const probes = [];
  const context = { filesDir: '/app/files' };
  let params = { filePath: '/app/files/wallpapers/animation.gif', fileName: 'animation.gif' };
  let pauses = 0;
  const page = runInNewContext(executable, {
    router: {
      getParams: () => params,
    },
    MistStage: { push: (route) => { routes.push(structuredClone(route)); return Promise.resolve(); }, ready() {}, hold() {} },
    readAnimatedInfo: () => new Promise((resolve) => { probes.push(resolve); }),
    parseWallpaperResourceSource: (value) => value,
    wpIsWide: () => false, wpBreakpoint: () => 'sm',
    WallpaperResourceSource: { LOCAL_IMPORT: 'local-import' },
    WallpaperApplyTarget: { SYSTEM: 'system' },
    WpButtonKind: { Primary: 'primary', Secondary: 'secondary' },
    WpButton: (options) => { buttons.push(options); },
    SaveButton: (options) => {
      const button = { ...options };
      galleryButtons.push(button);
      return {
        enabled(value) { button.isEnabled = value; return this; },
        onClick(callback) { button.onClick = callback; return this; },
      };
    },
    SaveIconStyle: { FULL_FILLED: 'filled' }, SaveDescription: { SAVE_TO_GALLERY: 'gallery' },
    ButtonType: { Capsule: 'capsule' }, SaveButtonOnClickResult: { SUCCESS: 'success' },
    getContext: () => context, getAppContext: () => context, removePreparedWallpaper:()=>{},
    imageGalleryMime,
    restoreThemedChrome: () => {}, removeTemporaryFrame: () => {},
    saveMediaFile: (...args) => new Promise((resolve, reject) => { saves.push({ args, resolve, reject }); }),
    prepareStaticWallpaper: (...args) => new Promise((resolve, reject) => { applies.push({ args, resolve, reject }); }),
    AppTheme: { btnLg: 48, btnMd: 40 },
    SymbolGlyph: () => {}, Text: () => {}, $r: (value) => value,
    hilog: { info: () => {} }, DOMAIN: 0, TAG: 'test',
  });
  Object.assign(page, {
    isActive: true, appInBackground: false, isVideo: false, isVideoReady: false,
    animatedFrameCount: 50, mediaError: '', filePath: params.filePath, fileName: params.fileName,
    typeSource: '', originalPhotoPath: '', showImageExportFormatSheet: false, isVideoPlaying: false,
    isStaticSupported: true, isApplying: false, isCapabilityChecking: false,
    isExportingMedia: false, temporaryFrame: false, preparedWallpaperPath:'',showWallpaperSaveSheet:false,
    wallpaperSheetPresented:false,stageWidth:900,stageHeight:1600,cropFocusX:0.5,cropFocusY:0.5,imageScale:1,
    capabilityRestricted: false, capabilityHint: '', operationSequence: 0,
    chromeSequence: 0, capabilitySequence: 0,
    videoController: { pause: () => { pauses++; }, stop: () => {} },
    wallpaperTargetPicker: () => {}, wallpaperTargetLabel: () => '主屏',
    systemApplyAccessibilityLabel: () => '设置壁纸', sourceAwareHint: (value) => value,
    unsupportedSystemActionLabel: () => '不可用', unsupportedMediaHint: () => '不可用',
    openFrameStudio: () => {}, openNotice: (...args) => { notices.push(args); },
    displayTitle: () => 'Original image', describeApplyFailure: () => 'System rejected',
    syncChromeForControls: () => {}, probeSystemWallpaperPermission: () => {},
    loadVideoInfo: () => {}, toDisplayUri: (value) => value,
    isAppOwnedWallpaperPath: (value) => value.startsWith('/app/files/wallpapers/'),
    ...overrides,
  });
  return { page, buttons, galleryButtons, saves, applies, notices, context, routes, probes,
    pauses: () => pauses, setParams: (value) => { params = value; } };
}

test('MOV/M4V preview routes to video metadata without starting animated-image decoding',()=>{
  for(const name of ['source.MOV','source.m4v']) {
    const h=createPage();let videoProbes=0;h.page.loadVideoInfo=()=>{videoProbes++;};
    h.setParams({filePath:`/app/files/wallpapers/${name}`,fileName:name});h.page.aboutToAppear();
    assert.equal(h.page.isVideo,true);assert.equal(h.page.isStaticSupported,false);
    assert.equal(videoProbes,1);assert.equal(h.probes.length,0);assert.equal(h.page.originalPhotoPath,'');
  }
});

test('a decoded 50-frame image exposes conversion alongside the existing static and frame actions', () => {
  const { page, buttons, routes, pauses } = createPage({ capabilityRestricted: true });
  page.imageBottomPanel();
  assert.ok(buttons.some((button) => button.label === '前往设置壁纸'));
  assert.ok(buttons.some((button) => button.label === '选择其它帧' && button.accessibilityLabel === '选择其它帧（共 50 帧）'));
  assert.ok(buttons.some((button) => button.label === '转换为实况照片'), 'animated images expose the unified live-photo entry');
  const convert = buttons.find((button) => button.label === '更多导出' && button.accessibilityLabel === '导出为图片、GIF 或 WebP');
  assert.ok(convert, 'animated-image bottom panel must expose the export entry');
  assert.equal(convert.isEnabled, true, 'system wallpaper permission must not block local conversion');
  convert.onPress();
  assert.equal(page.showImageExportFormatSheet, true);
  for (const format of ['jpg', 'gif', 'webp', 'lab']) page.openImageExport(format);
  assert.deepEqual(routes.map((route) => route.url), [
    'pages/WallpaperImageExportPage', 'pages/WallpaperImageExportPage',
    'pages/WallpaperImageExportPage', 'pages/WallpaperImageExperimentPage',
  ]);
  assert.ok(routes.every((route) => route.params.sourceType === 'animated'));
  assert.ok(routes.every((route) => route.params.filePath === page.filePath));
  assert.deepEqual(routes.slice(0, 3).map((route) => route.params.format), ['jpg', 'gif', 'webp']);
  assert.equal(pauses(), 0, 'image conversion must never touch the VideoController');
});

test('static or undecoded images cannot expose or enter animated conversion despite non-video readiness', () => {
  for (const animatedFrameCount of [0, 1]) {
    const { page, buttons, routes, pauses } = createPage({ animatedFrameCount, isVideoReady: true });
    page.imageBottomPanel();
    assert.ok(buttons.some((button) => button.label === '前往设置壁纸'));
    assert.equal(buttons.some((button) => button.label === '动图转换'), false);
    page.openImageExportFormatSheet();
    page.openImageExport('gif');
    assert.equal(page.showImageExportFormatSheet, false);
    assert.equal(routes.length, 0);
    assert.equal(pauses(), 0);
  }
});

test('export entry and format selection both recheck lifecycle, path and media failures', () => {
  for (const invalid of [
    { isActive: false }, { appInBackground: true }, { filePath: '' }, { mediaError: 'decode failed' },
  ]) {
    const { page, routes, pauses } = createPage();
    page.openImageExportFormatSheet();
    assert.equal(page.showImageExportFormatSheet, true);
    Object.assign(page, invalid, { showImageExportFormatSheet: false });
    page.openImageExportFormatSheet();
    page.openImageExport('gif');
    page.openImageExport('lab');
    assert.equal(page.showImageExportFormatSheet, false);
    assert.equal(routes.length, 0);
    assert.equal(pauses(), 0);
  }
  const { page, buttons } = createPage({ mediaError: 'decode failed' });
  page.imageBottomPanel();
  assert.equal(buttons.some((button) => button.label === '动图转换'), false);
});

test('video and scene-video exports still require video readiness and pause only their player', () => {
  for (const [typeSource, sourceType] of [['', 'video'], ['mpkg-scene-video', 'scene']]) {
    const { page, routes, pauses } = createPage({ isVideo: true, typeSource, isVideoPlaying: true });
    page.openImageExportFormatSheet();
    page.openImageExport('gif');
    assert.equal(page.showImageExportFormatSheet, false);
    assert.equal(routes.length, 0, 'a stale image frame count must not bypass video readiness');
    assert.equal(pauses(), 0);
    page.isVideoReady = true;
    page.openImageExportFormatSheet();
    assert.equal(page.showImageExportFormatSheet, true);
    page.openImageExport('gif');
    page.openImageExport('lab');
    assert.ok(routes.every((route) => route.params.sourceType === sourceType));
    assert.equal(pauses(), 2);
    assert.equal(page.isVideoPlaying, false);
    page.mediaError = 'playback failed';
    page.openImageExport('webp');
    assert.equal(routes.length, 2);
    assert.equal(pauses(), 2);
  }
});

test('opening a static image clears the previous animation count before exposing actions', async () => {
  const { page, buttons, probes, setParams } = createPage();
  setParams({ filePath: '/app/files/wallpapers/still.png', fileName: 'still.png' });
  page.aboutToAppear();
  assert.equal(page.animatedFrameCount, 0);
  assert.equal(page.isVideoReady, true, 'existing non-video readiness is preserved');
  page.imageBottomPanel();
  assert.equal(buttons.some((button) => button.label === '动图转换'), false);
  assert.equal(probes.length, 1);
  probes[0]({ frameCount: 1 });
  await new Promise(setImmediate);
  assert.equal(page.canOpenImageExport(), false);
});

test('APNG stored with a PNG extension exposes conversion only after actual animation detection', async () => {
  const { page, buttons, probes, routes, setParams } = createPage();
  setParams({ filePath: '/app/files/wallpapers/animated.png', fileName: 'animated.png' });
  page.aboutToAppear();
  assert.equal(page.isAnimatedImageSource(), false);
  assert.equal(page.canOpenImageExport(), false);
  probes[0]({ frameCount: 24 });
  await new Promise(setImmediate);
  assert.equal(page.isAnimatedImageSource(), true);
  page.imageBottomPanel();
  buttons.find((button) => button.label === '更多导出').onPress();
  page.openImageExport('webp');
  assert.equal(routes[0].params.sourceType, 'animated');
});

test('a stale animation probe cannot restore an old frame count after reopening the same file', async () => {
  const { page, probes } = createPage();
  page.aboutToAppear();
  page.aboutToAppear();
  assert.equal(probes.length, 2);
  probes[0]({ frameCount: 50 });
  await new Promise(setImmediate);
  assert.equal(page.animatedFrameCount, 0);
  probes[1]({ frameCount: 1 });
  await new Promise(setImmediate);
  assert.equal(page.animatedFrameCount, 1);
  assert.equal(page.canOpenImageExport(), false);
});

test('static and animated images save the original file only after the gallery security button succeeds', async () => {
  for (const [fileName, animatedFrameCount] of [['combined.jpg', 1], ['animation.gif', 50]]) {
    const originalPath = `/app/files/wallpapers/${fileName}`;
    const { page, galleryButtons, saves, notices, context } = createPage({
      fileName, filePath: originalPath, animatedFrameCount, capabilityRestricted: true,
      imageScale: 2.5, cropFocusX: 0.2, cropFocusY: 0.8,
    });
    page.imageBottomPanel();
    assert.equal(galleryButtons.length, 1);
    const button = galleryButtons[0];
    assert.equal(button.text, 'gallery', 'system save wording does not promise animation');
    assert.equal(button.isEnabled, true, 'system wallpaper restrictions do not block gallery saving');
    assert.equal(saves.length, 0, 'rendering must never save automatically');
    button.onClick({}, 'denied', { message: 'Not authorized' });
    assert.equal(saves.length, 0);
    assert.deepEqual(notices.at(-1), ['未获得相册授权', 'Not authorized']);
    button.onClick({}, 'success');
    assert.equal(saves.length, 1, 'save begins synchronously in the authorization callback');
    assert.deepEqual(saves[0].args, [context, originalPath, 'Original image', false],
      'save receives the untouched source path and image type, independent of crop and zoom');
    saves[0].resolve({ ok: true });
    await new Promise(setImmediate);
    assert.equal(page.isExportingMedia, false);
    assert.deepEqual(notices.at(-1), ['图片已保存到图库', '可在图库中打开这张图片并设置为壁纸。']);
  }
});

test('embedded-photo preview converts the extracted video but saves the complete original JPG', async () => {
  const original = '/app/files/wallpapers/original.jpg', extracted = '/app/files/wallpapers/derived.moving.mp4';
  const { page, routes, saves, context, notices } = createPage({
    filePath: extracted, fileName: 'original.jpg', isVideo: true, isVideoReady: true,
    typeSource: 'single-file-moving-photo', originalPhotoPath: original,
  });
  page.openImageExport('motion');
  assert.equal(routes[0].params.filePath, extracted);assert.equal(routes[0].params.sourceType, 'video');
  page.exportVideoToAlbum();
  assert.deepEqual(saves[0].args, [context, original, 'Original image', false]);
  saves[0].resolve({ ok: true });await new Promise(setImmediate);
  assert.equal(notices.at(-1)[0], '动态 JPG 已保存到图库');
});

test('a claimed original outside the owned library is ignored and normal video saving is preserved', () => {
  const h = createPage();h.setParams({ filePath: '/app/files/wallpapers/derived.mp4',
    fileName: 'original.jpg', wallpaperType: 'video', typeSource: 'single-file-moving-photo', originalPhotoPath: '/outside/original.jpg' });
  h.page.aboutToAppear();assert.equal(h.page.originalPhotoPath, '');assert.equal(h.page.isVideo, true);
  h.page.exportVideoToAlbum();assert.equal(h.saves[0].args[1], '/app/files/wallpapers/derived.mp4');assert.equal(h.saves[0].args[3], true);
});

test('saving and wallpaper application are mutually exclusive and repeated save clicks start one request', async () => {
  const { page, galleryButtons, buttons, saves, applies } = createPage({ animatedFrameCount: 1 });
  page.imageBottomPanel();
  const save = galleryButtons[0];
  save.onClick({}, 'success');
  save.onClick({}, 'success');
  page.applyToSystem();
  assert.equal(saves.length, 1);
  assert.equal(applies.length, 0);
  page.imageBottomPanel();
  assert.equal(galleryButtons.at(-1).isEnabled, false);
  assert.equal(buttons.at(-1).isEnabled, false);
  saves[0].resolve({ ok: true });
  await new Promise(setImmediate);
  page.applyToSystem();
  assert.equal(applies.length, 1);
  page.imageBottomPanel();
  assert.equal(galleryButtons.at(-1).isEnabled, false);
  save.onClick({}, 'success');
  assert.equal(saves.length, 1, 'a stale authorization callback rechecks the application lock');
  applies[0].resolve({ ok: false, errorCode: 202 });
  await new Promise(setImmediate);
  assert.equal(page.isApplying, false);
});

test('gallery entry omits unsupported or broken images and callbacks recheck current page validity', () => {
  for (const invalid of [{ isStaticSupported: false }, { mediaError: 'decode failed' }]) {
    const { page, galleryButtons } = createPage(invalid);
    page.imageBottomPanel();
    assert.equal(galleryButtons.length, 0);
  }
  for (const invalid of [
    { isActive: false }, { appInBackground: true }, { filePath: '' }, { mediaError: 'decode failed' },
  ]) {
    const { page, galleryButtons, saves } = createPage();
    page.imageBottomPanel();
    Object.assign(page, invalid);
    galleryButtons[0].onClick({}, 'success');
    assert.equal(saves.length, 0);
  }
});

test('save completions after departure or replacement cannot overwrite page state or show old notices', async () => {
  for (const leave of [true, false]) {
    for (const reject of [true, false]) {
      const { page, galleryButtons, saves, notices } = createPage();
      page.imageBottomPanel();
      galleryButtons[0].onClick({}, 'success');
      if (leave) page.aboutToDisappear();
      else page.operationSequence += 1;
      const busyAfterChange = page.isExportingMedia;
      if (reject) saves[0].reject(new Error('late failure'));
      else saves[0].resolve({ ok: true });
      await new Promise(setImmediate);
      assert.equal(page.isExportingMedia, busyAfterChange);
      assert.deepEqual(notices, []);
    }
  }
});

test('an active gallery save failure releases its lock and reports the actual save outcome', async () => {
  for (const reject of [true, false]) {
    const { page, galleryButtons, saves, notices } = createPage();
    page.imageBottomPanel();
    galleryButtons[0].onClick({}, 'success');
    if (reject) saves[0].reject(new Error('write failed'));
    else saves[0].resolve({ ok: false, errorCode: 201 });
    await new Promise(setImmediate);
    assert.equal(page.isExportingMedia, false);
    assert.equal(notices.at(-1)[0], '保存失败');
    assert.match(notices.at(-1)[1], reject ? /文件未保存/ : /重新点击/);
  }
});
