/**
 * 单文件 JPG 导出：可信的本 App 自产 JPEG cover0 + 对应 MP4 原字节封装。
 * 调用方必须从同一视频第 0 帧生成 JPEG；本服务不接受非零封面时间、不转码，
 * 容器检查无法证明封面对应关系或 codec 可播放。图库扫描/壁纸播放是后续独立验收。
 * 输出仅位于 cache/single-file-moving-photo/；保存后或页面离场应调用 remove。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { getAppContext } from './AppContext';
import { getDeviceFreeBytes } from './LocalWallpaperStore';
import { hasDeviceSpace } from '../model/DeviceSpaceLedger';
import {
  SingleFileByteReader, SingleFileContainerInfo, SingleFileMovingPhotoError,
  SINGLE_FILE_IMAGE_LIMIT, SINGLE_FILE_VIDEO_LIMIT, SINGLE_FILE_CHUNK_BYTES,
  SINGLE_FILE_TRAILER_BYTES, validateSingleFileMovingPhotoInputs, openHarmonyMovingPhotoTrailer,
} from '../model/SingleFileMovingPhotoModel';

const CACHE_ROOT: string = 'single-file-moving-photo';
const CACHE_LIMIT_BYTES: number = 256 * 1024 * 1024;
const CACHE_MAX_TASKS: number = 32;
const STALE_MS: number = 60 * 60 * 1000;
const FREE_SPACE_RESERVE: number = 8 * 1024 * 1024;
let sequence: number = 0;
let buildRunning: boolean = false;

export interface SingleFileMovingPhotoOptions {
  isCancelled?: () => boolean;
  progress?: (percent: number) => void;
}

export interface SingleFileMovingPhotoResult {
  ok: boolean;
  path: string;
  bytes: number;
  imageBytes: number;
  videoBytes: number;
  width: number;
  height: number;
  profile: string;
  coverFrameIndex: number;
  containerValidated: boolean;
  codecValidated: boolean;
  code: string;
  message: string;
}

function checkCancelled(options: SingleFileMovingPhotoOptions): void {
  if (options.isCancelled !== undefined && options.isCancelled()) {
    throw new SingleFileMovingPhotoError('cancelled');
  }
}

function occupied(path: string): boolean {
  try {
    fileIo.lstatSync(path);
    return true;
  } catch (_error) {
    return false;
  }
}

/** 不接受 URI、遍历、重复分隔符或 sandbox 根下的符号链接。 */
function ownedPath(ctx: common.Context, path: string): boolean {
  if (path.indexOf('\\') >= 0 || /[\x00-\x1f\x7f]/.test(path)) {
    return false;
  }
  const roots: string[] = [ctx.cacheDir, ctx.filesDir];
  for (let i: number = 0; i < roots.length; i++) {
    const root: string = roots[i];
    if (path.indexOf(`${root}/`) !== 0) {
      continue;
    }
    const parts: string[] = path.substring(root.length + 1).split('/');
    let cursor: string = root;
    try {
      const rootStat: fileIo.Stat = fileIo.lstatSync(root);
      if (!rootStat.isDirectory() || rootStat.isSymbolicLink()) {
        return false;
      }
      for (let part: number = 0; part < parts.length; part++) {
        if (parts[part].length === 0 || parts[part] === '.' || parts[part] === '..') {
          return false;
        }
        cursor = `${cursor}/${parts[part]}`;
        const stat: fileIo.Stat = fileIo.lstatSync(cursor);
        if (stat.isSymbolicLink() || (part < parts.length - 1 && !stat.isDirectory())) {
          return false;
        }
      }
      return true;
    } catch (_error) {
      return false;
    }
  }
  return false;
}

class FileReader implements SingleFileByteReader {
  readonly length: number;
  readonly file: fileIo.File;
  private readonly mtime: number;
  private readonly options: SingleFileMovingPhotoOptions;
  constructor(file: fileIo.File, stat: fileIo.Stat, options: SingleFileMovingPhotoOptions) {
    this.file = file;
    this.length = stat.size;
    this.mtime = stat.mtime;
    this.options = options;
  }
  stable(): void {
    checkCancelled(this.options);
    const stat: fileIo.Stat = fileIo.statSync(this.file.fd);
    if (!stat.isFile() || stat.size !== this.length || stat.mtime !== this.mtime) {
      throw new SingleFileMovingPhotoError('sourceChanged');
    }
  }
  readAt(position: number, length: number): Uint8Array {
    this.stable();
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
      length > SINGLE_FILE_CHUNK_BYTES || position + length > this.length) {
      throw new SingleFileMovingPhotoError('range');
    }
    const out: Uint8Array = new Uint8Array(length);
    let filled: number = 0;
    while (filled < length) {
      checkCancelled(this.options);
      const buffer: ArrayBuffer = new ArrayBuffer(length - filled);
      const count: number = fileIo.readSync(this.file.fd, buffer,
        { offset: position + filled, length: length - filled });
      if (count <= 0 || count > length - filled) {
        throw new SingleFileMovingPhotoError('shortRead');
      }
      out.set(new Uint8Array(buffer, 0, count), filled);
      filled += count;
    }
    return out;
  }
}

class FileSlice implements SingleFileByteReader {
  readonly length: number;
  private readonly reader: FileReader;
  private readonly start: number;
  constructor(reader: FileReader, start: number, length: number) {
    this.reader = reader;
    this.start = start;
    this.length = length;
  }
  readAt(position: number, length: number): Uint8Array {
    if (position < 0 || length < 0 || position + length > this.length) {
      throw new SingleFileMovingPhotoError('range');
    }
    return this.reader.readAt(this.start + position, length);
  }
}

function openInput(ctx: common.Context, path: string, limit: number,
  options: SingleFileMovingPhotoOptions): FileReader {
  if (!ownedPath(ctx, path)) {
    throw new SingleFileMovingPhotoError('sourcePath');
  }
  const before: fileIo.Stat = fileIo.lstatSync(path);
  if (!before.isFile() || !Number.isSafeInteger(before.size) || before.size < 1 || before.size > limit) {
    throw new SingleFileMovingPhotoError('size');
  }
  const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
  try {
    const opened: fileIo.Stat = fileIo.statSync(file.fd);
    if (!opened.isFile() || opened.size !== before.size || opened.ino !== before.ino) {
      throw new SingleFileMovingPhotoError('sourceChanged');
    }
    return new FileReader(file, opened, options);
  } catch (error) {
    fileIo.closeSync(file);
    throw new SingleFileMovingPhotoError(
      error instanceof SingleFileMovingPhotoError ? (error as SingleFileMovingPhotoError).code : 'io');
  }
}

function resultFailure(code: string): SingleFileMovingPhotoResult {
  let message: string = '单文件 JPG 导出失败';
  if (code === 'cancelled') message = '单文件 JPG 导出已取消';
  else if (code === 'busy') message = '另一个单文件 JPG 导出正在进行';
  else if (code === 'space') message = '存储空间不足';
  else if (code === 'cacheFull') message = '单文件 JPG 临时缓存已满，请先保存或清理已有结果';
  else if (code === 'size') message = '源文件超过 JPEG 16 MiB / MP4 64 MiB 安全范围';
  else if (code === 'sourcePath') message = '只允许应用自产的私有 JPEG 和 MP4';
  else if (code === 'jpeg' || code === 'jpegTrailing') message = 'JPEG 容器不完整或已含尾部数据';
  else if (code === 'mp4') message = 'MP4 容器结构无法确认';
  else if (code === 'sourceChanged' || code === 'shortRead') message = '源文件读取期间发生变化';
  return {
    ok: false, path: '', bytes: 0, imageBytes: 0, videoBytes: 0, width: 0, height: 0,
    profile: 'openharmony-live-photo-v3', coverFrameIndex: 0,
    containerValidated: false, codecValidated: false, code, message,
  };
}

function cacheRoot(ctx: common.Context): string {
  return `${ctx.cacheDir}/${CACHE_ROOT}`;
}

function outputTaskPath(ctx: common.Context, path: string): string {
  const prefix: string = `${cacheRoot(ctx)}/`;
  if (path.indexOf(prefix) !== 0 || !/^single_\d+_\d+\/single-file\.jpg$/.test(path.substring(prefix.length))) {
    return '';
  }
  return path.substring(0, path.lastIndexOf('/'));
}

/** 只删除本服务的唯一输出；不会递归删除含未知文件的目录。 */
export function removeSingleFileMovingPhoto(path: string, context?: common.Context): void {
  const ctx: common.Context = context ?? getAppContext();
  const task: string = outputTaskPath(ctx, path);
  if (task.length === 0 || !ownedPath(ctx, task)) return;
  try {
    const names: string[] = fileIo.listFileSync(task);
    if (names.some((name: string): boolean => name !== 'single-file.jpg')) return;
    if (occupied(path)) {
      if (!ownedPath(ctx, path) || !fileIo.lstatSync(path).isFile()) return;
      fileIo.unlinkSync(path);
    }
    fileIo.rmdirSync(task);
  } catch (_error) {
    // 已清理或 I/O 失败不会扩大删除范围。
  }
}

function prepareCache(ctx: common.Context, incomingBytes: number): string {
  const root: string = cacheRoot(ctx);
  if (!occupied(root)) fileIo.mkdirSync(root);
  if (!ownedPath(ctx, root) || !fileIo.lstatSync(root).isDirectory()) {
    throw new SingleFileMovingPhotoError('sourcePath');
  }
  const names: string[] = fileIo.listFileSync(root);
  if (names.length > CACHE_MAX_TASKS) throw new SingleFileMovingPhotoError('cacheFull');
  let bytes: number = 0;
  let tasks: number = 0;
  for (let i: number = 0; i < names.length; i++) {
    if (!/^single_\d+_\d+$/.test(names[i])) throw new SingleFileMovingPhotoError('cacheFull');
    const path: string = `${root}/${names[i]}/single-file.jpg`;
    const task: string = `${root}/${names[i]}`;
    if (!ownedPath(ctx, task)) throw new SingleFileMovingPhotoError('cacheFull');
    if (Date.now() - fileIo.lstatSync(task).mtime * 1000 > STALE_MS) {
      removeSingleFileMovingPhoto(path, ctx);
      if (!occupied(task)) continue;
    }
    tasks++;
    if (!ownedPath(ctx, path) || !fileIo.lstatSync(path).isFile()) {
      throw new SingleFileMovingPhotoError('cacheFull');
    }
    bytes += fileIo.statSync(path).size;
  }
  if (tasks >= CACHE_MAX_TASKS || bytes + incomingBytes > CACHE_LIMIT_BYTES) {
    throw new SingleFileMovingPhotoError('cacheFull');
  }
  const free: number = getDeviceFreeBytes(ctx);
  if (free >= 0 && !hasDeviceSpace(free, incomingBytes, FREE_SPACE_RESERVE)) {
    throw new SingleFileMovingPhotoError('space');
  }
  for (let i: number = 0; i < CACHE_MAX_TASKS; i++) {
    sequence = (sequence + 1) % 1000000;
    const task: string = `${root}/single_${Date.now()}_${sequence}`;
    if (occupied(task)) continue;
    fileIo.mkdirSync(task);
    return `${task}/single-file.jpg`;
  }
  throw new SingleFileMovingPhotoError('cacheFull');
}

async function writeExact(file: fileIo.File, position: number, bytes: Uint8Array,
  options: SingleFileMovingPhotoOptions): Promise<void> {
  let written: number = 0;
  while (written < bytes.length) {
    checkCancelled(options);
    const buffer: ArrayBuffer = bytes.slice(written).buffer as ArrayBuffer;
    const count: number = await fileIo.write(file.fd, buffer,
      { offset: position + written, length: bytes.length - written });
    if (count <= 0 || count > bytes.length - written) throw new SingleFileMovingPhotoError('shortWrite');
    written += count;
  }
}

async function copyExact(reader: FileReader, target: fileIo.File, targetStart: number,
  totalBytes: number, options: SingleFileMovingPhotoOptions): Promise<void> {
  let position: number = 0;
  while (position < reader.length) {
    reader.stable();
    const want: number = Math.min(SINGLE_FILE_CHUNK_BYTES, reader.length - position);
    const out: Uint8Array = new Uint8Array(want);
    let filled: number = 0;
    while (filled < want) {
      checkCancelled(options);
      const buffer: ArrayBuffer = new ArrayBuffer(want - filled);
      const count: number = await fileIo.read(reader.file.fd, buffer,
        { offset: position + filled, length: want - filled });
      if (count <= 0 || count > want - filled) throw new SingleFileMovingPhotoError('shortRead');
      out.set(new Uint8Array(buffer, 0, count), filled);
      filled += count;
    }
    await writeExact(target, targetStart + position, out, options);
    position += want;
    if (options.progress !== undefined) options.progress(Math.min(99, Math.floor((targetStart + position) * 100 / totalBytes)));
  }
  reader.stable();
}

/**
 * imagePath 必须是 videoPath 第 0 帧自产 JPEG。只支持 cover0 原字节封装，
 * 返回成功表示有界容器写出并复读通过，codecValidated 始终 false。
 */
export async function exportSingleFileMovingPhoto(imagePath: string, videoPath: string,
  options: SingleFileMovingPhotoOptions = {}, context?: common.Context): Promise<SingleFileMovingPhotoResult> {
  const ctx: common.Context = context ?? getAppContext();
  if (buildRunning) return resultFailure('busy');
  buildRunning = true;
  let image: FileReader | null = null;
  let video: FileReader | null = null;
  let output: fileIo.File | null = null;
  let verification: FileReader | null = null;
  let path: string = '';
  let outputCreated: boolean = false;
  let succeeded: boolean = false;
  try {
    checkCancelled(options);
    image = openInput(ctx, imagePath, SINGLE_FILE_IMAGE_LIMIT, options);
    video = openInput(ctx, videoPath, SINGLE_FILE_VIDEO_LIMIT, options);
    const info: SingleFileContainerInfo = validateSingleFileMovingPhotoInputs(image, video);
    const trailer: Uint8Array = openHarmonyMovingPhotoTrailer(info.videoBytes);
    path = prepareCache(ctx, info.totalBytes);
    checkCancelled(options);
    if (occupied(path)) throw new SingleFileMovingPhotoError('targetExists');
    output = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
    outputCreated = true;
    await copyExact(image, output, 0, info.totalBytes, options);
    await copyExact(video, output, info.imageBytes, info.totalBytes, options);
    await writeExact(output, info.imageBytes + info.videoBytes, trailer, options);
    image.stable();
    video.stable();
    fileIo.fsyncSync(output.fd);
    fileIo.closeSync(output);
    output = null;
    verification = openInput(ctx, path, SINGLE_FILE_IMAGE_LIMIT + SINGLE_FILE_VIDEO_LIMIT + SINGLE_FILE_TRAILER_BYTES, options);
    if (verification.length !== info.totalBytes) throw new SingleFileMovingPhotoError('outputVerify');
    validateSingleFileMovingPhotoInputs(new FileSlice(verification, 0, info.imageBytes),
      new FileSlice(verification, info.imageBytes, info.videoBytes));
    const writtenTrailer: Uint8Array = verification.readAt(info.imageBytes + info.videoBytes, trailer.length);
    for (let i: number = 0; i < trailer.length; i++) {
      if (writtenTrailer[i] !== trailer[i]) throw new SingleFileMovingPhotoError('outputVerify');
    }
    checkCancelled(options);
    if (options.progress !== undefined) options.progress(100);
    succeeded = true;
    return {
      ok: true, path, bytes: info.totalBytes, imageBytes: info.imageBytes, videoBytes: info.videoBytes,
      width: info.width, height: info.height, profile: 'openharmony-live-photo-v3', coverFrameIndex: 0,
      containerValidated: true, codecValidated: false, code: '',
      message: '单文件 JPG 已生成；容器检查通过，图库和系统播放需独立验证',
    };
  } catch (error) {
    return resultFailure(error instanceof SingleFileMovingPhotoError ? (error as SingleFileMovingPhotoError).code : 'io');
  } finally {
    const files: (fileIo.File | null)[] = [output, image === null ? null : image.file,
      video === null ? null : video.file, verification === null ? null : verification.file];
    for (let i: number = 0; i < files.length; i++) {
      const file: fileIo.File | null = files[i];
      if (file !== null) {
        try { fileIo.closeSync(file); } catch (_error) { /* cleanup */ }
      }
    }
    if (!succeeded && path.length > 0) {
      if (outputCreated) {
        removeSingleFileMovingPhoto(path, ctx);
      } else {
        // 尚未创建输出时只清理空目录，不能删除并发出现的已有文件。
        const task: string = outputTaskPath(ctx, path);
        try {
          if (ownedPath(ctx, task) && fileIo.listFileSync(task).length === 0) fileIo.rmdirSync(task);
        } catch (_error) { /* cleanup */ }
      }
    }
    buildRunning = false;
  }
}
