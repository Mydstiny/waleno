import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const api = await loadEtsModule(new URL('../../entry/src/main/ets/model/LoopSeamSearch.ets', import.meta.url).pathname);
const timeline = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url).pathname);
const crop = { x: 0, y: 0, width: 1, height: 1 };
const descriptor = value => new Uint8Array(16 * 16 * 3).fill(value);
const candidate = (endMs, before, last) => ({ endMs, before: descriptor(before), last: descriptor(last) });

test('endpoint search retains the original and bounds trimming and candidate count', () => {
  for (const [start, end] of [[0, 1000], [2000, 6200], [0, 60000], [123, 2377]]) {
    const endpoints = api.loopSeamEndpoints(start, end);
    assert.equal(endpoints[0], end);
    assert(endpoints.length <= 9);
    assert.equal(new Set(endpoints).size, endpoints.length);
    for (const e of endpoints) {
      assert(e - start >= 1000);
      assert(end - e <= 1500);
      assert(end - e <= (end - start) * 0.15);
    }
  }
  for (const args of [[0, 999], [NaN, 4000], [-1, 4000], [0, Infinity], [0, 86400001]]) {
    assert.throws(() => api.loopSeamEndpoints(...args));
  }
});

test('spatially different images with equal global color means remain different', () => {
  const make = reverse => {
    const bytes = new Uint8Array(16 * 16 * 4);
    for (let i = 0; i < 256; i++) {
      const left = i % 16 < 8;
      bytes[i * 4 + (left !== reverse ? 0 : 2)] = 255;
      bytes[i * 4 + 3] = 255;
    }
    return api.describeLoopSeamRgba(bytes, 16, 16, crop);
  };
  const first = make(false), other = make(true);
  assert.equal(first.reduce((a, b) => a + b, 0), other.reduce((a, b) => a + b, 0));
  assert(api.loopSeamError(first, first, other, other) > 0.3);
});

test('descriptor measures the selected crop and rejects excessive or invalid pixel layouts', () => {
  const rgba = new Uint8Array(32 * 16 * 4);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 32; x++) {
    const p = (y * 32 + x) * 4;
    rgba[p] = x < 16 ? 10 : 240; rgba[p + 3] = 255;
  }
  const left = api.describeLoopSeamRgba(rgba, 32, 16, { ...crop, width: 0.5 });
  const right = api.describeLoopSeamRgba(rgba, 32, 16, { ...crop, x: 0.5, width: 0.5 });
  assert.equal(left[0], 10); assert.equal(right[0], 240);
  assert.throws(() => api.describeLoopSeamRgba(rgba, 257, 16, crop));
  assert.throws(() => api.describeLoopSeamRgba(rgba.subarray(1), 32, 16, crop));
  assert.throws(() => api.describeLoopSeamRgba(rgba, 32, 16, { ...crop, x: 0.9 }));
});

test('area descriptors see small subjects between old sample centers and retain fractional crop coverage', () => {
  const rgba = new Uint8Array(128 * 80 * 4);
  for (let y = 0; y < 4; y++) for (let x = 0; x < 4; x++) rgba[(y * 128 + x) * 4] = 255;
  const full = api.describeLoopSeamRgba(rgba, 128, 80, crop);
  assert.equal(full[0], 102, '16 red pixels occupy16/40of the first grid cell');
  assert.equal(full.filter(x => x !== 0).length, 1, 'no source content is duplicated into neighboring cells');
  const partial = api.describeLoopSeamRgba(rgba, 128, 80, { x: 2 / 128, y: 0, width: 1 / 128, height: 4 / 80 });
  assert(partial.every((v, i) => v === (i % 3 === 0 ? 255 : 0)));
});

function subject(x, value = 240) {
  const result = descriptor(100);
  for (let y = 6; y < 8; y++) for (let dx = 0; dx < 2; dx++) {
    const p = (y * 16 + x + dx) * 3;
    result.set([30, 80, value], p);
  }
  return result;
}

test('static backgrounds cannot conceal a localized subject jump from the adaptive cut gate', () => {
  const first = subject(2), tail = subject(11);
  const global = first.reduce((sum, v, i) => sum + Math.abs(v - tail[i]), 0) / (first.length * 255);
  assert(global < .01, 'the old full-image threshold would miss the subject');
  const result = api.chooseLoopSeam(first, first, [{ endMs: 5000, before: tail, last: tail }], 0, 5000);
  assert(result.score > .01);
  assert(api.loopFrameDifference(first, tail) > .01, 'transition duration scoring must retain the same local sensitivity');
});

test('spatial displacement distinguishes distant resets from nearby motion without magnifying uniform exposure noise', () => {
  const first = subject(2), nearby = subject(4), distant = subject(11);
  const error = second => first.reduce((sum, v, i) => sum + Math.abs(v - second[i]), 0);
  assert.equal(error(nearby), error(distant), 'the same number of changed pixels is insufficient to judge a moving subject');
  assert(api.loopFrameDifference(first, distant) > api.loopFrameDifference(first, nearby) * 1.5);
  assert(api.loopFrameDifference(descriptor(100), descriptor(101)) < .01);
});

test('locally continuous motion and small quantization changes retain an untrimmed natural loop', () => {
  const at = value => subject(4, value);
  const first = at(100), next = at(110), before = at(80), last = at(90);
  const good = api.chooseLoopSeam(first, next, [{ endMs: 5000, before, last }], 0, 5000);
  assert.equal(good.score, 0); assert.equal(good.improved, false); assert.equal(good.endMs, 5000);
  const noisy = api.chooseLoopSeam(at(100), at(101), [{ endMs: 5000, before: at(100), last: at(99) }], 0, 5000);
  assert(noisy.score < .01); assert.equal(noisy.endMs, 5000);
  assert.throws(() => api.loopFrameDifference(first, new Uint8Array(3)));
});

function orbit(timeMs) {
  const w = 128, h = 80, rgba = new Uint8Array(w * h * 4);
  const cx = 64 + 28 * Math.sin(timeMs / 2000 * 2 * Math.PI);
  const cy = 40 + 14 * Math.cos(timeMs / 2000 * 2 * Math.PI);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    rgba.set(Math.abs(x + .5 - cx) < 4 && Math.abs(y + .5 - cy) < 4 ? [20, 50, 240, 255] : [100, 100, 100, 255], (y * w + x) * 4);
  }
  return api.describeLoopSeamRgba(rgba, w, h, crop);
}

test('real spatial orbits stay untrimmed without a fade, including30fps sources held on a60fps output grid', () => {
  for (const fps of [30, 60]) for (const sourceFps of [30, 60]) {
    const at = time => orbit(Math.floor(time * sourceFps / 1000 + 1e-7) * 1000 / sourceFps);
    const endpoints = api.loopSeamEndpoints(0, 2000);
    const coarse = api.chooseLoopSeam(at(0), at(100), endpoints.map(endMs => ({ endMs, before: at(endMs - 200), last: at(endMs - 100) })), 0, 2000);
    assert(coarse.baselineScore > .01, 'coarse local differences alone would unnecessarily blend this natural orbit');
    const refined = api.refineLoopSeamBoundary(coarse, fps, at);
    assert.equal(refined.endMs, 2000); assert.equal(refined.improved, false);
    assert.equal(api.loopSeamNeedsTransition(refined, fps), false);
    const times = api.loopBoundaryTimes(0, 2000, fps);
    assert.equal(times[0], 0); assert.equal(times.at(-1), (Math.round(2000 * fps / 1000) - 1) * 1000 / fps);
    assert(times.every(t => t >= 0 && t < 2000));
  }
});

test('dense boundary evidence rejects a distant small-subject reset and ignores mismatched or invalid receipts', () => {
  const at = t => subject(t < 2500 ? 2 : 11);
  const coarse = api.chooseLoopSeam(at(0), at(100), [{ endMs: 5000, before: at(4800), last: at(4900) }], 0, 5000);
  const match = api.refineLoopSeamBoundary(coarse, 60, at);
  assert.equal(api.loopSeamNeedsTransition(match, 60), true);
  assert(match.boundary.excessScore > .01);
  const staticMatch = api.refineLoopSeamBoundary({ ...coarse }, 60, () => descriptor(100));
  assert.equal(api.loopSeamNeedsTransition(staticMatch, 60), false);
  for (const patch of [{ fps: 30 }, { endMs: 4999 }, { startMs: 1 }, { excessScore: NaN }, { boundaryScore: -1 }, { normalStepScore: Infinity }]) {
    assert.equal(api.loopSeamNeedsTransition({ ...staticMatch, boundary: { ...staticMatch.boundary, ...patch } }, 60), true);
  }
  assert.throws(() => api.loopBoundaryTimes(0, 999, 60));
  assert.throws(() => api.loopBoundaryTimes(0, 5000, 24));
  assert.throws(() => api.inspectLoopBoundary(0, 5000, 60, () => new Uint8Array(3)));
});

test('matching motion direction beats a visually matching but reversing endpoint', () => {
  const first = descriptor(100), next = descriptor(110);
  const forward = api.loopSeamError(first, next, descriptor(80), descriptor(90));
  const reversing = api.loopSeamError(first, next, descriptor(110), descriptor(100));
  assert.equal(forward, 0);
  assert(reversing > forward + 0.02);
});

test('search suggests the best valid seam and prefers the longer of equivalent candidates', () => {
  const result = api.chooseLoopSeam(descriptor(100), descriptor(110), [
    candidate(5000, 180, 180), candidate(4500, 80, 90), candidate(4600, 80, 90),
  ], 0, 5000);
  assert.equal(result.improved, true);
  assert.equal(result.endMs, 4600);
  assert.equal(result.trimmedMs, 400);
  assert(result.improvement > 0.8);
});

test('static loops and insignificant gains keep the complete original interval', () => {
  for (const [first, next, candidates] of [
    [100, 100, [candidate(5000, 100, 100), candidate(4500, 100, 100)]],
    [100, 100, [candidate(5000, 101, 101), candidate(4500, 100, 100)]],
  ]) {
    const result = api.chooseLoopSeam(descriptor(first), descriptor(next), candidates, 0, 5000);
    assert.equal(result.improved, false); assert.equal(result.endMs, 5000); assert.equal(result.trimmedMs, 0);
  }
});

test('search requires an original baseline and refuses injected or duplicate endpoints', () => {
  const run = candidates => api.chooseLoopSeam(descriptor(100), descriptor(100), candidates, 0, 5000);
  assert.throws(() => run([]));
  assert.throws(() => run([candidate(4500, 100, 100)]));
  assert.throws(() => run([candidate(5000, 100, 100), candidate(2000, 100, 100)]));
  assert.throws(() => run([candidate(5000, 100, 100), candidate(5000, 100, 100)]));
});

test('selected source end is honored by cut, crossfade, and ping-pong timelines', () => {
  for (const seam of ['cut', 'crossfade', 'pingPong']) {
    const plan = timeline.planMotionTimeline({ sourceDurationMs: 10000, startMs: 1200, endMs: 4600,
      mode: 'duration', repeatCount: 1, totalDurationMs: 18000, seam, transitionMs: 400 });
    assert.equal(plan.sourceDurationMs, 3400);
    assert.equal(plan.sourceStartMs, 1200);
    assert(plan.frameCount <= 60);
    for (let t = 0; t < plan.durationMs; t += 37) {
      const frame = timeline.motionSampleAt(plan, t);
      assert(frame.firstMs >= 1200 && frame.firstMs < 4600);
      assert(frame.secondMs === -1 || frame.secondMs >= 1200 && frame.secondMs < 4600);
    }
  }
});

test('source range validation keeps duration and original source limits', () => {
  const options = { sourceDurationMs: 10000, startMs: 1200, endMs: 4600, mode: 'count',
    repeatCount: 3, totalDurationMs: 10000, seam: 'cut', transitionMs: 0, quality: 'smooth60' };
  const plan = timeline.planMotionTimeline(options);
  assert.equal(plan.durationMs, 10200); assert.equal(plan.frameCount, 612);
  for (const invalid of [{ endMs: NaN }, { endMs: 11000 }, { endMs: 1201 },
    { endMs: Infinity }, { sourceDurationMs: 86400001 }]) {
    assert.throws(() => timeline.planMotionTimeline({ ...options, ...invalid }));
  }
});
