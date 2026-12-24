import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const src = '../../entry/src/main/ets/';
const load = name => loadEtsModule(fileURLToPath(new URL(src + name, import.meta.url)));
const model = await load('model/ImageExport.ets');
const timeline = await load('model/MotionTimeline.ets');
const webp = await load('model/AnimatedWebp.ets');
const apng = await load('model/AnimatedPng.ets');
const executable = (name, exports) => stripTypeScriptTypes(readFileSync(new URL(src + name, import.meta.url), 'utf8')
  .replace(/^import[\s\S]*?;\r?$/gm, '').replace(/^export /gm, '')) + `\n({${exports}});`;

test('every loop strategy stays in the selected late source interval', () => {
  for (const mode of ['repeat', 'pingPong', 'auto']) {
    for (const [start, remaining] of [[20000, 2500], [8000, 1], [123, 333.333]]) {
      const times = model.sampleLoopFrameTimes(start, 10000, remaining, 24, mode);
      assert.equal(times.length, 150);
      assert.equal(times[0], start);
      assert(times.every(t => t >= start && t < start + remaining));
    }
  }
});

test('cumulative GIF/WebP/APNG clocks preserve duration at the 150-frame cap', () => {
  for (const quantum of [1, 10]) for (const [count, duration] of [[150, 10000], [72, 3000], [24, 1001], [2, 1]]) {
    const delays = model.imageFrameDurations(count, duration, quantum);
    const expected = Math.max(count, Math.round(duration / quantum)) * quantum;
    assert.equal(delays.length, count);
    assert.equal(delays.reduce((a, b) => a + b, 0), expected);
    let sum = 0;
    delays.forEach((d, i) => {
      assert(Number.isInteger(d / quantum) && d >= quantum);
      sum += d;
      assert(Math.abs(sum - (i + 1) * expected / count) <= quantum / 2 + 1e-8);
    });
  }
  for (const args of [[151, 1000], [2, NaN], [0, 1000], [2, 10001], [2, 1000, 5]]) {
    assert.throws(() => model.imageFrameDurations(...args));
  }
});

test('variable source delays and boundaries determine source indices', () => {
  assert.deepEqual(model.imageSourceFrameIndices([0, 99, 100, 399, 400, 999], [100, 300, 600]), [0, 0, 1, 1, 2, 2]);
  assert.deepEqual(model.imageSourceFrameDelays(3, [0, 30, 70]), [1, 30, 70]);
  assert.deepEqual(model.imageSourceFrameDelays(3, []), Array(3).fill(1000 / 30));
  assert.deepEqual(model.imageSourceFrameDelays(3, [1, NaN, 2]), Array(3).fill(1000 / 30));
  for (const time of [-1, 1000, NaN]) assert.throws(() => model.imageSourceFrameIndices([time], [100, 300, 600]));
});

test('same-rate ping-pong traverses each endpoint once in both timelines', () => {
  const expected = [0, 1, 2, 3, 4, 3, 2, 1];
  assert.deepEqual(model.sampleLoopFrameTimes(0, 1600, 500, 10, 'pingPong').map(t => t / 100), [...expected, ...expected]);
  for (const fps of [30, 60]) {
    const p = timeline.planMotionTimeline({ sourceDurationMs: 500, quality: fps === 30 ? 'smooth30' : 'smooth60',
      mode: 'count', repeatCount: 2, totalDurationMs: 1000, seam: 'pingPong', transitionMs: 300 });
    const n = fps / 2;
    const expectedCycle = [...Array(n)].map((_, i) => i).concat([...Array(n - 2)].map((_, i) => n - 2 - i));
    assert.equal(p.frameCount, 2 * expectedCycle.length);
    const actual = Array.from({ length: p.frameCount }, (_, i) => Math.round(timeline.motionSampleAt(p, i * 1000 / fps).firstMs * fps / 1000));
    assert.deepEqual(actual, [...expectedCycle, ...expectedCycle]);
  }
});

test('container writers reject incomplete or unrepresentable override delays', () => {
  const image = new Uint8Array([1]);
  const png = Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=', 'base64')).buffer;
  for (const delays of [[50], [0, 50], [50, NaN], [1.2, 2]]) {
    assert.equal(webp.animatedWebpBytes([image, image], 1, 1, 10, 0, delays), null);
    assert.equal(apng.buildAnimatedPng([png, png], 10, 0, delays), null);
  }
  assert.equal(apng.buildAnimatedPng([png, png], 10, 0, [1, 65536]), null);
});

const serviceCode = executable('services/WallpaperImageExportService.ets', 'exportVideo,exportAnimatedWithSession,exportAnimated');
function runtime({ frameFailure = -1, cancelAt = -1, blendFails = false, badDuration = false, cancelOnVerify = false,
  sourceDelays = [100, 300, 600], apngSession = null } = {}) {
  const fetches = [], decoded = [], maps = [], packed = [], removed = [], reports = [];
  let cancelled = false, encoded = null;
  function map(id) {
    const frame = { id, releases: 0, release: async () => { frame.releases++; },
      convertPixelFormat: async () => { if (blendFails) throw Error('controlled blend failure'); } };
    maps.push(frame); return frame;
  }
  const fileIo = { OpenMode: { CREATE: 1, TRUNC: 2, WRITE_ONLY: 4 }, mkdirSync() {},
    openSync: () => ({ fd: 7 }), closeSync() {}, statSync: () => ({ size: 100 }),
    writeSync: (_fd, bytes) => { if (typeof bytes === 'string') reports.push(JSON.parse(bytes)); },
    unlinkSync: path => removed.push(path) };
  function record(frames, delays) {
    packed.push({ ids: Array.from(frames, f => f.id), delays: [...delays] });
    encoded = { width: 320, height: 200, frameCount: frames.length, delays: delays.map((d, i) => d + (badDuration && i === 0 ? 10 : 0)) };
  }
  const api = runInNewContext(serviceCode, { ...model, Uint8Array, ArrayBuffer, Map, Set,
    image: { PixelMapFormat: { RGBA_8888: 1 }, createImagePacker: () => ({
      packToFileFromPixelmapSequence: async (frames, _fd, opts) => record(frames, opts.delayTimeList.map(d => d * 10)),
      packToData: async frame => new Uint8Array([frame.id]).buffer, release: async () => {} }) },
    AnimatedInfo: class {}, fileIo, deviceInfo: { productModel: 'test', osFullName: 'test' },
    getAppContext: () => ({ cacheDir: '/cache' }),
    probeVideoInfo: async () => ({ width: 320, height: 200, durationMs: 22500, hasAudio: false }),
    analyzeVideoSeam: async () => ({ strategy: blendFails ? 'crossfade' : 'naturalCut',
      seamScore: { score: 1, ghostingRisk: 0 }, explanation: 'test' }),
    fetchFramesAt: async (_path, times, _edge, _info, accurate, cancellation) => {
      fetches.push({ times: [...times], accurate, cancellation });
      return times.map((t, i) => { if (i === cancelAt) cancelled = true; return i === frameFailure ? null : map(t); });
    },
    readAnimatedInfo: async path => {
      if (path.startsWith('/input')) return { width: 320, height: 200, frameCount: sourceDelays.length, delays: sourceDelays };
      if (cancelOnVerify) cancelled = true;
      return encoded;
    },
    decodeAnimatedFrame: async (path, index) => {
      if (path.startsWith('/input')) { decoded.push(index); if (index === frameFailure) return null; }
      return map(index);
    },
    openApngDecodeSession: async () => apngSession,
    extractWebpImageChunks: data => new Uint8Array(data),
    animatedWebpBytes: (frames, _w, _h, _fps, _loop, delays) => {
      record(frames.map(f => ({ id: f[0] })), delays); return new ArrayBuffer(1);
    },
  });
  const config = extra => ({ format: 'gif', sourceType: 'video', startMs: 20000, targetDurationMs: 10000,
    fps: 24, maxEdge: 720, taskId: 'clock', loopCount: 0, loopMode: 'repeat', isCancelled: () => cancelled, ...extra });
  return { api, config, fetches, decoded, maps, packed, removed, reports };
}

test('video service uses precise late-range samples and encodes a truthful ten-second capped GIF', async () => {
  const rt = runtime();
  const result = await rt.api.exportVideo('/input.mp4', { cacheDir: '/cache' }, rt.config());
  assert.equal(result.ok, true);
  assert.equal(result.frameCount, 150); assert.equal(result.durationMs, 10000); assert.equal(result.fps, 15);
  assert.match(result.seamExplanation, /所选重复策略/);
  assert.equal(rt.fetches[0].accurate, true);
  assert(rt.fetches[0].times.every(t => t >= 20000 && t < 22500));
  assert.equal(rt.packed[0].delays.reduce((a, b) => a + b, 0), 10000);
  assert.equal(rt.reports[0].outputDurationMs, 10000); assert.equal(rt.reports[0].fps, 15);
  assert(rt.maps.every(m => m.releases === 1));
});

test('explicit ping-pong reports the actual chosen strategy instead of a proposed crossfade', async () => {
  const rt = runtime({ blendFails: true });
  const result = await rt.api.exportVideo('/input.mp4', { cacheDir: '/cache' }, rt.config({ loopMode: 'pingPong' }));
  assert.equal(result.ok, true); assert.equal(result.loopStrategy, 'pingPong');
  assert.match(result.seamExplanation, /所选往返策略/); assert.doesNotMatch(result.seamExplanation, /交叉溶解/);
  assert.equal(rt.fetches.length, 1);
});

test('partial or cancelled video decode releases all maps and never packs a shortened success', async () => {
  for (const opts of [{ frameFailure: 7 }, { cancelAt: 7 }]) {
    const rt = runtime(opts);
    const result = await rt.api.exportVideo('/input.mp4', { cacheDir: '/cache' }, rt.config());
    assert.equal(result.ok, false); assert.equal(rt.packed.length, 0);
    assert(rt.maps.every(m => m.releases === 1));
  }
});

test('failed crossfade really resamples ping-pong before reporting that fallback', async () => {
  const rt = runtime({ blendFails: true });
  const result = await rt.api.exportVideo('/input.mp4', { cacheDir: '/cache' }, rt.config({ loopMode: 'auto', fps: 10 }));
  assert.equal(result.ok, true); assert.equal(result.loopStrategy, 'pingPong');
  assert.equal(rt.fetches.length, 2);
  assert.deepEqual(rt.packed[0].ids, rt.fetches[1].times);
  assert(rt.fetches[1].times.some((t, i, a) => i > 0 && t < a[i - 1]));
  assert(rt.maps.every(m => m.releases === 1));
});

test('animated service honors variable source delays, selected start, and shared-frame ownership', async () => {
  for (const [startMs, expected] of [[0, [0, 1, 1, 1, 2, 2, 2, 2, 2, 2]], [400, Array(10).fill(2)]]) {
    const rt = runtime();
    const result = await rt.api.exportAnimatedWithSession('/input.gif', { cacheDir: '/cache' },
      rt.config({ sourceType: 'animated', startMs, targetDurationMs: 1000, fps: 10 }), null);
    assert.equal(result.ok, true); assert.equal(result.sourceDurationMs, 1000);
    assert.deepEqual(rt.packed[0].ids, expected); assert.equal(result.durationMs, 1000);
    assert.deepEqual(rt.decoded, [...new Set(expected)]);
    assert(rt.maps.every(m => m.releases === 1));
  }
});

test('source clock drives all repeated slots and APNG decoding stays monotone and closes', async () => {
  const rt = runtime();
  const result = await rt.api.exportAnimatedWithSession('/input.webp', { cacheDir: '/cache' },
    rt.config({ sourceType: 'animated', format: 'webp', startMs: 0, targetDurationMs: 2000, fps: 10 }), null);
  assert.equal(result.ok, true);
  assert.deepEqual(rt.packed[0].ids, [0, 1, 1, 1, 2, 2, 2, 2, 2, 2, 0, 1, 1, 1, 2, 2, 2, 2, 2, 2]);
  assert.equal(result.durationMs, 2000);
  const calls = [], planned = []; let closed = 0, released = 0;
  const session = { width: 320, height: 200, frameCount: 3, delays: [100, 300, 600],
    canDecodeForwardFrames: ids => { planned.push([...ids]); return true; },
    decodeFrame: async index => { calls.push(index); return { id: index, release: async () => { released++; } }; },
    close: () => { closed++; } };
  const ap = runtime({ apngSession: session });
  const result2 = await ap.api.exportAnimated('/input.apng', { cacheDir: '/cache' }, ap.config({ sourceType: 'animated',
    startMs: 0, targetDurationMs: 2000, fps: 10, loopMode: 'pingPong' }));
  assert.equal(result2.ok, true); assert.deepEqual(calls, [0, 1, 2]); assert.deepEqual(planned, [[0, 1, 2]]);
  assert.equal(released, 3); assert.equal(closed, 1);
});

test('wrong encoded duration and incomplete animated decode fail with bounded cleanup', async () => {
  const wrong = runtime({ badDuration: true });
  const result = await wrong.api.exportVideo('/input.mp4', { cacheDir: '/cache' }, wrong.config());
  assert.equal(result.ok, false); assert.equal(result.errorCode, 'animationVerifyFailed'); assert.equal(wrong.removed.length, 1);
  const broken = runtime({ frameFailure: 1 });
  const failed = await broken.api.exportAnimatedWithSession('/input.gif', { cacheDir: '/cache' },
    broken.config({ sourceType: 'animated', startMs: 0, targetDurationMs: 1000, fps: 10 }), null);
  assert.equal(failed.ok, false); assert.equal(broken.packed.length, 0);
  assert(broken.maps.every(m => m.releases === 1));
});

test('cancellation during readback discards an encoded result for video and animated sources', async () => {
  for (const animated of [false, true]) {
    const rt = runtime({ cancelOnVerify: true });
    const fn = animated ? rt.api.exportAnimatedWithSession : rt.api.exportVideo;
    const result = await fn(animated ? '/input.gif' : '/input.mp4', { cacheDir: '/cache' },
      rt.config({ startMs: animated ? 0 : 20000 }), ...(animated ? [null] : []));
    assert.equal(result.ok, false); assert.equal(result.errorCode, 'cancelled');
    assert.equal(rt.removed.length, 1); assert.equal(rt.reports.length, 0);
    assert(rt.maps.every(m => m.releases === 1));
  }
});

test('APNG sequential budget refusal stops before any decoding or packing', async () => {
  let closed = 0;
  const rt = runtime({ apngSession: { width: 320, height: 200, frameCount: 3, delays: [100, 300, 600],
    canDecodeForwardFrames: () => false, decodeFrame: async () => { throw Error('budget violation'); }, close: () => { closed++; } } });
  const result = await rt.api.exportAnimated('/input.apng', { cacheDir: '/cache' }, rt.config({ startMs: 0 }));
  assert.equal(result.ok, false); assert.equal(result.errorCode, 'frameDecodeFailed');
  assert.equal(rt.packed.length, 0); assert.equal(closed, 1);
});

test('experimental APNG uses the same precise clock and rejects missing or cancelled slots', async () => {
  for (const mode of ['complete', 'missing', 'cancelled']) {
    let encoded = 0, cancelled = false, info;
    const maps = [], seen = [];
    const api = runInNewContext(executable('services/ExperimentalImageExportService.ets', 'exportExperimentalApng'), {
      ...model, ArrayBuffer, deviceInfo: {},
      fileIo: { OpenMode: {}, mkdirSync() {}, openSync: () => ({ fd: 7 }), closeSync() {}, writeSync() {}, statSync: () => ({ size: 100 }) },
      probeVideoInfo: async () => ({ durationMs: 22500, width: 320, height: 200, hasAudio: false }),
      fetchFramesAt: async (_path, times, _edge, _info, accurate) => {
        seen.push({ times: [...times], accurate });
        return times.map((_, i) => {
          if (i === 9 && mode === 'missing') return null;
          if (mode === 'cancelled') cancelled = true;
          const m = { releases: 0, release: async () => { m.releases++; } }; maps.push(m); return m;
        });
      },
      image: { createImagePacker: () => ({ packToData: async () => new ArrayBuffer(1), release: async () => {} }) },
      buildAnimatedPng: (frames, _fps, _loops, delays) => {
        encoded++; info = { width: 320, height: 200, frameCount: frames.length, delays: [...delays] }; return new ArrayBuffer(1);
      },
      readAnimatedInfo: async () => info,
      decodeAnimatedFrame: async () => ({ release: async () => {} }),
    });
    const result = await api.exportExperimentalApng('/input.mp4', { startMs: 20000, targetDurationMs: 10000,
      fps: 24, maxEdge: 720, loopCount: 0, loopMode: 'repeat', isCancelled: () => cancelled }, { cacheDir: '/cache' });
    assert.equal(seen[0].accurate, true); assert(seen[0].times.every(t => t >= 20000 && t < 22500));
    assert.equal(result.ok, mode === 'complete'); assert(maps.every(m => m.releases === 1));
    if (mode === 'complete') {
      assert.equal(result.outputDurationMs, 10000); assert.equal(result.frameCount, 150); assert.equal(result.fps, 15);
      assert.equal(info.delays.reduce((a, b) => a + b, 0), 10000);
    } else assert.equal(encoded, 0);
  }
});

test('batch reader keeps thumbnail sync behavior but accurately queries export frames and pads cancelled slots', async () => {
  const code = executable('services/VideoThumbnailService.ets', 'fetchFramesAt');
  const queries = []; let releases = 0, closes = 0, cancel = false;
  const api = runInNewContext(code, { media: { AVImageQueryOptions: { AV_IMAGE_QUERY_CLOSEST: 3, AV_IMAGE_QUERY_CLOSEST_SYNC: 2 },
    createAVImageGenerator: async () => ({ release: async () => { releases++; }, fetchFrameByTime: async (t, option) => {
      queries.push([t, option]); if (t === 300000) cancel = true; return { t }; } }) },
    fileIo: { OpenMode: { READ_ONLY: 1 }, openSync: () => ({ fd: 1 }), statSync: () => ({ size: 99 }), closeSync: () => { closes++; } } });
  const info = { width: 320, height: 200 };
  await api.fetchFramesAt('/input.mp4', [100], 100, info);
  const precise = await api.fetchFramesAt('/input.mp4', [200, 300, 400], 100, info, true, () => cancel);
  assert.deepEqual(queries, [[100000, 2], [200000, 3], [300000, 3]]);
  assert.equal(precise.length, 3); assert.equal(precise[2], null);
  assert.equal(releases, 2); assert.equal(closes, 2);
});
