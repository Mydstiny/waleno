import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const settle = () => new Promise(setImmediate);
const output = '/app/cache/single-file-moving-photo/task/single-file.jpg';
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

function harness(video) {
  const pageName = video ? 'MovingPhotoEditorPage' : 'WallpaperImageExportPage';
  const source = readEtsSource(new URL(`../../entry/src/main/ets/pages/${pageName}.ets`, import.meta.url));
  const signatures = [
    'private singleFileBusy(): boolean {', 'private resetSingleFile(): void {',
    'private cancelSingleFileExport(): void {', 'private async startSingleFileExport(): Promise<void> {',
    'private async saveSingleFileToFile(): Promise<void> {',
    'private async saveSingleFileToGallery(): Promise<void> {', 'aboutToDisappear(): void {',
  ];
  if (video) signatures.push('private startExport(): void {');
  const bodies = signatures.map((signature) => {
    const body = methodBody(source, signature);
    assert.ok(body, signature);
    return body;
  });
  const panel = methodBody(source, 'private singleFilePanel(): void {')
    .replace(/Column\([^)]*\)\s*\{/g, '{')
    .replace(/^\s*\.(?!enabled\b|onClick\b)[^\n]+$/gm, '');
  const ctx = { cacheDir: '/app/cache' };
  const generated = [], covers = [], saves = [], galleries = [], pickers = [], copies = [], encoded = [];
  const removed = [], workRemoved = [], opened = [], closed = [], synced = [], buttons = [], saveButtons = [];
  let targetSize = 128;
  let syncFails = false;
  const page = runInNewContext(stripTypeScriptTypes(`class Page { ${bodies.join('\n')} ${panel} } new Page();`), {
    PHASE_EXPORTING: 'exporting', PHASE_SAVING: 'saving', PHASE_GENERATED: 'generated', HANDOFF_NONE: 'none', getContext: () => ctx,
    MAX_CLIP_MS: 2900, MOTION_MAX_SOURCE_MS: 10000,
    GallerySaveResult: class {}, VideoInfo: class {},
    beginMediaDiagnostics: ()=>1, updateMediaDiagnostics(){}, mediaFailureStage:()=> 'encoderSetup', recordMotionObservation(){},
    inspectPreencodedMovingPhoto: () => ({ eligible: false }),
    exportMovingClip: (...args) => { const pending = deferred(); encoded.push({ args, ...pending }); return pending.promise; },
    movingPhotoWorkDir: () => '/app/cache/movingphoto',
    exportSingleFileMovingPhoto: (cover, clip, options, context) => {
      assert.equal(context, ctx);
      const pending = deferred(); generated.push({ cover, clip, options, ...pending }); return pending.promise;
    },
    generateCover: (clip, time, path) => {
      const pending = deferred(); covers.push({ clip, time, path, ...pending }); return pending.promise;
    },
    removeSingleFileMovingPhoto: (path, context) => {
      assert.equal(context, ctx); if (path) removed.push(path);
    },
    removeWorkFile: (context, path) => { assert.equal(context, ctx); if (path) workRemoved.push(path); },
    saveMediaFile: (...args) => { const pending = deferred(); saves.push({ args, ...pending }); return pending.promise; },
    openGallery: (...args) => { const pending = deferred(); galleries.push({ args, ...pending }); return pending.promise; },
    picker: {
      DocumentSaveOptions: class {},
      DocumentViewPicker: class {
        constructor(context) { assert.equal(context, ctx); }
        save(options) { const pending = deferred(); pickers.push({ options, ...pending }); return pending.promise; }
      },
    },
    fileIo: {
      OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, TRUNC: 2 },
      openSync: (path, mode) => { const file = { fd: opened.length + 10, path, mode }; opened.push(file); return file; },
      statSync: (fd) => ({ size: opened.find((file) => file.fd === fd).path === output ? 128 : targetSize }),
      copyFile: (...args) => { const pending = deferred(); copies.push({ args, ...pending }); return pending.promise; },
      fsyncSync: (fd) => { if (syncFails) throw new Error('fsync failed'); synced.push(fd); },
      closeSync: (file) => closed.push(file.fd),
    },
    restoreThemedChrome: () => Promise.resolve(), cancelMovingClip: () => {}, clearTimeout,
    WpButton: (options) => buttons.push(options), WpButtonKind: { Secondary: 'secondary' },
    AppTheme: { btnMd: 40 }, Text: () => {}, currentPalette: () => ({}),
    SaveIconStyle: { FULL_FILLED: 'filled' }, SaveDescription: { SAVE_TO_GALLERY: 'gallery' },
    ButtonType: { Capsule: 'capsule' }, SaveButtonOnClickResult: { SUCCESS: 'success' },
    SaveButton: (options) => {
      const button = { ...options }; saveButtons.push(button);
      return { enabled(value) { button.enabled = value; return this; },
        onClick(callback) { button.onClick = callback; return this; } };
    },
  });
  Object.assign(page, {
    legacyOutputAllowed: () => true, isActive: true, operation: 3, exportSequence: 3, phase: 'generated', ctx: () => ctx,
    isRunning: false, movingPhotoRunning: false, movingPhotoSaving: false,
    movingPhotoClipPath: '/app/cache/movingphoto/clip.mp4', clipPath: '/app/cache/movingphoto/clip.mp4',
    movingPhotoCoverPath: '/app/cache/movingphoto/paired.jpg', coverPath: '/app/cache/movingphoto/paired.jpg',
    fileName: 'source.gif', sourceName: 'source.mp4', coverMs: 1750, exportedCoverRelMs: 0,
    rangeStart: 0, rangeEnd: 2900, layout: () => ({}), range: () => ({}),
    videoController: { pause: () => {} }, startProgressTimer: () => {}, tr: (text) => text,
    singleFileSequence: 0, singleFilePath: '', singleFileRunning: false, singleFileSaving: false, singleFileText: '',
    stopTaskPolling: () => {}, stopProgressTimer: () => {}, releaseThumbs: () => {}, releaseCoverFrame: () => {},
    coverTimer: -1, revealTimer: -1, loadSequence: 1, coverSequence: 1, previewProbeSequence: 1,
    previewController: { pause: () => {} },
  });
  return { page, ctx, generated, covers, saves, galleries, pickers, copies, encoded, removed, workRemoved,
    opened, closed, synced, buttons, saveButtons, setTargetSize: (size) => { targetSize = size; },
    failSync: () => { syncFails = true; } };
}

async function reachContainer(h, video) {
  const pending = h.page.startSingleFileExport();
  if (video) { h.covers.at(-1).resolve(true); await settle(); }
  return { pending };
}

// 动图导出页不再自带实况生成流程（统一由“转换为实况照片”处理），只验证视频编辑器。
for (const video of [true]) {
  const route = video ? 'video' : 'animated';

  test(`${route}: single JPG is explicit, blocks duplicate work and preserves the paired source`, async () => {
    const h = harness(video);
    h.page.singleFilePanel();
    assert.equal(h.generated.length, 0);
    h.buttons.find((button) => button.label === '生成单文件 JPG').onPress();
    await h.page.startSingleFileExport();
    if (video) {
      assert.equal(h.covers.length, 1);
      assert.equal(h.covers[0].time, 0, 'single JPG always uses clip time zero despite the chosen paired cover');
      assert.notEqual(h.covers[0].path, h.page.coverPath);
      h.covers[0].resolve(true); await settle();
    }
    assert.equal(h.generated.length, 1);
    if (!video) assert.equal(h.generated[0].cover, h.page.movingPhotoCoverPath);
    h.generated[0].resolve({ ok: true, path: output, bytes: 128, message: 'ok' });
    await settle();
    assert.equal(h.page.singleFilePath, output);
    assert.equal(h.page.singleFileRunning, false);
    assert.equal(h.page.coverPath, '/app/cache/movingphoto/paired.jpg');
    assert.equal(h.workRemoved.includes(h.page.coverPath), false);
    if (video) assert.deepEqual(h.workRemoved, [h.covers[0].path]);
  });

  test(`${route}: cancellation or departure discards a late generated container without stale state`, async () => {
    for (const leave of [false, true]) {
      const h = harness(video);
      const { pending } = await reachContainer(h, video);
      if (leave) h.page.aboutToDisappear(); else h.page.cancelSingleFileExport();
      assert.equal(h.generated[0].options.isCancelled(), true);
      const text = h.page.singleFileText;
      h.generated[0].resolve({ ok: true, path: output, bytes: 128, message: 'ok' });
      await pending;
      assert.equal(h.page.singleFilePath, '');
      assert.equal(h.page.singleFileText, text);
      assert.ok(h.removed.includes(output));
    }
  });

  test(`${route}: failed generation reports its message and permits a retry`, async () => {
    const h = harness(video);
    const first = await reachContainer(h, video);
    h.generated[0].resolve({ ok: false, path: '', message: 'Unsupported MP4 layout' });
    await first.pending;
    assert.equal(h.page.singleFileText, 'Unsupported MP4 layout');
    assert.equal(h.page.singleFileRunning, false);
    const second = await reachContainer(h, video);
    assert.equal(h.generated.length, 2);
    h.generated[1].resolve({ ok: true, path: output, message: 'ok' });
    await second.pending;
    h.page.aboutToDisappear();
    assert.ok(h.removed.includes(output));
  });

  test(`${route}: gallery requires the security callback and saves one ordinary image without claiming recognition`, async () => {
    const h = harness(video); h.page.singleFilePath = output;
    h.page.singleFilePanel();
    assert.equal(h.saves.length, 0);
    h.saveButtons[0].onClick({}, 'denied', { message: 'Denied' });
    assert.equal(h.saves.length, 0);
    h.saveButtons[0].onClick({}, 'success');
    await h.page.saveSingleFileToGallery();
    assert.equal(h.saves.length, 1);
    assert.equal(h.saves[0].args[0], h.ctx);
    assert.equal(h.saves[0].args[1], output);
    assert.equal(h.saves[0].args[3], false);
    h.saves[0].resolve({ ok: true, uri: 'file://media/Photo/88' });
    await settle();
    assert.equal(h.page.singleFilePath, '');
    assert.ok(h.removed.includes(output));
    assert.match(h.page.singleFileText, /识别可能需要片刻/);
    assert.equal(h.galleries.length, 1);
    h.galleries[0].resolve(false); await settle();
    assert.equal(h.page.singleFileSaving, false);
    assert.match(h.page.singleFileText, /手动打开图库确认/);
  });

  test(`${route}: gallery failure keeps a retryable file; late success after leaving never opens Gallery`, async () => {
    const h = harness(video); h.page.singleFilePath = output;
    const first = h.page.saveSingleFileToGallery();
    h.saves[0].resolve({ ok: false, errorMessage: 'Permission expired' }); await first;
    assert.equal(h.page.singleFilePath, output);
    assert.equal(h.page.singleFileText, 'Permission expired');
    assert.equal(h.removed.includes(output), false);
    const second = h.page.saveSingleFileToGallery();
    h.page.aboutToDisappear();
    assert.equal(h.removed.includes(output), false, 'in-flight save retains the source until completion');
    h.saves[1].resolve({ ok: true, uri: 'file://media/Photo/88' }); await second;
    assert.equal(h.galleries.length, 0);
    assert.ok(h.removed.includes(output));
  });

  test(`${route}: file destination is selected by the user and success verifies bytes, syncs and closes both descriptors`, async () => {
    const h = harness(video); h.page.singleFilePath = output;
    const pending = h.page.saveSingleFileToFile();
    await h.page.saveSingleFileToFile();
    assert.equal(h.pickers.length, 1);
    assert.equal(h.opened.length, 0);
    h.pickers[0].resolve(['file://docs/chosen.jpg']); await settle();
    assert.deepEqual(h.opened.map((file) => file.path), [output, 'file://docs/chosen.jpg']);
    h.copies[0].resolve(); await pending;
    assert.deepEqual(h.closed.sort(), h.opened.map((file) => file.fd).sort());
    assert.deepEqual(h.synced, [h.opened[1].fd]);
    assert.equal(h.page.singleFilePath, '');
    assert.ok(h.removed.includes(output));
    assert.match(h.page.singleFileText, /已保存到所选位置/);
  });

  test(`${route}: cancelled picker and failed, truncated or unsynced copies retain the file for retry`, async () => {
    for (const failure of ['cancel', 'copy', 'truncate', 'sync']) {
      const h = harness(video); h.page.singleFilePath = output;
      const pending = h.page.saveSingleFileToFile();
      h.pickers[0].resolve(failure === 'cancel' ? [] : ['file://docs/chosen.jpg']); await settle();
      if (failure === 'copy') h.copies[0].reject(new Error('disk full'));
      else if (failure !== 'cancel') {
        if (failure === 'truncate') h.setTargetSize(127);
        if (failure === 'sync') h.failSync();
        h.copies[0].resolve();
      }
      await pending;
      assert.equal(h.page.singleFileSaving, false);
      assert.equal(h.page.singleFilePath, output);
      assert.equal(h.removed.includes(output), false);
      assert.deepEqual(h.closed.sort(), h.opened.map((file) => file.fd).sort());
      assert.match(h.page.singleFileText, failure === 'cancel' ? /已取消保存/ : /保存到文件失败/);
    }
  });

  test(`${route}: departure during picker or copy cleans private output without stale success`, async () => {
    for (const duringCopy of [false, true]) {
      const h = harness(video); h.page.singleFilePath = output;
      const pending = h.page.saveSingleFileToFile();
      if (duringCopy) { h.pickers[0].resolve(['file://docs/chosen.jpg']); await settle(); }
      h.page.aboutToDisappear();
      if (duringCopy) h.copies[0].resolve(); else h.pickers[0].resolve(['file://docs/chosen.jpg']);
      await pending;
      assert.equal(h.page.singleFileText, '');
      assert.ok(h.removed.includes(output));
      assert.equal(h.opened.length, duringCopy ? 2 : 0);
      assert.deepEqual(h.closed.sort(), h.opened.map((file) => file.fd).sort());
    }
  });
}

test('video departure while generating its separate first-frame cover removes that cover and never packages', async () => {
  const h = harness(true);
  const pending = h.page.startSingleFileExport();
  h.page.aboutToDisappear();
  h.covers[0].resolve(true); await pending;
  assert.equal(h.generated.length, 0);
  assert.ok(h.workRemoved.includes(h.covers[0].path));
});

test('video single-file export rejects a nonzero exported cover even if the editor selection later changes', async () => {
  const h = harness(true);
  h.page.phase = 'edit'; h.page.rangeStart = 500; h.page.coverMs = 1400;
  h.page.startExport();
  assert.equal(h.encoded[0].args[6], 900);
  assert.equal(h.page.exportedCoverRelMs, 900);
  h.page.coverMs = 500;
  h.encoded[0].resolve({ ok: true, width: 1080, height: 2330, durationMs: 2900, hasAudio: false });
  await settle(); h.covers[0].resolve(true); await settle();
  assert.equal(h.page.phase, 'generated');
  h.page.singleFilePanel();
  assert.equal(h.buttons.find((button) => button.label === '生成单文件 JPG').isEnabled, false);
  await h.page.startSingleFileExport();
  assert.equal(h.generated.length, 0);
  assert.equal(h.covers.length, 1);
  assert.match(h.page.singleFileText, /片段第一帧/);
});

test('video first-frame eligibility is frozen from the actual export rather than later editor controls', async () => {
  const h = harness(true);
  h.page.phase = 'edit'; h.page.rangeStart = 500; h.page.coverMs = 500;
  h.page.startExport();
  assert.equal(h.encoded[0].args[6], 0);
  h.page.coverMs = 1900;
  h.encoded[0].resolve({ ok: true, width: 1080, height: 2330, durationMs: 2900, hasAudio: false });
  await settle(); h.covers[0].resolve(true); await settle();
  assert.equal(h.page.exportedCoverRelMs, 0);
  const pending = h.page.startSingleFileExport();
  assert.equal(h.covers[1].time, 0);
  h.covers[1].resolve(true); await settle();
  h.generated[0].resolve({ ok: true, path: output, bytes: 128, message: '' }); await pending;
  assert.equal(h.page.singleFilePath, output);
});

function matchingEnd(text, start, open, close) {
  let depth = 0;
  for (let i = start; i < text.length; i++) {
    if ('\'"`'.includes(text[i])) {
      const quote = text[i++];
      while (i < text.length && text[i] !== quote) { if (text[i] === '\\') i++; i++; }
    } else if (text[i] === open) depth++;
    else if (text[i] === close && --depth === 0) return i;
  }
  throw new Error('Unbalanced production build method');
}

test('video result preview and save controls share a bounded Scroll while editing retains its fixed stage', () => {
  const source = readEtsSource(new URL('../../entry/src/main/ets/pages/MovingPhotoEditorPage.ets', import.meta.url));
  const build = methodBody(source, 'build() {');
  const edits = [];
  for (const match of build.matchAll(/\b(?:Stack|Column|Scroll|Row)\(/g)) {
    const open = match.index + match[0].length - 1;
    const end = matchingEnd(build, open, '(', ')');
    let body = end + 1;
    while (/\s/.test(build[body] ?? '')) body++;
    if (build[body] !== '{') continue;
    const close = matchingEnd(build, body, '{', '}');
    edits.push([end, body + 1, `${build.slice(open + 1, end).trim() ? ', ' : ''}() => {`], [close + 1, close + 1, ')']);
  }
  let executable = build;
  for (const [start, end, value] of edits.sort((a, b) => b[0] - a[0])) {
    executable = executable.slice(0, start) + value + executable.slice(end);
  }
  const stack = [], calls = [], nodes = [];
  const node = (type) => (...args) => {
    const instance = { type, modifiers: {} }; nodes.push(instance);
    if (typeof args.at(-1) === 'function') { stack.push(instance); args.at(-1)(); stack.pop(); }
    let proxy;
    proxy = new Proxy({}, { get: (_, name) => (...values) => { instance.modifiers[name] = values; return proxy; } });
    return proxy;
  };
  const opaque = new Proxy({}, { get: (_, name) => name });
  const context = { Stack: node('stack'), Column: node('column'), Scroll: node('scroll'), Row: node('row'), currentPalette: () => ({}),
    wpSheetType: () => 'bottom', wpSheetWidth: () => undefined, mistVeilLayer: () => {} };
  for (const name of ['Alignment', 'HitTestMode', 'SheetSize', 'SheetType', 'BlurStyle', 'SafeAreaType', 'SafeAreaEdge', 'HorizontalAlign', 'BarState']) context[name] = opaque;
  for (const phase of ['EDIT', 'EXPORTING', 'SAVING', 'GENERATED', 'RESULT']) context[`PHASE_${phase}`] = phase.toLowerCase();
  const page = runInNewContext(stripTypeScriptTypes(`class Page { ${executable.replace(/\$\$this\./g, 'this.')} } new Page();`), context);
  Object.assign(page, { mist: { amount: 0 }, clipPath: '/app/clip.mp4', stageW: () => 250, confirmSheet: () => {}, sourceSheet: () => {} });
  for (const name of ['topBar', 'stage', 'finalPreview', 'editPanel', 'exportingPanel', 'generatedPanel', 'resultPanel', 'failedPanel']) {
    page[name] = () => calls.push({ name, scroll: stack.find((item) => item.type === 'scroll') });
  }
  for (const phase of ['generated', 'result', 'edit']) {
    calls.length = 0; nodes.length = 0; page.phase = phase; page.build();
    if (phase === 'edit') {
      assert.deepEqual(calls.map((call) => call.name), ['topBar', 'stage', 'editPanel']);
      assert.ok(calls.every((call) => !call.scroll));
    } else {
      const preview = calls.find((call) => call.name === 'finalPreview');
      const panel = calls.find((call) => call.name === `${phase}Panel`);
      assert.ok(preview.scroll);
      assert.equal(preview.scroll, panel.scroll);
      assert.equal(preview.scroll.modifiers.layoutWeight[0], 1);
      assert.equal(calls.find((call) => call.name === 'topBar').scroll, undefined);
    }
  }
});
