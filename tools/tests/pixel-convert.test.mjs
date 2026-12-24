import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readFileSync(new URL('../../entry/src/main/ets/model/PixelConvert.ets', import.meta.url), 'utf8');
const { rgbaToNv12 } = runInNewContext(stripTypeScriptTypes(source.replace(/^export /gm, ''))
  + '\n({ rgbaToNv12 });', { Uint8Array, Number, Error });

const solid = (w, h, r, g, b) => {
  const px = new Uint8Array(w * h * 4);
  for (let i = 0; i < px.length; i += 4) { px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = 255; }
  return px;
};

test('NV12 layout is Y plane then interleaved half-resolution UV', () => {
  const out = rgbaToNv12(solid(4, 2, 0, 0, 0), 4, 2);
  assert.equal(out.length, 12);
  assert.deepEqual([...out.slice(0, 8)], [16, 16, 16, 16, 16, 16, 16, 16]);
  assert.deepEqual([...out.slice(8)], [128, 128, 128, 128]);
});

test('BT.601 limited-range coefficients match the native encoder path', () => {
  const white = rgbaToNv12(solid(2, 2, 255, 255, 255), 2, 2);
  assert.equal(white[0], 235);
  const red = rgbaToNv12(solid(2, 2, 255, 0, 0), 2, 2);
  assert.equal(red[0], 82);
  assert.equal(red[4], 90);
  assert.equal(red[5], 240);
});

test('rejects odd or mismatched frame sizes', () => {
  assert.throws(() => rgbaToNv12(new Uint8Array(12), 3, 1));
  assert.throws(() => rgbaToNv12(new Uint8Array(15), 2, 2));
});
