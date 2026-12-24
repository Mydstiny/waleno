import assert from 'node:assert/strict';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source = readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets', import.meta.url));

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

// Interpret the actual ArkUI container tree and modifier receivers. Layout values are
// opaque; unlike a count/regex assertion, this tracks which FrameNode owns each sheet.
function executableBuild() {
  const build = methodBody(source, 'build() {');
  assert.ok(build);
  const edits = [];
  for (const match of build.matchAll(/\b(?:Stack|Column)\(/g)) {
    const open = match.index + match[0].length - 1;
    const end = matchingEnd(build, open, '(', ')');
    let body = end + 1;
    while (/\s/.test(build[body] ?? '')) body++;
    if (build[body] !== '{') continue;
    const close = matchingEnd(build, body, '{', '}');
    const comma = build.slice(open + 1, end).trim() ? ', ' : '';
    edits.push([end, body + 1, `${comma}() => {`], [close + 1, close + 1, ')']);
  }
  let result = build;
  for (const [start, end, value] of edits.sort((a, b) => b[0] - a[0])) {
    result = result.slice(0, start) + value + result.slice(end);
  }
  return `class Page { ${result.replace(/\$\$this\./g, 'this.')} } new Page();`;
}

function harness() {
  let stack = [];
  let roots = [];
  let bindings = [];
  const visible = new Map();
  function node(...args) {
    const siblings = stack.length ? stack.at(-1).children : roots;
    const host = { id: `${stack.at(-1)?.id ?? 'root'}/${siblings.length}`, children: [] };
    siblings.push(host);
    const body = args.at(-1);
    if (typeof body === 'function') { stack.push(host); body(); stack.pop(); }
    let proxy;
    proxy = new Proxy({}, { get: (_, name) => (...values) => {
      if (name === 'bindSheet') {
        const [show, content, options] = values;
        bindings.push({ host: host.id, show, content, options });
        // ArkUI OverlayManager keys sheets by the target node ID, even for false.
        if (show) visible.set(host.id, content);
        else visible.delete(host.id);
      }
      return proxy;
    } });
    return proxy;
  }
  const page = runInNewContext(executableBuild(), {
    Stack: node, Column: node, Blank: node, WpStateView: node,
    Alignment: { Top: 'top' }, HitTestMode: { None: 'none', Transparent: 'transparent' },
    SheetSize: { FIT_CONTENT: 'fit' }, SheetType: { BOTTOM: 'bottom' },
    wpSheetType: () => 'bottom', wpSheetWidth: () => undefined,
    Color: { Transparent: 'transparent' }, BlurStyle: { NONE: 'none' },
    SafeAreaType: { SYSTEM: 'system' }, SafeAreaEdge: { TOP: 'top', BOTTOM: 'bottom' },
    WpStateKind: { Error: 'error' }, currentPalette: () => ({ bg: 'background' }), HorizontalAlign: { Center: 'center' },
    router: { back: () => {} }, mistVeilLayer: () => {},
  });
  Object.assign(page, {
    mist: { amount: 0 },
    filePath: '/app/files/wallpapers/original.jpg', pathError: '', controlsVisible: true,
    limitedNotice: '', showWallpaperSaveSheet:false, showNoticeSheet: false, noticeGalleryUri: '', showImageExportFormatSheet: false,
    previewStage: () => {}, topChrome: () => {}, bottomPanel: () => {}, limitedBanner: () => {}, isWideScreen: () => false,
    noticeSheet: () => 'notice', imageExportFormatSheet: () => 'format',wallpaperSaveSheet:()=> 'wallpaper',discardPreparedWallpaper:()=>{},
  });
  return { page, visible, render() {
    stack = []; roots = []; bindings = [];
    page.build();
    return bindings;
  } };
}

test('notice and format sheets use different hosts, so an inactive binding cannot dismiss the active sheet', () => {
  const h = harness();
  for (const content of ['notice', 'format','wallpaper']) {
    h.page.showWallpaperSaveSheet=content==='wallpaper';
    h.page.showNoticeSheet = content === 'notice';
    h.page.showImageExportFormatSheet = content === 'format';
    const bindings = h.render();
    assert.equal(bindings.length, 3);
    assert.equal(new Set(bindings.map((binding) => binding.host)).size, 3);
    assert.deepEqual([...h.visible.values()], [content]);
    h.render();
    assert.deepEqual([...h.visible.values()], [content], 'unrelated rerenders retain the open sheet');
  }
});

test('both sheet hosts remain mounted across hidden controls, limited notices and invalid preview paths', () => {
  const h = harness();
  const hosts = h.render().map(({ content, host }) => [content, host]);
  for (const changes of [
    { controlsVisible: false }, { limitedNotice: 'Limited source' }, { filePath: '', pathError: 'Invalid file' },
  ]) {
    Object.assign(h.page, changes);
    assert.deepEqual(h.render().map(({ content, host }) => [content, host]), hosts);
  }
});

test('each sheet disappearance resets only its own visibility state', () => {
  const h = harness();
  for (const content of ['notice', 'format']) {
    h.page.showNoticeSheet = true;
    h.page.showImageExportFormatSheet = true;
    h.render().find((binding) => binding.content === content).options.onDisappear();
    assert.equal(h.page.showNoticeSheet, content !== 'notice');
    assert.equal(h.page.showImageExportFormatSheet, content !== 'format');
  }
});
