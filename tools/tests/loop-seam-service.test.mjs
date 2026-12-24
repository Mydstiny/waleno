import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const model = await loadEtsModule(new URL('../../entry/src/main/ets/model/LoopSeamSearch.ets', import.meta.url).pathname);
const service = readFileSync(new URL('../../entry/src/main/ets/services/LoopSeamSearchService.ets', import.meta.url), 'utf8');
const executable = stripTypeScriptTypes(service.replace(/import\s*\{[\s\S]*?\}\s*from\s*'[^']+';/g, '')
  .replaceAll('export async function ', 'async function ') + '\n({searchVideoLoopSeam,suggestShortClip});');

function serviceRuntime(settings = {}) {
  const calls = { opened: 0, closed: 0, released: 0, converted: 0, reads: 0, times: [] };
  const state = { cancelled: false };
  const map = () => ({
    getImageInfo: async () => ({ size: { width: settings.oversized ? 400 : 32, height: 16 }, pixelFormat: 3 }),
    getPixelBytesNumber: () => 32 * 16 * 4,
    readPixelsToBuffer: async buffer => {
      calls.reads++; const bytes = new Uint8Array(buffer), time = calls.times.at(-1);
      bytes.fill(settings.pixelValue?.(time) ?? 100);
      if (settings.pixel) for (let y = 0; y < 16; y++) for (let x = 0; x < 32; x++) {
        bytes.set(settings.pixel(time, x, y), (y * 32 + x) * 4);
      }
    },
    release: async () => { calls.released++; },
  });
  class Session {
    async open(_path, edge) { calls.opened++; assert.equal(edge, 128); return !settings.openFailure; }
    async fetch(time) {
      calls.times.push(time);
      if (settings.missingFrame) return null;
      if (settings.firstTransient && calls.times.length === 1) return null;
      if (settings.pending) return await settings.pending;
      return map();
    }
    async close() { calls.closed++; }
  }
  const api = runInNewContext(executable, { ...model, hilog:{info(){}}, image: { PixelMapFormat: { RGBA_8888: 3 } },
    VideoFrameSession: Session, ArrayBuffer, Uint8Array, setTimeout });
  const options = { sourcePath: '/owned/source.mp4', info: { width: 128, height: 64, durationMs: 5000 },
    startMs: 1000, endMs: 5000, crop: { x: 0, y: 0, width: 1, height: 1 }, cancelled: () => state.cancelled };
  return { ...api, calls, options, state, map };
}

test('seam service reuses one session, bounds work, releases every map and keeps static intervals', async () => {
  const r = serviceRuntime(); const result = await r.searchVideoLoopSeam(r.options);
  assert.equal(result.improved, false); assert.equal(result.endMs, 5000);
  assert.equal(r.calls.opened, 1); assert.equal(r.calls.closed, 1);
  assert(r.calls.times.length <= 20);
  assert.equal(r.calls.released, r.calls.times.length);
  assert(r.calls.times.every(t => t >= 1000 && t < 5000));
});

test('cancellation after an awaited frame releases it and closes the decoder', async () => {
  let resolve; const pending = new Promise(done => { resolve = done; });
  const r = serviceRuntime({ pending }); const task = r.searchVideoLoopSeam(r.options);
  await new Promise(setImmediate); r.state.cancelled = true; resolve(r.map());
  await assert.rejects(task, /已取消/);
  assert.equal(r.calls.reads, 0); assert.equal(r.calls.released, 1); assert.equal(r.calls.closed, 1);
});

test('oversized decoder output is rejected before allocating pixel storage', async () => {
  const r = serviceRuntime({ oversized: true });
  await assert.rejects(r.searchVideoLoopSeam(r.options), /大小限制/);
  assert.equal(r.calls.reads, 0); assert.equal(r.calls.released, 1); assert.equal(r.calls.closed, 1);
});

test('missing frames and open failures close their session without publishing a match', async () => {
  for (const settings of [{ missingFrame: true }, { openFailure: true }]) {
    const r = serviceRuntime(settings); await assert.rejects(r.searchVideoLoopSeam(r.options));
    assert.equal(r.calls.closed, 1); assert.equal(r.calls.reads, 0);
  }
});

test('a transient empty frame is retried at the same timestamp, never replaced by another frame', async () => {
  const r = serviceRuntime({ firstTransient: true }); await r.searchVideoLoopSeam(r.options);
  assert.equal(r.calls.times[0], r.calls.times[1]);
  assert.equal(r.calls.released, r.calls.times.length - 1); assert.equal(r.calls.closed, 1);
});

const access = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionAccessPolicy.ets', import.meta.url).pathname);
const pageSource = readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets', import.meta.url));
const signatures = ['private blocked(): boolean {', 'private sourceEnd(): number {',
  'private async findLoopSeam(short: boolean = false): Promise<void> {', 'private cancelSeamSearch(): void {',
  'private applySeamSuggestion(): void {', 'private setSourceEnd(value: number, snap: boolean = true): void {',
  'private invalidateOutput(): void {', 'onPageHide(): void {'];
const pageExecutable = stripTypeScriptTypes(`class Page { ${signatures.map(s => methodBody(pageSource, s)).join('\n')} }\nnew Page();`);
const match = { startMs: 1000, endMs: 4577, trimmedMs: 400, baselineScore: 0.3, score: 0.02,
  improvement: 0.9, improved: true };
function pageRuntime(search = async () => match) {
  const calls = { search: [], cleared: 0, sought: 0, paused: 0 };
  const page = runInNewContext(pageExecutable, { ...access, MIN_PLAY_MS: 1000,
    PreparedVideoError:class extends Error {},cancelMovingClip:()=>{},
    prepareVideoSource:async(_ctx,path)=>({path,timelineOffsetUs:0,current:()=>true,release:()=>{}}),
    searchVideoLoopSeam: async options => { calls.search.push(options); return await search(options); } });
  Object.assign(page, { active: true, stage: 'edit', saving: false, analyzingSeam: false, appInBackground: false,
    seamGeneration: 0, seamStatus: '', seamSuggestion: null, sourceKind: 'video', sourcePath: '/owned/video.mp4',
    sourceDuration: 4977, sourceEndMs: 0, startMs: 1000, playMs: 6000, coverOffsetMs: 0,
    sourceVideoInfo: { width: 200, height: 100, durationMs: 4977 }, sourceW: 200, sourceH: 100,
    ctx:()=>({}),audioRoute: () => false, layout: () => ({ srcX: 50, srcY: 0, srcW: 100, srcH: 100 }),
    clampPlay: value => value, clipLengthMs: () => 6000, clearOutput: () => { calls.cleared++; },
    syncPlayLength: () => {},
    seekPreview: () => { calls.sought++; }, pausePreview: () => { calls.paused++; } });
  return { page, calls };
}

test('page publishes a proposal without trimming, then applies its exact analyzed endpoint only on action', async () => {
  const { page, calls } = pageRuntime(); await page.findLoopSeam();
  assert.equal(page.sourceEndMs, 0); assert.equal(page.seamSuggestion, match);
  assert.equal(calls.search[0].crop.x, 0.25); assert.equal(calls.search[0].crop.width, 0.5);
  page.applySeamSuggestion();
  assert.equal(page.sourceEndMs, 4577, 'do not snap an analyzed endpoint to a different time');
  assert.equal(page.seamSuggestion, null); assert.equal(calls.sought, 1);
});

test('page cancellation ignores a late completed proposal and keeps the original source range', async () => {
  let resolve; const pending = new Promise(done => { resolve = done; });
  const { page, calls } = pageRuntime(async () => await pending);
  const work = page.findLoopSeam(); assert.equal(page.analyzingSeam, true);
  await new Promise(setImmediate);assert.equal(calls.search.length,1);
  page.cancelSeamSearch(); assert.equal(calls.search[0].cancelled(), true); resolve(match); await work;
  assert.equal(page.sourceEndMs, 0); assert.equal(page.seamSuggestion, null); assert.equal(page.analyzingSeam, false);
});

test('hiding the page invalidates the search, blocks re-entry while pending, and releases its UI lock', async () => {
  let resolve; const pending = new Promise(done => { resolve = done; });
  const { page, calls } = pageRuntime(async () => await pending); const task = page.findLoopSeam();
  await new Promise(setImmediate);assert.equal(calls.search.length,1);
  assert.equal(calls.paused, 1, 'analysis pauses video preview before decoding');
  page.onPageHide(); await page.findLoopSeam();
  assert.equal(calls.search.length, 1); assert.equal(calls.paused, 2);
  resolve(match); await task; assert.equal(page.seamSuggestion, null); assert.equal(page.analyzingSeam, false);
});

test('seam failures leave parameters intact and do not block subsequent generation', async () => {
  const { page } = pageRuntime(async () => { throw new Error('decode'); }); await page.findLoopSeam();
  assert.equal(page.sourceEndMs, 0); assert.equal(page.analyzingSeam, false); assert.equal(page.blocked(), false);
  assert.match(page.seamStatus, /手动调整/);
});

test('parameter invalidation removes an old suggestion and paired audio does not start seam search', async () => {
  const { page, calls } = pageRuntime(); await page.findLoopSeam(); page.invalidateOutput();
  assert.equal(page.seamSuggestion, null);
  page.audioRoute = () => true; await page.findLoopSeam(); assert.equal(calls.search.length, 1);
});

test('short clip proposal stays in bounds, ignores dark frames and releases the entire session', async () => {
  const r = serviceRuntime({pixelValue: t => t < 1800 ? 0 : Math.round(70 + t / 100)});
  const start = await r.suggestShortClip(r.options);
  assert.ok(start >= 1800 && start <= 3000);
  assert.equal(r.calls.closed,1);
  assert.equal(r.calls.reads,30);
  assert.equal(r.calls.released,r.calls.reads);
  const flat = serviceRuntime();
  assert.equal(await flat.suggestShortClip(flat.options),-1);
  flat.state.cancelled=true;
  await assert.rejects(flat.suggestShortClip(flat.options),/取消/);
  assert.equal(flat.calls.closed,2);
});
