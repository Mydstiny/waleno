import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source = readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets', import.meta.url));
const body = methodBody(source, 'private async generate(): Promise<void> {');
assert.ok(body);
const note = methodBody(source, 'private interpolationSummary(result: ClipResult): string {');
const executable = stripTypeScriptTypes(`class Page { ${body} ${note} }\nnew Page();`);
const nativeOk = { ok: true, code: 'ok', frames: 60, durationMs: 30000 };
const resample = { ok: false, code: 'resampleRequired', message: 'resample' };
const sampled = { ok: true, frames: 60, durationMs: 30000 };

function runtime(native = nativeOk, sequence = sampled, extra = {}, preparation = null) {
  const calls = { native: [], sequence: [], cover: [], container: [], removed: [], color: [], released: [] };
  const plan = { sourceDurationMs: 700, sourceStartMs: 0, durationMs: 30000,
    cycleDurationMs: 700, frameCount: 60, fps: 2, seam: 'cut', quality: 'compatibility' };
  const page = runInNewContext(executable, {
    PreparedVideoError:class extends Error {},
    beginMediaDiagnostics:()=>1, updateMediaDiagnostics(){}, updateMediaSourceRate(){}, mediaFailureStage:()=> 'encoderSetup',
    recordMotionObservation(){},
    prepareVideoSource:async(_ctx,path,...args)=>{
      calls.color.push({path,args});
      return preparation!==null?await preparation:
        {path,timelineOffsetUs:0,toneMapped:false,current:()=>true,release:()=>{calls.released.push(path);}};
    },
    assertMotionPlanLimits() {},
    movingPhotoWorkDir: () => '/cache/movingphoto',
    exportMovingClip: async (...args) => { calls.native.push(args); return await native; },
    exportMotionTimeline: async (options, timeline) => { calls.sequence.push({ ...options, timeline }); return await sequence; },
    generateCover: async (...args) => { calls.cover.push(args); return true; },
    exportSingleFileMovingPhoto: async (...args) => {
      calls.container.push(args); return { ok: true, path: '/cache/owned.jpg', bytes: 1024 };
    },
    removeWorkFile: (_ctx, path) => { calls.removed.push(path); },
    removeSingleFileMovingPhoto: (path) => { if (path) calls.removed.push(path); },
  });
  Object.assign(page, {
    active: true, generation: 0, stage: 'edit', sourceDuration: 700, sourceKind: 'video',
    sourcePath: '/owned/source.mp4', sourceW: 1080, sourceH: 2340, playMs: 30000,
    startMs: 0, coverOffsetMs: 0, outputPath: '', clipPath: '', outputSummary: '',
    motionInterpolation: false, outputInterpolationSummary: '', tr: text => text,
    blocked: () => false, plan: () => plan, clearOutput: () => {}, ctx: () => ({}),
    audioRoute: () => false, needsRepeat: () => true,
    measuredBitrate: () => 0,
    layout: () => ({ srcX: 0, srcY: 0, srcW: 1080, srcH: 2340,
      outW: 1080, outH: 2340, dstW: 1080, dstH: 2340 }),
    ...extra,
  });
  return { page, calls, plan };
}

test('resampling-required repeat keeps the full timeline and completes normal JPG packaging', async () => {
  const { page, calls, plan } = runtime(resample);
  await page.generate();
  assert.equal(calls.native.length, 1);
  assert.equal(calls.sequence.length, 1);
  assert.equal(calls.sequence[0].timeline, plan);
  assert.equal(calls.sequence[0].timeline.frameCount, 60);
  assert.equal(calls.sequence[0].sourceKind, 'video');
  assert.equal(calls.sequence[0].outputPath, calls.native[0][1]);
  assert.equal(calls.sequence[0].cancelled(), false);
  assert.equal(calls.cover.length, 1);
  assert.equal(calls.container.length, 1);
  assert.equal(page.stage, 'ready');
  assert.match(page.outputSummary, /60 帧/);
  assert.equal(page.outputPath, '/cache/owned.jpg');
  assert(!calls.removed.includes(page.clipPath));
});

test('summary shows the measured average beside the encoder target and omits it when unreadable', async () => {
  const native = { ...nativeOk, encoderBitrate: 8000000 };
  const measured = [];
  const shown = runtime(native, sampled, { measuredBitrate: path => { measured.push(path); return 5250000; } });
  await shown.page.generate();
  assert.match(shown.page.outputSummary, /编码目标 8\.00 Mbps · 实际平均 5\.25 Mbps/);
  assert.deepEqual(measured, [shown.calls.native[0][1]]);
  const hidden = runtime(native);
  await hidden.page.generate();
  assert.match(hidden.page.outputSummary, /编码目标 8\.00 Mbps/);
  assert.doesNotMatch(hidden.page.outputSummary, /实际平均/);
});

test('aligned repeat retains the native-only path', async () => {
  const { page, calls } = runtime();
  await page.generate();
  assert.equal(calls.native.length, 1);
  assert.equal(calls.sequence.length, 0);
  assert.equal(page.stage, 'ready');
});

test('one prepared HDR lease supplies native and fallback routes without shifting the selected interval or original source',async()=>{
 for(const seam of ['cut','crossfade'])for(const fallback of [false,true]) {
  let released=0;
  const prepared={path:'/cache/prepared.mp4',timelineOffsetUs:2002000,toneMapped:true,current:()=>true,release:()=>{released++;}};
  const {page,calls,plan}=runtime(fallback?resample:nativeOk,sampled,{startMs:2301,sourceDuration:5000},prepared);
  Object.assign(plan,{sourceStartMs:2301,sourceDurationMs:2408,seam});
  await page.generate();assert.equal(page.stage,'ready');assert.equal(calls.color.length,1);
  assert.deepEqual(calls.color[0].args.slice(0,2),[2301,4709]);
  for(const args of calls.native){assert.equal(args[0],prepared.path);assert.equal(args[2],2301);assert.equal(args[13],2002000);}
  for(const options of calls.sequence){assert.equal(options.sourcePath,prepared.path);assert.equal(options.inputTimelineOffsetUs,2002000);}
  assert.equal(page.sourcePath,'/owned/source.mp4');assert.equal(plan.sourceStartMs,2301);
  assert.match(page.outputSummary,/HDR→SDR/);assert.equal(released,1);
 }
});

test('cancellation or page exit during pending color preparation publishes no output and releases only after completion',async()=>{
 for(const action of ['cancel','exit']) {
  let resolve,released=0;const pending=new Promise(done=>{resolve=done;});
  const {page,calls}=runtime(nativeOk,sampled,{},pending);
  const task=page.generate();assert.equal(calls.color.length,1);
  page.generation++;if(action==='exit')page.active=false;
  assert.equal(released,0);assert.equal(calls.native.length,0);
  resolve({path:'/cache/prepared.mp4',timelineOffsetUs:0,toneMapped:true,current:()=>true,release:()=>{released++;}});
  await task;assert.equal(released,1);assert.equal(calls.native.length,0);assert.equal(calls.sequence.length,0);
  assert.equal(calls.container.length,0);assert.equal(page.outputPath,'');if(action==='cancel')assert.equal(page.stage,'edit');
 }
});

test('replacing the original file during encoding discards the prepared-source result before cover or packaging',async()=>{
 let resolve,current=true,released=0;const pending=new Promise(done=>{resolve=done;});
 const lease={path:'/cache/prepared.mp4',timelineOffsetUs:0,toneMapped:true,current:()=>current,release:()=>{released++;}};
 const {page,calls}=runtime(pending,sampled,{},lease);const task=page.generate();
 await new Promise(setImmediate);assert.equal(calls.native.length,1);current=false;resolve(nativeOk);await task;
 assert.equal(calls.cover.length,0);assert.equal(calls.container.length,0);assert.equal(released,1);
 assert.equal(page.stage,'edit');assert.match(page.statusText,/源视频已变化/);
 assert(calls.removed.includes(calls.native[0][1]));
});

test('enabled60fps export reports actual one-cycle predictions instead of multiplying repetitions', async () => {
 const native={...nativeOk,frames:306,durationMs:5100,interpolatedFrames:51,interpolationFallback:''};
 for (const seam of ['cut','crossfade']) {
  const h=runtime(native,native,{motionInterpolation:true});
  Object.assign(h.plan,{quality:'smooth60',sourceDurationMs:2000,durationMs:5100,frameCount:306,fps:60,seam});
  await h.page.generate();assert.equal(h.page.stage,'ready');
  if (seam==='cut') assert.equal(h.calls.native[0][12],true);
  else assert.equal(h.calls.sequence[0].motionInterpolation,true);
  assert.match(h.page.outputInterpolationSummary,/单轮新增 51 帧/);
  assert.doesNotMatch(h.page.outputInterpolationSummary,/153/);
 }
});

test('zero predictions and sampled fallback never claim successful motion generation', async () => {
 for (const direct of [true,false]) {
  const h=runtime(direct?{...nativeOk,interpolatedFrames:0,interpolationFallback:'cadenceUnsupported'}:resample,
   {...sampled,interpolatedFrames:undefined},{motionInterpolation:true});
  h.plan.quality='smooth60';await h.page.generate();
  assert.equal(h.page.stage,'ready');assert.match(h.page.outputInterpolationSummary,/未新增运动帧/);
 }
});

test('interpolation is not requested for compatibility,30fps,animation or audio output', async () => {
 for (const extra of [{quality:'compatibility'},{quality:'smooth30'},{kind:'animated'},{audio:true}]) {
  const h=runtime(nativeOk,sampled,{motionInterpolation:true,sourceKind:extra.kind??'video',audioRoute:()=>!!extra.audio});
  h.plan.quality=extra.quality??'smooth60';await h.page.generate();
  assert.equal(h.page.outputInterpolationSummary,'');
  assert(!h.calls.native.some(a=>a[12]===true));assert(!h.calls.sequence.some(a=>a.motionInterpolation===true));
 }
});

test('prediction feedback rejects invalid counters and cannot survive a stale conversion completion', async () => {
 const h=runtime();
 for(const count of [NaN,Infinity,-1,1.5,18001])assert.match(h.page.interpolationSummary({interpolatedFrames:count}),/未新增/);
 assert.match(h.page.interpolationSummary({interpolatedFrames:5,interpolationFallback:'gpuUnavailable'}),/部分位置/);
 let resolve;const pending=new Promise(done=>{resolve=done;});
 const late=runtime(pending,sampled,{motionInterpolation:true});late.plan.quality='smooth60';
 const work=late.page.generate();await new Promise(setImmediate);assert.equal(late.calls.native.length,1);late.page.generation++;
 resolve({...nativeOk,interpolatedFrames:30});await work;
 assert.equal(late.page.outputInterpolationSummary,'');assert.equal(late.calls.container.length,0);
});

test('codec failures are reported rather than retried through an unrelated fallback', async () => {
  const { page, calls } = runtime({ ok: false, code: 'encoderFailed', message: 'encoder failed' });
  await page.generate();
  assert.equal(calls.sequence.length, 0);
  assert.equal(calls.cover.length, 0);
  assert.equal(page.stage, 'edit');
  assert.equal(page.statusText, 'encoder failed');
});

test('fallback failures clean unfinished outputs and never package a false success', async () => {
  const { page, calls } = runtime(resample, { ok: false, message: 'decode failed' });
  await page.generate();
  assert.equal(page.stage, 'edit');
  assert.equal(page.statusText, 'decode failed');
  assert.equal(page.outputPath, '');
  assert.equal(calls.container.length, 0);
  assert(calls.removed.includes(calls.native[0][1]));
});

test('cancellation after native completion prevents starting the fallback', async () => {
  let resolve;
  const pending = new Promise(done => { resolve = done; });
  const { page, calls } = runtime(pending);
  const work = page.generate();
  await new Promise(setImmediate);assert.equal(calls.native.length,1);
  page.generation++;
  resolve(resample);
  await work;
  assert.equal(calls.sequence.length, 0);
  assert.equal(calls.container.length, 0);
  assert.equal(page.stage, 'edit');
  assert.match(page.statusText, /已取消/);
});

test('cancellation during fallback propagates to sampling and rejects stale completion', async () => {
  let resolve;
  const pending = new Promise(done => { resolve = done; });
  const { page, calls } = runtime(resample, pending);
  const work = page.generate();
  await new Promise(setImmediate);
  assert.equal(calls.sequence.length, 1);
  page.generation++;
  assert.equal(calls.sequence[0].cancelled(), true);
  resolve(sampled);
  await work;
  assert.equal(calls.cover.length, 0);
  assert.equal(calls.container.length, 0);
  assert.equal(page.outputPath, '');
  assert(calls.removed.includes(calls.native[0][1]));
});

test('crossfade still goes directly through the frame timeline', async () => {
  const { page, calls, plan } = runtime();
  plan.seam = 'crossfade';
  await page.generate();
  assert.equal(calls.native.length, 0);
  assert.equal(calls.sequence.length, 1);
  assert.equal(page.stage, 'ready');
});

test('paired audio failures never fall back to silent frame output', async () => {
  const { page, calls } = runtime(resample, sampled, { audioRoute: () => true });
  await page.generate();
  assert.equal(calls.native.length, 1);
  assert.equal(calls.sequence.length, 0);
  assert.equal(calls.container.length, 0);
  assert.equal(page.stage, 'edit');
});

for (const [quality, smooth, budget] of [['compatibility', 0, 2], ['smooth30', 30, 0], ['smooth60', 60, 0]]) {
  test(`native output uses correct rate path for ${quality}`, async () => {
    const { page, calls, plan } = runtime();
    Object.assign(plan, { quality, fps: quality === 'compatibility' ? 2 : smooth });
    await page.generate();
    assert.equal(calls.native[0][7], smooth);
    assert.equal(calls.native[0][9], budget);
    assert.equal(page.stage, 'ready');
  });
}

for (const quality of ['compatibility', 'smooth30', 'smooth60']) {
  test(`one nonrepeated source range supplies a valid native duration for ${quality}`, async () => {
    const { page, calls, plan } = runtime(nativeOk, sampled,
      { sourceDuration: 2000, playMs: 1000, needsRepeat: () => false });
    Object.assign(plan, { quality, sourceDurationMs: 2000, durationMs: 1000,
      fps: quality === 'smooth60' ? 60 : 30 });
    await page.generate();
    assert.equal(calls.native[0][2], 0);
    assert.equal(calls.native[0][3], 1000);
    // High-rate native dispatch always validates totalDurationMs, even for one cycle.
    assert.equal(calls.native[0][8], quality === 'compatibility' ? 0 : 1000);
    assert.equal(calls.sequence.length, 0);
    assert.equal(page.stage, 'ready');
  });
}

test('cancelling while native export is pending discards the result before packaging', async () => {
 let resolve;const pending = new Promise(done=>{resolve=done;});
 const {page,calls} = runtime(pending);const task=page.generate();
 await new Promise(setImmediate);assert.equal(calls.native.length,1);page.generation++;resolve(nativeOk);
 await task;assert.equal(page.stage,'edit');assert.equal(calls.cover.length,0);assert.equal(calls.container.length,0);
 assert(calls.removed.includes(calls.native[0][1]));
});
