import assert from 'node:assert/strict';
import { crc32, deflateSync, inflateSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const { buildAnimatedPng } = await loadEtsModule(fileURLToPath(
  new URL('../../entry/src/main/ets/model/AnimatedPng.ets', import.meta.url)));
const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

function chunk(type, payload) {
  const result = Buffer.alloc(payload.length + 12);
  result.writeUInt32BE(payload.length, 0);
  result.write(type, 4, 4, 'ascii');
  payload.copy(result, 8);
  result.writeUInt32BE(crc32(result.subarray(4, 8 + payload.length)), 8 + payload.length);
  return result;
}

function png(colorType, beforeImage, scanline) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(2, 0);
  ihdr.writeUInt32BE(1, 4);
  ihdr[8] = 8;
  ihdr[9] = colorType;
  return Buffer.concat([
    SIGNATURE, chunk('IHDR', ihdr), ...beforeImage,
    chunk('IDAT', deflateSync(scanline)), chunk('IEND', Buffer.alloc(0)),
  ]);
}

// Independent structural reader: the production packer cannot validate its
// own output here. Node's zlib verifies CRCs and decompresses frame payloads.
function readChunks(bytes) {
  assert.deepEqual(bytes.subarray(0, 8), SIGNATURE);
  const chunks = [];
  let offset = 8;
  while (offset < bytes.length) {
    assert.ok(offset + 12 <= bytes.length, `complete chunk header/trailer at ${offset}`);
    const length = bytes.readUInt32BE(offset);
    assert.ok(length <= bytes.length - offset - 12, `chunk payload fits at ${offset}: ${length}`);
    const end = offset + 8 + length;
    const type = bytes.toString('ascii', offset + 4, offset + 8);
    assert.equal(bytes.readUInt32BE(end), crc32(bytes.subarray(offset + 4, end)), `${type} CRC`);
    chunks.push({ type, length, offset, payload: bytes.subarray(offset + 8, end), raw: bytes.subarray(offset, end + 4) });
    offset = end + 4;
    if (type === 'IEND') {
      assert.equal(length, 0);
      assert.equal(offset, bytes.length, 'IEND ends the complete PNG stream');
      break;
    }
  }
  assert.equal(chunks.at(-1)?.type, 'IEND');
  for (let index = 1; index < chunks.length; index++) {
    assert.equal(chunks[index].offset, chunks[index - 1].offset + chunks[index - 1].length + 12);
  }
  return chunks;
}

function buildAndRead(frames) {
  for (const frame of frames) readChunks(frame);
  const output = buildAnimatedPng(frames.map((frame) => Uint8Array.from(frame).buffer), 10, 0);
  assert.ok(output);
  const chunks = readChunks(Buffer.from(output));
  const controls = chunks.filter((entry) => entry.type === 'fcTL');
  assert.equal(controls.length, 2);
  assert.equal(chunks.find((entry) => entry.type === 'acTL').payload.readUInt32BE(0), 2);
  assert.deepEqual(chunks.filter((entry) => entry.type === 'fcTL' || entry.type === 'fdAT')
    .map((entry) => entry.payload.readUInt32BE(0)), [0, 1, 2]);
  return chunks;
}

function assertFramePayloads(chunks, frames, scanlines) {
  const first = chunks.find((entry) => entry.type === 'IDAT').payload;
  const second = chunks.find((entry) => entry.type === 'fdAT').payload.subarray(4);
  for (const [index, payload] of [first, second].entries()) {
    assert.deepEqual(payload, readChunks(frames[index]).find((entry) => entry.type === 'IDAT').payload);
    assert.deepEqual(inflateSync(payload), scanlines[index]);
  }
}

test('APNG preserves a pHYs chunk including its length, payload and CRC', () => {
  const density = Buffer.alloc(9);
  density.writeUInt32BE(3780, 0);
  density.writeUInt32BE(3780, 4);
  density[8] = 1;
  const phys = chunk('pHYs', density);
  const scanlines = [Buffer.from([0, 255, 0, 0, 0, 255, 0]), Buffer.from([0, 0, 0, 255, 255, 255, 0])];
  const frames = scanlines.map((scanline) => png(2, [phys], scanline));
  const chunks = buildAndRead(frames);
  assert.deepEqual(chunks.map((entry) => entry.type), ['IHDR', 'acTL', 'fcTL', 'pHYs', 'IDAT', 'fcTL', 'fdAT', 'IEND']);
  const preserved = chunks.find((entry) => entry.type === 'pHYs');
  assert.equal(preserved.length, 9);
  assert.deepEqual(preserved.payload, density);
  assert.deepEqual(preserved.raw, phys);
  assertFramePayloads(chunks, frames, scanlines);
});

test('APNG keeps indexed PNG palette and transparency chunks intact and only once before image data', () => {
  const paletteBytes = Buffer.from([255, 0, 0, 0, 255, 0]);
  const transparencyBytes = Buffer.from([255, 96]);
  const palette = chunk('PLTE', paletteBytes);
  const transparency = chunk('tRNS', transparencyBytes);
  const scanlines = [Buffer.from([0, 0, 1]), Buffer.from([0, 1, 0])];
  const frames = scanlines.map((scanline) => png(3, [palette, transparency], scanline));
  const chunks = buildAndRead(frames);
  assert.deepEqual(chunks.map((entry) => entry.type), ['IHDR', 'acTL', 'fcTL', 'PLTE', 'tRNS', 'IDAT', 'fcTL', 'fdAT', 'IEND']);
  assert.equal(chunks.find((entry) => entry.type === 'IHDR').payload[9], 3);
  for (const [type, payload, original] of [['PLTE', paletteBytes, palette], ['tRNS', transparencyBytes, transparency]]) {
    const preserved = chunks.filter((entry) => entry.type === type);
    assert.equal(preserved.length, 1);
    assert.equal(preserved[0].length, payload.length);
    assert.deepEqual(preserved[0].payload, payload);
    assert.deepEqual(preserved[0].raw, original);
  }
  assertFramePayloads(chunks, frames, scanlines);
});
