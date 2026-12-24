import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';
import { loadEtsModule } from './ets-module.mjs';

const ets = new URL('../../entry/src/main/ets/', import.meta.url);
const plan = await loadEtsModule(new URL('model/LiveClipPlan.ets', ets).pathname);
const runtime = await loadEtsModule(new URL('model/WebWallpaperRuntime.ets', ets).pathname);

/** 真实时间由测试推进的最小浏览器环境。 */
function browser(properties = '{}') {
  let time = 1000, id = 1;
  const rafs = new Map(), timers = new Map(), loads = [], animations = [];
  const window = {
    performance: { now: () => time }, console, Promise, Map, Array, Object, Math, Number, Function, String, isNaN,
    requestAnimationFrame: fn => { rafs.set(id, fn); return id++; }, cancelAnimationFrame: i => rafs.delete(i),
    setTimeout: (fn, ms = 0) => { timers.set(id, { fn, due: time + ms }); return id++; }, clearTimeout: i => timers.delete(i),
    setInterval: () => { throw new Error('页面定时器不应直接使用真实 setInterval'); }, clearInterval: () => {},
    addEventListener: (name, fn) => { if (name === 'load') loads.push(fn); },
    document: { getAnimations: () => animations, querySelectorAll: () => [] },
  };
  class FakeDate extends Date { static now() { return 5_000_000 + time; } constructor(...a) { super(...(a.length ? a : [5_000_000 + time])); } }
  window.Date = FakeDate;
  window.window = window;
  vm.createContext(window);
  vm.runInContext(runtime.webRuntimeScript(properties), window);
  return {
    window, animations, load: () => loads.forEach(fn => fn()),
    pass(ms) {
      for (const end = time + ms; time < end;) {
        time += 1;
        for (const [key, t] of [...timers]) if (t.due <= time) { timers.delete(key); t.fn(); }
        if (time % 16 === 0) { const now = [...rafs.values()]; rafs.clear(); now.forEach(fn => fn(time)); }
      }
    },
  };
}

test('during conversion every page clock moves only by the requested frame time', async () => {
  const b = browser(), w = b.window, seen = [];
  let ticks = 0, once = 0;
  w.setInterval(() => { ticks += 1; }, 100);
  w.setTimeout(() => { once += 1; }, 250);
  const loop = t => { seen.push(t); w.requestAnimationFrame(loop); };
  w.requestAnimationFrame(loop);
  const animation = { playState: 'running', currentTime: 40, playbackRate: 2, pause() { this.playState = 'paused'; }, play() { this.playState = 'running'; } };
  b.animations.push(animation);
  w.__walenoClock.hold();
  const start = w.performance.now(), date = w.Date.now();
  b.pass(5000);
  assert.equal(w.performance.now(), start, 'real time must not leak in');
  assert.equal(ticks + once, 0);
  seen.length = 0;
  for (let i = 0; i < 30; i++) { b.pass(37); await w.__walenoClock.step(1000 / 30); }
  assert.ok(Math.abs(w.performance.now() - start - 1000) < 1e-6);
  assert.ok(Math.abs(w.Date.now() - date - 1000) <= 1);
  assert.equal(ticks, 10);
  assert.equal(once, 1);
  assert.equal(seen.length, 30);
  assert.ok(Math.abs(animation.currentTime - 2040) < 1e-6, 'CSS animation follows with its own playback rate');
  w.__walenoClock.release();
  const resumed = w.performance.now();
  assert.ok(Math.abs(resumed - start - 1000) < 1e-6, 'no jump after conversion');
  b.pass(520);
  assert.equal(ticks, 15);
  assert.equal(animation.playState, 'running');
});

test('cancelled frames and timers never run, and a throwing callback does not stop the frame', async () => {
  const b = browser(), w = b.window;
  let ran = 0;
  w.cancelAnimationFrame(w.requestAnimationFrame(() => { ran += 1; }));
  w.clearInterval(w.setInterval(() => { ran += 1; }, 10));
  w.setTimeout(() => { throw new Error('page bug'); }, 5);
  w.setTimeout(() => { ran += 100; }, 6);
  w.__walenoClock.hold();
  await w.__walenoClock.step(20);
  assert.equal(ran, 100);
});

test('author properties reach the page as data and cannot break out of the script', () => {
  const manifest = JSON.stringify({ general: { properties: { schemecolor: { value: '1 0 0' }, evil: { value: '</script>\u2028alert(1)' } } } });
  const text = runtime.webWallpaperProperties(manifest);
  assert.doesNotMatch(runtime.webRuntimeScript(text), /<\/script>|\u2028/);
  const b = browser(text);
  let got = null;
  b.window.wallpaperPropertyListener = { applyUserProperties: p => { got = p; } };
  b.load();
  assert.equal(got.schemecolor.value, '1 0 0');
  assert.equal(got.evil.value, '</script>\u2028alert(1)');
  for (const bad of ['', '[]', 'null', '{"general":{"properties":[1]}}', '{"general":1}']) assert.equal(runtime.webWallpaperProperties(bad), '{}');
});

test('clip sizes stay even, keep the aspect ratio and refuse unusable input', () => {
  assert.deepEqual({ ...plan.planLiveClip(2560, 1600, 1920, 60, 5, true) }, { width: 1920, height: 1200, fps: 60, frames: 300 });
  assert.deepEqual({ ...plan.planLiveClip(1080, 2412, 2560, 30, 3, false) }, { width: 1080, height: 2412, fps: 30, frames: 90 });
  const odd = plan.planLiveClip(1081, 1921, 1921, 30, 1, false);
  assert.equal(odd.width % 2 + odd.height % 2, 0);
  for (const size of [[0, 100], [100, NaN], [-1, 5], [7000, 10]]) assert.equal(plan.planLiveClip(size[0], size[1], 1920, 30, 5, true), null);
});

test('scene and web previews share the conversion panel and always hand control back', () => {
  const read = name => readFileSync(new URL(name, ets), 'utf8');
  const panel = read('components/LiveConvertPanel.ets');
  assert.match(panel, /this\.end\(\);\s*this\.converting = false;/);
  assert.match(panel, /if \(this\.suspended && this\.converting\) \{ this\.cancelled = true; \}/);
  for (const page of ['pages/SceneStudioPage.ets', 'pages/SandboxWebPage.ets']) assert.match(read(page), /LiveConvertPanel\(\{/);
  assert.match(read('pages/SandboxWebPage.ets'), /renderMode: RenderMode\.SYNC_RENDER/, 'Canvas and WebGL content must be part of the snapshot');
  assert.doesNotMatch(read('pages/SandboxWebPage.ets'), /await this\.webController\.runJavaScript/, 'page scripts may never settle and need a time limit');
  assert.match(read('pages/SceneStudioPage.ets'), /aboutToDisappear\(\): void \{[\s\S]*?this\.engine\?\.close\(\);/);
  assert.doesNotMatch(readFileSync(new URL('../cpp/wpscene/session.cpp', ets), 'utf8'), /eglTerminate\(/);
});
