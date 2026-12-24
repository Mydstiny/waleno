/**
 * ImageSourceFormat.ets — 以文件头识别图片容器，避免把“无扩展名的动图”误交给视频解码器。
 *
 * 这只是安全的容器提示，不代表设备一定支持该编码。真正的能力仍由 ImageSource
 * 的 getFrameCount/createPixelMap 重新解码验证；未知容器继续走原有失败路径。
 * 不依赖 ArkUI 或文件系统，便于在 Node 中做结构和边界测试。
 */

export type ImageContainer =
  'gif' | 'png' | 'apng' | 'webp' | 'jpeg' | 'bmp' | 'tiff' | 'heif' | 'avif' |
  'jxl' | 'mng' | 'unknown';

export interface ImageSourceSignature {
  container: ImageContainer;
  isImage: boolean;
  /** 文件头明确包含动画标记时为 true；静态图片和未知图片为 false。 */
  animatedLikely: boolean;
}

function asciiAt(bytes: Uint8Array, offset: number, length: number): string {
  if (offset < 0 || offset + length > bytes.length) {
    return '';
  }
  let value: string = '';
  for (let i: number = 0; i < length; i++) {
    value += String.fromCharCode(bytes[offset + i]);
  }
  return value;
}

function hasPrefix(bytes: Uint8Array, prefix: number[]): boolean {
  if (bytes.length < prefix.length) {
    return false;
  }
  for (let i: number = 0; i < prefix.length; i++) {
    if (bytes[i] !== prefix[i]) {
      return false;
    }
  }
  return true;
}

function readBe32(bytes: Uint8Array, offset: number): number {
  if (offset < 0 || offset + 4 > bytes.length) {
    return -1;
  }
  return (((bytes[offset] << 24) >>> 0) | (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
}

function pngHasAnimationControl(bytes: Uint8Array): boolean {
  if (!hasPrefix(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return false;
  }
  let offset: number = 8;
  // Only inspect the bounded head supplied by the caller. A malformed length stops the scan.
  while (offset + 12 <= bytes.length) {
    const length: number = readBe32(bytes, offset);
    if (length < 0 || length > bytes.length - offset - 12) {
      return false;
    }
    const type: string = asciiAt(bytes, offset + 4, 4);
    if (type === 'acTL') {
      return true;
    }
    offset += 12 + length;
    if (type === 'IEND') {
      break;
    }
  }
  return false;
}

function webpHasAnimation(bytes: Uint8Array): boolean {
  if (asciiAt(bytes, 0, 4) !== 'RIFF' || asciiAt(bytes, 8, 4) !== 'WEBP') {
    return false;
  }
  let offset: number = 12;
  while (offset + 8 <= bytes.length) {
    const size: number = readLe32(bytes, offset + 4);
    if (size < 0 || size > bytes.length - offset - 8) {
      return false;
    }
    const type: string = asciiAt(bytes, offset, 4);
    if (type === 'ANIM' || type === 'ANMF') {
      return true;
    }
    offset += 8 + size + (size % 2);
  }
  return false;
}

function readLe32(bytes: Uint8Array, offset: number): number {
  if (offset < 0 || offset + 4 > bytes.length) {
    return -1;
  }
  return (bytes[offset] | (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) | (bytes[offset + 3] << 24)) >>> 0;
}

function isoBmffBrand(bytes: Uint8Array): string {
  // A valid ftyp box has size + "ftyp" + major_brand at offsets 0..11.
  return asciiAt(bytes, 4, 4) === 'ftyp' ? asciiAt(bytes, 8, 4).toLowerCase() : '';
}

/**
 * Recognise common image containers by magic bytes. Extension names are deliberately not
 * consulted, because Workshop assets often have no extension or a misleading one.
 */
export function sniffImageSource(bytes: Uint8Array): ImageSourceSignature {
  if (asciiAt(bytes, 0, 6) === 'GIF87a' || asciiAt(bytes, 0, 6) === 'GIF89a') {
    return { container: 'gif', isImage: true, animatedLikely: true };
  }
  if (hasPrefix(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    const apng: boolean = pngHasAnimationControl(bytes);
    return { container: apng ? 'apng' : 'png', isImage: true, animatedLikely: apng };
  }
  if (asciiAt(bytes, 0, 4) === 'RIFF' && asciiAt(bytes, 8, 4) === 'WEBP') {
    return { container: 'webp', isImage: true, animatedLikely: webpHasAnimation(bytes) };
  }
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return { container: 'jpeg', isImage: true, animatedLikely: false };
  }
  if (asciiAt(bytes, 0, 2) === 'BM') {
    return { container: 'bmp', isImage: true, animatedLikely: false };
  }
  if (asciiAt(bytes, 0, 4) === 'II*\u0000' || asciiAt(bytes, 0, 4) === 'MM\u0000*') {
    return { container: 'tiff', isImage: true, animatedLikely: false };
  }
  if (hasPrefix(bytes, [0x00, 0x00, 0x00, 0x0c, 0x4a, 0x58, 0x4c, 0x20, 0x0d, 0x0a, 0x87, 0x0a])) {
    return { container: 'jxl', isImage: true, animatedLikely: false };
  }
  if (hasPrefix(bytes, [0x8a, 0x4d, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return { container: 'mng', isImage: true, animatedLikely: true };
  }
  const brand: string = isoBmffBrand(bytes);
  if (brand === 'avif' || brand === 'avis') {
    return { container: 'avif', isImage: true, animatedLikely: brand === 'avis' };
  }
  if (brand === 'heic' || brand === 'heix' || brand === 'hevc' || brand === 'hevx' ||
      brand === 'mif1' || brand === 'msf1') {
    return { container: 'heif', isImage: true, animatedLikely: brand === 'msf1' };
  }
  return { container: 'unknown', isImage: false, animatedLikely: false };
}
