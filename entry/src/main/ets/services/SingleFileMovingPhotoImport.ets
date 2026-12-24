/**
 * 将已复制到本地库的单 JPG 内嵌 MP4 按原字节提取为受管副本。
 * 原 JPG 必须保留，用于再次分享/保存。两份文件由同一库记录计费和清理。
 * 不调用图库，也不把容器校验当作设备解码或系统壁纸验收。
 */
import { fileIo } from '@kit.CoreFileKit';
import { SingleFileByteReader, SingleFileContainerInfo, SingleFileMovingPhotoError,
  SINGLE_FILE_CHUNK_BYTES, inspectSingleFileMovingPhoto, inspectSingleFileMp4 } from '../model/SingleFileMovingPhotoModel';

export interface ImportedSingleFileVideo {
  path: string;
  originalPath: string;
  bytes: number;
  width: number;
  height: number;
}

let sequence: number = 0;

function requireOwnedFile(path: string, context: Context): void {
  const root: string = `${context.filesDir}/wallpapers`;
  if (!path.startsWith(`${root}/`) || /[\\\x00-\x1f\x7f]/.test(path)) {
    throw new SingleFileMovingPhotoError('sourcePath');
  }
  const parts: string[] = path.slice(root.length + 1).split('/');
  let cursor: string = root;
  const rootStat: fileIo.Stat = fileIo.lstatSync(root);
  if (!rootStat.isDirectory() || rootStat.isSymbolicLink()) { throw new SingleFileMovingPhotoError('sourcePath'); }
  for (let i: number = 0; i < parts.length; i++) {
    if (parts[i].length === 0 || parts[i] === '.' || parts[i] === '..') { throw new SingleFileMovingPhotoError('sourcePath'); }
    cursor += `/${parts[i]}`;
    const stat: fileIo.Stat = fileIo.lstatSync(cursor);
    if (stat.isSymbolicLink() || (i < parts.length - 1 ? !stat.isDirectory() : !stat.isFile())) {
      throw new SingleFileMovingPhotoError('sourcePath');
    }
  }
}

class ImportReader implements SingleFileByteReader {
  readonly length: number;
  private readonly fd: number;
  private readonly mtime: number;
  private readonly cancelled: () => boolean;
  constructor(fd: number, cancelled: () => boolean) {
    const stat: fileIo.Stat = fileIo.statSync(fd);
    if (!stat.isFile()) { throw new SingleFileMovingPhotoError('sourcePath'); }
    this.fd = fd;
    this.length = stat.size;
    this.mtime = stat.mtime;
    this.cancelled = cancelled;
  }
  stable(): void {
    if (this.cancelled()) { throw new SingleFileMovingPhotoError('cancelled'); }
    const stat: fileIo.Stat = fileIo.statSync(this.fd);
    if (stat.size !== this.length || stat.mtime !== this.mtime) { throw new SingleFileMovingPhotoError('sourceChanged'); }
  }
  readAt(position: number, length: number): Uint8Array {
    this.stable();
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
      length > SINGLE_FILE_CHUNK_BYTES || position + length > this.length) { throw new SingleFileMovingPhotoError('range'); }
    const bytes: Uint8Array = new Uint8Array(length);
    let done: number = 0;
    while (done < length) {
      const buffer: ArrayBuffer = new ArrayBuffer(length - done);
      const count: number = fileIo.readSync(this.fd, buffer, { offset: position + done, length: length - done });
      if (count < 1 || count > length - done) { throw new SingleFileMovingPhotoError('shortRead'); }
      bytes.set(new Uint8Array(buffer, 0, count), done);done += count;
    }
    return bytes;
  }
}

/** reserve 在创建副本之前校核总库配额及磁盘空间；它可能异步等待，因此之后重新检查源文件。 */
export async function extractImportedSingleFileVideo(path: string, context: Context,
  reserve: (videoBytes: number) => Promise<void>, cancelled: () => boolean = (): boolean => false): Promise<ImportedSingleFileVideo | null> {
  if (cancelled()) { throw new SingleFileMovingPhotoError('cancelled'); }
  requireOwnedFile(path, context);
  const input: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
  let output: fileIo.File | null = null;
  let target: string = '';
  let created: boolean = false;
  let kept: boolean = false;
  try {
    const source: ImportReader = new ImportReader(input.fd, cancelled);
    const info: SingleFileContainerInfo | null = inspectSingleFileMovingPhoto(source);
    if (info === null) { return null; }
    await reserve(info.videoBytes);source.stable();
    sequence += 1;
    target = `${path}.${Date.now()}_${sequence}.moving.mp4`;
    // 同一进程使用递增序号，沙箱中已有同名文件时拒绝覆盖。
    let exists: boolean = false;
    try { fileIo.lstatSync(target);exists = true; } catch (_error) {}
    if (exists) { throw new SingleFileMovingPhotoError('targetExists'); }
    output = fileIo.openSync(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
    created = true;
    let copied: number = 0;
    while (copied < info.videoBytes) {
      const bytes: Uint8Array = source.readAt(info.imageBytes + copied, Math.min(SINGLE_FILE_CHUNK_BYTES, info.videoBytes - copied));
      let written: number = 0;
      while (written < bytes.length) {
        source.stable();
        const remaining: ArrayBuffer = bytes.slice(written).buffer as ArrayBuffer;
        const count: number = await fileIo.write(output.fd, remaining, { offset: copied + written, length: remaining.byteLength });
        if (count < 1 || count > remaining.byteLength) { throw new SingleFileMovingPhotoError('shortWrite'); }
        written += count;
      }
      copied += bytes.length;
    }
    source.stable();fileIo.fsyncSync(output.fd);fileIo.closeSync(output);output = null;
    const check: fileIo.File = fileIo.openSync(target, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
    try {
      const reader: ImportReader = new ImportReader(check.fd, cancelled);
      if (reader.length !== info.videoBytes) { throw new SingleFileMovingPhotoError('outputVerify'); }
      inspectSingleFileMp4(reader);
    } finally { fileIo.closeSync(check); }
    source.stable();kept = true;
    return { path: target, originalPath: path, bytes: info.videoBytes, width: info.width, height: info.height };
  } finally {
    if (output !== null) { try { fileIo.closeSync(output); } catch (_error) {} }
    try { fileIo.closeSync(input); } catch (_error) {}
    if (created && !kept) { try { fileIo.unlinkSync(target); } catch (_error) {} }
  }
}
