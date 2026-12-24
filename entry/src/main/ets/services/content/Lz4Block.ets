/**
 * Lz4Block.ets — LZ4 block 格式解码（无 frame 头、无校验和），纯函数。
 *
 * 输出缓冲按调用方给出的期望大小一次分配，解码过程中不随包内数据增长；分配前先用两道上限挡住
 * 声明大小炸弹：绝对上限 LZ4_MAX_OUTPUT_BYTES，以及 LZ4 block 的理论最大膨胀（每输入字节最多
 * 产出约 255 字节）。偏移为 0、偏移指向输出之前、字面量或匹配超出期望大小、输入截断都直接失败，
 * 不返回残缺结果。长度累加都在 53 位安全整数内，扩展字节数受输入长度约束，不会溢出。
 *
 * ArkTS strict mode: 禁止 any
 */
import { ContainerError } from './ContainerIo';

/** 单次解码输出上限（字节）。纹理解析另有更小的上限。 */
export const LZ4_MAX_OUTPUT_BYTES: number = 256 * 1024 * 1024;
/** 每个输入字节最多可表示的输出字节数（匹配长度扩展字节 255），外加最后序列的常数余量。 */
const LZ4_MAX_EXPANSION: number = 255;
const LZ4_EXPANSION_SLACK: number = 64;

/** 解码一个 LZ4 block。expectedSize 必须与最终输出字节数精确相等。 */
export function lz4BlockDecode(src: Uint8Array, expectedSize: number): Uint8Array {
  if (!Number.isSafeInteger(expectedSize) || expectedSize < 0) {
    throw new ContainerError('badSize');
  }
  if (expectedSize > LZ4_MAX_OUTPUT_BYTES) {
    throw new ContainerError('tooLarge');
  }
  const n: number = src.length;
  // 声明的输出超过输入能表示的最大值时，不分配直接拒绝。
  if (expectedSize > n * LZ4_MAX_EXPANSION + LZ4_EXPANSION_SLACK) {
    throw new ContainerError('overflow');
  }
  const out: Uint8Array = new Uint8Array(expectedSize);
  if (n === 0) {
    if (expectedSize === 0) {
      return out;
    }
    throw new ContainerError('truncated');
  }
  let pos: number = 0;
  let outPos: number = 0;
  while (pos < n) {
    const token: number = src[pos];
    pos++;

    let literal: number = token >> 4;
    if (literal === 15) {
      let b: number = 255;
      while (b === 255) {
        if (pos >= n) {
          throw new ContainerError('truncated');
        }
        b = src[pos];
        pos++;
        literal += b;
      }
    }
    if (literal > 0) {
      if (pos + literal > n) {
        throw new ContainerError('truncated');
      }
      if (outPos + literal > expectedSize) {
        throw new ContainerError('overflow');
      }
      out.set(src.subarray(pos, pos + literal), outPos);
      outPos += literal;
      pos += literal;
    }
    // 最后一个序列只有字面量，输入在此结束。
    if (pos >= n) {
      break;
    }

    if (pos + 2 > n) {
      throw new ContainerError('truncated');
    }
    const offset: number = src[pos] | (src[pos + 1] << 8);
    pos += 2;
    if (offset === 0 || offset > outPos) {
      throw new ContainerError('badOffset');
    }

    let matchLength: number = token & 0x0F;
    if (matchLength === 15) {
      let b: number = 255;
      while (b === 255) {
        if (pos >= n) {
          throw new ContainerError('truncated');
        }
        b = src[pos];
        pos++;
        matchLength += b;
      }
    }
    matchLength += 4;
    if (outPos + matchLength > expectedSize) {
      throw new ContainerError('overflow');
    }
    const start: number = outPos - offset;
    if (offset >= matchLength) {
      // 源与目标不重叠：整段复制。
      out.set(out.subarray(start, start + matchLength), outPos);
    } else {
      // 与输出自身重叠（offset < matchLength）：必须逐字节复制，后面的字节依赖刚写入的字节。
      for (let i: number = 0; i < matchLength; i++) {
        out[outPos + i] = out[start + i];
      }
    }
    outPos += matchLength;
  }
  if (outPos !== expectedSize) {
    throw new ContainerError('sizeMismatch');
  }
  return out;
}
