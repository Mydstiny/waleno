import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const timeline = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url)));
const pixels = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/PixelConvert.ets', import.meta.url)));

const source = readFileSync(new URL('../../entry/src/main/ets/services/AnimatedMovingPhotoService.ets', import.meta.url), 'utf8');
const executable = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace(/^export /gm, ''))
  + '\n({ exportAnimatedImageMovingClip, sequenceLayout, writeAnimatedFrameSequence });';
const noCompletedReuseSource = source.replace('const unmixed: boolean = sink !== null', 'const unmixed: boolean = false && sink !== null');
assert.notEqual(noCompletedReuseSource, source, 'comparison baseline disables only the completed-frame reuse gate');
const noCompletedReuseExecutable = stripTypeScriptTypes(noCompletedReuseSource.replace(/^import .*;\n/gm, '').replace(/^export /gm, ''))
  + '\n({ exportAnimatedImageMovingClip, sequenceLayout, writeAnimatedFrameSequence });';

function runtime({ width = 1440, height = 900, nativeFailure, rejectNative = false,
  actualSize, paddedRgba = false, capacityPadding = false, alphaType = 1,
  pixelSamples = [[11, 22, 33, 255]], byteCountOverride, apng = null,
  sourceFrames = 2, delays = [100, 100], streamFailureIndex = -1, onStreamPush,
  streamAutoFinish = true, streamId = 7, reuseCompleted = true, pixelSamplesByIndex, nativeBlend } = {}) {
  const calls = [];
  const removed = [];
  const writes = [];
  const logs = [];
  const readCapacities = [];
  let mapsCreated = 0;
  let mapsReleased = 0;
  let sourcesReleased = 0;
  let sourcesCreated = 0;
  const decoded = [], pushed = [], pushedBytes = [], streamRequests = [], streamCancels = [];
  let finishStream;
  const completion = new Promise(resolve => { finishStream = resolve; });
  const finish = (ok = true) => finishStream({ ok, code: ok ? 'ok' : 'cancelled', message: 'stream test',
    frames: ok ? pushed.length : 0, durationMs: ok ? Math.round(pushed.length * 1000 / streamRequests[0].request.fps) : 0,
    width: streamRequests[0]?.request.outW ?? 0, height: streamRequests[0]?.request.outH ?? 0, hasAudio: false });
  const api = runInNewContext(reuseCompleted ? executable : noCompletedReuseExecutable, {
    ArrayBuffer, Uint8Array, DataView,
    ...timeline, ...pixels,
    hilog: { info: (...args) => { logs.push(args); } },
    ClipLayout: class {},
    openApngDecodeSession: async () => apng,
    readAnimatedInfo: async () => ({ width, height, frameCount: sourceFrames, delays }),
    image: {
      PixelMapFormat: { NV12: 1, RGBA_8888: 2 },
      AlphaType: { UNKNOWN: 0, OPAQUE: 1, PREMUL: 2, UNPREMUL: 3 }, AntiAliasingLevel: { HIGH: 3 },
      createImageSource: () => { const sourceId = ++sourcesCreated; return {
        release: async () => { sourcesReleased++; },
        createPixelMap: async ({ desiredSize, index }) => {
          mapsCreated++;
          decoded.push({ sourceId, index });
          let { width: w, height: h } = actualSize ?? desiredSize;
          const stride = paddedRgba ? Math.ceil(w * 4 / 64) * 64 : w * 4;
          const capacity = byteCountOverride ?? (capacityPadding ? stride * Math.ceil(h / 16) * 16 : w * h * 4);
          return {
            crop: async ({ size }) => { w = size.width; h = size.height; },
            scale: async (x, y) => { w = Math.round(w * x); h = Math.round(h * y); },
            convertPixelFormat: async () => { throw new Error('must preserve source alpha, without NV12 roundtrip'); },
            getImageInfo: async () => ({ stride, size: { width: w, height: h }, pixelFormat: 2, alphaType }),
            getPixelBytesNumber: () => capacity,
            readPixelsToBuffer: async (buffer) => {
              assert.equal(buffer.byteLength, capacity, 'reader receives the advertised capacity');
              readCapacities.push(buffer.byteLength);
              const rgba = new Uint8Array(buffer);
              rgba.fill(222); // Tail capacity must not become pixels in the WPEF frame.
              const samples = pixelSamplesByIndex ? pixelSamplesByIndex(index) : pixelSamples;
              for (let offset = 0; offset < w * h * 4; offset += 4) {
                rgba.set(samples[(offset / 4) % samples.length], offset);
              }
            },
            readPixels: async () => { throw new Error('PositionArea would change alpha semantics'); },
            release: async () => { mapsReleased++; },
          };
        },
      }; },
    },
    fileIo: {
      OpenMode: { CREATE: 1, TRUNC: 2, WRITE_ONLY: 4 },
      openSync: () => ({ fd: 7 }),
      writeSync: (_fd, bytes) => { writes.push(bytes); return bytes.byteLength; },
      closeSync() {},
      unlinkSync: (path) => { removed.push(path); },
    },
    movingnapi: {
      blendPackedRgba: nativeBlend,
      beginFrameStream(request, header) {
        streamRequests.push({ request, header });
        if (!streamId) finish(false);
        return { id: streamId, completion };
      },
      async pushFrameStream(id, index, bytes) {
        assert.equal(id, streamId);
        assert.equal(index, pushed.length);
        assert.equal(bytes.byteLength, width * height * 3 / 2);
        if (index === streamFailureIndex) return false;
        pushed.push(index);
        // Production N-API also copies the supplied immutable pixels before its asynchronous queue work.
        pushedBytes.push(Buffer.from(new Uint8Array(bytes)));
        if (onStreamPush) await onStreamPush(index, bytes);
        if (streamAutoFinish && index + 1 === new DataView(streamRequests[0].header).getUint32(20, true)) finish();
        return true;
      },
      cancelFrameStream(id) { streamCancels.push(id); if (streamAutoFinish) finish(false); },
      exportFrameSequence: async (request) => {
        calls.push(request);
        if (rejectNative) throw new Error('native rejected');
        return nativeFailure ?? { ok: true, code: 'ok', message: '帧序列已编码为 H.264', frames: 4,
          durationMs: 1000, width: request.outW, height: request.outH, hasAudio: false };
      },
    },
  });
  return { api, calls, removed, writes, logs, readCapacities, decoded, pushed, pushedBytes, streamRequests, streamCancels, finish,
    sourceCount: () => sourcesCreated,
    releases: () => ({ mapsCreated, mapsReleased, sourcesReleased }) };
}

function options(overrides = {}) {
  return {
    sourcePath: '/input.gif', sequencePath: '/cache/frames.wpef', outputPath: '/cache/moving.mp4',
    fps: 4, targetDurationMs: 1000, maxEdge: 360,
    layoutSourceWidth: 720, layoutSourceHeight: 450,
    layout: { outW: 720, outH: 450, dstX: 0, dstY: 0, dstW: 720, dstH: 450,
      srcX: 0, srcY: 0, srcW: 720, srcH: 450 },
    ...overrides,
  };
}

test('APNG sequence reuses one composition session across wraparound and closes it after encoding', async () => {
  const indices = [];
  let closed = 0;
  let released = 0;
  const apng = { width: 320, height: 690, frameCount: 2, delays: [100, 100],
    close() { closed++; },
    async decodeFrame(index, maxEdge) {
      indices.push(index);
      assert.equal(maxEdge, 540);
      let width = 250, height = 540;
      return {
        async getImageInfo() { return { size: { width, height }, stride: width * 4, pixelFormat: 2, alphaType: 2 }; },
        async scale(x, y) { width = Math.round(width * x); height = Math.round(height * y); },
        async convertPixelFormat() { throw new Error('APNG alpha must survive'); },
        getPixelBytesNumber() { return width * height * 4; },
        async readPixelsToBuffer() {},
        async release() { released++; },
      };
    },
  };
  const rt = runtime({ apng });
  const result = await rt.api.exportAnimatedImageMovingClip(options({ fps: 10, targetDurationMs: 500, maxEdge: 540 }));
  assert.equal(result.ok, true);
  assert.deepEqual(indices, [0, 1, 0, 1, 0]);
  assert.equal(closed, 1);
  assert.equal(released, 5);
  assert.equal(rt.releases().mapsCreated, 0, 'APNG never takes ImageKit multi-frame decode');
});

test('APNG decode failure closes the session and removes the partial sequence without native encoding', async () => {
  let closed = 0;
  const rt = runtime({ apng: { width: 320, height: 690, frameCount: 2, delays: [100, 100],
    close() { closed++; }, async decodeFrame() { throw new Error('APNG_CANCELLED'); },
  } });
  const result = await rt.api.exportAnimatedImageMovingClip(options());
  assert.equal(result.ok, false);
  assert.equal(closed, 1);
  assert.equal(rt.calls.length, 0);
  assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
});

test('animated source coordinates follow the written sequence while output layout stays unchanged', async () => {
  const rt = runtime();
  const result = await rt.api.exportAnimatedImageMovingClip(options());
  assert.equal(result.ok, true);
  assert.equal(result.message, '帧序列已编码为 H.264');
  const request = rt.calls[0];
  assert.deepEqual([request.srcW, request.srcH, request.outW, request.outH], [360, 224, 720, 450]);
  const header = new DataView(rt.writes[0]);
  assert.equal(request.srcW, header.getUint32(8, true));
  assert.equal(request.srcH, header.getUint32(12, true));
  assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
  assert.deepEqual(rt.releases(), { mapsCreated: 4, mapsReleased: 4, sourcesReleased: 4 });
});

test('animated cropped sources scale independently after even dimension rounding', async () => {
  const rt = runtime();
  const layout = { outW: 640, outH: 640, dstX: 0, dstY: 120, dstW: 640, dstH: 400,
    srcX: 180, srcY: 45, srcW: 360, srcH: 360 };
  await rt.api.exportAnimatedImageMovingClip(options({ layout }));
  const request = rt.calls[0];
  assert.equal(request.srcX, 90);
  assert.equal(request.srcW, 180);
  assert.equal(request.srcY, 45 * 224 / 450);
  assert.equal(request.srcH, 360 * 224 / 450);
  for (const key of ['outW', 'outH', 'dstX', 'dstY', 'dstW', 'dstH']) assert.equal(request[key], layout[key]);
  assert.deepEqual(layout, { outW: 640, outH: 640, dstX: 0, dstY: 120, dstW: 640, dstH: 400,
    srcX: 180, srcY: 45, srcW: 360, srcH: 360 }, 'caller layout is not mutated');
});

test('small animated inputs retain real source dimensions with a larger encoder canvas', async () => {
  const rt = runtime({ width: 32, height: 18 });
  await rt.api.exportAnimatedImageMovingClip(options({
    layoutSourceWidth: 32, layoutSourceHeight: 18,
    layout: { outW: 114, outH: 64, dstX: 0, dstY: 0, dstW: 114, dstH: 64,
      srcX: 0, srcY: 0, srcW: 32, srcH: 18 },
  }));
  assert.deepEqual([rt.calls[0].srcW, rt.calls[0].srcH, rt.calls[0].outW, rt.calls[0].outH], [32, 18, 114, 64]);
});

test('native encoding failure becomes the bridge result and still removes its sequence', async () => {
  const clip = { ok: false, code: 'encodeFailed', message: '帧序列编码失败', frames: 0,
    durationMs: 0, width: 0, height: 0, hasAudio: false };
  const rt = runtime({ nativeFailure: clip });
  const result = await rt.api.exportAnimatedImageMovingClip(options());
  assert.equal(result.ok, false);
  assert.equal(result.code, clip.code);
  assert.equal(result.message, clip.message);
  assert.equal(result.clip, clip);
  assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
});

test('rejected native work returns failure and cleans the sequence', async () => {
  const rt = runtime({ rejectNative: true });
  const result = await rt.api.exportAnimatedImageMovingClip(options());
  assert.equal(result.ok, false);
  assert.equal(result.code, 'nativeUnavailable');
  assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
});

test('invalid crops fail before native work and still remove the sequence', async () => {
  const rt = runtime();
  const opt = options();
  opt.layout.srcX = 1;
  const result = await rt.api.exportAnimatedImageMovingClip(opt);
  assert.equal(result.ok, false);
  assert.equal(result.code, 'invalidLayout');
  assert.equal(rt.calls.length, 0);
  assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
});

test('crop remapping rejects nonfinite, negative, out of bounds and missing crop canvas values', () => {
  const { api } = runtime();
  const sequence = { width: 360, height: 224 };
  for (const key of ['srcX', 'srcY', 'srcW', 'srcH']) {
    for (const value of [NaN, Infinity, -1]) {
      const opt = options();
      opt.layout[key] = value;
      assert.equal(api.sequenceLayout(opt, sequence), null, `${key}=${value}`);
    }
  }
  const withoutBasis = options({ layoutSourceWidth: undefined, layoutSourceHeight: undefined });
  assert.equal(api.sequenceLayout(withoutBasis, sequence).srcW, 360, 'legacy full-frame callers remain supported');
  withoutBasis.layout.srcX = 10;
  withoutBasis.layout.srcW = 700;
  assert.equal(api.sequenceLayout(withoutBasis, sequence), null, 'crop origin alone does not reveal the full source canvas');
  const edge = options();
  edge.layout.srcX = 720 / 7;
  edge.layout.srcW = 720 - edge.layout.srcX;
  const mapped = api.sequenceLayout(edge, sequence);
  assert.ok(mapped.srcX <= sequence.width - mapped.srcW, 'right-edge rounding satisfies native bounds');
});

function deviceGifOptions() {
  return options({ fps: 10, targetDurationMs: 2900, maxEdge: 540,
    layoutSourceWidth: 250, layoutSourceHeight: 540,
    layout: { outW: 250, outH: 540, dstX: 0, dstY: 0, dstW: 250, dstH: 540,
      srcX: 0, srcY: 0, srcW: 250, srcH: 540 } });
}

test('device GIF parameters produce 250×540, 29 frames and 2.9 seconds with packed RGBA', async () => {
  const rt = runtime({ width: 320, height: 690 });
  const result = await rt.api.exportAnimatedImageMovingClip(deviceGifOptions());
  const header = new DataView(rt.writes[0]);
  assert.equal(result.ok, true);
  assert.deepEqual([result.width, result.height, result.frameCount, result.durationMs], [250, 540, 29, 2900]);
  assert.deepEqual([header.getUint32(16, true), header.getUint32(24, true), header.getUint32(28, true)],
    [1000, 2, 540000]);
  assert.equal(rt.calls[0].fps, 10);
});

test('RGBA reads strip internal row padding and exclude unused buffer capacity from WPEF', async () => {
  const rt = runtime({ width: 320, height: 690, paddedRgba: true, capacityPadding: true });
  const result = await rt.api.exportAnimatedImageMovingClip(deviceGifOptions());
  const header = new DataView(rt.writes[0]);
  assert.equal(result.ok, true);
  assert.deepEqual([header.getUint32(8, true), header.getUint32(12, true), header.getUint32(16, true),
    header.getUint32(24, true), header.getUint32(28, true)], [250, 540, 1000, 2, 540000]);
  const first = new Uint8Array(rt.writes[1]);
  assert.deepEqual([...first.slice(0, 4)], [11, 22, 33, 255], 'native channel order remains RGBA');
  assert.deepEqual([...first.slice(1000, 1004)], [11, 22, 33, 255], 'second row starts at the canonical stride');
  assert.deepEqual([...first.slice(-4)], [11, 22, 33, 255], 'last pixel ends before padding');
  assert.equal(first.byteLength, 540000);
  assert.equal(rt.readCapacities[0], 557056);
  assert.equal(rt.logs.length, 1, 'one original-layout diagnostic per sequence');
  assert.deepEqual(rt.logs[0].slice(3), [250, 540, 250, 540, 1024, 557056, 1000, 540000, 2, 1]);
});

test('actual decoded size determines the WPEF header and native crop when desiredSize is not honored', async () => {
  const rt = runtime({ width: 320, height: 690, actualSize: { width: 320, height: 690 } });
  const result = await rt.api.exportAnimatedImageMovingClip(deviceGifOptions());
  const header = new DataView(rt.writes[0]);
  assert.equal(result.ok, true);
  assert.deepEqual([header.getUint32(8, true), header.getUint32(12, true), header.getUint32(28, true)],
    [320, 690, 883200]);
  assert.deepEqual([rt.calls[0].srcW, rt.calls[0].srcH, rt.calls[0].outW, rt.calls[0].outH], [320, 690, 250, 540]);
  assert.deepEqual(rt.logs[0].slice(3), [250, 540, 320, 690, 1280, 883200, 1280, 883200, 2, 1]);
});

function tinyOptions() {
  return options({ maxEdge: 2, layoutSourceWidth: 2, layoutSourceHeight: 2,
    layout: { outW: 64, outH: 64, dstX: 0, dstY: 0, dstW: 64, dstH: 64,
      srcX: 0, srcY: 0, srcW: 2, srcH: 2 } });
}

for (const fixture of [
  { name: 'UNPREMUL', alphaType: 3,
    source: [[255, 80, 20, 128], [140, 240, 12, 0], [10, 40, 250, 255], [80, 100, 200, 64]],
    expected: [[128, 40, 10, 255], [0, 0, 0, 255], [10, 40, 250, 255], [20, 25, 50, 255]] },
  { name: 'PREMUL', alphaType: 2,
    source: [[128, 40, 10, 128], [140, 240, 12, 0], [10, 40, 250, 255], [20, 25, 50, 64]],
    expected: [[128, 40, 10, 255], [0, 0, 0, 255], [10, 40, 250, 255], [20, 25, 50, 255]] },
  { name: 'OPAQUE', alphaType: 1,
    source: [[255, 80, 20, 128], [140, 240, 12, 0], [10, 40, 250, 255], [80, 100, 200, 64]],
    expected: [[255, 80, 20, 255], [140, 240, 12, 255], [10, 40, 250, 255], [80, 100, 200, 255]] },
]) {
  test(`RGBA ${fixture.name} preserves color and correctly flattens transparency onto black`, async () => {
    const rt = runtime({ width: 2, height: 2, alphaType: fixture.alphaType, pixelSamples: fixture.source });
    const result = await rt.api.exportAnimatedImageMovingClip(tinyOptions());
    assert.equal(result.ok, true);
    assert.deepEqual([...new Uint8Array(rt.writes[1])], fixture.expected.flat());
  });
}

test('unknown alpha and invalid reported buffer capacities fail before reading pixels', async () => {
  for (const overrides of [{ alphaType: 0 }, { byteCountOverride: 15 }, { byteCountOverride: NaN },
    { byteCountOverride: 16.5 }, { byteCountOverride: 256 * 1024 * 1024 + 1 }]) {
    const rt = runtime({ width: 2, height: 2, ...overrides });
    const result = await rt.api.exportAnimatedImageMovingClip(tinyOptions());
    assert.equal(result.ok, false);
    assert.equal(result.code, 'pixelReadFailed');
    assert.equal(rt.calls.length, 0);
    assert.equal(rt.readCapacities.length, 0);
    assert.deepEqual(rt.removed, ['/cache/frames.wpef']);
    assert.deepEqual(rt.releases(), { mapsCreated: 1, mapsReleased: 1, sourcesReleased: 1 });
  }
});

function streamedOptions({ sourceDurationMs = 14400, seam = 'cut', ...overrides } = {}) {
  return options({ streamFrames: true, sourceKind: 'animated',
    timeline: timeline.planMotionTimeline({ sourceDurationMs, mode: 'count', repeatCount: 1,
      totalDurationMs: sourceDurationMs, seam, transitionMs: seam === 'crossfade' ? 300 : 0, quality: 'smooth60' }),
    layout: { outW: 64, outH: 64, dstX: 0, dstY: 0, dstW: 64, dstH: 64,
      srcX: 0, srcY: 0, srcW: 64, srcH: 64 },
    region: { srcX: 0, srcY: 0, srcW: 64, srcH: 64, outW: 64, outH: 64 },
    layoutSourceWidth: 64, layoutSourceHeight: 64, ...overrides });
}

test('streamed long animation supplies every source frame at60fps through one persistent decoder without a raw-cycle file', async () => {
  const rt = runtime({ width: 64, height: 64, sourceFrames: 720, delays: Array(720).fill(20) });
  const result = await rt.api.exportAnimatedImageMovingClip(streamedOptions());
  assert.equal(result.ok, true);
  assert.deepEqual([result.frameCount, result.durationMs, result.pixelFormat], [864, 14400, 1]);
  assert.equal(rt.pushed.length, 864);
  assert.deepEqual([...new Set(rt.decoded.map(d => d.index))], Array.from({ length: 720 }, (_, i) => i));
  assert.equal(rt.sourceCount(), 1);
  assert.deepEqual(rt.releases(), { mapsCreated: 720, mapsReleased: 720, sourcesReleased: 1 });
  assert.deepEqual(rt.writes, []);
  assert.deepEqual(rt.removed, []);
  assert.equal(rt.calls.length, 0, 'no legacy WPEF encoder call');
  assert.equal(rt.streamRequests.length, 1);
  const { request, header } = rt.streamRequests[0];
  assert.equal(request.fps, 60);
  assert.match(request.videoId, /^\d{17}$/);
  assert.deepEqual([new DataView(header).getUint32(20, true), new DataView(header).getUint32(28, true)], [864, 6144]);
});

test('stream producer waits for encoder acceptance before decoding the next frame', async () => {
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const rt = runtime({ width: 64, height: 64, onStreamPush: index => index === 0 ? gate : undefined });
  const pending = rt.api.exportAnimatedImageMovingClip(streamedOptions({ sourceDurationMs: 100 }));
  while (!rt.pushed.length) await new Promise(resolve => setImmediate(resolve));
  assert.equal(rt.decoded.length, 1);
  release();
  assert.equal((await pending).ok, true);
  assert.equal(rt.pushed.length, 6);
});

test('cancelled/failed streamed producers await native cleanup before returning; all maps/sources are released', async () => {
  for (const cause of ['cancel', 'reject']) {
    let cancelled = false;
    const rt = runtime({ width: 64, height: 64, streamAutoFinish: false,
      streamFailureIndex: cause === 'reject' ? 2 : -1,
      onStreamPush: index => { if (cause === 'cancel' && index === 2) cancelled = true; } });
    let returned = false;
    const pending = rt.api.exportAnimatedImageMovingClip(streamedOptions({ sourceDurationMs: 100,
      cancelled: () => cancelled })).then(value => { returned = true; return value; });
    while (!rt.streamCancels.length) await new Promise(resolve => setImmediate(resolve));
    assert.equal(returned, false);
    assert.equal(rt.releases().mapsCreated, rt.releases().mapsReleased);
    assert.equal(rt.releases().sourcesReleased, 1);
    rt.finish(false);
    const result = await pending;
    assert.equal(result.ok, false);
    assert.equal(result.code, cause === 'cancel' ? 'cancelled' : 'nativeStreamStopped');
    assert.ok(rt.streamCancels.every(id => id === 7));
    assert.equal(rt.writes.length, 0);
  }
});

test('streamed crossfade uses independent head and tail decoders and releases both', async () => {
  const rt = runtime({ width: 64, height: 64, sourceFrames: 720, delays: Array(720).fill(20) });
  const result = await rt.api.exportAnimatedImageMovingClip(streamedOptions({ seam: 'crossfade' }));
  assert.equal(result.ok, true);
  assert.equal(rt.pushed.length, 846);
  assert.equal(rt.sourceCount(), 2);
  assert.equal(rt.releases().sourcesReleased, 2);
  const tail = rt.decoded.filter(d => d.sourceId === 1).map(d => d.index);
  const head = rt.decoded.filter(d => d.sourceId === 2).map(d => d.index);
  assert.equal(Math.max(...tail), 719);
  assert.ok(head.length > 0 && Math.max(...head) <= 15);
  assert.ok(tail.every((index, i) => !i || index >= tail[i - 1]), 'head reads never rewind tail');
  assert.equal(rt.releases().mapsCreated, rt.releases().mapsReleased);
});

test('completed-frame reuse preserves every output byte/PTS slot for unequal delays, trims, crossfade and ping-pong', async () => {
  for (const seam of ['cut', 'crossfade', 'pingPong']) {
    const plan = timeline.planMotionTimeline({ sourceDurationMs: 500, startMs: 35, endMs: 420,
      mode: 'count', repeatCount: 2, totalDurationMs: 1000, seam,
      transitionMs: seam === 'crossfade' ? 100 : 0, quality: 'smooth60' });
    const settings = { width: 64, height: 64, sourceFrames: 5, delays: [100, 10, 90, 100, 200],
      pixelSamplesByIndex: index => [[20 + index * 40, 210 - index * 30, 15 + index * 19, 255]] };
    const baseline = runtime({ ...settings, reuseCompleted: false }), cached = runtime(settings);
    const opts = streamedOptions({ timeline: plan });
    const a = await baseline.api.exportAnimatedImageMovingClip(opts);
    const b = await cached.api.exportAnimatedImageMovingClip(opts);
    assert.equal(a.ok, true); assert.equal(b.ok, true);
    assert.deepEqual(cached.pushed, baseline.pushed, seam + ': every logical output index is submitted');
    assert.equal(cached.pushed.length, plan.frameCount);
    assert.deepEqual(cached.pushedBytes, baseline.pushedBytes, seam + ': converted pixels match without skipping blends');
    assert(cached.decoded.length < baseline.decoded.length, seam + ': redundant decode/crop/scale is skipped');
    assert.equal(cached.releases().mapsCreated, cached.releases().mapsReleased);
    assert.equal(new DataView(cached.streamRequests[0].header).getUint32(20, true), plan.frameCount);
  }
});

test('crossfade weights are never cached even when both decoded source indices remain unchanged', async () => {
  const settings = { width: 64, height: 64, sourceFrames: 2, delays: [500, 500],
    pixelSamplesByIndex: index => [[index ? 230 : 20, index ? 30 : 220, 50, 255]] };
  const baseline = runtime({ ...settings, reuseCompleted: false }), cached = runtime(settings);
  const opts = streamedOptions({ sourceDurationMs: 1000, seam: 'crossfade' });
  assert.equal((await baseline.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.equal((await cached.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.deepEqual(cached.pushedBytes, baseline.pushedBytes);
  const mixed = cached.pushed.map(index => timeline.motionSampleAt(opts.timeline, index * 1000 / 60))
    .map((sample, index) => ({ sample, index })).filter(x => x.sample.secondMs >= 0 && x.sample.mix > 0);
  assert(mixed.length >= 3);
  assert(new Set(mixed.map(x => cached.pushedBytes[x.index].toString('base64'))).size >= 3,
    'different weights produce different completed pixels despite identical head/tail source indices');
});

test('native packed blending preserves every streamed output pixel and changing weight against the JS fallback', async () => {
  const settings = { width: 64, height: 64, sourceFrames: 2, delays: [500, 500],
    pixelSamplesByIndex: index => [[index ? 230 : 20, index ? 30 : 220, 50, 255]] };
  const calls = [];
  const native = runtime({ ...settings, nativeBlend(first, second, mix) {
    calls.push(mix);
    return timeline.blendMotionRgba(new Uint8Array(first), new Uint8Array(second), mix).buffer;
  } });
  const fallback = runtime(settings), opts = streamedOptions({ sourceDurationMs: 1000, seam: 'crossfade' });
  assert.equal((await native.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.equal((await fallback.api.exportAnimatedImageMovingClip(opts)).ok, true);
  const expected = Array.from({ length: opts.timeline.frameCount }, (_, i) => timeline.motionSampleAt(opts.timeline, i * 1000 / 60))
    .filter(sample => sample.secondMs >= 0 && sample.mix > 0).map(sample => sample.mix);
  assert.deepEqual(calls, expected);
  assert.deepEqual(native.pushed, fallback.pushed);
  assert.deepEqual(native.pushedBytes, fallback.pushedBytes);
  assert.equal(native.releases().mapsCreated, native.releases().mapsReleased);
});

test('invalid or failed native blending cancels its original stream and releases decoded frames', async () => {
  for (const nativeBlend of [() => new ArrayBuffer(4), () => { throw new Error('allocation failed'); }]) {
    const rt = runtime({ width: 64, height: 64, sourceFrames: 2, delays: [500, 500], nativeBlend });
    const opts = streamedOptions({ sourceDurationMs: 1000, seam: 'crossfade' });
    const result = await rt.api.exportAnimatedImageMovingClip(opts);
    assert.equal(result.ok, false);
    assert.equal(result.code, 'nativeStreamStopped');
    assert(rt.pushed.length < opts.timeline.frameCount);
    assert(rt.streamCancels.includes(7));
    assert.equal(rt.releases().mapsCreated, rt.releases().mapsReleased);
    assert.equal(rt.releases().sourcesReleased, 2);
  }
});

test('completed-frame state is task-local and output slots still respect backpressure and cancellation on cache hits', async () => {
  let previous;
  let hits = 0, cancelled = false;
  const first = runtime({ width: 64, height: 64, sourceFrames: 2, delays: [500, 500],
    onStreamPush(index, bytes) { if (previous === bytes) hits++; previous = bytes; if (index === 2) cancelled = true; } });
  const result = await first.api.exportAnimatedImageMovingClip(streamedOptions({ sourceDurationMs: 100,
    cancelled: () => cancelled }));
  assert.equal(result.ok, false); assert.equal(result.code, 'cancelled');
  assert.deepEqual(first.pushed, [0, 1, 2]); assert.equal(first.decoded.length, 1); assert.equal(hits, 2);
  const second = runtime({ width: 64, height: 64, sourceFrames: 2, delays: [500, 500],
    pixelSamples: [[200, 10, 20, 255]] });
  assert.equal((await second.api.exportAnimatedImageMovingClip(streamedOptions({ sourceDurationMs: 100 }))).ok, true);
  assert.equal(second.decoded.length, 1); assert.notDeepEqual(second.pushedBytes[0], first.pushedBytes[0]);
  assert.equal(first.releases().mapsCreated, first.releases().mapsReleased);
});

test('free10-second50fps source retains600 output slots while requiring only500 completed frame renders', async () => {
  const baseline = runtime({ width: 64, height: 64, sourceFrames: 720, delays: Array(720).fill(20), reuseCompleted: false });
  const cached = runtime({ width: 64, height: 64, sourceFrames: 720, delays: Array(720).fill(20) });
  const opts = streamedOptions({ sourceDurationMs: 10000 });
  assert.equal((await baseline.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.equal((await cached.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.equal(cached.pushed.length, 600); assert.equal(baseline.decoded.length, 600); assert.equal(cached.decoded.length, 500);
  assert.deepEqual(cached.pushedBytes, baseline.pushedBytes);
  assert.deepEqual([...new Set(cached.decoded.map(x => x.index))], Array.from({ length: 500 }, (_, i) => i));
});

test('streamed APNG reuse keeps independent composition sessions and byte-identical changing crossfade weights', async () => {
  function composition() {
    const calls = [], closed = [], released = [];
    function session(head = false) {
      return { width: 64, height: 64, frameCount: 2, delays: [500, 500],
        fork: () => session(true), close: () => closed.push(head),
        async decodeFrame(index) {
          calls.push({ head, index });
          return { crop: async () => {}, scale: async () => {},
            getImageInfo: async () => ({ size: { width: 64, height: 64 }, stride: 256, pixelFormat: 2, alphaType: 1 }),
            getPixelBytesNumber: () => 64 * 64 * 4,
            async readPixelsToBuffer(buffer) {
              const bytes = new Uint8Array(buffer);
              for (let i = 0; i < bytes.length; i += 4) bytes.set([index ? 230 : 20, index ? 30 : 220, 50, 255], i);
            }, release: async () => { released.push(head); } };
        } };
    }
    return { apng: session(), calls, closed, released };
  }
  const a = composition(), b = composition();
  const baseline = runtime({ width: 64, height: 64, apng: a.apng, reuseCompleted: false });
  const cached = runtime({ width: 64, height: 64, apng: b.apng });
  const opts = streamedOptions({ sourceDurationMs: 1000, seam: 'crossfade' });
  assert.equal((await baseline.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.equal((await cached.api.exportAnimatedImageMovingClip(opts)).ok, true);
  assert.deepEqual(cached.pushedBytes, baseline.pushedBytes);
  assert(b.calls.length < a.calls.length);
  assert.deepEqual(b.closed.sort(), [false, true]); assert.equal(b.released.length, b.calls.length);
  assert.equal(cached.sourceCount(), 0, 'APNG composition does not create an ImageKit animation decoder');
  const tail = b.calls.filter(x => !x.head).map(x => x.index);
  assert(tail.every((index, i) => !i || index >= tail[i - 1]));
});

test('generic sinks may mutate their input and never receive a reused completed buffer', async () => {
  const rt = runtime({ width: 64, height: 64 }); const frames = [];
  const sequence = await rt.api.writeAnimatedFrameSequence(streamedOptions({ sourceDurationMs: 100 }), {
    start: () => true,
    async write(bytes) { frames.push(Buffer.from(new Uint8Array(bytes))); new Uint8Array(bytes).fill(99); return true; },
  });
  assert.equal(sequence.ok, true); assert.equal(frames.length, 6); assert.equal(rt.decoded.length, 6);
  assert(frames.every(frame => frame.equals(frames[0])), 'sink mutation never contaminates the next decoded frame');
});
