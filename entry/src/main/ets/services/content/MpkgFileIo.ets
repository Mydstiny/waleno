/**
 * MpkgFileIo.ets — MPKG 的 @ohos.file.fs 平台适配层（薄封装）
 *
 * 所有平台文件调用集中在这里；索引校验、范围、哈希、物化、清单解析的逻辑都在纯模块中（可在 Node 测试）。
 *
 * fileIo 语义要点（OpenHarmony @ohos.file.fs 文档）：ReadOptions/WriteOptions 的 offset 是**文件位置**，
 * 不是缓冲区偏移；数据总是从 ArrayBuffer 起点取/放。本文件每次读写都显式传 offset，从不做游标式读写，
 * 因此 fd 的文件指针始终为 0，多个范围读者共享同一 fd 时互不移动位置（R19）。
 *
 * 引用固定：MpkgPackageHandle 记录活跃范围读者；有读者未关闭时 close() 只登记请求，最后一个读者关闭时
 * 才真正关闭 fd。isMpkgPackagePinned(path) 供缓存清理在删除包之前检查（第08节“固定底层bundle引用”）。
 *
 * ArkTS strict mode: 禁止 any
 */
import { fileIo } from '@kit.CoreFileKit';
import { ByteSource, ContainerError, VirtualFileRange, containerErrorCode } from './ContainerIo';
import { ContentDigestFactory, DIGEST_CHUNK_BYTES, hashMpkgEntry } from './ContentDigest';
import { CryptoFrameworkSha256Factory } from './ContentDigestPlatform';
import {
  MaterializeOptions,
  MaterializeResult,
  StagingFileSystem,
  StagingWriter,
  materializeMpkgEntry,
} from './EntryMaterializer';
import { MpkgEntry, MpkgReader, looksLikeMpkg } from './MpkgReader';
import { MpkgProjectInfo, MpkgProjectOptions, mpkgOpenErrorCode, readMpkgProject } from './MpkgProject';

/** 小读取（目录表字段）走缓存窗口，减少系统调用。 */
const SMALL_READ_BYTES: number = 4096;
const READ_WINDOW_BYTES: number = 64 * 1024;

/** 包路径 → 活跃句柄/读者计数。仅本进程内有效。 */
const pinnedPackages: Map<string, number> = new Map<string, number>();

function pinPackage(path: string): void {
  const count: number | undefined = pinnedPackages.get(path);
  pinnedPackages.set(path, count === undefined ? 1 : count + 1);
}

function unpinPackage(path: string): void {
  const count: number | undefined = pinnedPackages.get(path);
  if (count === undefined || count <= 1) {
    pinnedPackages.delete(path);
  } else {
    pinnedPackages.set(path, count - 1);
  }
}

/** 包是否仍被打开的句柄或范围读者引用；清理器删除包前必须检查。 */
export function isMpkgPackagePinned(path: string): boolean {
  return pinnedPackages.has(path);
}

/** 基于只读 fd 的定位读取字节源。返回的字节均为独立缓冲。 */
export class FileByteSource implements ByteSource {
  readonly length: number;
  private readonly file: fileIo.File;
  private closed: boolean = false;
  private windowStart: number = -1;
  private windowBytes: Uint8Array = new Uint8Array(0);

  constructor(file: fileIo.File, length: number) {
    this.file = file;
    this.length = length;
  }

  /** 以只读方式打开普通文件；长度取打开时的 stat。 */
  static openReadOnly(path: string): FileByteSource {
    const stat: fileIo.Stat = fileIo.statSync(path);
    if (!stat.isFile()) {
      throw new ContainerError('notAFile');
    }
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    return new FileByteSource(file, stat.size);
  }

  readAt(position: number, length: number): Uint8Array {
    if (this.closed) {
      throw new ContainerError('sourceClosed');
    }
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
      position + length > this.length) {
      throw new ContainerError('outOfBounds');
    }
    if (length === 0) {
      return new Uint8Array(0);
    }
    if (length <= SMALL_READ_BYTES) {
      if (this.windowStart < 0 || position < this.windowStart ||
        position + length > this.windowStart + this.windowBytes.length) {
        const windowLength: number = Math.min(READ_WINDOW_BYTES, this.length - position);
        this.windowBytes = this.readExact(position, windowLength);
        this.windowStart = position;
      }
      const relative: number = position - this.windowStart;
      // 复制出所需字节：窗口里还有相邻数据，不能把窗口视图交出去。
      return this.windowBytes.slice(relative, relative + length);
    }
    return this.readExact(position, length);
  }

  /** 精确读取；短读时继续读，读到 0 字节（文件被截断）则失败。 */
  private readExact(position: number, length: number): Uint8Array {
    const out: Uint8Array = new Uint8Array(length);
    let filled: number = 0;
    while (filled < length) {
      const want: number = length - filled;
      const buffer: ArrayBuffer = filled === 0 ? out.buffer as ArrayBuffer : new ArrayBuffer(want);
      const count: number = fileIo.readSync(this.file.fd, buffer, { offset: position + filled, length: want });
      if (count <= 0 || count > want) {
        throw new ContainerError('shortRead');
      }
      if (filled > 0) {
        out.set(new Uint8Array(buffer, 0, count), filled);
      }
      filled += count;
    }
    return out;
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.windowBytes = new Uint8Array(0);
    fileIo.closeSync(this.file);
  }
}

/** 打开的 MPKG：持有 fd 与已校验索引，按需创建独立范围读者。 */
export class MpkgPackageHandle {
  readonly path: string;
  readonly reader: MpkgReader;
  private readonly source: FileByteSource;
  private activeRanges: number = 0;
  private closeRequested: boolean = false;
  private released: boolean = false;

  private constructor(path: string, source: FileByteSource, reader: MpkgReader) {
    this.path = path;
    this.source = source;
    this.reader = reader;
    pinPackage(path);
  }

  /** 打开并校验 .mpkg；容器无效时抛出 ContainerError（code 同 openMpkgIndex）。 */
  static open(path: string): MpkgPackageHandle {
    const source: FileByteSource = FileByteSource.openReadOnly(path);
    try {
      const reader: MpkgReader = new MpkgReader(source);
      return new MpkgPackageHandle(path, source, reader);
    } catch (error) {
      source.close();
      throw error as Error;
    }
  }

  get activeRangeCount(): number {
    return this.activeRanges;
  }

  /** 为条目创建独立读者（精确名或清单路径折叠匹配）。读者关闭前包保持固定。 */
  openRange(name: string): VirtualFileRange {
    if (this.closeRequested) {
      throw new ContainerError('packageClosed');
    }
    const entry: MpkgEntry | null = this.reader.resolveEntry(name);
    if (entry === null) {
      throw new ContainerError('entryNotFound');
    }
    this.activeRanges++;
    try {
      return this.reader.openEntryRange(entry, (): void => {
        this.releaseRange();
      });
    } catch (error) {
      this.activeRanges--;
      throw error as Error;
    }
  }

  private releaseRange(): void {
    if (this.activeRanges > 0) {
      this.activeRanges--;
    }
    if (this.closeRequested && this.activeRanges === 0) {
      this.releaseNow();
    }
  }

  private releaseNow(): void {
    if (this.released) {
      return;
    }
    this.released = true;
    try {
      this.source.close();
    } finally {
      unpinPackage(this.path);
    }
  }

  /** 请求关闭；仍有活跃读者时延后到最后一个读者关闭。 */
  close(): void {
    this.closeRequested = true;
    if (this.activeRanges === 0) {
      this.releaseNow();
    }
  }
}

/** fileIo 暂存写入器：显式传文件位置，处理短写由 EntryMaterializer 负责。 */
export class FileStagingWriter implements StagingWriter {
  private readonly file: fileIo.File;
  private position: number = 0;
  private closed: boolean = false;

  constructor(file: fileIo.File) {
    this.file = file;
  }

  write(bytes: Uint8Array): number {
    if (bytes.length === 0) {
      return 0;
    }
    // writeSync 总是从 ArrayBuffer 起点取数据；子视图先复制成独立缓冲。
    const whole: boolean = bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength;
    const buffer: ArrayBuffer = whole ? bytes.buffer as ArrayBuffer : bytes.slice().buffer as ArrayBuffer;
    const count: number = fileIo.writeSync(this.file.fd, buffer, { offset: this.position, length: bytes.length });
    if (count > 0) {
      this.position += count;
    }
    return count;
  }

  sync(): void {
    fileIo.fsyncSync(this.file.fd);
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    fileIo.closeSync(this.file);
  }
}

/**
 * 路径上是否已有任何目录项（含悬空符号链接）。用 lstat 而不是 access：access 会跟随链接，
 * 悬空链接会被误判为“不存在”。
 */
function pathOccupied(path: string): boolean {
  try {
    fileIo.lstatSync(path);
    return true;
  } catch (_error) {
    return false;
  }
}

/** fileIo 暂存目录操作。createNew 拒绝已存在的路径与符号链接（NOFOLLOW 兜底）。 */
export class FileIoStagingFileSystem implements StagingFileSystem {
  exists(path: string): boolean {
    return pathOccupied(path);
  }

  createNew(path: string): StagingWriter {
    if (pathOccupied(path)) {
      throw new ContainerError('targetExists');
    }
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
    return new FileStagingWriter(file);
  }

  rename(fromPath: string, toPath: string): void {
    fileIo.renameSync(fromPath, toPath);
  }

  remove(path: string): void {
    fileIo.unlinkSync(path);
  }
}

/** 只看文件头判断是否为 .mpkg；打不开或太短返回 false。不代表容器有效。 */
export function isMpkgFile(path: string): boolean {
  let source: FileByteSource | null = null;
  try {
    source = FileByteSource.openReadOnly(path);
    return looksLikeMpkg(source);
  } catch (_error) {
    return false;
  } finally {
    if (source !== null) {
      source.close();
    }
  }
}

/** 打开并校验 .mpkg；调用方用完必须 close()。 */
export function openMpkgFile(path: string): MpkgPackageHandle {
  return MpkgPackageHandle.open(path);
}

/**
 * 读取包内 project.json 并解析入口。容器打不开或无效时 status=invalidContainer，reason 为容器错误码。
 * 供 LocalWallpaperStore 识别 .mpkg 的入口、标题与预览。
 */
export function readMpkgProjectFile(packagePath: string, options: MpkgProjectOptions | null = null): MpkgProjectInfo {
  let handle: MpkgPackageHandle | null = null;
  try {
    handle = MpkgPackageHandle.open(packagePath);
    return readMpkgProject(handle.reader, options);
  } catch (error) {
    const info: MpkgProjectInfo = new MpkgProjectInfo();
    info.status = 'invalidContainer';
    info.reason = mpkgOpenErrorCode(error as Error);
    return info;
  } finally {
    if (handle !== null) {
      handle.close();
    }
  }
}

/** 流式计算包内条目的 SHA-256（默认 cryptoFramework）。失败抛出 ContainerError。 */
export function hashMpkgEntryFile(packagePath: string, entryName: string,
  factory: ContentDigestFactory | null = null): string {
  const digestFactory: ContentDigestFactory = factory !== null ? factory : new CryptoFrameworkSha256Factory();
  const handle: MpkgPackageHandle = MpkgPackageHandle.open(packagePath);
  try {
    return hashMpkgEntry(handle.reader, entryName, digestFactory.create(), DIGEST_CHUNK_BYTES);
  } finally {
    handle.close();
  }
}

/**
 * 把包内条目物化到 stagingPath（调用方给定、位于本应用暂存目录的新文件路径）。
 * 原包只读打开；目标已存在、路径与原包相同、容器无效时都不写任何文件。不抛异常。
 */
export function materializeMpkgEntryToFile(packagePath: string, entryName: string, stagingPath: string,
  options: MaterializeOptions | null = null): MaterializeResult {
  const opts: MaterializeOptions = options !== null ? options : new MaterializeOptions();
  if (stagingPath === packagePath) {
    const same: MaterializeResult = new MaterializeResult();
    same.code = 'invalidTarget';
    same.targetPath = stagingPath;
    return same;
  }
  let handle: MpkgPackageHandle | null = null;
  try {
    handle = MpkgPackageHandle.open(packagePath);
    return materializeMpkgEntry(handle.reader, entryName, stagingPath, new FileIoStagingFileSystem(), opts);
  } catch (error) {
    const failed: MaterializeResult = new MaterializeResult();
    failed.code = containerErrorCode(error as Error, 'openFailed');
    failed.targetPath = stagingPath;
    return failed;
  } finally {
    if (handle !== null) {
      handle.close();
    }
  }
}
