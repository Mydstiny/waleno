import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readFileSync(new URL('../../entry/src/main/ets/services/VideoThumbnailService.ets', import.meta.url), 'utf8');
const code = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace(/^export /gm, '')) + '\nVideoFrameSession;';

function runtime({ rejectCreate = false, rejectFrame = false, rejectSource = false } = {}) {
  const calls = { created: 0, released: 0, closed: 0, times: [] };
  const Class = runInNewContext(code, {
    fileIo: { OpenMode: { READ_ONLY: 1 }, openSync: () => ({ fd: 4 }), statSync: () => ({ size: 999 }),
      closeSync: () => { calls.closed++; } },
    media: { AVImageQueryOptions: { AV_IMAGE_QUERY_CLOSEST: 7 }, createAVImageGenerator: async () => {
      calls.created++;
      if (rejectCreate) throw new Error('decoder unavailable');
      return { set fdSrc(v) { if (rejectSource) throw new Error('invalid source'); assert.equal(v.fd, 4); },
        fetchFrameByTime: async (time, query, params) => {
          calls.times.push(time); assert.equal(query, 7); assert.deepEqual([params.width, params.height], [360, 720]);
          if (rejectFrame) throw new Error('bad frame');
          return { time };
        }, release: async () => { calls.released++; } };
    } },
  });
  return { session: new Class(), calls };
}

test('video sequence reuses one decoder for forward samples and a loop rewind, then closes once', async () => {
  const { session, calls } = runtime();
  assert.equal(await session.open('/owned/test.mp4', 720, { width: 1080, height: 2160 }), true);
  for (const time of [0, 300, 2500, 5500, 300]) assert.equal((await session.fetch(time)).time, time * 1000);
  assert.equal(calls.created, 1);
  await session.close(); await session.close();
  assert.equal(calls.released, 1); assert.equal(calls.closed, 1);
  assert.equal(await session.fetch(0), null);
});

test('decoder creation/source errors release every already acquired resource', async () => {
  for (const failure of [{ rejectCreate: true }, { rejectSource: true }]) {
    const { session, calls } = runtime(failure);
    assert.equal(await session.open('/owned/test.mp4', 720, { width: 1080, height: 2160 }), false);
    assert.equal(calls.closed, 1);
    assert.equal(calls.released, failure.rejectSource ? 1 : 0);
    await session.close(); assert.equal(calls.closed, 1);
  }
});

test('frame failure remains a decode failure and does not strand the decoder or source file', async () => {
  const { session, calls } = runtime({ rejectFrame: true });
  await session.open('/owned/test.mp4', 720, { width: 1080, height: 2160 });
  assert.equal(await session.fetch(1000), null);
  await session.close(); assert.equal(calls.released, 1); assert.equal(calls.closed, 1);
});

test('a prepared HDR source maps original absolute times to its exact microsecond timeline',async()=>{
  const {session,calls}=runtime();
  assert.equal(await session.open('/owned/prepared.mp4',720,{width:1080,height:2160},2002000),true);
  assert.equal((await session.fetch(2301)).time,299000);
  assert.equal((await session.fetch(2334.367)).time,332367);
  assert.equal(await session.fetch(2001.999),null);assert.deepEqual(calls.times,[299000,332367]);
  await session.close();assert.equal(calls.closed,1);assert.equal(calls.released,1);
  const invalid=runtime();assert.equal(await invalid.session.open('/owned/test.mp4',720,{width:1080,height:2160},NaN),false);
  assert.equal(invalid.calls.created,0);assert.equal(invalid.calls.closed,0);
});
