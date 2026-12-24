/**
 * PreencodedMovingPhoto.ets — 严格的已编码 AVC MP4 复用检查。
 *
 * 这是没有 H.264 编码器的设备上的有限回退：它只复用已经存在的 AVC
 * elementary stream，不做裁切、缩放、旋转、转码或音频复制。任何无法被
 * MP4 box 结构确认的文件都会拒绝，避免把 HEVC/VP9/AV1 当成动态照片。
 *
 * 通过检查并不等于系统图库一定会识别 MOVING_PHOTO；源文件如果没有
 * com.openharmony.* 动态照片元数据，最终识别仍需在设备图库中验证。
 */
import { fileIo } from '@kit.CoreFileKit';
import { ClipLayout, ClipRange, MAX_CLIP_MS } from './MovingPhotoLayout';
import { VideoInfo } from './VideoThumbnailService';

const MAX_PREENCODED_BYTES: number = 256 * 1024 * 1024;
const COPY_CHUNK_BYTES: number = 1024 * 1024;
const MAX_BOXES: number = 100000;
const MAX_BOX_DEPTH: number = 32;

export interface PreencodedMovingPhotoCheck {
  eligible: boolean;
  code: string;
  message: string;
  codec: string;
  bytes: number;
}

interface BoxHeader {
  start: number;
  end: number;
  payload: number;
  type: string;
}

interface ScanState {
  boxes: number;
  hasFtyp: boolean;
  hasMoov: boolean;
  avcEntries: number;
  unsupportedVideoEntries: number;
  malformed: boolean;
}

function fourcc(bytes: Uint8Array, offset: number): string {
  if (offset < 0 || offset + 4 > bytes.length) {
    return '';
  }
  return String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);
}

function u32(bytes: Uint8Array, offset: number): number {
  if (offset < 0 || offset + 4 > bytes.length) {
    return -1;
  }
  return ((bytes[offset] * 0x1000000) + (bytes[offset + 1] << 16) + (bytes[offset + 2] << 8) + bytes[offset + 3]);
}

function u64(bytes: Uint8Array, offset: number): number {
  const high: number = u32(bytes, offset);
  const low: number = u32(bytes, offset + 4);
  if (high < 0 || low < 0) {
    return -1;
  }
  const value: number = high * 0x100000000 + low;
  return Number.isSafeInteger(value) ? value : -1;
}

function readBoxHeader(file: fileIo.File, fileSize: number, start: number): BoxHeader | null {
  if (start < 0 || start + 8 > fileSize) {
    return null;
  }
  const bytes: ArrayBuffer = new ArrayBuffer(16);
  const read: number = fileIo.readSync(file.fd, bytes, { offset: start, length: Math.min(16, fileSize - start) });
  if (read < 8) {
    return null;
  }
  const view: Uint8Array = new Uint8Array(bytes, 0, read);
  const size32: number = u32(view, 0);
  const type: string = fourcc(view, 4);
  if (size32 < 0 || type.length !== 4) {
    return null;
  }
  let headerSize: number = 8;
  let boxSize: number = size32;
  if (size32 === 1) {
    if (read < 16) {
      return null;
    }
    boxSize = u64(view, 8);
    headerSize = 16;
  } else if (size32 === 0) {
    boxSize = fileSize - start;
  }
  if (boxSize < headerSize || boxSize > fileSize - start) {
    return null;
  }
  return { start, end: start + boxSize, payload: start + headerSize, type };
}

function isContainer(type: string): boolean {
  return ['moov', 'trak', 'mdia', 'minf', 'stbl', 'edts', 'dinf', 'mvex', 'moof', 'traf', 'mfra', 'udta'].indexOf(type) >= 0;
}

function scanBoxes(file: fileIo.File, start: number, end: number, state: ScanState,
  fullBoxOffset: number = 0, depth: number = 0): void {
  if (depth > MAX_BOX_DEPTH) {
    state.malformed = true;
    return;
  }
  let cursor: number = start;
  while (cursor + 8 <= end && state.boxes < MAX_BOXES) {
    const box: BoxHeader | null = readBoxHeader(file, end, cursor);
    if (box === null || box.end > end) {
      state.malformed = true;
      return;
    }
    state.boxes += 1;
    if (box.type === 'ftyp') {
      state.hasFtyp = true;
    } else if (box.type === 'moov') {
      state.hasMoov = true;
    } else if (box.type === 'avc1' || box.type === 'avc3') {
      state.avcEntries += 1;
    } else if (['hvc1', 'hev1', 'vp09', 'av01', 'mp4v', 'jpeg'].indexOf(box.type) >= 0) {
      state.unsupportedVideoEntries += 1;
    }

    // stsd is a FullBox: version/flags occupy 4 bytes, then entry_count 4 bytes.
    // meta is also a FullBox before its child boxes. Other containers start directly.
    if (box.type === 'stsd' && box.payload + 8 <= box.end) {
      scanBoxes(file, box.payload + 8, box.end, state, 0, depth + 1);
    } else if (box.type === 'meta' && box.payload + 4 <= box.end) {
      scanBoxes(file, box.payload + 4, box.end, state, 0, depth + 1);
    } else if (isContainer(box.type)) {
      scanBoxes(file, box.payload + fullBoxOffset, box.end, state, 0, depth + 1);
    }
    if (state.malformed || state.boxes >= MAX_BOXES) {
      return;
    }
    cursor = box.end;
  }
  if (cursor !== end && cursor + 8 > end && end - cursor > 0) {
    // A legal MP4 container can have at most 7 bytes of trailing padding. Larger
    // tails make the positive result too uncertain, so fail closed.
    state.malformed = end - cursor > 7;
  }
}

function fail(code: string, message: string, bytes: number = 0): PreencodedMovingPhotoCheck {
  return { eligible: false, code, message, codec: '', bytes };
}

/** 检查源文件是否可以在没有编码器时被无损复用。 */
export function inspectPreencodedMovingPhoto(path: string, info: VideoInfo, range: ClipRange,
  layout: ClipLayout): PreencodedMovingPhotoCheck {
  if (!/\.mp4$/i.test(path)) {
    return fail('container', '仅允许 MP4 容器的已编码回退');
  }
  if (info.durationMs <= 0 || info.durationMs > MAX_CLIP_MS || range.startMs !== 0 ||
      Math.abs(range.endMs - info.durationMs) > 20) {
    return fail('range', '已编码回退必须覆盖完整且不超过 2.9 秒的源视频');
  }
  if (info.hasAudio || info.rotation !== 0) {
    return fail('tracks', '已编码回退要求无音频且无旋转元数据');
  }
  const epsilon: number = 1;
  if (layout.outW !== info.width || layout.outH !== info.height ||
      Math.abs(layout.srcX) > epsilon || Math.abs(layout.srcY) > epsilon ||
      Math.abs(layout.srcW - info.width) > epsilon || Math.abs(layout.srcH - info.height) > epsilon ||
      layout.dstX !== 0 || layout.dstY !== 0 || layout.dstW !== info.width || layout.dstH !== info.height) {
    return fail('layout', '已编码回退不允许裁切、缩放或画面偏移');
  }
  let file: fileIo.File | null = null;
  try {
    const stat: fileIo.Stat = fileIo.statSync(path);
    if (stat.size <= 0 || stat.size > MAX_PREENCODED_BYTES) {
      return fail('size', '已编码回退文件超过安全大小上限', Math.max(0, stat.size));
    }
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const state: ScanState = {
      boxes: 0, hasFtyp: false, hasMoov: false, avcEntries: 0, unsupportedVideoEntries: 0, malformed: false,
    };
    scanBoxes(file, 0, stat.size, state);
    if (state.malformed || state.boxes <= 0 || !state.hasFtyp || !state.hasMoov) {
      return fail('mp4Structure', 'MP4 box 结构无法安全确认', stat.size);
    }
    if (state.unsupportedVideoEntries > 0 || state.avcEntries !== 1) {
      return fail('codec', '源视频不是唯一的 H.264/AVC 视频轨', stat.size);
    }
    return { eligible: true, code: 'ok', message: '可无损复用已编码 H.264 MP4', codec: 'avc1', bytes: stat.size };
  } catch (_error) {
    return fail('unreadable', '无法读取已编码 MP4');
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

/** readSync 的 offset 是文件位置；每个短读都继续累计 position，而非重读第 0 块。 */
function readCopyBlock(file: fileIo.File, position: number, length: number): Uint8Array {
  const out: Uint8Array = new Uint8Array(length);
  let filled: number = 0;
  while (filled < length) {
    const buffer: ArrayBuffer = new ArrayBuffer(length - filled);
    const count: number = fileIo.readSync(file.fd, buffer,
      { offset: position + filled, length: length - filled });
    if (count <= 0 || count > length - filled) {
      throw new Error('preencodedShortRead');
    }
    out.set(new Uint8Array(buffer, 0, count), filled);
    filled += count;
  }
  return out;
}

/** writeSync 也可能短写；buffer 始终从起点写，offset 明确指定目标文件位置。 */
function writeCopyBlock(file: fileIo.File, position: number, bytes: Uint8Array): void {
  let written: number = 0;
  while (written < bytes.length) {
    const buffer: ArrayBuffer = bytes.slice(written).buffer as ArrayBuffer;
    const count: number = fileIo.writeSync(file.fd, buffer,
      { offset: position + written, length: bytes.length - written });
    if (count <= 0 || count > bytes.length - written) {
      throw new Error('preencodedShortWrite');
    }
    written += count;
  }
}

function copySourceStable(source: fileIo.File, before: fileIo.Stat): boolean {
  const after: fileIo.Stat = fileIo.statSync(source.fd);
  return after.isFile() && after.size === before.size && after.mtime === before.mtime;
}

/**
 * 将已检查的源文件复制到新的动态照片工作文件。保留完整字节，逐块复读比较；
 * 已有目标、短读/短写、源变化和校验失败均拒绝，失败只清理本次创建的输出。
 */
export function copyPreencodedMovingPhoto(sourcePath: string, outputPath: string): boolean {
  let source: fileIo.File | null = null;
  let target: fileIo.File | null = null;
  let created: boolean = false;
  let succeeded: boolean = false;
  try {
    if (sourcePath === outputPath) return false;
    // lstat 拒绝已有文件和悬空符号链接，避免 TRUNC 破坏源或其它已存在的输出。
    try {
      fileIo.lstatSync(outputPath);
      return false;
    } catch (_missing) {
      // 新输出路径不存在时才继续。
    }
    source = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
    const stat: fileIo.Stat = fileIo.statSync(source.fd);
    if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size <= 0 || stat.size > MAX_PREENCODED_BYTES) {
      return false;
    }
    target = fileIo.openSync(outputPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.NOFOLLOW);
    created = true;
    let offset: number = 0;
    while (offset < stat.size) {
      if (!copySourceStable(source, stat)) return false;
      const want: number = Math.min(COPY_CHUNK_BYTES, stat.size - offset);
      const bytes: Uint8Array = readCopyBlock(source, offset, want);
      writeCopyBlock(target, offset, bytes);
      offset += want;
    }
    fileIo.fsyncSync(target.fd);
    if (!copySourceStable(source, stat) || fileIo.statSync(target.fd).size !== stat.size) return false;
    offset = 0;
    while (offset < stat.size) {
      const want: number = Math.min(COPY_CHUNK_BYTES, stat.size - offset);
      const original: Uint8Array = readCopyBlock(source, offset, want);
      const copied: Uint8Array = readCopyBlock(target, offset, want);
      for (let i: number = 0; i < want; i++) {
        if (original[i] !== copied[i]) return false;
      }
      offset += want;
    }
    succeeded = copySourceStable(source, stat) && fileIo.statSync(target.fd).size === stat.size;
    return succeeded;
  } catch (_error) {
    return false;
  } finally {
    if (target !== null) {
      try {
        fileIo.closeSync(target);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
    if (source !== null) {
      try {
        fileIo.closeSync(source);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
    if (created && !succeeded) {
      try {
        fileIo.unlinkSync(outputPath);
      } catch (_cleanup) {
        // 无输出时无需清理，已有目标从不由本次失败删除。
      }
    }
  }
}
