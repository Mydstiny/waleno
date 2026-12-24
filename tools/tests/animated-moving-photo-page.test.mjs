import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperImageExportPage.ets', import.meta.url));
const { ClipLayout, computeClipLayout, MODE_FIT } = await loadEtsModule(fileURLToPath(
  new URL('../../entry/src/main/ets/services/MovingPhotoLayout.ets', import.meta.url)));
const { sniffImageSource } = await loadEtsModule(fileURLToPath(
  new URL('../../entry/src/main/ets/model/ImageSourceFormat.ets', import.meta.url)));
const signatures = [
  'private useNativeAnimatedPreview(): boolean {',
  'private async loadPreviewContainer(): Promise<void> {',
  'aboutToDisappear(): void {',
  'private stopTaskPolling(): void {',
];
const executable = stripTypeScriptTypes(`class ExportPageHarness {
${signatures.map((signature) => {
  const body = methodBody(source, signature);
  assert.ok(body, `production method is present: ${signature}`);
  return body;
}).join('\n')}
}\nnew ExportPageHarness();`);

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => { resolve = done; reject = fail; });
  return { promise, resolve, reject };
}
const settle = () => new Promise(setImmediate);
const completedResult = (width = 320, height = 690) => ({ ok: true, width, height });
const encoded = () => ({
  ok: true, code: 'ok', message: 'encoded', clip: { ok: true, frames: 29, width: 320, height: 690 },
});
const savedAsset = () => ({ ok: true, uri: 'file://media/Photo/42', verifiedMovingPhoto: true });

const pngHead = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);
const apngHead = Uint8Array.from([...pngHead, 0, 0, 0, 8, ...Buffer.from('acTL'), ...new Uint8Array(12)]);
const gifHead = Uint8Array.from(Buffer.from('GIF89a'));
const webpHead = Uint8Array.from([...Buffer.from('RIFF'), 4, 0, 0, 0, ...Buffer.from('WEBP')]);

function finishPreviewRead(read, bytes) {
  assert.equal(read.options.length, 64 * 1024, 'preview only reads a bounded file head');
  new Uint8Array(read.buffer).set(bytes);
  read.resolve(bytes.length);
}

test('native preview permits only actual GIF/WebP containers, independent of the displayed extension', async () => {
  for (const [fileName, bytes, allowed] of [
    ['renamed.gif', apngHead, false], ['renamed.webp', apngHead, false],
    ['late_animation.gif', pngHead, false], ['unknown.gif', Uint8Array.of(1, 2, 3), false],
    ['empty.webp', new Uint8Array(0), false], ['real_gif.apng', gifHead, true],
    ['no_extension', webpHead, true],
  ]) {
    const harness = createPage({ fileName });
    assert.equal(harness.page.useNativeAnimatedPreview(), false, 'initial/unverified sources use the cover');
    const loading = harness.page.loadPreviewContainer();
    await settle();
    assert.equal(harness.page.useNativeAnimatedPreview(), false, 'pending probes do not trust the filename');
    finishPreviewRead(harness.previewReads[0], bytes);
    await loading;
    assert.equal(harness.page.useNativeAnimatedPreview(), allowed, fileName);
    assert.equal(harness.previewClosed.length, 1);
    harness.page.filePath = '/app/files/wallpapers/replaced.gif';
    assert.equal(harness.page.useNativeAnimatedPreview(), false, 'a verified container belongs to its exact source');
  }
});

test('preview open/read failures remain denied and opened descriptors are closed', async () => {
  for (const failOpen of [true, false]) {
    const harness = createPage();
    if (failOpen) harness.previewFiles.open = async () => { throw new Error('cannot open'); };
    const loading = harness.page.loadPreviewContainer();
    await settle();
    if (!failOpen) harness.previewReads[0].reject(new Error('cannot read'));
    await loading;
    assert.equal(harness.page.previewContainer, 'unknown');
    assert.equal(harness.page.useNativeAnimatedPreview(), false);
    assert.equal(harness.previewClosed.length, failOpen ? 0 : 1);
  }
});

test('preview reads completing after leaving or changing source do not write stale state', async () => {
  for (const leave of [true, false]) {
    const harness = createPage();
    const loading = harness.page.loadPreviewContainer();
    await settle();
    if (leave) harness.page.aboutToDisappear();
    else harness.page.filePath = '/app/files/wallpapers/new.apng';
    harness.writes.length = 0;
    finishPreviewRead(harness.previewReads[0], gifHead);
    await loading;
    assert.deepEqual(harness.writes, []);
    assert.equal(harness.page.useNativeAnimatedPreview(), false);
    assert.equal(harness.previewClosed.length, 1);
  }
});

test('a superseded preview probe cannot replace the newer container even for the same path', async () => {
  const harness = createPage();
  const oldLoading = harness.page.loadPreviewContainer();
  await settle();
  const newLoading = harness.page.loadPreviewContainer();
  await settle();
  finishPreviewRead(harness.previewReads[1], apngHead);
  await newLoading;
  assert.equal(harness.page.previewContainer, 'apng');
  harness.writes.length = 0;
  finishPreviewRead(harness.previewReads[0], gifHead);
  await oldLoading;
  assert.deepEqual(harness.writes, []);
  assert.equal(harness.page.previewContainer, 'apng');
  assert.equal(harness.page.useNativeAnimatedPreview(), false);
  assert.equal(harness.previewClosed.length, 2);
});

function createPage(overrides = {}, screen = { width: 1320, height: 2848 }) {
  const ctx = { cacheDir: '/app/cache' };
  const exports = [];
  const covers = [];
  const saves = [];
  const galleries = [];
  const removed = [];
  const writes = [];
  const previewReads = [];
  const previewClosed = [];
  let nextPreviewFd = 10;
  const previewFiles = {
    OpenMode: { READ_ONLY: 0 },
    open: async (path) => ({ path, fd: nextPreviewFd++ }),
    read: (fd, buffer, options) => {
      const completion = deferred();
      previewReads.push({ fd, buffer, options, ...completion });
      return completion.promise;
    },
    close: async (file) => { previewClosed.push(file.fd); },
  };
  let previewPauses = 0;
  const rawPage = runInNewContext(executable, {
    ClipLayout, computeClipLayout, MODE_FIT, sniffImageSource, fileIo: previewFiles, getContext: () => ctx,
    display: { getDefaultDisplaySync: () => {
      if (screen instanceof Error) throw screen;
      return screen;
    } },
    movingPhotoWorkDir: () => '/app/cache/movingphoto',
    exportAnimatedImageMovingClip: (options) => {
      const completion = deferred();
      exports.push({ options, ...completion });
      return completion.promise;
    },
    generateCover: (clipPath, coverMs, coverPath) => {
      const completion = deferred();
      covers.push({ clipPath, coverMs, coverPath, ...completion });
      return completion.promise;
    },
    saveMovingPhoto: (context, coverPath, clipPath, fileName) => {
      assert.equal(context, ctx);
      const completion = deferred();
      saves.push({ coverPath, clipPath, fileName, ...completion });
      return completion.promise;
    },
    openGallery: (context, uri) => {
      assert.equal(context, ctx);
      const completion = deferred();
      galleries.push({ uri, ...completion });
      return completion.promise;
    },
    removeWorkFile: (context, path) => {
      assert.equal(context, ctx);
      if (path.length > 0) removed.push(path);
    },
    removeSingleFileMovingPhoto: () => {},
    restoreThemedChrome: () => Promise.resolve(), clearTimeout, clearInterval,
  });
  Object.assign(rawPage, {
    isActive: true, operation: 1, isRunning: false,
    sourceType: 'animated', filePath: '/app/files/wallpapers/source.gif', fileName: 'source.gif',
    previewContainer: 'unknown', previewSourcePath: '', previewProbeSequence: 0,
    fps: 10, durationMs: 3000, maxEdge: 540,
    movingPhotoRunning: false, movingPhotoSaving: false, movingPhotoText: '',
    singleFilePath: '', singleFileRunning: false, singleFileSaving: false, singleFileText: '', singleFileSequence: 0,
    movingPhotoClipPath: '', movingPhotoCoverPath: '', taskTimer: -1, revealTimer: -1,
    previewController: { pause: () => { previewPauses++; } },
    ...overrides,
  });
  const page = new Proxy(rawPage, {
    set(target, property, value) {
      writes.push([property, value]);
      return Reflect.set(target, property, value);
    },
  });
  return { page, exports, covers, saves, galleries, removed, writes, previewReads, previewClosed, previewFiles,
    previewPauses: () => previewPauses };
}
