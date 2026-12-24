import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { changeChunk, decodeFixturePng, makeApng, pngChunk, readPngChunks, signature } from './apng-fixtures.mjs';

const { parseApng, apngFramePng, ApngCompositor, APNG_MAX_BYTES, APNG_MAX_FRAMES } = await loadEtsModule(fileURLToPath(
  new URL('../../entry/src/main/ets/model/ApngDecoder.ets', import.meta.url)));
const R = [255, 0, 0, 255], G = [0, 255, 0, 255], B = [0, 0, 255, 255], T = [0, 0, 0, 0];
const fixture = (frames, options = {}) => makeApng({ frames, ...options });
function render(bytes) {
  const doc = parseApng(bytes);
  const canvas = new ApngCompositor(doc.width, doc.height);
  return doc.frames.map((frame, index) => {
    const patch = decodeFixturePng(apngFramePng(doc, index));
    canvas.compose(frame, patch.rgba, patch.width * 4, 3);
    return Array.from(canvas.snapshot());
  });
}

test('APNG rebuilds real offset PNG payloads, CRCs, split fdAT and exact rational delays', () => {
  const phys = pngChunk('pHYs', Buffer.from([0, 0, 14, 196, 0, 0, 14, 196, 1]));
  const doc = parseApng(fixture([
    { pixels: [...R, ...G], delayNum: 1, delayDen: 0 },
    { pixels: B, width: 1, height: 1, x: 1, split: true, delayNum: 1, delayDen: 3 },
  ], { metadata: [phys], plays: 7 }));
  assert.equal(doc.plays, 7);
  assert.deepEqual(doc.frames.map(f => f.delayMs), [10, 1000 / 3]);
  assert.deepEqual(doc.frames.map(f => f.data.length), [1, 2]);
  const rebuilt = apngFramePng(doc, 1);
  const chunks = readPngChunks(rebuilt);
  assert.deepEqual(chunks.map(c => c.type), ['IHDR', 'pHYs', 'IDAT', 'IDAT', 'IEND']);
  assert.deepEqual(chunks[1].raw, phys);
  assert.deepEqual(decodeFixturePng(rebuilt), { width: 1, height: 1, rgba: Buffer.from(B) });
});

test('SOURCE clears transparent pixels and offsets are patches on the original canvas', () => {
  assert.deepEqual(render(fixture([
    { pixels: [...R, ...G] },
    { width: 1, height: 1, x: 1, pixels: [91, 17, 233, 0] },
    { width: 1, height: 1, x: 0, pixels: B },
  ])), [[...R, ...G], [...R, ...T], [...B, ...T]]);
});

test('OVER blends half alpha, keeps premultiplied output, and NONE retains other pixels', () => {
  assert.deepEqual(render(fixture([
    { pixels: [...B, ...T] },
    { width: 1, height: 1, pixels: [255, 0, 0, 128], blend: 1 },
    { width: 1, height: 1, x: 1, pixels: [0, 255, 0, 128], blend: 1 },
  ])), [[...B, ...T], [128, 0, 127, 255, ...T], [128, 0, 127, 255, 0, 128, 0, 128]]);
});

test('BACKGROUND clears only the disposed rectangle before rendering the next frame', () => {
  assert.deepEqual(render(fixture([
    { pixels: [...R, ...G] },
    { width: 1, height: 1, x: 1, pixels: B, dispose: 1 },
    { width: 1, height: 1, pixels: G },
  ])), [[...R, ...G], [...R, ...B], [...G, ...T]]);
});

test('PREVIOUS restores the pre-frame canvas and first-frame PREVIOUS clears to transparent', () => {
  assert.deepEqual(render(fixture([
    { pixels: [...R, ...G] },
    { width: 1, height: 1, pixels: B, dispose: 2 },
    { width: 1, height: 1, x: 1, pixels: B },
  ])), [[...R, ...G], [...B, ...G], [...R, ...B]]);
  assert.deepEqual(render(fixture([
    { pixels: [...R, ...G], dispose: 2 }, { width: 1, height: 1, x: 1, pixels: B },
  ])), [[...R, ...G], [...T, ...B]]);
});

test('an IDAT poster excluded from animation never seeds the transparent canvas', () => {
  assert.deepEqual(render(fixture([
    { width: 1, height: 1, x: 1, pixels: G }, { width: 1, height: 1, pixels: B },
  ], { poster: [...R, ...R] })), [[...T, ...G], [...B, ...G]]);
});

test('indexed PNG rebuild keeps PLTE/tRNS and decoded alpha participates in OVER', () => {
  const bytes = fixture([
    { pixels: [0, 0] }, { width: 1, height: 1, x: 1, pixels: [1], blend: 1 },
  ], { color: 3, metadata: [pngChunk('PLTE', [...R.slice(0, 3), ...B.slice(0, 3)]), pngChunk('tRNS', [255, 128])] });
  assert.deepEqual(render(bytes), [[...R, ...R], [...R, 127, 0, 128, 255]]);
});

test('stride padding, PREMUL and OPAQUE sources do not swap or multiply channels twice', () => {
  const doc = parseApng(fixture([{ pixels: [...T, ...T, ...T, ...T] }], { width: 2, height: 2 }));
  const canvas = new ApngCompositor(2, 2);
  const padded = new Uint8Array([...R, ...G, 9, 9, 9, 9, ...B, 64, 32, 16, 128, 9, 9, 9, 9]);
  canvas.compose(doc.frames[0], padded, 12, 2);
  assert.deepEqual(Array.from(canvas.snapshot()), [...R, ...G, ...B, 64, 32, 16, 128]);
  canvas.reset();
  canvas.compose(doc.frames[0], new Uint8Array([...R, ...G, ...B, 23, 45, 67, 0]), 8, 1);
  assert.deepEqual(Array.from(canvas.snapshot()), [...R, ...G, ...B, 23, 45, 67, 255]);
  assert.throws(() => canvas.compose(doc.frames[0], padded, 12, 0), /RGBA_LAYOUT/);
});

test('CRC, sequence, frame count, rect bounds and illegal IDAT-frame geometry are rejected', () => {
  const good = fixture([{ pixels: [...R, ...G] }, { pixels: [...G, ...B] }]);
  const crcBad = Buffer.from(good); crcBad[crcBad.length - 1] ^= 1;
  assert.throws(() => parseApng(crcBad), /CRC/);
  assert.throws(() => parseApng(good.subarray(0, good.length - 2)), /CHUNK_HEADER/);
  assert.throws(() => parseApng(changeChunk(good, 'fdAT', d => { d.writeUInt32BE(99); return d; })), /FDAT_SEQUENCE/);
  assert.throws(() => parseApng(changeChunk(good, 'acTL', d => { d.writeUInt32BE(3); return d; })), /FRAME_COUNT/);
  assert.throws(() => parseApng(changeChunk(good, 'fcTL', d => { d.writeUInt32BE(1, 12); return d; })), /FRAME_CONTROL/);
  assert.throws(() => parseApng(changeChunk(good, 'fcTL', d => { d.writeUInt32BE(1, 4); return d; })), /DEFAULT_FRAME_RECT/);
  assert.throws(() => parseApng(Buffer.concat([good, Buffer.from([0])])), /IEND/);
});

test('declared frames, compressed bytes, canvas and total patch work are bounded; cancellation stops parsing', () => {
  const good = fixture([{ pixels: [...R, ...G] }]);
  assert.throws(() => parseApng(changeChunk(good, 'acTL', d => { d.writeUInt32BE(APNG_MAX_FRAMES + 1); return d; })), /FRAME_BUDGET/);
  assert.throws(() => parseApng(changeChunk(good, 'IHDR', d => { d.writeUInt32BE(0xffffffff); return d; })), /PIXEL_BUDGET/);
  const huge = new Uint8Array(APNG_MAX_BYTES + 1); huge.set(signature);
  assert.throws(() => parseApng(huge), /BYTE_BUDGET/);
  assert.throws(() => parseApng(good, () => true), /CANCELLED/);
  const headers = readPngChunks(fixture([{ pixels: [...R, ...G] }])).map(c => c.raw);
  const ihdr = Buffer.from(readPngChunks(good)[0].data); ihdr.writeUInt32BE(2048); ihdr.writeUInt32BE(2048, 4);
  const actl = Buffer.alloc(8); actl.writeUInt32BE(33);
  const frames = [];
  let seq = 0;
  for (let i = 0; i < 33; i++) {
    const control = Buffer.from(readPngChunks(good).find(c => c.type === 'fcTL').data);
    control.writeUInt32BE(seq++); control.writeUInt32BE(2048, 4); control.writeUInt32BE(2048, 8);
    frames.push(pngChunk('fcTL', control));
    if (!i) frames.push(headers.find(c => c.toString('ascii', 4, 8) === 'IDAT'));
    else { const data = Buffer.alloc(5); data.writeUInt32BE(seq++); frames.push(pngChunk('fdAT', data)); }
  }
  assert.throws(() => parseApng(Buffer.concat([signature, pngChunk('IHDR', ihdr), pngChunk('acTL', actl), ...frames, pngChunk('IEND')])), /PIXEL_WORK_BUDGET/);
});

test('a valid 720-frame APNG preserves every frame and exact source timing within pixel/byte budgets', () => {
  const frames = Array.from({ length: 720 }, (_, i) => ({ pixels: [i % 256, 0, 255, 255], delayNum: 1, delayDen: 60 }));
  const doc = parseApng(fixture(frames, { width: 1, height: 1 }));
  assert.equal(doc.frames.length, 720);
  assert.ok(Math.abs(doc.frames.reduce((sum, frame) => sum + frame.delayMs, 0) - 12000) < 1e-8);
  assert.deepEqual(Array.from(decodeFixturePng(apngFramePng(doc, 719)).rgba), [719 % 256, 0, 255, 255]);
});

test('unsupported depth/HDR are explicit errors while a real static PNG returns null', () => {
  const good = fixture([{ pixels: [...R, ...G] }]);
  assert.throws(() => parseApng(changeChunk(good, 'IHDR', d => { d[8] = 16; return d; })), /UNSUPPORTED_PIXEL_FORMAT/);
  assert.throws(() => parseApng(fixture([{ pixels: [...R, ...G] }], { metadata: [pngChunk('cICP', [9, 16, 0, 1])] })), /UNSUPPORTED_PIXEL_FORMAT/);
  const doc = parseApng(good);
  assert.equal(parseApng(new Uint8Array(apngFramePng(doc, 0))), null);
  assert.equal(parseApng(new Uint8Array([1, 2, 3])), null);
  assert.throws(() => apngFramePng(doc, 99), /FRAME_INDEX/);
});
