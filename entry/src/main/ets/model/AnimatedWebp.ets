/**
 * AnimatedWebp.ets — 只依赖标准 Uint8Array 的 WebP 动画容器工具。
 *
 * 静态帧仍由 HarmonyOS ImagePacker 编码；本文件只负责读取 VP8/VP8L 子块，
 * 生成带 VP8X、ANIM、ANMF 的 RIFF/WEBP 容器，便于在 Node 中做结构回归。
 */

interface WebpChunkSlice {
  start: number;
  length: number;
  pad: number;
}

function writeAscii(target: Uint8Array, offset: number, value: string): number {
  for (let i: number = 0; i < value.length; i++) {
    target[offset + i] = value.charCodeAt(i) & 0xff;
  }
  return offset + value.length;
}

function writeLe24(target: Uint8Array, offset: number, value: number): number {
  const safe: number = Math.max(0, Math.min(0xffffff, Math.round(value)));
  target[offset] = safe & 0xff;
  target[offset + 1] = (safe >>> 8) & 0xff;
  target[offset + 2] = (safe >>> 16) & 0xff;
  return offset + 3;
}

function writeLe32(target: Uint8Array, offset: number, value: number): number {
  const safe: number = Math.max(0, Math.min(0xffffffff, Math.round(value)));
  target[offset] = safe & 0xff;
  target[offset + 1] = (safe >>> 8) & 0xff;
  target[offset + 2] = (safe >>> 16) & 0xff;
  target[offset + 3] = (safe >>> 24) & 0xff;
  return offset + 4;
}

function readLe32(bytes: Uint8Array, offset: number): number {
  return (bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16)
    | (bytes[offset + 3] << 24)) >>> 0;
}

/** 检测已提取的 WebP 图像子块中是否包含透明通道（ALPH 子块或 VP8L alpha 标志位）。 */
function frameHasAlpha(frame: Uint8Array): boolean {
  let offset: number = 0;
  while (offset + 8 <= frame.length) {
    const type: string = String.fromCharCode(frame[offset], frame[offset + 1], frame[offset + 2], frame[offset + 3]);
    const size: number = readLe32(frame, offset + 4);
    const dataEnd: number = offset + 8 + size;
    if (dataEnd > frame.length) {
      break;
    }
    if (type === 'ALPH') {
      return true;
    }
    // VP8L 负载前 5 字节：signature(0x2f) + 32 位小端头，其中 bit 28（第 5 字节 0x10）表示 alpha_is_used。
    if (type === 'VP8L' && size >= 5 && frame[offset + 8] === 0x2f && (frame[offset + 12] & 0x10) !== 0) {
      return true;
    }
    offset = dataEnd + (size & 1);
  }
  return false;
}

/** 从静态 RIFF/WEBP 中保留透明通道与 VP8/VP8L 编码子块，并补齐奇数字节末块的对齐填充。 */
export function extractWebpImageChunks(encoded: ArrayBuffer): Uint8Array | null {
  const bytes: Uint8Array = new Uint8Array(encoded);
  if (bytes.length < 12 || String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]) !== 'RIFF'
    || String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]) !== 'WEBP') {
    return null;
  }
  const slices: WebpChunkSlice[] = [];
  let totalBytes: number = 0;
  let hasImage: boolean = false;
  let offset: number = 12;
  while (offset + 8 <= bytes.length) {
    const type: string = String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);
    const size: number = readLe32(bytes, offset + 4);
    const dataEnd: number = offset + 8 + size;
    if (dataEnd > bytes.length) {
      return null;
    }
    if (type === 'ALPH' || type === 'VP8 ' || type === 'VP8L') {
      const length: number = 8 + size;
      const pad: number = size & 1;
      slices.push({ start: offset, length, pad });
      totalBytes += length + pad;
      if (type === 'VP8 ' || type === 'VP8L') {
        hasImage = true;
      }
    }
    offset = dataEnd + (size & 1);
  }
  if (!hasImage || totalBytes === 0) {
    return null;
  }
  const output: Uint8Array = new Uint8Array(totalBytes);
  let cursor: number = 0;
  for (let i: number = 0; i < slices.length; i++) {
    const slice: WebpChunkSlice = slices[i];
    output.set(bytes.subarray(slice.start, slice.start + slice.length), cursor);
    cursor += slice.length;
    if (slice.pad !== 0) {
      output[cursor++] = 0;
    }
  }
  return output;
}

export function animatedWebpBytes(frames: Uint8Array[], width: number, height: number,
  fps: number, loopCount: number, durationsMs?: number[]): ArrayBuffer | null {
  if (frames.length < 2 || width <= 0 || height <= 0) {
    return null;
  }
  if (durationsMs !== undefined && (durationsMs.length !== frames.length ||
      !durationsMs.every((v: number): boolean => Number.isInteger(v) && v >= 1 && v <= 0xffffff))) { return null; }
  let hasAlpha: boolean = false;
  let anmfTotalBytes: number = 0;
  for (let i: number = 0; i < frames.length; i++) {
    if (!hasAlpha && frameHasAlpha(frames[i])) {
      hasAlpha = true;
    }
    const payloadLength: number = 16 + frames[i].length;
    anmfTotalBytes += 8 + payloadLength + (payloadLength & 1);
  }
  // RIFF(12) + VP8X(8+10) + ANIM(8+6) + 各 ANMF 块。
  const totalBytes: number = 12 + 18 + 14 + anmfTotalBytes;
  const result: Uint8Array = new Uint8Array(totalBytes);
  let pos: number = 0;
  pos = writeAscii(result, pos, 'RIFF');
  pos = writeLe32(result, pos, totalBytes - 8);
  pos = writeAscii(result, pos, 'WEBP');

  // VP8X：Animation 位 0x02，存在透明帧时叠加 Alpha 位 0x10。
  pos = writeAscii(result, pos, 'VP8X');
  pos = writeLe32(result, pos, 10);
  result[pos++] = hasAlpha ? 0x12 : 0x02;
  result[pos++] = 0;
  result[pos++] = 0;
  result[pos++] = 0;
  pos = writeLe24(result, pos, width - 1);
  pos = writeLe24(result, pos, height - 1);

  // ANIM：循环次数按规范钳制在 0..0xffff。
  const safeLoop: number = Math.max(0, Math.min(0xffff, Math.round(Number.isFinite(loopCount) ? loopCount : 0)));
  pos = writeAscii(result, pos, 'ANIM');
  pos = writeLe32(result, pos, 6);
  result[pos++] = 0;
  result[pos++] = 0;
  result[pos++] = 0;
  result[pos++] = 0;
  result[pos++] = safeLoop & 0xff;
  result[pos++] = (safeLoop >>> 8) & 0xff;

  const frameDelay: number = Math.max(1, Math.min(0xffffff, Math.round(1000 / Math.max(1, fps))));
  for (let i: number = 0; i < frames.length; i++) {
    const frameData: Uint8Array = frames[i];
    const payloadLength: number = 16 + frameData.length;
    pos = writeAscii(result, pos, 'ANMF');
    pos = writeLe32(result, pos, payloadLength);
    pos = writeLe24(result, pos, 0);
    pos = writeLe24(result, pos, 0);
    pos = writeLe24(result, pos, width - 1);
    pos = writeLe24(result, pos, height - 1);
    pos = writeLe24(result, pos, durationsMs === undefined ? frameDelay : durationsMs[i]);
    // 全画布帧使用 0x02（do not blend），避免透明区域与上一帧残留混叠。
    result[pos++] = 0x02;
    result.set(frameData, pos);
    pos += frameData.length;
    if ((payloadLength & 1) !== 0) {
      result[pos++] = 0;
    }
  }
  return result.buffer;
}
