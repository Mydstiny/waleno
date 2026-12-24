/**
 * OpenHarmony v3 单文件动态照片的有界容器模型。
 * JPEG + MP4 + ASCII [v3_f0 pad20][0:0 pad20][LIVE_<videoBytes+20> pad20]。
 * 只验证容器结构；不验证图片/视频编解码器，也无法证明 JPEG 是视频第 0 帧。
 * 布局来源：multimedia_media_library ad09a5f888ed78c2c46f5c218fa144ef6774e8e9
 * moving_photo_file_utils.cpp 的 MergeFile / WriteExtraData。
 */
export const SINGLE_FILE_IMAGE_LIMIT: number = 16 * 1024 * 1024;
export const SINGLE_FILE_VIDEO_LIMIT: number = 64 * 1024 * 1024;
export const SINGLE_FILE_CHUNK_BYTES: number = 64 * 1024;
export const SINGLE_FILE_TRAILER_BYTES: number = 60;
const MAX_MP4_BOXES: number = 65536;

export interface SingleFileByteReader {
  readonly length: number;
  /** 精确定位读取；返回的长度必须等于 length，失败抛出异常。 */
  readAt(position: number, length: number): Uint8Array;
}

export interface SingleFileJpegInfo {
  imageBytes: number;
  width: number;
  height: number;
}

export interface SingleFileContainerInfo extends SingleFileJpegInfo {
  videoBytes: number;
  totalBytes: number;
}

export class SingleFileMovingPhotoError extends Error {
  readonly code: string;
  constructor(code: string) {
    super(code);
    this.code = code;
  }
}

function fail(code: string): never {
  throw new SingleFileMovingPhotoError(code);
}

function boundedLength(length: number, limit: number): void {
  if (!Number.isSafeInteger(length) || length < 1 || length > limit) {
    fail('size');
  }
}

function exact(reader: SingleFileByteReader, position: number, length: number): Uint8Array {
  if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
    position + length > reader.length || length > SINGLE_FILE_CHUNK_BYTES) {
    fail('range');
  }
  const bytes: Uint8Array = reader.readAt(position, length);
  if (bytes.length !== length) {
    fail('shortRead');
  }
  return bytes;
}

/** 顺序 JPEG marker walker 用有界窗口读熵数据，不能用 naive FF D9 搜索。 */
class JpegWindow {
  private reader: SingleFileByteReader;
  private start: number = -1;
  private bytes: Uint8Array = new Uint8Array(0);
  constructor(reader: SingleFileByteReader) {
    this.reader = reader;
  }
  byte(position: number): number {
    if (position < 0 || position >= this.reader.length) {
      fail('jpeg');
    }
    if (position < this.start || position >= this.start + this.bytes.length) {
      this.start = position;
      this.bytes = exact(this.reader, position, Math.min(SINGLE_FILE_CHUNK_BYTES, this.reader.length - position));
    }
    return this.bytes[position - this.start];
  }
  u16(position: number): number {
    return this.byte(position) * 256 + this.byte(position + 1);
  }
}

export function inspectSingleFileJpeg(reader: SingleFileByteReader): SingleFileJpegInfo {
  boundedLength(reader.length, SINGLE_FILE_IMAGE_LIMIT);
  const window: JpegWindow = new JpegWindow(reader);
  if (reader.length < 4 || window.u16(0) !== 0xffd8) {
    fail('jpeg');
  }
  let offset: number = 2;
  let inScan: boolean = false;
  let scans: number = 0;
  let width: number = 0;
  let height: number = 0;
  while (offset < reader.length) {
    if (inScan) {
      while (offset < reader.length && window.byte(offset) !== 0xff) {
        offset++;
      }
    } else if (window.byte(offset) !== 0xff) {
      fail('jpeg');
    }
    while (offset < reader.length && window.byte(offset) === 0xff) {
      offset++;
    }
    if (offset >= reader.length) {
      fail('jpeg');
    }
    const marker: number = window.byte(offset++);
    if (inScan && (marker === 0 || (marker >= 0xd0 && marker <= 0xd7))) {
      continue;
    }
    inScan = false;
    if (marker === 0xd9) {
      if (scans === 0 || width === 0 || height === 0) {
        fail('jpeg');
      }
      return { imageBytes: offset, width, height };
    }
    if (marker === 0 || marker === 0xd8 || (marker >= 0xd0 && marker <= 0xd7)) {
      fail('jpeg');
    }
    if (marker === 1) {
      continue;
    }
    if (offset + 2 > reader.length) {
      fail('jpeg');
    }
    const length: number = window.u16(offset);
    if (length < 2 || length > reader.length - offset) {
      fail('jpeg');
    }
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      if (length < 8) {
        fail('jpeg');
      }
      height = window.u16(offset + 3);
      width = window.u16(offset + 5);
      if (width === 0 || height === 0 || width > 8192 || height > 8192) {
        fail('jpeg');
      }
    }
    offset += length;
    if (marker === 0xda) {
      inScan = true;
      scans++;
    }
  }
  return fail('jpeg');
}

function u32(bytes: Uint8Array, position: number): number {
  return bytes[position] * 0x1000000 + bytes[position + 1] * 65536 +
    bytes[position + 2] * 256 + bytes[position + 3];
}

/** 只走顶层 ISO BMFF box 边界；不把 ftyp/moov/mdat 存在当成 codec 可播放证明。 */
export function inspectSingleFileMp4(reader: SingleFileByteReader): void {
  boundedLength(reader.length, SINGLE_FILE_VIDEO_LIMIT);
  if (reader.length < 24) {
    fail('mp4');
  }
  let offset: number = 0;
  let boxes: number = 0;
  let hasMoov: boolean = false;
  let hasMdat: boolean = false;
  while (offset < reader.length) {
    if (reader.length - offset < 8 || boxes >= MAX_MP4_BOXES) {
      fail('mp4');
    }
    const head: Uint8Array = exact(reader, offset, Math.min(16, reader.length - offset));
    let size: number = u32(head, 0);
    const type: string = String.fromCharCode(head[4], head[5], head[6], head[7]);
    let header: number = 8;
    if (size === 1) {
      if (head.length < 16) {
        fail('mp4');
      }
      size = u32(head, 8) * 0x100000000 + u32(head, 12);
      header = 16;
      if (!Number.isSafeInteger(size)) {
        fail('mp4');
      }
    } else if (size === 0) {
      size = reader.length - offset;
    }
    if (size < header || size > reader.length - offset || (type === 'mdat' && size === header)) {
      fail('mp4');
    }
    if (boxes === 0 && type !== 'ftyp') {
      fail('mp4');
    }
    hasMoov = hasMoov || type === 'moov';
    hasMdat = hasMdat || type === 'mdat';
    boxes++;
    offset += size;
  }
  if (!hasMoov || !hasMdat) {
    fail('mp4');
  }
}

export function validateSingleFileMovingPhotoInputs(image: SingleFileByteReader,
  video: SingleFileByteReader): SingleFileContainerInfo {
  const jpeg: SingleFileJpegInfo = inspectSingleFileJpeg(image);
  if (jpeg.imageBytes !== image.length) {
    fail('jpegTrailing');
  }
  inspectSingleFileMp4(video);
  return {
    imageBytes: image.length, width: jpeg.width, height: jpeg.height,
    videoBytes: video.length, totalBytes: image.length + video.length + SINGLE_FILE_TRAILER_BYTES,
  };
}

/** 固定 cover 0。LIVE 长度包括 MP4 和 version field，不包括最后两字段。 */
export function openHarmonyMovingPhotoTrailer(videoBytes: number): Uint8Array {
  boundedLength(videoBytes, SINGLE_FILE_VIDEO_LIMIT);
  const out: Uint8Array = new Uint8Array(SINGLE_FILE_TRAILER_BYTES);
  out.fill(32);
  const fields: string[] = ['v3_f0', '0:0', `LIVE_${videoBytes + 20}`];
  for (let field: number = 0; field < fields.length; field++) {
    if (fields[field].length > 20) {
      fail('size');
    }
    for (let i: number = 0; i < fields[field].length; i++) {
      out[field * 20 + i] = fields[field].charCodeAt(i);
    }
  }
  return out;
}

class ContainerSlice implements SingleFileByteReader {
  readonly length: number;
  private readonly source: SingleFileByteReader;
  private readonly start: number;
  constructor(source: SingleFileByteReader, start: number, length: number) {
    this.source = source;
    this.start = start;
    this.length = length;
  }
  readAt(position: number, length: number): Uint8Array {
    if (position < 0 || length < 0 || position + length > this.length) { fail('range'); }
    return exact(this.source, this.start + position, length);
  }
}

/**
 * 只识别本 App 已验证的 cover0/v3 单文件格式。普通图片及其它实况格式返回 null，
 * 不凭扩展名、XMP 声明或载荷中的 ftyp 字样把静态图误判为视频。
 * 尾标匹配后的截断/越界/非法容器抛错；不得静默丢弃动态部分再按静态图导入。
 */
export function inspectSingleFileMovingPhoto(source: SingleFileByteReader): SingleFileContainerInfo | null {
  if (!Number.isSafeInteger(source.length) || source.length < SINGLE_FILE_TRAILER_BYTES + 4 ||
    source.length > SINGLE_FILE_IMAGE_LIMIT + SINGLE_FILE_VIDEO_LIMIT + SINGLE_FILE_TRAILER_BYTES) {
    return null;
  }
  const head: Uint8Array = exact(source, 0, 2);
  if (head[0] !== 0xff || head[1] !== 0xd8) { return null; }
  const tail: Uint8Array = exact(source, source.length - SINGLE_FILE_TRAILER_BYTES, SINGLE_FILE_TRAILER_BYTES);
  let text: string = '';
  for (let i: number = 0; i < tail.length; i++) { text += String.fromCharCode(tail[i]); }
  if (text.substring(0, 40) !== 'v3_f0'.padEnd(20, ' ') + '0:0'.padEnd(20, ' ')) { return null; }
  const live: string = text.substring(40);
  if (!/^LIVE_[1-9][0-9]* *$/.test(live)) { fail('trailer'); }
  const videoBytes: number = Number(live.substring(5).trim()) - 20;
  boundedLength(videoBytes, SINGLE_FILE_VIDEO_LIMIT);
  const expected: Uint8Array = openHarmonyMovingPhotoTrailer(videoBytes);
  for (let i: number = 0; i < tail.length; i++) { if (tail[i] !== expected[i]) { fail('trailer'); } }
  const imageBytes: number = source.length - SINGLE_FILE_TRAILER_BYTES - videoBytes;
  boundedLength(imageBytes, SINGLE_FILE_IMAGE_LIMIT);
  return validateSingleFileMovingPhotoInputs(new ContainerSlice(source, 0, imageBytes),
    new ContainerSlice(source, imageBytes, videoBytes));
}
