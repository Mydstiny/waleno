import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const base = new URL('../../entry/src/main/ets/', import.meta.url);
const { MotionFrameCache } = await loadEtsModule(new URL('model/MotionFrameCache.ets', base).pathname);
const timeline = await loadEtsModule(new URL('model/MotionTimeline.ets', base).pathname);
const pixels = await loadEtsModule(new URL('model/PixelConvert.ets', base).pathname);
const frame = (value = 7, size = 16) => ({ bytes: new Uint8Array(size).fill(value).buffer,
  width: 2, height: 2, stride: 8, format: 2 });

test('cache stores only repeated planned timestamps within byte and entry bounds', () => {
  const cache = new MotionFrameCache([1,2,3], 32, 2);
  cache.put(9, frame());assert.equal(cache.byteLength, 0);
  cache.put(1, frame());cache.put(2, frame());cache.put(3, frame());
  assert.equal(cache.byteLength, 32);assert.equal(cache.get(3), null);
  cache.put(1, frame(9));assert.equal(new Uint8Array(cache.get(1).bytes)[0], 7);
  const large = new MotionFrameCache([1], 8, 2);large.put(1, frame());assert.equal(large.byteLength, 0);
});

test('cached pixels isolate both decoder and blend mutations and clear releases all retained bytes', () => {
  const cache = new MotionFrameCache([1]);const input = frame();cache.put(1, input);
  new Uint8Array(input.bytes)[0] = 22;
  const read = cache.get(1);assert.equal(new Uint8Array(read.bytes)[0], 7);
  new Uint8Array(read.bytes).fill(90);read.width = 100;read.bytes = new ArrayBuffer(2);
  const again = cache.get(1);assert.equal(new Uint8Array(again.bytes)[0], 7);assert.equal(again.width, 2);
  cache.clear();assert.equal(cache.byteLength, 0);assert.equal(cache.get(1), null);
});

test('optional cache allocation failure releases memory and falls back to decoding for the task', () => {
  const cache = new MotionFrameCache([1,2]);cache.put(1, frame());
  const failing = frame();failing.bytes.slice = () => { throw new Error('allocation failed'); };
  assert.doesNotThrow(() => cache.put(2, failing));assert.equal(cache.byteLength, 0);
  cache.put(1, frame());assert.equal(cache.get(1), null);
});

const source = readFileSync(new URL('services/AnimatedMovingPhotoService.ets', base), 'utf8');
const executable = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace(/^export /gm, ''))
  + '\n({writeAnimatedFrameSequence});';
function runtime({ cached = true, cancelAfter = Infinity, decodeFailure = false, offset = 0 } = {}) {
  const writes = [], reads = [], instances = [], removed = [];let releases = 0, closed = 0, checks = 0;
  class Cache extends MotionFrameCache {
    constructor(keys) { super(keys, cached ? 32 * 1024 * 1024 : 0);instances.push(this); }
  }
  class Session {
    async open() { return true; }
    async fetch(time) {
      reads.push(time);if (decodeFailure) return null;
      const key = Math.max(0, Math.round(time * 1000));
      return { getImageInfo: async () => ({ size: { width: 2, height: 2 }, stride: 8, pixelFormat: 2, alphaType: 1 }),
        getPixelBytesNumber: () => 16,
        async readPixelsToBuffer(buffer) {
          const bytes = new Uint8Array(buffer);
          for (let i = 0; i < 16; i += 4) bytes.set([(Math.round(key / 1000) + offset) % 256, Math.floor(key / 4000) % 256, 77, 255], i);
        }, async release() { releases++; } };
    }
    async close() { closed++; }
  }
  const api = runInNewContext(executable, { ...timeline, ...pixels, movingnapi: {}, MotionFrameCache: Cache,
    VideoFrameSession: Session, probeVideoInfo: async () => ({ width: 2, height: 2, durationMs: 2500 }),
    image: { PixelMapFormat: { RGBA_8888: 2 }, AlphaType: { OPAQUE: 1, PREMUL: 2, UNPREMUL: 3 } },
    hilog: { info() {} }, fileIo: { OpenMode: { CREATE: 1, TRUNC: 2, WRITE_ONLY: 4 },
      openSync: () => ({ fd: 8 }), writeSync: (_fd, bytes) => { writes.push(Buffer.from(bytes).subarray());return bytes.byteLength; },
      closeSync() {}, unlinkSync: path => removed.push(path) } });
  return { api, writes, reads, instances, removed, cancelled: () => ++checks > cancelAfter,
    released: () => releases, closed: () => closed };
}
const options = (plan, rt) => ({ sourceKind: 'video', sourcePath: '/owned/input.mp4', sequencePath: '/owned/sequence.wpef',
  maxEdge: 2, timeline: plan, cancelled: rt.cancelled });

test('real service emits byte-identical crossfade frames while decoding each reusable timestamp once', async () => {
  const plan = timeline.planMotionTimeline({ sourceDurationMs: 1000, mode: 'duration', totalDurationMs: 3000,
    repeatCount: 1, seam: 'crossfade', transitionMs: 100, quality: 'smooth60' });
  const baseline = runtime({ cached: false }), cached = runtime();
  const a = await baseline.api.writeAnimatedFrameSequence(options(plan, baseline));
  const b = await cached.api.writeAnimatedFrameSequence(options(plan, cached));
  assert.equal(a.ok, true);assert.equal(b.ok, true);assert.equal(b.frameCount, 180);
  assert.deepEqual(Buffer.concat(cached.writes), Buffer.concat(baseline.writes));
  assert(cached.reads.length < baseline.reads.length / 2, `${cached.reads.length}/${baseline.reads.length}`);
  assert.equal(new Set(cached.reads.map(t => Math.round(t * 1000))).size, cached.reads.length);
  assert.equal(cached.released(), cached.reads.length);assert.equal(cached.closed(), 1);
  assert(cached.instances.every(cache => cache.byteLength === 0));
});

test('unaligned repeats and ping-pong retain exact source phase, timestamps and pixels', async () => {
  for (const seam of ['cut','pingPong']) {
    const plan = timeline.planMotionTimeline({ sourceDurationMs: 2500, startMs: 500, endMs: 1200, mode: 'duration', totalDurationMs: 30000,
      repeatCount: 1, seam, transitionMs: 0, quality: 'compatibility' });
    const baseline = runtime({ cached: false }), cached = runtime();
    assert.equal((await baseline.api.writeAnimatedFrameSequence(options(plan, baseline))).ok, true);
    assert.equal((await cached.api.writeAnimatedFrameSequence(options(plan, cached))).ok, true);
    assert.deepEqual(Buffer.concat(cached.writes), Buffer.concat(baseline.writes));
    assert(cached.reads.length < baseline.reads.length);assert(cached.reads.every(t => t >= 500 && t < 1200));
  }
});

test('failed and cancelled sequences release cached pixels, decoder and incomplete output', async () => {
  const plan = timeline.planMotionTimeline({ sourceDurationMs: 1000, mode: 'count', repeatCount: 3,
    totalDurationMs: 3000, seam: 'cut', transitionMs: 0, quality: 'smooth60' });
  for (const settings of [{ cancelAfter: 10 }, { decodeFailure: true }]) {
    const rt = runtime(settings);const result = await rt.api.writeAnimatedFrameSequence(options(plan, rt));
    assert.equal(result.ok, false);assert.equal(rt.closed(), 1);assert.deepEqual(rt.removed, ['/owned/sequence.wpef']);
    assert(rt.instances.every(cache => cache.byteLength === 0));
  }
});

test('one-shot video sampling does not retain unused frames and separate tasks cannot share pixel data', async () => {
  const plan = timeline.planMotionTimeline({ sourceDurationMs: 1000, mode: 'count', repeatCount: 1,
    totalDurationMs: 1000, seam: 'cut', transitionMs: 0, quality: 'smooth60' });
  const first = runtime(), second = runtime({ offset: 40 });
  await first.api.writeAnimatedFrameSequence(options(plan, first));await second.api.writeAnimatedFrameSequence(options(plan, second));
  assert.equal(first.reads.length, 60);assert.equal(second.reads.length, 60);
  assert.notDeepEqual(Buffer.concat(first.writes), Buffer.concat(second.writes));
});
