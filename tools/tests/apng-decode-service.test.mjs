import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { decodeFixturePng, makeApng } from './apng-fixtures.mjs';

const model = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/ApngDecoder.ets', import.meta.url)));
function executable(relative, exports) {
  const text = readFileSync(new URL(relative, import.meta.url), 'utf8');
  return stripTypeScriptTypes(text.replace(/^import\s[\s\S]*?;\n/gm, '').replace(/^export /gm, '')) + `\n({${exports}});`;
}
const serviceCode = executable('../../entry/src/main/ets/services/ApngDecodeService.ets', 'readApngDocument,openApngDecodeSession,ApngDecodeSession');
const captureCode = executable('../../entry/src/main/ets/services/FrameCaptureService.ets', 'readAnimatedInfo,decodeAnimatedFrame');
const R = [255, 0, 0, 255], G = [0, 255, 0, 255], B = [0, 0, 255, 255], T = [0, 0, 0, 0];
const sample = makeApng({ frames: [{ pixels: [...R, ...G] }, { width: 1, height: 1, x: 1, pixels: B },
  { width: 1, height: 1, pixels: T }] });
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }

function runtime(settings = {}) {
  const bytes = settings.bytes ?? sample;
  const stats = { opens: 0, closes: 0, patchDecodes: 0, patchReleases: 0, sourceReleases: 0, outputReleases: 0, nativeDecodes: 0 };
  const outputs = [], diagnostics = [];
  const image = {
    PixelMapFormat: { RGBA_8888: 3 }, AlphaType: { PREMUL: 2 },
    createImageSource(input) {
      if (typeof input === 'string') return {
        getFrameCount: async () => {
          if ('nativeProbeError' in settings) throw settings.nativeProbeError;
          if (settings.nativeProbeThrows) throw new Error('ImageKit no APNG');
          return settings.nativeCount ?? 1;
        },
        getImageInfo: async () => ({ size: { width: 2, height: 1 } }),
        getDelayTimeList: async () => settings.nativeDelays ?? [50, 60],
        createPixelMap: async options => { stats.nativeDecodes++; return { options, release: async () => {} }; },
        release: async () => { stats.sourceReleases++; },
      };
      const patch = decodeFixturePng(input);
      return {
        createPixelMap: async options => {
          stats.patchDecodes++;
          assert.equal(options.desiredPixelFormat, 3);
          if (settings.patchGate) await settings.patchGate.promise;
          if (settings.patchError) throw new Error('native png decode rejected');
          let rgba = Buffer.from(patch.rgba);
          const alphaType = settings.alphaType ?? 3;
          if (alphaType === 2) {
            for (let i = 0; i < rgba.length; i += 4) for (let c = 0; c < 3; c++) rgba[i + c] = Math.round(rgba[i + c] * rgba[i + 3] / 255);
          }
          return {
            getImageInfo: async () => ({ size: { width: patch.width, height: patch.height },
              stride: settings.stride ?? patch.width * 4, pixelFormat: 3, alphaType, isHdr: false }),
            getPixelBytesNumber: () => settings.byteCount ?? rgba.length,
            readPixelsToBuffer: async target => { new Uint8Array(target).set(rgba); },
            release: async () => { stats.patchReleases++; },
          };
        },
        release: async () => { stats.sourceReleases++; },
      };
    },
    async createPixelMap(buffer, options) {
      assert.equal(options.srcPixelFormat, 3);
      assert.equal(options.pixelFormat, 3);
      assert.equal(options.alphaType, 2);
      const output = { pixels: Array.from(new Uint8Array(buffer)), options, scales: [],
        scale: async (x, y) => { output.scales.push([x, y]); if (settings.scaleError) throw new Error('scale rejected'); },
        release: async () => { stats.outputReleases++; } };
      outputs.push(output);
      if (settings.outputGate) await settings.outputGate.promise;
      return output;
    },
  };
  const fileIo = {
    OpenMode: { READ_ONLY: 1 },
    openSync() { stats.opens++; return { fd: 7 }; },
    statSync: () => ({ size: settings.fileSize ?? bytes.length }),
    async read(_fd, target, { offset, length }) {
      const count = Math.max(0, Math.min(length, bytes.length - offset, settings.shortRead ?? Infinity));
      new Uint8Array(target).set(bytes.subarray(offset, offset + count));
      return count;
    },
    closeSync() { stats.closes++; },
  };
  const context = { ...model, APNG_MAX_PIXEL_WORK: settings.workBudget ?? model.APNG_MAX_PIXEL_WORK,
    image, fileIo, hilog: { warn: (...args) => diagnostics.push(args), info: (...args) => diagnostics.push(args) },
    ArrayBuffer, Uint8Array, setTimeout, console };
  const service = runInNewContext(serviceCode, context);
  const capture = runInNewContext(captureCode, { ...context, ...service, getAppContext: () => ({ filesDir: '/test' }) });
  return { service, capture, stats, outputs, diagnostics };
}

test('sequential APNG session composites skipped frames once, same-index reads reuse canvas, backwards seeks replay', async () => {
  const rt = runtime({ shortRead: 7 });
  const session = await rt.service.openApngDecodeSession('/renamed.png');
  assert.deepEqual([session.width, session.height, session.frameCount, ...session.delays], [2, 1, 3, 100, 100, 100]);
  assert.equal(rt.stats.closes, 1);
  const first = await session.decodeFrame(0, 1);
  assert.deepEqual(first.pixels, [...R, ...G]);
  assert.deepEqual(first.scales, [[0.5, 1]]);
  assert.deepEqual((await session.decodeFrame(2)).pixels, [...T, ...B]);
  assert.equal(rt.stats.patchDecodes, 3);
  assert.deepEqual((await session.decodeFrame(2)).pixels, [...T, ...B]);
  assert.equal(rt.stats.patchDecodes, 3);
  assert.deepEqual((await session.decodeFrame(1)).pixels, [...R, ...B]);
  assert.equal(rt.stats.patchDecodes, 5);
  session.close();
  await assert.rejects(session.decodeFrame(0), /SESSION_CLOSED/);
  assert.equal(rt.stats.patchReleases, 5);
  assert.equal(rt.stats.sourceReleases, 5);
});

test('ImageKit readPixelsToBuffer uses packed RGBA even when reported DMA stride is larger', async () => {
  const bytes = makeApng({ width: 1, height: 2, frames: [{ pixels: [255, 0, 0, 128, 0, 0, 255, 255] }] });
  for (const alphaType of [2, 3]) {
    const rt = runtime({ bytes, stride: 256, alphaType });
    const session = await rt.service.openApngDecodeSession('/alpha.apng');
    assert.deepEqual((await session.decodeFrame(0)).pixels, [128, 0, 0, 128, 0, 0, 255, 255]);
    session.close();
  }
});

test('APNG crossfade head fork shares compressed input but keeps independent sequential composition state', async () => {
  const rt = runtime();
  const tail = await rt.service.openApngDecodeSession('/a.png');
  const head = tail.fork();
  assert.equal(rt.stats.opens, 1);
  assert.deepEqual((await tail.decodeFrame(2)).pixels, [...T, ...B]);
  assert.equal(rt.stats.patchDecodes, 3);
  assert.deepEqual((await head.decodeFrame(0)).pixels, [...R, ...G]);
  assert.equal(rt.stats.patchDecodes, 4);
  assert.deepEqual((await tail.decodeFrame(2)).pixels, [...T, ...B]);
  assert.equal(rt.stats.patchDecodes, 4, 'head decode must not rewind the tail compositor');
  tail.close();
  assert.deepEqual((await head.decodeFrame(1)).pixels, [...R, ...B]);
  assert.equal(rt.stats.patchDecodes, 5);
  await assert.rejects(tail.decodeFrame(0), /SESSION_CLOSED/);
  head.close();
  assert.throws(() => tail.fork(), /SESSION_CLOSED/);
  assert.equal(rt.stats.patchReleases, 5);
});

test('long native animation metadata is not truncated; incomplete or invalid timing uses a full-source fallback', async () => {
  const delays = Array(720).fill(20);
  const rt = runtime({ nativeCount: 720, nativeDelays: delays });
  const info = await rt.capture.readAnimatedInfo('/a.gif');
  assert.equal(info.frameCount, 720);
  assert.equal(info.delays.length, 720);
  assert.equal(info.delays.reduce((a, b) => a + b), 14400);
  assert.equal(rt.stats.opens, 0);
  assert.equal(rt.stats.sourceReleases, 1);
  for (const nativeDelays of [[20, 20], Array(721).fill(20), [...delays.slice(1), NaN], [...delays.slice(1), -1]]) {
    const bad = runtime({ nativeCount: 720, nativeDelays });
    const partial = await bad.capture.readAnimatedInfo('/a.gif');
    assert.equal(partial.frameCount, 720);
    assert.equal(partial.delays.length, 0);
  }
  const over = runtime({ bytes: Buffer.from('GIF89a123456'), nativeCount: 18001 });
  assert.equal((await over.capture.readAnimatedInfo('/a.gif')).frameCount, 0);
  assert.equal(over.stats.sourceReleases, 1);
});

test('metadata diagnostics never turn non-object decoder failures into a rejected source read or expose source text', async () => {
  for (const nativeProbeError of [null, undefined, 'decode_failed', 11, { code: 7600901 }]) {
    const rt = runtime({ bytes: Buffer.from('GIF89a123456'), nativeProbeError });
    assert.equal((await rt.capture.readAnimatedInfo('/private/owned-source.gif')).frameCount, 0);
    assert.equal(rt.stats.sourceReleases, 1);
    assert.ok(!JSON.stringify(rt.diagnostics).includes('/private/'));
    assert.ok(!JSON.stringify(rt.diagnostics).includes('decode_failed'));
  }
});

test('cancellation after native patch decode releases patch/source and never writes an output', async () => {
  const patchGate = deferred();
  const rt = runtime({ patchGate });
  let cancelled = false;
  const session = await rt.service.openApngDecodeSession('/a.png', () => cancelled);
  const pending = session.decodeFrame(0);
  while (!rt.stats.patchDecodes) await new Promise(r => setTimeout(r, 1));
  cancelled = true;
  patchGate.resolve();
  await assert.rejects(pending, /CANCELLED/);
  assert.equal(rt.stats.patchReleases, 1);
  assert.equal(rt.stats.sourceReleases, 1);
  assert.equal(rt.outputs.length, 0);
});

test('close while output creation awaits releases the late PixelMap', async () => {
  const outputGate = deferred();
  const rt = runtime({ outputGate });
  const session = await rt.service.openApngDecodeSession('/a.png');
  const pending = session.decodeFrame(0);
  while (!rt.outputs.length) await new Promise(r => setTimeout(r, 1));
  session.close(); outputGate.resolve();
  await assert.rejects(pending, /SESSION_CLOSED/);
  assert.equal(rt.stats.outputReleases, 1);
});

test('native decode/scale errors clean resources; malformed decoded layout reports only numeric structure', async () => {
  for (const settings of [{ patchError: true }, { scaleError: true }, { byteCount: 1 }]) {
    const rt = runtime(settings);
    const session = await rt.service.openApngDecodeSession('/private/source.png');
    await assert.rejects(session.decodeFrame(0, 1), /decode rejected|scale rejected|DECODED_LAYOUT/);
    assert.equal(rt.stats.sourceReleases, 1);
    assert.equal(rt.stats.patchReleases, settings.patchError ? 0 : 1);
    assert.equal(rt.stats.outputReleases, settings.scaleError ? 1 : 0);
    assert.ok(!JSON.stringify(rt.diagnostics).includes('/private/'));
    await assert.rejects(session.decodeFrame(0), /SESSION_CLOSED/);
  }
});

test('concurrent requests fail busy without disrupting the first decode and cumulative budget survives backwards seeks', async () => {
  const patchGate = deferred();
  const rt = runtime({ patchGate, workBudget: 7 });
  const session = await rt.service.openApngDecodeSession('/a.png');
  const pending = session.decodeFrame(0);
  await assert.rejects(session.decodeFrame(1), /SESSION_BUSY/);
  patchGate.resolve();
  await pending; // 2 patch + 2 output pixels.
  await session.decodeFrame(1); // +1 patch +2 output pixels.
  await assert.rejects(session.decodeFrame(0), /PIXEL_WORK_BUDGET/);
  assert.equal(rt.stats.patchDecodes, 2);
});

test('forward-frame budget preflight predicts actual patch and snapshot work without spending or resetting it',async()=>{
 const rt=runtime({workBudget:7}),session=await rt.service.openApngDecodeSession('/a.png');
 for(let i=0;i<3;i++)assert.equal(session.canDecodeForwardFrames([0,1]),true);
 assert.equal(rt.stats.patchDecodes,0);assert.equal(session.canDecodeForwardFrames([0,1,2]),false);
 for(const indices of [[],[-1],[2,1],[3],[NaN]])assert.equal(session.canDecodeForwardFrames(indices),false);
 await session.decodeFrame(0);assert.equal(session.canDecodeForwardFrames([1]),true);
 assert.equal(session.canDecodeForwardFrames([1,2]),false);assert.equal(session.canDecodeForwardFrames([0,0]),false);
 await session.decodeFrame(1);assert.equal(session.canDecodeForwardFrames([2]),false);
 await assert.rejects(session.decodeFrame(2),/PIXEL_WORK_BUDGET/);session.close();
 assert.throws(()=>session.canDecodeForwardFrames([2]),/SESSION_CLOSED/);
});

test('file reads close on static formats, truncation, byte-budget errors and cancellation', async () => {
  const nonPng = runtime({ bytes: Buffer.from('GIF89a123456') });
  assert.equal(await nonPng.service.openApngDecodeSession('/a.gif'), null);
  assert.equal(nonPng.stats.closes, 1);
  for (const settings of [{ fileSize: model.APNG_MAX_BYTES + 1 }, { fileSize: sample.length + 1 }]) {
    const rt = runtime(settings);
    await assert.rejects(rt.service.openApngDecodeSession('/a.png'), /BYTE_BUDGET|TRUNCATED_FILE/);
    assert.equal(rt.stats.closes, 1);
  }
  const cancelled = runtime();
  await assert.rejects(cancelled.service.openApngDecodeSession('/a.png', () => true), /CANCELLED/);
  assert.equal(cancelled.stats.opens, 0);
});

test('real FrameCapture metadata falls back for native 0/1/error and single-frame decode returns APNG canvas', async () => {
  for (const settings of [{ nativeCount: 0 }, { nativeCount: 1 }, { nativeProbeThrows: true }]) {
    const rt = runtime(settings);
    const info = await rt.capture.readAnimatedInfo('/animation.png');
    assert.deepEqual([info.frameCount, info.width, info.height, ...info.delays], [3, 2, 1, 100, 100, 100]);
    assert.deepEqual((await rt.capture.decodeAnimatedFrame('/animation.png', 2, 0, 2, 1)).pixels, [...T, ...B]);
    assert.equal(rt.stats.nativeDecodes, 0);
  }
  const gif = runtime({ bytes: Buffer.from('GIF89a123456'), nativeCount: 2 });
  assert.equal((await gif.capture.readAnimatedInfo('/a.gif')).frameCount, 2);
  assert.equal(gif.stats.opens, 0, 'native multiframe metadata stays on ImageKit');
  await gif.capture.decodeAnimatedFrame('/a.gif', 1, 0, 2, 1);
  assert.equal(gif.stats.nativeDecodes, 1);
  const bad = Buffer.from(sample); bad[bad.length - 1] ^= 1;
  const invalid = runtime({ bytes: bad });
  assert.equal((await invalid.capture.readAnimatedInfo('/bad.png')).frameCount, 0);
  assert.equal(await invalid.capture.decodeAnimatedFrame('/bad.png', 1, 0, 2, 1), null);
});
