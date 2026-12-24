/**
 * TexReader.ets — Wallpaper Engine .tex 纹理解析（已验证子集，纯函数）
 *
 * 按固定偏移顺序读取三段，不在字节流里搜索 TEXI/TEXB（R10）：
 *   "TEXV0005\0"                       9 字节
 *   "TEXI0001\0" + u32[7]              9 + 28 字节：[0] formatId；[1] flags（原值保留）；
 *                                      [2..3] 逻辑尺寸；[4..5] 物理尺寸（仅记录）；[6] id/哈希
 *   "TEXB0003\0" + u32[8]              9 + 32 字节：[0]=1 [1]=0xFFFFFFFF [2]=1 [3..4] 存储尺寸
 *                                      [5] 压缩标记 [6] 未压缩大小 [7] 压缩大小
 *   payload                            compressedSize 字节
 *
 * 已验证子集：formatId 0 → RGBA8（4 字节/像素），5 → R8（1 字节/像素，见下）；分配与解码都按存储尺寸
 * （earth 1037→1040、overlay 1920×1281→1284；deep_space 还有存储尺寸小于逻辑尺寸的样本）。
 *
 * TEXB[5]：资料写作常量 1。本地 73 张报告样本 + 41 张引擎资源样本中，[5]=1 恰好对应 LZ4 载荷、
 * [5]=0 恰好对应 compressedSize==uncompressedSize 的裸像素（114/114 无反例）。因此只接受这两种
 * 组合，其它组合报告 unsupportedVariant:lz4Flag；这是样本相关性，不是资料给出的字段定义。
 * TEXB[0]/[1]/[2] 与常量不符（多图像、非裸像素封装、[2]>1 时文件尾部带额外数据，疑似 mip 链）
 * 都报告 unsupportedVariant，不当成单图像解码（R16、D.5、D.9）。
 *
 * 载荷之后的数据：报告样本中 9 张 flags=13/15 的精灵图在载荷后带一个 "TEXS0003\0" 段（帧表）。
 * 像素图集本身按上面的单图布局解码，帧表不解释，只在描述里如实记录 trailerMagic 与 warnings，
 * 由使用方决定是否把它当作静态图使用；不是合法 9 字节段头的尾部数据一律拒绝。
 *
 * ArkTS strict mode: 禁止 any
 * 更正（2026-12-24）：官方移动包里的 format 5 实为 ETC2 RGBA8 压缩块，恰好也是每像素 1 字节，长度校验无法区分。
 * 本读取器只用于研究测试；应用内的场景贴图由 cpp/wpscene/texture.cpp 解码，不要用这里的结果显示画面。
 */
import { ByteSource, ContainerError } from './ContainerIo';
import { lz4BlockDecode } from './Lz4Block';

const TEXV_MAGIC: string = 'TEXV';
const TEXV_VERSION: string = 'TEXV0005';
const TEXI_MAGIC: string = 'TEXI0001';
const TEXB_MAGIC: string = 'TEXB0003';
const TEXI_OFFSET: number = 9;
const TEXB_OFFSET: number = TEXI_OFFSET + 9 + 28;
const PAYLOAD_OFFSET: number = TEXB_OFFSET + 9 + 32;
const SECTION_HEADER_BYTES: number = 9;
export const TEX_MAX_STORAGE_SIDE: number = 16384;
export const TEX_MAX_DECODED_BYTES: number = 64 * 1024 * 1024;
/** 报告文字记录的 flags 观察值是 0/2/10/11；本地 73 张样本实测还出现 8/13/15。超出此集合时告警，不拒绝。 */
export const TEX_OBSERVED_FLAGS: number[] = [0, 2, 8, 10, 11, 13, 15];

export interface TexDescriptor {
  formatId: number;
  formatName: string;
  bytesPerPixel: number;
  /** TEXI flags 原值，不解释为旋转、压缩或 mip。 */
  flags: number;
  logicalWidth: number;
  logicalHeight: number;
  physicalWidth: number;
  physicalHeight: number;
  idHash: number;
  storageWidth: number;
  storageHeight: number;
  uncompressedSize: number;
  compressedSize: number;
  /** compressedSize == uncompressedSize 且 TEXB[5]==0：payload 为裸像素。 */
  stored: boolean;
  payloadOffset: number;
  /** TEXB[5] 原值（样本中 0=裸像素、1=LZ4）。 */
  compressionFlag: number;
  /** 载荷之后的段头（如 TEXS0003）；没有尾部数据时为空串。 */
  trailerMagic: string;
  /** 载荷之后的字节数（含段头）。 */
  trailerLength: number;
  /** unparsedTrailer:<magic>、unobservedFlags:<n>；不影响像素解码，但使用方不能据此宣称动画/语义已支持。 */
  warnings: string[];
}

function readBytes(source: ByteSource, position: number, length: number): Uint8Array {
  if (position + length > source.length) {
    throw new ContainerError('truncated');
  }
  const bytes: Uint8Array = source.readAt(position, length);
  if (bytes.length !== length) {
    throw new ContainerError('truncated');
  }
  return bytes;
}

function readU32At(bytes: Uint8Array, offset: number): number {
  return (bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16)) + bytes[offset + 3] * 0x1000000;
}

function asciiOf(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]);
  }
  return out;
}

/** 9 字节段头的形状：4 个大写字母 + 4 个数字 + NUL。 */
function isSectionHeader(header: Uint8Array): boolean {
  if (header.length !== SECTION_HEADER_BYTES || header[8] !== 0) {
    return false;
  }
  for (let i: number = 0; i < 4; i++) {
    if (header[i] < 0x41 || header[i] > 0x5A) {
      return false;
    }
  }
  for (let i: number = 4; i < 8; i++) {
    if (header[i] < 0x30 || header[i] > 0x39) {
      return false;
    }
  }
  return true;
}

/** 检查 9 字节段头 "XXXXNNNN\0"：前 8 字节必须等于期望值，第 9 字节必须是 NUL。 */
function expectSectionMagic(source: ByteSource, position: number, expected: string, kind: string): void {
  const header: Uint8Array = readBytes(source, position, SECTION_HEADER_BYTES);
  const text: string = asciiOf(header.subarray(0, 8));
  if (header[8] !== 0 || text !== expected) {
    if (header[8] === 0 && text.startsWith(kind) && isSectionHeader(header)) {
      throw new ContainerError(`unsupportedVariant:${text}`);
    }
    throw new ContainerError('badMagic');
  }
}

/** 解析 .tex 头部与 TEXB 描述，不读取像素。 */
export function parseTexDescriptor(source: ByteSource): TexDescriptor {
  const signature: Uint8Array = readBytes(source, 0, SECTION_HEADER_BYTES);
  const signatureText: string = asciiOf(signature.subarray(0, 8));
  if (signature[8] !== 0 || !signatureText.startsWith(TEXV_MAGIC)) {
    throw new ContainerError('badMagic');
  }
  if (signatureText !== TEXV_VERSION) {
    if (isSectionHeader(signature)) {
      throw new ContainerError(`unsupportedVariant:${signatureText}`);
    }
    throw new ContainerError('badMagic');
  }

  expectSectionMagic(source, TEXI_OFFSET, TEXI_MAGIC, 'TEXI');
  const info: Uint8Array = readBytes(source, TEXI_OFFSET + SECTION_HEADER_BYTES, 28);

  expectSectionMagic(source, TEXB_OFFSET, TEXB_MAGIC, 'TEXB');
  const bitmap: Uint8Array = readBytes(source, TEXB_OFFSET + SECTION_HEADER_BYTES, 32);
  const imageCount: number = readU32At(bitmap, 0);
  const containerHint: number = readU32At(bitmap, 4);
  const levelCount: number = readU32At(bitmap, 8);
  const compressionFlag: number = readU32At(bitmap, 20);
  if (imageCount !== 1) {
    throw new ContainerError(`unsupportedVariant:imageCount:${imageCount}`);
  }
  if (containerHint !== 0xFFFFFFFF) {
    throw new ContainerError(`unsupportedVariant:containerHint:${containerHint}`);
  }
  if (levelCount !== 1) {
    // 引擎资源中 [2]=2..10 的纹理在第一段载荷后还有大量数据；结构未在资料中给出，按多层级变体拒绝。
    throw new ContainerError(`unsupportedVariant:levelCount:${levelCount}`);
  }

  const formatId: number = readU32At(info, 0);
  let formatName: string = '';
  let bytesPerPixel: number = 0;
  if (formatId === 0) {
    formatName = 'RGBA8';
    bytesPerPixel = 4;
  } else if (formatId === 5) {
    formatName = 'R8';
    bytesPerPixel = 1;
  } else {
    throw new ContainerError(`unsupportedFormat:${formatId}`);
  }

  const storageWidth: number = readU32At(bitmap, 12);
  const storageHeight: number = readU32At(bitmap, 16);
  if (storageWidth < 1 || storageHeight < 1 || storageWidth > TEX_MAX_STORAGE_SIDE ||
    storageHeight > TEX_MAX_STORAGE_SIDE) {
    throw new ContainerError('badDimensions');
  }
  const uncompressedSize: number = readU32At(bitmap, 24);
  const compressedSize: number = readU32At(bitmap, 28);
  // 按存储尺寸和格式的每像素字节数交叉核对，而不是只看长度猜格式。
  if (uncompressedSize !== storageWidth * storageHeight * bytesPerPixel) {
    throw new ContainerError('sizeMismatch');
  }
  if (uncompressedSize > TEX_MAX_DECODED_BYTES) {
    throw new ContainerError('tooLarge');
  }
  if (compressedSize < 1 || PAYLOAD_OFFSET + compressedSize > source.length) {
    throw new ContainerError('truncated');
  }
  const sizesEqual: boolean = compressedSize === uncompressedSize;
  if (!((compressionFlag === 0 && sizesEqual) || (compressionFlag === 1 && !sizesEqual))) {
    throw new ContainerError(`unsupportedVariant:lz4Flag:${compressionFlag}`);
  }

  const warnings: string[] = [];
  const payloadEnd: number = PAYLOAD_OFFSET + compressedSize;
  const trailerLength: number = source.length - payloadEnd;
  let trailerMagic: string = '';
  if (trailerLength > 0) {
    if (trailerLength < SECTION_HEADER_BYTES) {
      throw new ContainerError('unsupportedVariant:trailingBytes');
    }
    const trailer: Uint8Array = readBytes(source, payloadEnd, SECTION_HEADER_BYTES);
    if (!isSectionHeader(trailer)) {
      throw new ContainerError('unsupportedVariant:trailingBytes');
    }
    trailerMagic = asciiOf(trailer.subarray(0, 8));
    warnings.push(`unparsedTrailer:${trailerMagic}`);
  }
  const flags: number = readU32At(info, 4);
  if (TEX_OBSERVED_FLAGS.indexOf(flags) < 0) {
    warnings.push(`unobservedFlags:${flags}`);
  }

  return {
    formatId: formatId,
    formatName: formatName,
    bytesPerPixel: bytesPerPixel,
    flags: flags,
    logicalWidth: readU32At(info, 8),
    logicalHeight: readU32At(info, 12),
    physicalWidth: readU32At(info, 16),
    physicalHeight: readU32At(info, 20),
    idHash: readU32At(info, 24),
    storageWidth: storageWidth,
    storageHeight: storageHeight,
    uncompressedSize: uncompressedSize,
    compressedSize: compressedSize,
    stored: sizesEqual,
    payloadOffset: PAYLOAD_OFFSET,
    compressionFlag: compressionFlag,
    trailerMagic: trailerMagic,
    trailerLength: trailerLength,
    warnings: warnings,
  };
}

/** 解出存储尺寸的像素字节（RGBA8 为 4 字节/像素，R8 为 1 字节/像素），长度与描述精确一致。 */
export function decodeTexPixels(source: ByteSource, descriptor: TexDescriptor): Uint8Array {
  if (descriptor.uncompressedSize !== descriptor.storageWidth * descriptor.storageHeight * descriptor.bytesPerPixel ||
    descriptor.uncompressedSize > TEX_MAX_DECODED_BYTES) {
    throw new ContainerError('sizeMismatch');
  }
  const payload: Uint8Array = readBytes(source, descriptor.payloadOffset, descriptor.compressedSize);
  if (descriptor.stored) {
    if (payload.length !== descriptor.uncompressedSize) {
      throw new ContainerError('sizeMismatch');
    }
    return payload;
  }
  return lz4BlockDecode(payload, descriptor.uncompressedSize);
}
