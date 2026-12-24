import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const timing = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/ImageExport.ets', import.meta.url)));

const source = readFileSync(new URL('../../entry/src/main/ets/services/WallpaperImageExportService.ets', import.meta.url), 'utf8');
const code = stripTypeScriptTypes(source.replace(/^import\s[\s\S]*?;\n/gm, '').replace(/^export /gm, '')) + `
newOutputPath = () => '/cache/output.gif';
finishResult = async (result) => result;
packGif = __pack;
packAnimatedWebp = __pack;
packStill = __pack;
verifyAnimatedOutput = async (_path, frameCount, width, height, duration) => ({
  frameCount, width, height, delays: Array(frameCount).fill(duration / frameCount) });
({ exportAnimated });`;

function runtime(settings = {}) {
  const calls = [], released = [], packed = [];
  let opens = 0, closes = 0, cancelled = false, nativeProbes = 0;
  const info = { width: 4, height: 2, frameCount: 3, delays: [50, 70, 100] };
  const decode = async index => {
    calls.push(index);
    if (settings.cancelAfter === index) cancelled = true;
    if (settings.nullAt === index) return null;
    if (settings.throwAt === index) throw new Error('APNG native PNG failure');
    return { index, release: async () => { released.push(index); } };
  };
  const session = { ...info, decodeFrame: decode, canDecodeForwardFrames: () => true, close: () => { closes++; } };
  const api = runInNewContext(code, {
    ...timing,
    AnimatedInfo: class {}, IMAGE_EXPORT_MAX_ANIMATED_FRAMES: 150,
    imageExportExtension: format => format,
    readAnimatedInfo: async () => { nativeProbes++; return info; },
    decodeAnimatedFrame: async (_path, index) => decode(index),
    openApngDecodeSession: async (_path, isCancelled) => {
      opens++;
      assert.equal(isCancelled(), false);
      return settings.nativeOnly ? null : session;
    },
    __pack: async frames => {
      packed.push(Array.isArray(frames) ? Array.from(frames, f => f.index) : [frames.index]);
      if (settings.packThrows) throw new Error('encoder rejected');
      return !settings.packFails;
    },
    fileIo: { statSync: () => ({ size: 999 }) },
  });
  const run = overrides => api.exportAnimated('/source.png', { cacheDir: '/cache' }, {
    sourceType: 'animated', format: 'gif', fps: 10, maxEdge: 4, loopCount: 0,
    startMs: 0, targetDurationMs: 300, loopMode: 'repeat',
    isCancelled: () => cancelled, ...overrides,
  });
  return { run, calls, released, packed, stats: () => ({ opens, closes, nativeProbes }) };
}

test('ordinary APNG export uses one sequential session and preserves requested duration and source timing', async () => {
  for (const format of ['gif', 'webp']) {
    const rt = runtime();
    const result = await rt.run({ format });
    assert.equal(result.ok, true);
    assert.deepEqual(rt.calls, [0, 1, 2]);
    assert.deepEqual(rt.packed, [[0, 1, 2]]);
    assert.deepEqual(rt.released, [0, 1, 2]);
    assert.deepEqual(rt.stats(), { opens: 1, closes: 1, nativeProbes: 0 });
    assert.equal(result.frameCount, 3);
    assert.equal(result.durationMs, 300);
    assert.equal(result.sourceDurationMs, 220);
  }
});

test('a missing middle frame fails export and releases earlier frames instead of encoding a shortened animation', async () => {
  for (const nativeOnly of [false, true]) {
    const rt = runtime({ nullAt: 1, nativeOnly });
    const result = await rt.run();
    assert.equal(result.ok, false);
    assert.equal(result.errorCode, 'frameDecodeFailed');
    assert.deepEqual(rt.calls, [0, 1]);
    assert.deepEqual(rt.released, [0]);
    assert.deepEqual(rt.packed, []);
    assert.equal(rt.stats().closes, nativeOnly ? 0 : 1);
  }
});

test('APNG decode rejection releases previous frames and closes its session', async () => {
  const rt = runtime({ throwAt: 1 });
  await assert.rejects(rt.run(), /native PNG failure/);
  assert.deepEqual(rt.released, [0]);
  assert.deepEqual(rt.packed, []);
  assert.equal(rt.stats().closes, 1);
});

test('cancellation after first or final decode closes session, releases returned maps and never calls encoder', async () => {
  for (const cancelAfter of [0, 2]) {
    const rt = runtime({ cancelAfter });
    const result = await rt.run();
    assert.equal(result.ok, false);
    assert.equal(result.errorCode, 'cancelled');
    assert.deepEqual(rt.released, Array.from({ length: cancelAfter + 1 }, (_, i) => i));
    assert.deepEqual(rt.packed, []);
    assert.equal(rt.stats().closes, 1);
  }
});

test('encoder failure and rejection both release all frames and close APNG session', async () => {
  for (const packThrows of [false, true]) {
    const rt = runtime({ packThrows, packFails: true });
    if (packThrows) await assert.rejects(rt.run(), /encoder rejected/);
    else assert.equal((await rt.run()).ok, false);
    assert.deepEqual(rt.released, [0, 1, 2]);
    assert.equal(rt.stats().closes, 1);
  }
});

test('still export reads the selected APNG frame and releases frame/session on success or cancellation', async () => {
  for (const cancelAfter of [-1, 2]) {
    const rt = runtime({ cancelAfter });
    const result = await rt.run({ format: 'png', frameIndex: 2 });
    assert.equal(result.ok, cancelAfter < 0);
    assert.deepEqual(rt.calls, [2]);
    assert.deepEqual(rt.released, [2]);
    assert.deepEqual(rt.packed, cancelAfter < 0 ? [[2]] : []);
    assert.equal(rt.stats().closes, 1);
  }
});
