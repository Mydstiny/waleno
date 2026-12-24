import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source = readEtsSource(new URL('../../entry/src/main/ets/pages/MovingPhotoEditorPage.ets', import.meta.url));

function matchingEnd(text, start, open, close) {
  let depth = 0;
  for (let i = start; i < text.length; i++) {
    if ('\'"`'.includes(text[i])) {
      const quote = text[i++];
      while (i < text.length && text[i] !== quote) { if (text[i] === '\\') i++; i++; }
    } else if (text[i] === open) depth++;
    else if (text[i] === close && --depth === 0) return i;
  }
  throw new Error('Unbalanced production builder');
}

function executablePreview() {
  const builder = methodBody(source, 'finalPreview(): void {');
  assert.ok(builder);
  const edits = [];
  for (const match of builder.matchAll(/\b(?:Stack|Column)\(/g)) {
    const open = match.index + match[0].length - 1;
    const end = matchingEnd(builder, open, '(', ')');
    let body = end + 1;
    while (/\s/.test(builder[body] ?? '')) body++;
    if (builder[body] !== '{') continue;
    const close = matchingEnd(builder, body, '{', '}');
    edits.push([end, body + 1, `${builder.slice(open + 1, end).trim() ? ', ' : ''}() => {`], [close + 1, close + 1, ')']);
  }
  let result = builder;
  for (const [start, end, value] of edits.sort((a, b) => b[0] - a[0])) {
    result = result.slice(0, start) + value + result.slice(end);
  }
  return result;
}

function harness() {
  const calls = [], videos = [];
  let editPauseFails = false;
  let generatedNotReady = false;
  const node = (...args) => {
    if (typeof args.at(-1) === 'function') args.at(-1)();
    let proxy;
    proxy = new Proxy({}, { get: () => () => proxy });
    return proxy;
  };
  const methods = ['private syncGeneratedPlayback(): void {', 'private onAppBackgroundChange(): void {', 'onPageShow(): void {']
    .map((signature) => { const method = methodBody(source, signature); assert.ok(method, signature); return method; });
  const page = runInNewContext(stripTypeScriptTypes(`class Page { ${methods.join('\n')} ${executablePreview()} } new Page();`), {
    PHASE_EDIT: 'edit', PHASE_EXPORTING: 'exporting',
    setImmersivePageChrome: () => Promise.resolve(),
    Stack: node, Column: node, Text: node, Image: node,
    ImageFit: { Contain: 'contain', Cover: 'cover' },
    Video: (options) => {
      const video = { options }; videos.push(video);
      let proxy;
      proxy = new Proxy({}, { get: (_, name) => (...values) => { video[name] = values; return proxy; } });
      return proxy;
    },
  });
  Object.assign(page, {
    isActive: true, appInBackground: false, phase: 'generated', playing: false,
    clipPath: '/app/cache/movingphoto/clip.mp4', coverPath: '/app/cache/movingphoto/cover.jpg',
    pendingGalleryReturn: true, keepAudio: false, showLockscreen: true,
    ctx: () => ({}), toUri: (path) => path, stageW: () => 200, stageH: () => 432,
    lockscreenOverlay: () => {},
    videoController: {
      pause: () => { calls.push('edit.pause'); if (editPauseFails) throw new Error('not ready'); },
      start: () => calls.push('edit.start'),
    },
    generatedController: {
      pause: () => calls.push('generated.pause'),
      start: () => { calls.push('generated.start'); if (generatedNotReady) throw new Error('not ready'); },
    },
  });
  return { page, calls, videos, failEditPause: () => { editPauseFails = true; },
    setGeneratedNotReady: (value) => { generatedNotReady = value; } };
}

test('returning from Gallery resumes the visible generated clip for generated, saving, result and failed states', () => {
  for (const phase of ['generated', 'saving', 'result', 'failed']) {
    const h = harness(); h.page.phase = phase;
    h.page.appInBackground = true; h.page.onAppBackgroundChange();
    assert.deepEqual(h.calls, ['generated.pause', 'edit.pause']);
    h.calls.length = 0;
    h.page.appInBackground = false; h.page.onAppBackgroundChange();
    assert.deepEqual(h.calls, ['generated.start']);
    h.calls.length = 0; h.page.onPageShow();
    assert.deepEqual(h.calls, ['generated.start']);
    assert.equal(h.page.pendingGalleryReturn, false);
  }
});

test('an unprepared editor player cannot prevent the generated clip from pausing in the background', () => {
  const h = harness(); h.failEditPause(); h.page.appInBackground = true;
  assert.doesNotThrow(() => h.page.onAppBackgroundChange());
  assert.deepEqual(h.calls, ['generated.pause', 'edit.pause']);
});

test('the actual result Video waits for preparation and checks current foreground, lifecycle and visible phase', () => {
  for (const state of [{}, { appInBackground: true }, { isActive: false }, { phase: 'edit' }, { phase: 'exporting' }, { clipPath: '' }]) {
    const h = harness(); h.page.finalPreview();
    const video = h.videos[0];
    assert.equal(video.autoPlay[0], false);
    assert.equal(video.options.controller, h.page.generatedController);
    assert.equal(typeof video.onPrepared[0], 'function');
    Object.assign(h.page, state);
    video.onPrepared[0]();
    assert.deepEqual(h.calls, [Object.keys(state).length === 0 ? 'generated.start' : 'generated.pause']);
  }
});

test('a return before the result player is ready retries only when its prepared callback arrives', () => {
  const h = harness(); h.page.finalPreview(); h.setGeneratedNotReady(true);
  assert.doesNotThrow(() => h.page.onAppBackgroundChange());
  h.setGeneratedNotReady(false); h.videos[0].onPrepared[0]();
  assert.deepEqual(h.calls, ['generated.start', 'generated.start']);
});

test('editing preserves manual pause and only resumes an active playing editor; hidden clips never start', () => {
  for (const active of [true, false]) {
    for (const playing of [true, false]) {
      const h = harness(); h.page.phase = 'edit'; h.page.isActive = active; h.page.playing = playing;
      h.page.onAppBackgroundChange();
      assert.deepEqual(h.calls, active && playing ? ['generated.pause', 'edit.start'] : ['generated.pause']);
    }
  }
});
