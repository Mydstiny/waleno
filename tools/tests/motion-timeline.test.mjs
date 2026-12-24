import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readFileSync(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url), 'utf8');
const api = runInNewContext(stripTypeScriptTypes(source.replace(/^export /gm, ''))
  + '\n({ planMotionTimeline, motionSampleAt, blendMotionRgba });', { Uint8Array });
const options = (extra = {}) => ({ sourceDurationMs: 3000, mode: 'count', repeatCount: 4,
  totalDurationMs: 15000, seam: 'cut', transitionMs: 300, ...extra });

test('count and total-duration modes retain original source tempo across several cycles', () => {
  const plan = api.planMotionTimeline(options());
  assert.equal(plan.durationMs, 12000);
  assert.equal(plan.frameCount, 60);
  assert.equal(plan.fps, 5);
  assert.equal(api.motionSampleAt(plan, 3000).firstMs, 0);
  assert.equal(api.motionSampleAt(plan, 3500).firstMs, 500);
  const timed = api.planMotionTimeline(options({ mode: 'duration', totalDurationMs: 15500 }));
  assert.equal(timed.durationMs, 15500);
  assert.equal(timed.repeatCount, 15500 / 3000);
  assert.equal(timed.fps * timed.durationMs / 1000, 60);
});

test('crossfade overlaps tail with head and continues after the overlap without a rewind', () => {
  const plan = api.planMotionTimeline(options({ seam: 'crossfade' }));
  const seam = plan.transitionMs;
  assert.ok(seam >= 300);
  assert.ok(seam * plan.fps / 1000 >= 3);
  assert.equal(plan.cycleDurationMs, 3000 - seam);
  assert.equal(plan.durationMs, 4 * plan.cycleDurationMs);
  assert.equal(api.motionSampleAt(plan, 0).firstMs, seam);
  const mid = api.motionSampleAt(plan, 3000 - 1.5 * seam);
  assert.equal(mid.firstMs, 3000 - seam / 2);
  assert.equal(mid.secondMs, seam / 2);
  assert.equal(mid.mix, 0.5);
  const before = api.motionSampleAt(plan, plan.cycleDurationMs - 0.01);
  const after = api.motionSampleAt(plan, plan.cycleDurationMs);
  assert.ok(before.mix > 0.99999);
  assert.ok(Math.abs(before.secondMs - after.firstMs) < 0.02);
  assert.equal(api.motionSampleAt(plan, plan.cycleDurationMs + 400).firstMs, seam + 400);
});

test('ping-pong reverses time at the same speed and does not replay the last frame for an extra interval', () => {
  const plan = api.planMotionTimeline(options({ seam: 'pingPong', repeatCount: 2 }));
  assert.equal(plan.cycleDurationMs, 6000);
  assert.equal(plan.durationMs, 12000);
  assert.equal(api.motionSampleAt(plan, 2500).firstMs, 2500);
  assert.equal(api.motionSampleAt(plan, 3500).firstMs, 2500);
  assert.equal(api.motionSampleAt(plan, 5900).firstMs, 100);
  assert.equal(api.motionSampleAt(plan, 6000).firstMs, 0);
});

test('pixel crossfade produces actual intermediate RGB pixels and rejects incompatible layouts', () => {
  const out = api.blendMotionRgba(new Uint8Array([200, 0, 20, 255]), new Uint8Array([0, 100, 40, 255]), 0.5);
  assert.deepEqual([...out], [100, 50, 30, 255]);
  assert.throws(() => api.blendMotionRgba(new Uint8Array(4), new Uint8Array(8), 0.5));
  assert.throws(() => api.blendMotionRgba(new Uint8Array(4), new Uint8Array(4), NaN));
});

test('duration budget is bounded and invalid repeats are rejected rather than silently shortened', () => {
  const max = api.planMotionTimeline(options({ mode: 'duration', totalDurationMs: 300000 }));
  assert.equal(max.frameCount, 60);
  assert.equal(max.fps, 0.2);
  for (const invalid of [{ repeatCount: 0 }, { repeatCount: 1.5 }, { repeatCount: Infinity },
    { repeatCount: 101 }, { sourceDurationMs: NaN }, { seam: 'other' },
    { seam: 'crossfade', transitionMs: 0 }, { mode: 'duration', totalDurationMs: 300001 },
    { seam: 'crossfade', mode: 'duration', totalDurationMs: 300000 }]) {
    assert.throws(() => api.planMotionTimeline(options(invalid)));
  }
});

test('high-frame-rate plans keep 30/60 fps instead of thinning a long period to 60 frames', () => {
  for (const [quality, fps, frames] of [['smooth30', 30, 2025], ['smooth60', 60, 4050]]) {
    const plan = api.planMotionTimeline(options({ sourceDurationMs: 22500, repeatCount: 3, quality }));
    assert.equal(plan.durationMs, 67500);
    assert.equal(plan.fps, fps);
    assert.equal(plan.frameCount, frames);
    assert.equal(api.motionSampleAt(plan, 22600).firstMs, 100);
  }
  assert.throws(() => api.planMotionTimeline(options({ quality: 'fake' })));
  const max = api.planMotionTimeline(options({ mode: 'duration', totalDurationMs: 300000, quality: 'smooth60' }));
  assert.equal(max.frameCount, 18000);
  assert.equal(max.fps, 60);
});

test('start offset shifts samples into the chosen source segment within the system frame budget', () => {
  const plan = api.planMotionTimeline(options({ sourceDurationMs: 22500, startMs: 8000, mode: 'duration',
    totalDurationMs: 6000, quality: 'compatibility' }));
  assert.equal(plan.sourceStartMs, 8000);
  assert.equal(plan.sourceDurationMs, 14500);
  assert.equal(plan.frameCount, 60);
  assert.equal(plan.fps, 10);
  assert.equal(api.motionSampleAt(plan, 0).firstMs, 8000);
  assert.equal(api.motionSampleAt(plan, 5900).firstMs, 13900);
  const short = api.planMotionTimeline(options({ mode: 'duration', totalDurationMs: 2000, quality: 'compatibility' }));
  assert.equal(short.frameCount, 60);
  assert.equal(short.fps, 30);
  for (const startMs of [-1, 22480, Number.NaN]) {
    assert.throws(() => api.planMotionTimeline(options({ sourceDurationMs: 22500, startMs, mode: 'duration' })));
  }
});

test('arbitrary source endpoints produce fixed30/60fps cycles with bounded final-frame quantization', () => {
  for (const [quality,rate] of [['smooth30',30],['smooth60',60]]) {
    for (const source of [100,101,1234,3333,6667,10010,22501,299999]) for (const seam of ['cut','crossfade','pingPong']) {
      if(source<300 && seam==='crossfade')continue;
      const p=api.planMotionTimeline(options({sourceDurationMs:source+123,startMs:123,quality,seam,repeatCount:3,transitionMs:301}));
      const n=Math.max(2,Math.round(source*rate/1000)),l=seam==='crossfade'?Math.min(Math.floor(n/3),Math.max(3,Math.round(301*rate/1000))):0;
      const cycle=seam==='pingPong'?2*n-2:n-l;
      assert.equal(p.fps,rate);assert.equal(p.frameCount,3*cycle);
      assert.equal(p.durationMs,p.frameCount*1000/rate);assert.equal(p.cycleDurationMs,cycle*1000/rate);
      assert.equal(p.sourceDurationMs,source);assert.equal(p.sourceStartMs,123);
      assert(Math.abs(n*1000/rate-source)<=500/rate+1e-6);
      // Cycle starts stay identical even when floating-point modulo is near the previous cycle's end.
      const first=api.motionSampleAt(p,0);
      for(const k of [1,2,9,999]) {
        const next=api.motionSampleAt(p,k*cycle*1000/rate);
        assert(Math.abs(next.firstMs-first.firstMs)<1e-6);assert.equal(next.mix,first.mix);
      }
      for(let k=0;k<cycle;k+=Math.max(1,Math.floor(cycle/13))) {
        const sample=api.motionSampleAt(p,k*1000/rate);
        assert(sample.firstMs>=123 && sample.firstMs<123+source);
        assert(sample.secondMs<0 || (sample.secondMs>=123 && sample.secondMs<123+source));
      }
    }
    const timed=api.planMotionTimeline(options({quality,mode:'duration',totalDurationMs:1234}));
    assert.equal(timed.fps,rate);assert.equal(timed.frameCount,Math.floor(1234*rate/1000));
    assert.equal(timed.durationMs,timed.frameCount*1000/rate);
    assert(1234-timed.durationMs<1000/rate);
  }
});

test('compatibility frame budget belongs to the full duration',()=>{
 for(const [seconds,fps] of [[2,30],[5,12],[10,6],[30,2]]){
   const plan=api.planMotionTimeline(options({sourceDurationMs:seconds*1000,repeatCount:1,quality:'compatibility'}));
   assert.equal(plan.frameCount,60);
   assert.equal(plan.fps,fps);
 }
});
