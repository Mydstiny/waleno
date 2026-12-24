/**
 * AnimatedPng.ets — APNG 实验封装器。
 *
 * 输入必须是同尺寸 PNG 帧；输出仅放在实验目录，不能被稳定导出路径默认使用。
 * 结构遵循 PNG signature、acTL/fcTL/fdAT、IEND，CRC 在本地查表计算。
 */

interface PngFrame {
  width: number;
  height: number;
  ihdr: Uint8Array;
  beforeImage: Uint8Array[];
  idat: Uint8Array[];
}

const PNG_SIGNATURE: Uint8Array = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const CRC_TABLE: Uint32Array = buildCrcTable();

function buildCrcTable(): Uint32Array {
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

function readBe32(bytes: Uint8Array, offset: number): number {
  return (((bytes[offset] << 24) >>> 0) | (bytes[offset + 1] << 16)
    | (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
}

function writeBe32(target: Uint8Array, offset: number, value: number): number {
  target[offset] = (value >>> 24) & 0xff;
  target[offset + 1] = (value >>> 16) & 0xff;
  target[offset + 2] = (value >>> 8) & 0xff;
  target[offset + 3] = value & 0xff;
  return offset + 4;
}

function writeType(target: Uint8Array, offset: number, type: string): number {
  for (let i: number = 0; i < 4; i++) {
    target[offset + i] = type.charCodeAt(i) & 0xff;
  }
  return offset + 4;
}

function ascii(bytes: Uint8Array, offset: number): string {
  return String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);
}

function crc32Range(bytes: Uint8Array, start: number, end: number): number {
  let crc: number = 0xffffffff;
  for (let i: number = start; i < end; i++) {
    crc = CRC_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function writeChunk(target: Uint8Array, offset: number, type: string, data: Uint8Array): number {
  let pos: number = writeBe32(target, offset, data.length);
  const typeStart: number = pos;
  pos = writeType(target, pos, type);
  if (data.length > 0) {
    target.set(data, pos);
    pos += data.length;
  }
  return writeBe32(target, pos, crc32Range(target, typeStart, pos));
}

function writeFdatChunk(target: Uint8Array, offset: number, sequence: number, idat: Uint8Array): number {
  let pos: number = writeBe32(target, offset, 4 + idat.length);
  const typeStart: number = pos;
  pos = writeType(target, pos, 'fdAT');
  pos = writeBe32(target, pos, sequence);
  if (idat.length > 0) {
    target.set(idat, pos);
    pos += idat.length;
  }
  return writeBe32(target, pos, crc32Range(target, typeStart, pos));
}

function parseFrame(encoded: ArrayBuffer): PngFrame | null {
  const bytes: Uint8Array = new Uint8Array(encoded);
  if (bytes.length < 33 || bytes[0] !== 0x89 || bytes[1] !== 0x50 || bytes[2] !== 0x4e
    || bytes[3] !== 0x47 || bytes[4] !== 0x0d || bytes[5] !== 0x0a || bytes[6] !== 0x1a || bytes[7] !== 0x0a) {
    return null;
  }
  let offset: number = 8;
  let ihdr: Uint8Array | null = null;
  const beforeImage: Uint8Array[] = [];
  const idat: Uint8Array[] = [];
  let foundImage: boolean = false;
  while (offset + 12 <= bytes.length) {
    const length: number = readBe32(bytes, offset);
    const type: string = ascii(bytes, offset + 4);
    const dataStart: number = offset + 8;
    const dataEnd: number = dataStart + length;
    if (dataEnd + 4 > bytes.length) {
      return null;
    }
    if (type === 'IHDR') {
      if (length !== 13) {
        return null;
      }
      ihdr = bytes.subarray(dataStart, dataEnd);
    } else if (type === 'IDAT') {
      foundImage = true;
      idat.push(bytes.subarray(dataStart, dataEnd));
    } else if (type !== 'IEND' && !foundImage) {
      beforeImage.push(bytes.subarray(offset, dataEnd + 4));
    }
    offset = dataEnd + 4;
    if (type === 'IEND') {
      break;
    }
  }
  if (ihdr === null || idat.length === 0) {
    return null;
  }
  return {
    width: readBe32(ihdr, 0),
    height: readBe32(ihdr, 4),
    ihdr: ihdr,
    beforeImage: beforeImage,
    idat: idat,
  };
}

function writeControlPayload(target: Uint8Array, sequence: number, width: number, height: number,
  delayNumerator: number, delayDenominator: number): void {
  let pos: number = 0;
  pos = writeBe32(target, pos, sequence);
  pos = writeBe32(target, pos, width);
  pos = writeBe32(target, pos, height);
  pos = writeBe32(target, pos, 0);
  pos = writeBe32(target, pos, 0);
  target[pos++] = (delayNumerator >>> 8) & 0xff;
  target[pos++] = delayNumerator & 0xff;
  target[pos++] = (delayDenominator >>> 8) & 0xff;
  target[pos++] = delayDenominator & 0xff;
  target[pos++] = 0;
  target[pos] = 0;
}

export function buildAnimatedPng(frames: ArrayBuffer[], fps: number, loopCount: number = 0,
  durationsMs?: number[]): ArrayBuffer | null {
  if (frames.length < 2 || frames.length > 150) {
    return null;
  }
  if (durationsMs !== undefined && (durationsMs.length !== frames.length ||
      !durationsMs.every((v: number): boolean => Number.isInteger(v) && v >= 1 && v <= 0xffff))) { return null; }
  const parsed: PngFrame[] = [];
  for (let i: number = 0; i < frames.length; i++) {
    const frame: PngFrame | null = parseFrame(frames[i]);
    if (frame === null || (parsed.length > 0 && (frame.width !== parsed[0].width || frame.height !== parsed[0].height))) {
      return null;
    }
    parsed.push(frame);
  }
  // 预计算最终字节数：签名(8) + IHDR(12+13) + acTL(12+8) + IEND(12) + 各帧块。
  let totalBytes: number = 8 + (12 + parsed[0].ihdr.length) + 20 + 12;
  for (let i: number = 0; i < parsed[0].beforeImage.length; i++) {
    totalBytes += parsed[0].beforeImage[i].length;
  }
  for (let frameIndex: number = 0; frameIndex < parsed.length; frameIndex++) {
    const frame: PngFrame = parsed[frameIndex];
    totalBytes += 12 + 26; // fcTL
    for (let i: number = 0; i < frame.idat.length; i++) {
      totalBytes += frameIndex === 0 ? (12 + frame.idat[i].length) : (12 + 4 + frame.idat[i].length);
    }
  }
  const result: Uint8Array = new Uint8Array(totalBytes);
  result.set(PNG_SIGNATURE, 0);
  let pos: number = 8;
  pos = writeChunk(result, pos, 'IHDR', parsed[0].ihdr);
  const animationControl: Uint8Array = new Uint8Array(8);
  writeBe32(animationControl, 0, parsed.length);
  writeBe32(animationControl, 4, Math.max(0, Math.min(0xffffffff, loopCount)));
  pos = writeChunk(result, pos, 'acTL', animationControl);
  const delay: number = Math.max(1, Math.min(0xffff, Math.round(1000 / Math.max(1, fps))));
  const fctlPayload: Uint8Array = new Uint8Array(26);
  let sequence: number = 0;
  for (let frameIndex: number = 0; frameIndex < parsed.length; frameIndex++) {
    const frame: PngFrame = parsed[frameIndex];
    writeControlPayload(fctlPayload, sequence++, frame.width, frame.height,
      durationsMs === undefined ? delay : durationsMs[frameIndex], 1000);
    pos = writeChunk(result, pos, 'fcTL', fctlPayload);
    if (frameIndex === 0) {
      for (let i: number = 0; i < frame.beforeImage.length; i++) {
        result.set(frame.beforeImage[i], pos);
        pos += frame.beforeImage[i].length;
      }
    }
    for (let i: number = 0; i < frame.idat.length; i++) {
      if (frameIndex === 0) {
        pos = writeChunk(result, pos, 'IDAT', frame.idat[i]);
      } else {
        pos = writeFdatChunk(result, pos, sequence++, frame.idat[i]);
      }
    }
  }
  writeChunk(result, pos, 'IEND', new Uint8Array(0));
  return result.buffer;
}
