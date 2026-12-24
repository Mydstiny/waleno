import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const model = await loadEtsModule(new URL('../../entry/src/main/ets/model/LoopSeamSearch.ets', import.meta.url).pathname);
const source = readFileSync(new URL('../../entry/src/main/ets/services/AnimatedLoopSeamSearchService.ets', import.meta.url), 'utf8');
const executable = stripTypeScriptTypes(source.replace(/import\s*\{[\s\S]*?\}\s*from\s*'[^']+';/g, '').replace(/^export /gm, ''))
  + '\n({searchAnimatedLoopSeam});';
const crop = { x: 0, y: 0, width: 1, height: 1 };
const seamValue = index => index === 0 ? 100 : index === 1 ? 110 : index === 44 ? 80 : index === 45 ? 90 : 180;
function runtime(settings = {}) {
  const calls = { metadata: 0, opened: 0, closed: 0, apngOpened: 0, apngClosed: 0, decoded: [], released: 0,
    reads: 0, scaled: 0, converted: 0, pixels: [], logs: [], preflights: [] };
  const state = { cancelled: false, now: 1000 };
  const info = { width: 32, height: 16, frameCount: 50, delays: Array(50).fill(100), ...settings.info };
  const options = { sourcePath: '/owned/input.gif', startMs: 0, endMs: 5000, crop, cancelled: () => state.cancelled };
  const map = index => {
    let [width, height] = settings.actualSize ?? [Math.min(128, info.width), Math.min(128, info.height)];
    let format = settings.format ?? 2;
    return {
      getImageInfo: async () => ({ size: { width, height }, pixelFormat: format, alphaType: settings.alphaType ?? 1,
        isHdr: settings.hdr ?? false }),
      getPixelBytesNumber: () => settings.capacity ?? width * height * 4 + (settings.capacityPadding ? 128 : 0),
      async scale(x, y) { calls.scaled++; width = Math.round(width * x); height = Math.round(height * y); },
      async convertPixelFormat(value) { assert.equal(value, 2); calls.converted++; format = value; },
      async readPixelsToBuffer(buffer) {
        calls.reads++;
        const pixels = new Uint8Array(buffer); pixels.fill(221);
        for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
          const value = settings.pixel ? settings.pixel(index, x, y) : [seamValue(index), seamValue(index), seamValue(index), 255];
          pixels.set(value, (y * width + x) * 4);
        }
        settings.afterRead?.(state);
      },
      async release() { calls.released++; },
    };
  };
  async function decode(index) {
    calls.decoded.push(index);
    if (settings.failedIndex === index) throw Error('missing source frame');
    const output = map(index);
    if (settings.pending) await settings.pending;
    settings.afterDecode?.(state);
    return output;
  }
  const api = runInNewContext(executable, {
    ...model, ArrayBuffer, Uint8Array, Map, MAX_ANIMATED_SOURCE_FRAMES: 18000,
    Date: { now: () => state.now },
    hilog: { info: (...values) => calls.logs.push(values) },
    describeLoopSeamRgba(bytes, width, height, region) {
      if (width > 1) calls.pixels.push(Array.from(bytes.subarray(0, 4)));
      return model.describeLoopSeamRgba(bytes, width, height, region);
    },
    image: { PixelMapFormat: { RGBA_8888: 2 }, AlphaType: { OPAQUE: 1, PREMUL: 2, UNPREMUL: 3 },
      createImageSource() {
        calls.opened++;
        return { createPixelMap: async request => { assert(request.desiredSize.width <= 128); return await decode(request.index); },
          release: async () => { calls.closed++; } };
      } },
    readAnimatedInfo: async () => { calls.metadata++; settings.afterMetadata?.(state); return { ...info, delays: info.delays.slice() }; },
    openApngDecodeSession: async (_path, cancelled) => {
      calls.apngOpened++; assert.equal(typeof cancelled, 'function');
      if (!settings.apng) return null;
      return { ...info, canDecodeForwardFrames: indices => {
        calls.preflights.push(Array.from(indices));
        return settings.apngBudget ? settings.apngBudget(indices) : !settings.apngBudgetExceeded;
      },
        decodeFrame: async (index, edge) => { assert.equal(edge, 128); return await decode(index); },
        close: () => { calls.apngClosed++; } };
    },
  });
  return { ...api, options, state, calls, info };
}

test('actual animated service compares source pixels, chooses a better endpoint and releases every map', async () => {
  const r = runtime(), match = await r.searchAnimatedLoopSeam(r.options);
  assert.equal(match.improved, true); assert.equal(match.endMs, 4600); assert.equal(match.trimmedMs, 400);
  assert.equal(match.score, 0); assert.equal(r.calls.opened, 1); assert.equal(r.calls.closed, 1);
  assert(r.calls.decoded.length <= 20); assert.equal(r.calls.released, r.calls.decoded.length);
  assert.deepEqual(r.calls.decoded, [...new Set(r.calls.decoded)].sort((a,b) => a-b));
});

test('APNG uses a single forward-only compositor, without repeated backwards full-canvas replay', async () => {
  const r = runtime({ apng: true }); await r.searchAnimatedLoopSeam(r.options);
  assert.equal(r.calls.apngOpened, 1); assert.equal(r.calls.apngClosed, 1); assert.equal(r.calls.opened, 0);
  assert.deepEqual(r.calls.decoded, [...new Set(r.calls.decoded)].sort((a,b) => a-b));
  assert.equal(r.calls.released, r.calls.decoded.length);
});

test('variable delays and nonzero subranges sample exact source frames, deduplicating held images', async () => {
  const delays = [1000, 40, 20, 2000, 1400, 540];
  const r = runtime({ info: { frameCount: 6, delays } }); Object.assign(r.options, { startMs: 1000, endMs: 4877 });
  const expected = time => { let end = 0; return delays.findIndex(delay => (end += Math.max(1,delay)) > time); };
  const times = [1000,1100,...model.loopSeamEndpoints(1000,4877).flatMap(end => [end-200,end-100])];
  await r.searchAnimatedLoopSeam(r.options);
  assert.deepEqual(r.calls.decoded,[...new Set(times.map(expected))].sort((a,b) => a-b));
  assert(r.calls.decoded.length < times.length); assert(!r.calls.decoded.includes(0));
});

test('unknown delay metadata follows the same30fps fallback as production export sampling', async () => {
  const r = runtime({ info: { frameCount: 150, delays: [] } });
  await r.searchAnimatedLoopSeam(r.options);
  const times = [0,100,...model.loopSeamEndpoints(0,5000).flatMap(end => [end-200,end-100])];
  assert.deepEqual(r.calls.decoded,[...new Set(times.map(t => Math.floor(t/(1000/30))))].sort((a,b) => a-b));
});

test('crop matching uses spatial content and ignores a mismatched outside region', async () => {
  const r = runtime({ pixel: (index,x) => { const v=x<16 ? seamValue(index) : (index*83)%255;return [v,v,v,255]; } });
  r.options.crop = { ...crop,width:.5 };
  const match = await r.searchAnimatedLoopSeam(r.options);assert.equal(match.endMs,4600);assert.equal(match.score,0);
});

test('transparent and premultiplied inputs match the same visible black-composited pixels as export', async () => {
  for (const [alphaType, pixel, expected] of [
    [3, () => [200,100,50,128], [100,50,25,255]],
    [2, () => [100,50,25,128], [100,50,25,255]],
    [3, index => [index*3%255,180,240,0], [0,0,0,255]],
  ]) {
    const r = runtime({ alphaType, pixel, capacityPadding:true });
    const match = await r.searchAnimatedLoopSeam(r.options);assert.equal(match.improved,false);assert.equal(match.score,0);
    assert(r.calls.pixels.every(p => p.every((value,i) => value===expected[i])));
  }
});

test('an ignored desiredSize is scaled before reading small RGBA storage, and other formats are converted', async () => {
  const r=runtime({actualSize:[320,160],format:4});await r.searchAnimatedLoopSeam(r.options);
  assert.equal(r.calls.scaled,r.calls.decoded.length);assert.equal(r.calls.converted,r.calls.decoded.length);
});

test('bad metadata, unsupported layouts and invalid crops fail before reading pixel buffers', async () => {
  for (const settings of [{info:{frameCount:1}}, {info:{frameCount:18001}}, {info:{delays:[100]}},
    {info:{delays:Array(50).fill(NaN)}}, {info:{width:0}}, {hdr:true}, {capacity:2}, {alphaType:0},
    {actualSize:[8192,8192]}]) {
    const r=runtime(settings);await assert.rejects(r.searchAnimatedLoopSeam(r.options));
    assert.equal(r.calls.reads,0);assert.equal(r.calls.closed,r.calls.opened);assert.equal(r.calls.released,r.calls.decoded.length);
  }
  const r=runtime();r.options.crop={...crop,x:.9};await assert.rejects(r.searchAnimatedLoopSeam(r.options));
  assert.equal(r.calls.metadata,0);
});

test('cancel before metadata and during a pending decode neither publishes nor retains maps or sessions', async () => {
  const before=runtime();before.state.cancelled=true;await assert.rejects(before.searchAnimatedLoopSeam(before.options),/已取消/);
  assert.equal(before.calls.metadata,0);
  let resolve;const pending=new Promise(done=>{resolve=done;});const r=runtime({pending});
  const task=r.searchAnimatedLoopSeam(r.options);await new Promise(setImmediate);r.state.cancelled=true;resolve();
  await assert.rejects(task,/已取消/);assert.equal(r.calls.reads,0);assert.equal(r.calls.released,1);assert.equal(r.calls.closed,1);
});

test('late cancellation, deadline and decode failures release resources without publishing a fallback match', async () => {
  for(const settings of [{afterMetadata:s=>{s.cancelled=true;}}, {afterMetadata:s=>{s.now+=45001;}},
    {afterRead:s=>{s.cancelled=true;}}, {failedIndex:1}, {apng:true,failedIndex:1}]) {
    const r=runtime(settings);await assert.rejects(r.searchAnimatedLoopSeam(r.options));
    assert.equal(r.calls.closed,r.calls.opened);
    assert.equal(r.calls.released,r.calls.decoded.length-(settings.failedIndex===undefined?0:1));
    if(settings.apng)assert.equal(r.calls.apngClosed,1);
  }
});

const pageSource=readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets',import.meta.url));
const signatures=['private async findLoopSeam(short: boolean = false): Promise<void> {','private async suggestAdaptive(): Promise<void> {',
  'private cancelSeamSearch(): void {'];
const pageScript=stripTypeScriptTypes(`class Page { ${signatures.map(s=>methodBody(pageSource,s)).join('\n')} }new Page();`);
function pageRuntime(search=async()=>({startMs:1000,endMs:4600,improved:true,score:0,trimmedMs:400})) {
  const calls={animated:[],video:[]},state={pro:true,revision:1};
  const run=kind=>async options=>{calls[kind].push(options);return await search(options);};
  const page=runInNewContext(pageScript,{searchAnimatedLoopSeam:run('animated'),searchVideoLoopSeam:run('video'),
    PreparedVideoError:class extends Error {},
    prepareVideoSource:async(_ctx,path)=>({path,timelineOffsetUs:0,current:()=>true,release:()=>{}}),
    inspectVideoTransitionCapacity:async()=>null,
    motionVideoTransitionLimit:exportPolicy.motionVideoTransitionLimit,
    adaptiveMotionPlan:adaptive.adaptiveMotionPlan,wallpaperProSnapshot:()=>({...state}),
    wallpaperProStillCurrent:snapshot=>snapshot.pro&&state.pro&&snapshot.revision===state.revision});
  Object.assign(page,{advancedMotion:true,motionProAvailable:true,active:true,blocked:()=>page.analyzingSeam,appInBackground:false,analyzingSeam:false,
    sourceKind:'animated',sourcePath:'/owned/source.gif',sourceDuration:5000,startMs:1000,sourceEndMs:0,seamGeneration:0,
    sourceW:320,sourceH:200,sourceVideoInfo:null,quality:'smooth60',audioRoute:()=>false,pausePreview:()=>{},
    ctx:()=>({cacheDir:'/owned/cache'}),sourceEnd:()=>page.sourceEndMs||5000,
    layout:()=>({srcX:80,srcY:0,srcW:160,srcH:200,outW:2560,outH:1600})});
  return {page,calls,state};
}
