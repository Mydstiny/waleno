import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readFileSync(new URL('../../entry/src/main/ets/services/MovingPhotoDiagnostics.ets', import.meta.url), 'utf8');
const script = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace(/^export /gm, ''))
  + ';({requestMoving,requestImageData,requestVideoFile});';
function runtime({ delayedId = false, reject = false, throws = false } = {}) {
  const pending = {}, timers = new Map(), cancelled = [], requests = [];
  let timerId = 0;
  const request = name => (...args) => {
    requests.push(name);
    if (throws) throw Error('SDK unavailable');
    const handler = args.at(-1);
    let resolveId, rejectId;
    const id = new Promise((resolve, reject) => { resolveId = resolve; rejectId = reject; });
    pending[name] = { handler, resolveId: () => resolveId('owned-' + name), rejectId };
    if (reject) rejectId(Error('SDK rejected'));
    else if (!delayedId) resolveId('owned-' + name);
    return id;
  };
  const api = runInNewContext(script, {
    photoAccessHelper: { PhotoKeys: {}, DeliveryMode: { HIGH_QUALITY_MODE: 1 }, MediaAssetManager: {
      requestMovingPhoto: request('moving'), requestImageData: request('image'), requestVideoFile: request('video'),
      cancelRequest: async (_ctx, id) => { cancelled.push(id); },
    } },
    fileUri: { getUriFromPath: path => 'file://own' + path },
    hilog: { warn() {} },
    setTimeout: (fn, ms) => { const id = ++timerId; timers.set(id, { fn, ms }); return id; },
    clearTimeout: id => timers.delete(id),
  });
  const calls = {
    moving: () => api.requestMoving({}, {}),
    image: () => api.requestImageData({}, {}, { deliveryMode: 1 }),
    video: () => api.requestVideoFile({}, {}, { deliveryMode: 1 }, '/private/owned.mp4'),
  };
  return { pending, timers, cancelled, requests, start: name => calls[name](),
    deliver(name, data) { const callback = pending[name].handler.onDataPrepared; return callback(data); },
    timeout() { const [id, timer] = [...timers][0]; timers.delete(id); timer.fn(); return timer.ms; } };
}
const tick = () => new Promise(setImmediate);
test('actual moving/image/video handlers settle detached platform callbacks without a caller receiver', async () => {
  for (const name of ['moving','image','video']) {
    const h = runtime(), data = name === 'moving' ? { getUri: () => 'file://owned' } : name === 'image' ? new ArrayBuffer(4) : true;
    const task = h.start(name); await h.deliver(name, data); const result = await task;
    assert.equal(result.outcome, 'ok');
    if (name === 'moving') assert.equal(result.photo, data);
    if (name === 'image') assert.equal(result.data, data);
    if (name === 'video') assert.equal(result.written, true);
    assert.equal(h.timers.size, 0);
  }
});
test('undefined and false detached callbacks return failed outcomes rather than waiting for timeout', async () => {
  for (const name of ['moving','image','video']) {
    const h = runtime(), task = h.start(name); await h.deliver(name, name === 'video' ? false : undefined);
    assert.equal((await task).outcome, 'failed'); assert.equal(h.timers.size, 0);
  }
});
test('duplicate detached callbacks cannot replace the already delivered resource', async () => {
  for (const name of ['moving','image','video']) {
    const h = runtime(), task = h.start(name), first = name === 'video' ? true : {};
    await h.deliver(name, first); await h.deliver(name, name === 'video' ? false : undefined);
    const result = await task; assert.equal(result.outcome, 'ok');
    if (name === 'moving') assert.equal(result.photo, first);
    if (name === 'image') assert.equal(result.data, first);
    if (name === 'video') assert.equal(result.written, true);
  }
});
test('timeouts cancel the known own request and later detached callbacks cannot turn timeout into success', async () => {
  for (const name of ['moving','image','video']) {
    const h = runtime(), task = h.start(name); await tick();
    assert.equal(h.timeout(), name === 'moving' ? 20000 : 10000);
    const result = await task; assert.equal(result.outcome, 'timeout'); await h.deliver(name, true);
    assert.equal(result.outcome, 'timeout'); assert.deepEqual(h.cancelled, ['owned-' + name]); assert.equal(h.timers.size, 0);
  }
});
test('a request ID delivered after timeout is cancelled without reissuing its media request', async () => {
  for (const name of ['moving','image','video']) {
    const h = runtime({ delayedId: true }), task = h.start(name); h.timeout(); assert.equal((await task).outcome, 'timeout');
    h.pending[name].resolveId(); await tick(); assert.deepEqual(h.cancelled, ['owned-' + name]); assert.deepEqual(h.requests, [name]);
  }
});
test('synchronous SDK failures and rejected requests still settle and clear every timer', async () => {
  for (const mode of [{ reject: true }, { throws: true }]) for (const name of ['moving','image','video']) {
    const h = runtime(mode), result = await h.start(name); assert.equal(result.outcome, 'failed'); assert.equal(h.timers.size, 0);
  }
});
