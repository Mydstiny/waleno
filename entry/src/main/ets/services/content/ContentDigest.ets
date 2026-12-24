/**
 * ContentDigest.ets — 可插拔的流式摘要接口与纯 ArkTS SHA-256（纯函数，无平台依赖）
 *
 * 设备上优先用 ContentDigestPlatform.ets 中基于 cryptoFramework 的实现；本文件的 Sha256Digest
 * 是同一接口的纯计算实现，供 Node 测试与平台摘要不可用时使用，二者结果必须一致。
 * 条目哈希按块读取范围，内存占用与块大小成正比，不把整个条目读进内存。
 *
 * ArkTS strict mode: 禁止 any
 */
import { ContainerError, VirtualFileRange } from './ContainerIo';
import { MpkgEntry, MpkgReader } from './MpkgReader';

/** 流式摘要：update 可多次调用，digest 只调用一次并返回原始摘要字节。 */
export interface ContentDigest {
  update(bytes: Uint8Array): void;
  digest(): Uint8Array;
}

/** 摘要实例工厂：每次哈希一个条目都需要一个新实例。 */
export interface ContentDigestFactory {
  create(): ContentDigest;
}

/** 默认读取块大小（字节）。 */
export const DIGEST_CHUNK_BYTES: number = 1024 * 1024;

const SHA256_K: number[] = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/** 纯 ArkTS SHA-256（FIPS 180-4）。所有中间量用 >>> 0 保持在 u32。 */
export class Sha256Digest implements ContentDigest {
  private readonly state: Uint32Array = new Uint32Array([
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  private readonly block: Uint8Array = new Uint8Array(64);
  private readonly words: Uint32Array = new Uint32Array(64);
  private blockFill: number = 0;
  private totalBytes: number = 0;
  private finished: boolean = false;

  update(bytes: Uint8Array): void {
    if (this.finished) {
      throw new ContainerError('digestFinished');
    }
    let offset: number = 0;
    this.totalBytes += bytes.length;
    if (this.blockFill > 0) {
      const take: number = Math.min(64 - this.blockFill, bytes.length);
      this.block.set(bytes.subarray(0, take), this.blockFill);
      this.blockFill += take;
      offset = take;
      if (this.blockFill < 64) {
        return;
      }
      this.compress(this.block, 0);
      this.blockFill = 0;
    }
    while (offset + 64 <= bytes.length) {
      this.compress(bytes, offset);
      offset += 64;
    }
    if (offset < bytes.length) {
      this.block.set(bytes.subarray(offset), 0);
      this.blockFill = bytes.length - offset;
    }
  }

  digest(): Uint8Array {
    if (this.finished) {
      throw new ContainerError('digestFinished');
    }
    this.finished = true;
    const bitLengthHigh: number = Math.floor(this.totalBytes / 0x20000000);
    const bitLengthLow: number = (this.totalBytes * 8) >>> 0;
    this.block[this.blockFill] = 0x80;
    this.blockFill++;
    if (this.blockFill > 56) {
      this.block.fill(0, this.blockFill);
      this.compress(this.block, 0);
      this.blockFill = 0;
    }
    this.block.fill(0, this.blockFill);
    writeU32BigEndian(this.block, 56, bitLengthHigh);
    writeU32BigEndian(this.block, 60, bitLengthLow);
    this.compress(this.block, 0);
    const out: Uint8Array = new Uint8Array(32);
    for (let i: number = 0; i < 8; i++) {
      writeU32BigEndian(out, i * 4, this.state[i]);
    }
    return out;
  }

  private compress(data: Uint8Array, offset: number): void {
    const w: Uint32Array = this.words;
    for (let i: number = 0; i < 16; i++) {
      const p: number = offset + i * 4;
      w[i] = ((data[p] << 24) | (data[p + 1] << 16) | (data[p + 2] << 8) | data[p + 3]) >>> 0;
    }
    for (let i: number = 16; i < 64; i++) {
      const x: number = w[i - 15];
      const y: number = w[i - 2];
      const s0: number = (rotr(x, 7) ^ rotr(x, 18) ^ (x >>> 3)) >>> 0;
      const s1: number = (rotr(y, 17) ^ rotr(y, 19) ^ (y >>> 10)) >>> 0;
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let a: number = this.state[0];
    let b: number = this.state[1];
    let c: number = this.state[2];
    let d: number = this.state[3];
    let e: number = this.state[4];
    let f: number = this.state[5];
    let g: number = this.state[6];
    let h: number = this.state[7];
    for (let i: number = 0; i < 64; i++) {
      const sum1: number = (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) >>> 0;
      const choose: number = ((e & f) ^ (~e & g)) >>> 0;
      const t1: number = (h + sum1 + choose + SHA256_K[i] + w[i]) >>> 0;
      const sum0: number = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) >>> 0;
      const majority: number = ((a & b) ^ (a & c) ^ (b & c)) >>> 0;
      const t2: number = (sum0 + majority) >>> 0;
      h = g;
      g = f;
      f = e;
      e = (d + t1) >>> 0;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) >>> 0;
    }
    this.state[0] = (this.state[0] + a) >>> 0;
    this.state[1] = (this.state[1] + b) >>> 0;
    this.state[2] = (this.state[2] + c) >>> 0;
    this.state[3] = (this.state[3] + d) >>> 0;
    this.state[4] = (this.state[4] + e) >>> 0;
    this.state[5] = (this.state[5] + f) >>> 0;
    this.state[6] = (this.state[6] + g) >>> 0;
    this.state[7] = (this.state[7] + h) >>> 0;
  }
}

function rotr(value: number, bits: number): number {
  return ((value >>> bits) | (value << (32 - bits))) >>> 0;
}

function writeU32BigEndian(target: Uint8Array, offset: number, value: number): void {
  target[offset] = (value >>> 24) & 0xFF;
  target[offset + 1] = (value >>> 16) & 0xFF;
  target[offset + 2] = (value >>> 8) & 0xFF;
  target[offset + 3] = value & 0xFF;
}

/** 纯 ArkTS SHA-256 工厂。 */
export class Sha256DigestFactory implements ContentDigestFactory {
  create(): ContentDigest {
    return new Sha256Digest();
  }
}

const HEX_DIGITS: string = '0123456789abcdef';

/** 摘要字节转小写十六进制。 */
export function bytesToHex(bytes: Uint8Array): string {
  const parts: string[] = [];
  for (let i: number = 0; i < bytes.length; i++) {
    parts.push(HEX_DIGITS.charAt(bytes[i] >>> 4) + HEX_DIGITS.charAt(bytes[i] & 0x0F));
  }
  return parts.join('');
}

/**
 * 按块哈希整个范围，返回十六进制摘要。用定位读取，不移动范围读者自己的游标。
 * 读到的总字节数必须精确等于范围长度，短读视为失败。
 */
export function digestRange(range: VirtualFileRange, digest: ContentDigest, chunkBytes: number): string {
  if (!Number.isSafeInteger(chunkBytes) || chunkBytes < 1) {
    throw new ContainerError('invalidRange');
  }
  let position: number = 0;
  while (position < range.length) {
    const bytes: Uint8Array = range.readAt(position, Math.min(chunkBytes, range.length - position));
    if (bytes.length === 0) {
      throw new ContainerError('shortRead');
    }
    digest.update(bytes);
    position += bytes.length;
  }
  return bytesToHex(digest.digest());
}

/** 流式哈希一个 MPKG 条目（按精确名称或清单路径解析）。条目不存在时抛出 entryNotFound。 */
export function hashMpkgEntry(reader: MpkgReader, name: string, digest: ContentDigest, chunkBytes: number): string {
  const entry: MpkgEntry | null = reader.resolveEntry(name);
  if (entry === null) {
    throw new ContainerError('entryNotFound');
  }
  const range: VirtualFileRange = reader.openEntryRange(entry, null);
  try {
    return digestRange(range, digest, chunkBytes);
  } finally {
    range.close();
  }
}
