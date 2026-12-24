import assert from 'node:assert/strict';
import { crc32, deflateSync, inflateSync } from 'node:zlib';

export const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
export function pngChunk(type, data = Buffer.alloc(0)) {
  data = Buffer.from(data);
  const result = Buffer.alloc(data.length + 12);
  result.writeUInt32BE(data.length);
  result.write(type, 4, 4, 'ascii');
  data.copy(result, 8);
  result.writeUInt32BE(crc32(result.subarray(4, 8 + data.length)), data.length + 8);
  return result;
}

export function readPngChunks(bytes) {
  bytes = Buffer.from(bytes);
  assert.deepEqual(bytes.subarray(0, 8), signature);
  const result = [];
  let offset = 8;
  while (offset < bytes.length) {
    assert.ok(offset + 12 <= bytes.length);
    const length = bytes.readUInt32BE(offset);
    assert.ok(offset + length + 12 <= bytes.length);
    const type = bytes.toString('ascii', offset + 4, offset + 8);
    const data = bytes.subarray(offset + 8, offset + 8 + length);
    assert.equal(bytes.readUInt32BE(offset + 8 + length), crc32(bytes.subarray(offset + 4, offset + 8 + length)));
    result.push({ type, data, raw: bytes.subarray(offset, offset + length + 12) });
    offset += length + 12;
  }
  assert.equal(result.at(-1).type, 'IEND');
  return result;
}

export function makeApng({ width = 2, height = 1, frames, poster, metadata = [], depth = 8, color = 6, plays = 0 }) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = depth;
  ihdr[9] = color;
  const actl = Buffer.alloc(8);
  actl.writeUInt32BE(frames.length);
  actl.writeUInt32BE(plays, 4);
  const chunks = [signature, pngChunk('IHDR', ihdr), ...metadata, pngChunk('acTL', actl)];
  let sequence = 0;
  function compressed(frame) {
    const w = frame.width ?? width;
    const h = frame.height ?? height;
    const channels = color === 6 ? 4 : color === 2 ? 3 : color === 4 ? 2 : 1;
    const raw = Buffer.alloc(h * (w * channels + 1));
    for (let row = 0; row < h; row++) Buffer.from(frame.pixels).copy(raw, row * (w * channels + 1) + 1, row * w * channels, (row + 1) * w * channels);
    return deflateSync(raw);
  }
  if (poster) chunks.push(pngChunk('IDAT', compressed({ pixels: poster })));
  for (const [index, frame] of frames.entries()) {
    const fctl = Buffer.alloc(26);
    fctl.writeUInt32BE(sequence++);
    fctl.writeUInt32BE(frame.width ?? width, 4);
    fctl.writeUInt32BE(frame.height ?? height, 8);
    fctl.writeUInt32BE(frame.x ?? 0, 12);
    fctl.writeUInt32BE(frame.y ?? 0, 16);
    fctl.writeUInt16BE(frame.delayNum ?? 1, 20);
    fctl.writeUInt16BE(frame.delayDen ?? 10, 22);
    fctl[24] = frame.dispose ?? 0;
    fctl[25] = frame.blend ?? 0;
    chunks.push(pngChunk('fcTL', fctl));
    const data = compressed(frame);
    if (index === 0 && !poster) chunks.push(pngChunk('IDAT', data));
    else {
      const pieces = frame.split ? [data.subarray(0, 2), Buffer.alloc(0), data.subarray(2)] : [data];
      for (const piece of pieces) {
        const fd = Buffer.alloc(4 + piece.length);
        fd.writeUInt32BE(sequence++);
        piece.copy(fd, 4);
        chunks.push(pngChunk('fdAT', fd));
      }
    }
  }
  chunks.push(pngChunk('IEND'));
  return Buffer.concat(chunks);
}

// A tiny independent static-PNG test decoder. Fixtures use filter 0 and real zlib.
export function decodeFixturePng(bytes) {
  const chunks = readPngChunks(bytes);
  assert.ok(!chunks.some(({ type }) => ['acTL', 'fcTL', 'fdAT'].includes(type)));
  const header = chunks[0].data;
  const width = header.readUInt32BE(0), height = header.readUInt32BE(4);
  const color = header[9];
  assert.equal(header[8], 8);
  const channels = color === 6 ? 4 : color === 2 ? 3 : 1;
  const raw = inflateSync(Buffer.concat(chunks.filter(({ type }) => type === 'IDAT').map(({ data }) => data)));
  assert.equal(raw.length, height * (width * channels + 1));
  const palette = chunks.find(({ type }) => type === 'PLTE')?.data;
  const transparency = chunks.find(({ type }) => type === 'tRNS')?.data;
  const rgba = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    assert.equal(raw[y * (width * channels + 1)], 0);
    for (let x = 0; x < width; x++) {
      const from = y * (width * channels + 1) + 1 + x * channels, to = (y * width + x) * 4;
      if (color === 3) {
        palette.copy(rgba, to, raw[from] * 3, raw[from] * 3 + 3);
        rgba[to + 3] = transparency?.[raw[from]] ?? 255;
      } else {
        raw.copy(rgba, to, from, from + channels);
        if (color === 2) rgba[to + 3] = 255;
      }
    }
  }
  return { width, height, rgba };
}

export function changeChunk(input, wantedType, change, occurrence = 0) {
  let seen = 0;
  return Buffer.concat([signature, ...readPngChunks(input).map(({ type, data, raw }) =>
    type === wantedType && seen++ === occurrence ? pngChunk(type, change(Buffer.from(data))) : raw)]);
}
