/** Bounded APNG indexing and premultiplied RGBA compositing. PNG inflation stays in ImageKit. */
export const APNG_MAX_BYTES: number = 64 * 1024 * 1024;
export const APNG_MAX_PIXELS: number = 4 * 1024 * 1024;
export const APNG_MAX_FRAMES: number = 18000;
export const APNG_MAX_PIXEL_WORK: number = 128 * 1024 * 1024;

export interface ApngFrame {
  width: number;
  height: number;
  x: number;
  y: number;
  delayMs: number;
  dispose: number;
  blend: number;
  data: Uint8Array[];
}

export interface ApngDocument {
  width: number;
  height: number;
  plays: number;
  ihdr: Uint8Array;
  sharedChunks: Uint8Array[];
  frames: ApngFrame[];
}

const SIGNATURE: number[] = [137, 80, 78, 71, 13, 10, 26, 10];
const CRC_TABLE: Uint32Array = makeCrcTable();

function makeCrcTable(): Uint32Array {
  const table: Uint32Array = new Uint32Array(256);
  for (let n: number = 0; n < 256; n++) {
    let crc: number = n;
    for (let bit: number = 0; bit < 8; bit++) {
      crc = (crc & 1) !== 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
    }
    table[n] = crc >>> 0;
  }
  return table;
}

export function checkApngCancelled(cancelled?: () => boolean): void {
  if (cancelled !== undefined && cancelled()) {
    throw new Error('APNG_CANCELLED');
  }
}

function u32(bytes: Uint8Array, offset: number): number {
  return ((bytes[offset] << 24) | (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
}

function put32(bytes: Uint8Array, offset: number, value: number): void {
  bytes[offset] = (value >>> 24) & 255;
  bytes[offset + 1] = (value >>> 16) & 255;
  bytes[offset + 2] = (value >>> 8) & 255;
  bytes[offset + 3] = value & 255;
}

function crc32(bytes: Uint8Array, start: number, end: number, cancelled?: () => boolean): number {
  let crc: number = 0xffffffff;
  for (let i: number = start; i < end; i++) {
    if ((i & 65535) === 0) { checkApngCancelled(cancelled); }
    crc = CRC_TABLE[(crc ^ bytes[i]) & 255] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

export function isPngSignature(bytes: Uint8Array): boolean {
  if (bytes.length < 8) { return false; }
  for (let i: number = 0; i < 8; i++) {
    if (bytes[i] !== SIGNATURE[i]) { return false; }
  }
  return true;
}

function requireApng(ok: boolean, reason: string): void {
  if (!ok) { throw new Error(`APNG_${reason}`); }
}

/** Null means a static PNG/non-PNG. Invalid/unsupported APNG is never reported as a decoded animation. */
export function parseApng(bytes: Uint8Array, cancelled?: () => boolean): ApngDocument | null {
  checkApngCancelled(cancelled);
  if (!isPngSignature(bytes)) { return null; }
  requireApng(bytes.length <= APNG_MAX_BYTES, 'BYTE_BUDGET');
  let offset: number = 8;
  let count: number = 0;
  let declaredFrames: number = 0;
  let sequence: number = 0;
  let seenIdat: boolean = false;
  let idatBytes: number = 0;
  let closedIdat: boolean = false;
  let seenEnd: boolean = false;
  let firstUsesIdat: boolean = false;
  let pixelWork: number = 0;
  let paletteEntries: number = 0;
  let transparencySeen: boolean = false;
  let unsupported: boolean = false;
  const sharedTypes: string[] = [];
  const doc: ApngDocument = { width: 0, height: 0, plays: 0, ihdr: new Uint8Array(0),
    sharedChunks: [], frames: [] };
  let current: ApngFrame | null = null;
  while (offset < bytes.length) {
    checkApngCancelled(cancelled);
    requireApng(++count <= 100000 && offset + 12 <= bytes.length, 'CHUNK_HEADER');
    const length: number = u32(bytes, offset);
    requireApng(length <= bytes.length - offset - 12, 'CHUNK_LENGTH');
    const start: number = offset + 8;
    const end: number = start + length;
    const type: string = String.fromCharCode(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7]);
    requireApng(/^[A-Za-z]{2}[A-Z][A-Za-z]$/.test(type), 'CHUNK_TYPE');
    requireApng(count !== 1 || type === 'IHDR', 'IHDR_ORDER');
    // APNG 规范要求 acTL 必须位于首个 IDAT 之前；未见 acTL 即遇 IDAT 属于静态 PNG，立即返回 null。
    if (type === 'IDAT' && declaredFrames === 0) { return null; }
    requireApng(u32(bytes, end) === crc32(bytes, offset + 4, end, cancelled), 'CRC');
    if (seenIdat && type !== 'IDAT') { closedIdat = true; }
    if (type === 'IHDR') {
      requireApng(count === 1 && length === 13, 'IHDR');
      doc.ihdr = bytes.slice(start, end);
      doc.width = u32(bytes, start);
      doc.height = u32(bytes, start + 4);
      requireApng(doc.width > 0 && doc.height > 0, 'CANVAS_SIZE');
      unsupported = bytes[start + 8] !== 8 || [0, 2, 3, 4, 6].indexOf(bytes[start + 9]) < 0 ||
        bytes[start + 10] !== 0 || bytes[start + 11] !== 0 || bytes[start + 12] > 1;
    } else if (type === 'acTL') {
      requireApng(length === 8 && !seenIdat && declaredFrames === 0, 'ACTL');
      declaredFrames = u32(bytes, start);
      requireApng(declaredFrames > 0 && declaredFrames <= APNG_MAX_FRAMES, 'FRAME_BUDGET');
      requireApng(doc.width * doc.height <= APNG_MAX_PIXELS, 'PIXEL_BUDGET');
      doc.plays = u32(bytes, start + 4);
    } else if (type === 'fcTL') {
      requireApng(declaredFrames > 0 && length === 26 && u32(bytes, start) === sequence++, 'FCTL_SEQUENCE');
      requireApng(current === null || current.data.length > 0, 'EMPTY_FRAME');
      requireApng(doc.frames.length < declaredFrames, 'FRAME_COUNT');
      const denominator: number = (bytes[start + 22] << 8) | bytes[start + 23];
      current = { width: u32(bytes, start + 4), height: u32(bytes, start + 8),
        x: u32(bytes, start + 12), y: u32(bytes, start + 16),
        delayMs: 1000 * ((bytes[start + 20] << 8) | bytes[start + 21]) / (denominator || 100),
        dispose: bytes[start + 24], blend: bytes[start + 25], data: [] };
      requireApng(current.width > 0 && current.height > 0 && current.x + current.width <= doc.width &&
        current.y + current.height <= doc.height && current.dispose <= 2 && current.blend <= 1, 'FRAME_CONTROL');
      pixelWork += current.width * current.height;
      requireApng(pixelWork <= APNG_MAX_PIXEL_WORK, 'PIXEL_WORK_BUDGET');
      if (!seenIdat) {
        requireApng(doc.frames.length === 0 && current.width === doc.width && current.height === doc.height &&
          current.x === 0 && current.y === 0, 'DEFAULT_FRAME_RECT');
        firstUsesIdat = true;
      }
      doc.frames.push(current);
    } else if (type === 'IDAT') {
      requireApng(!closedIdat, 'IDAT_ORDER');
      seenIdat = true;
      idatBytes += length;
      if (firstUsesIdat && current !== null && length > 0) { current.data.push(bytes.subarray(start, end)); }
    } else if (type === 'fdAT') {
      requireApng(seenIdat && current !== null && length >= 4 && u32(bytes, start) === sequence++, 'FDAT_SEQUENCE');
      requireApng(!firstUsesIdat || doc.frames.length > 1, 'FDAT_DEFAULT_FRAME');
      if (current !== null && length > 4) { current.data.push(bytes.subarray(start + 4, end)); }
    } else if (type === 'IEND') {
      requireApng(length === 0 && end + 4 === bytes.length && seenIdat && idatBytes > 0, 'IEND');
      seenEnd = true;
    } else if (type === 'PLTE' || type === 'tRNS') {
      requireApng(!seenIdat, 'PALETTE_ORDER');
      const color: number = doc.ihdr[9];
      if (type === 'PLTE') {
        requireApng(paletteEntries === 0 && !transparencySeen && color !== 0 && color !== 4 &&
          length > 0 && length <= 768 && length % 3 === 0, 'PALETTE');
        paletteEntries = length / 3;
      } else {
        requireApng(!transparencySeen && ((color === 3 && paletteEntries > 0 && length > 0 && length <= paletteEntries) ||
          (color === 0 && length === 2) || (color === 2 && length === 6)), 'TRANSPARENCY');
        transparencySeen = true;
      }
      doc.sharedChunks.push(bytes.subarray(offset, end + 4));
    } else if (['cHRM', 'gAMA', 'sRGB', 'iCCP', 'sBIT', 'pHYs'].indexOf(type) >= 0) {
      requireApng(!seenIdat && sharedTypes.indexOf(type) < 0 && length <= 1024 * 1024, 'METADATA');
      sharedTypes.push(type);
      doc.sharedChunks.push(bytes.subarray(offset, end + 4));
    } else if (type === 'cICP' || type === 'mDCV' || type === 'cLLI') {
      unsupported = true;
    } else {
      requireApng((bytes[offset + 4] & 32) !== 0, 'UNKNOWN_CRITICAL_CHUNK');
    }
    offset = end + 4;
  }
  requireApng(seenEnd, 'MISSING_IEND');
  if (declaredFrames === 0) { return null; }
  requireApng(!unsupported, 'UNSUPPORTED_PIXEL_FORMAT');
  requireApng(doc.frames.length === declaredFrames && current !== null && current.data.length > 0, 'FRAME_COUNT');
  requireApng(doc.ihdr[9] !== 3 || paletteEntries > 0, 'MISSING_PALETTE');
  return doc;
}

function chunk(type: string, data: Uint8Array): Uint8Array {
  const bytes: Uint8Array = new Uint8Array(data.length + 12);
  put32(bytes, 0, data.length);
  for (let i: number = 0; i < 4; i++) { bytes[4 + i] = type.charCodeAt(i); }
  bytes.set(data, 8);
  put32(bytes, 8 + data.length, crc32(bytes, 4, 8 + data.length));
  return bytes;
}

/** Preserve compressed scanlines; only the frame dimensions and chunk wrappers change. */
export function apngFramePng(doc: ApngDocument, index: number): ArrayBuffer {
  requireApng(Number.isInteger(index) && index >= 0 && index < doc.frames.length, 'FRAME_INDEX');
  const frame: ApngFrame = doc.frames[index];
  const ihdr: Uint8Array = doc.ihdr.slice();
  put32(ihdr, 0, frame.width);
  put32(ihdr, 4, frame.height);
  const parts: Uint8Array[] = [new Uint8Array(SIGNATURE), chunk('IHDR', ihdr)];
  for (let i: number = 0; i < doc.sharedChunks.length; i++) { parts.push(doc.sharedChunks[i]); }
  for (let i: number = 0; i < frame.data.length; i++) { parts.push(chunk('IDAT', frame.data[i])); }
  parts.push(chunk('IEND', new Uint8Array(0)));
  let size: number = 0;
  for (let i: number = 0; i < parts.length; i++) { size += parts[i].length; }
  requireApng(size <= APNG_MAX_BYTES, 'BYTE_BUDGET');
  const output: Uint8Array = new Uint8Array(size);
  let offset: number = 0;
  for (let i: number = 0; i < parts.length; i++) { output.set(parts[i], offset); offset += parts[i].length; }
  return output.buffer;
}

/** One canvas and at most one pre-frame snapshot; never retains all decoded frames. */
export class ApngCompositor {
  private width: number;
  private height: number;
  private pixels: Uint8Array;
  private previous: Uint8Array | null = null;
  private last: ApngFrame | null = null;
  constructor(width: number, height: number) {
    requireApng(Number.isInteger(width) && Number.isInteger(height) && width > 0 && height > 0 &&
      width * height <= APNG_MAX_PIXELS, 'PIXEL_BUDGET');
    this.width = width;
    this.height = height;
    this.pixels = new Uint8Array(width * height * 4);
  }

  reset(): void {
    this.pixels.fill(0);
    this.previous = null;
    this.last = null;
  }

  clear(): void {
    this.pixels = new Uint8Array(0);
    this.previous = null;
    this.last = null;
  }

  snapshot(): Uint8Array { return this.pixels.slice(); }

  /** Input alpha is explicitly PREMUL/UNPREMUL/OPAQUE (ImageKit enum values 2/3/1). */
  compose(frame: ApngFrame, rgba: Uint8Array, stride: number, alpha: number, cancelled?: () => boolean): void {
    checkApngCancelled(cancelled);
    requireApng(this.pixels.length > 0 && frame.x >= 0 && frame.y >= 0 && frame.width > 0 && frame.height > 0 &&
      frame.x + frame.width <= this.width && frame.y + frame.height <= this.height &&
      Number.isInteger(stride) && stride >= frame.width * 4 && rgba.length >= stride * frame.height &&
      (alpha === 1 || alpha === 2 || alpha === 3), 'RGBA_LAYOUT');
    const last: ApngFrame | null = this.last;
    if (last !== null && last.dispose === 2 && this.previous !== null) {
      this.pixels.set(this.previous);
    } else if (last !== null && last.dispose === 1) {
      for (let y: number = 0; y < last.height; y++) {
        const start: number = ((last.y + y) * this.width + last.x) * 4;
        this.pixels.fill(0, start, start + last.width * 4);
      }
    }
    // First PREVIOUS restores the initial transparent canvas, equivalent to BACKGROUND.
    this.previous = frame.dispose === 2 ? this.pixels.slice() : null;
    for (let y: number = 0; y < frame.height; y++) {
      checkApngCancelled(cancelled);
      for (let x: number = 0; x < frame.width; x++) {
        const source: number = y * stride + x * 4;
        const target: number = ((frame.y + y) * this.width + frame.x + x) * 4;
        const a: number = alpha === 1 ? 255 : rgba[source + 3];
        const remaining: number = frame.blend === 0 ? 0 : (255 - a) / 255;
        for (let c: number = 0; c < 3; c++) {
          const premul: number = alpha === 3 ? rgba[source + c] * a / 255 : (a === 0 ? 0 : rgba[source + c]);
          this.pixels[target + c] = Math.min(255, Math.round(premul + this.pixels[target + c] * remaining));
        }
        this.pixels[target + 3] = Math.min(255, Math.round(a + this.pixels[target + 3] * remaining));
      }
    }
    this.last = frame;
  }
}
