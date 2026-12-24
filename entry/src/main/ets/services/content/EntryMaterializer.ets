/**
 * EntryMaterializer.ets — 受控物化：把已校验的条目范围复制到调用方给定的暂存文件（纯逻辑）
 *
 * 用途：MediaSaveService 保存包内视频、播放器不支持范围读取时的回退（第08节）。只复制所选条目的
 * 字节，不复制整个 MPKG，也不把 MPKG 改名为媒体文件；原包只读打开，任何情况下都不被修改。
 *
 * 流程：校验大小上限 → 目标已存在则拒绝（不覆盖别人的文件）→ 在目标旁新建本次专属的 .part 临时文件 →
 * 分块定位读取并写入（处理短写、取消）→ 字节数精确核对 → sync/close → 原子 rename 到目标。
 * 任一步失败：关闭句柄并只删除本次创建的临时文件，返回带错误码的结果，不抛异常。
 *
 * 平台 IO 通过 StagingFileSystem/StagingWriter 注入（设备实现见 MpkgFileIo.ets），本文件可在 Node 中测试。
 *
 * ArkTS strict mode: 禁止 any
 */
import { ContainerError, VirtualFileRange, containerErrorCode } from './ContainerIo';
import { ContentDigest, bytesToHex } from './ContentDigest';
import { MpkgEntry, MpkgReader } from './MpkgReader';

/** 暂存文件写入器。 */
export interface StagingWriter {
  /** 从 bytes 起点写入，返回实际写入的字节数；可能少于 bytes.length（短写），≤0 表示本次没有写入。 */
  write(bytes: Uint8Array): number;
  /** 把已写数据刷到存储。 */
  sync(): void;
  close(): void;
}

/** 暂存目录操作。 */
export interface StagingFileSystem {
  exists(path: string): boolean;
  /** 新建文件用于写入；文件已存在时必须失败，不能截断已有文件。 */
  createNew(path: string): StagingWriter;
  rename(fromPath: string, toPath: string): void;
  remove(path: string): void;
}

/** 物化选项；用 new MaterializeOptions() 创建后按需修改字段。 */
export class MaterializeOptions {
  /** 每次读写的块大小（字节）。 */
  chunkBytes: number = 1024 * 1024;
  /** 允许物化的最大条目字节数；默认不设人为上限，调用方可显式传入上限。 */
  maxBytes: number = Number.MAX_SAFE_INTEGER;
  /** 可选：边写边计算摘要（如 SHA-256），成功时结果带十六进制摘要。 */
  digest: ContentDigest | null = null;
  /** 可选：每块之前检查，返回 true 时取消并清理临时文件。 */
  isCancelled: (() => boolean) | null = null;
  /** 可选：进度回调（已写字节，总字节）。 */
  onProgress: ((written: number, total: number) => void) | null = null;
  /** 连续零字节写入的容忍次数，超过视为短写失败。 */
  maxZeroWrites: number = 3;
}

/** 物化结果。ok=false 时 code 为错误码，targetPath 不存在由本次创建的文件。 */
export class MaterializeResult {
  ok: boolean = false;
  /** 成功为空串；失败为 entryNotFound、entryTooLarge、invalidTarget、targetExists、tempUnavailable、
   * cancelled、shortRead、shortWrite、writeFailed、sizeMismatch、ioError 等。 */
  code: string = '';
  targetPath: string = '';
  bytesWritten: number = 0;
  /** 提供 digest 时的十六进制摘要；否则为空串。 */
  digestHex: string = '';
}

const TEMP_SUFFIX: string = '.part';
const TEMP_ATTEMPTS: number = 16;

function failure(code: string, targetPath: string): MaterializeResult {
  const result: MaterializeResult = new MaterializeResult();
  result.ok = false;
  result.code = code;
  result.targetPath = targetPath;
  return result;
}

function isUsableTargetPath(path: string): boolean {
  if (path.length === 0 || path.endsWith('/') || path.indexOf('\u0000') >= 0) {
    return false;
  }
  const parts: string[] = path.split('/');
  for (let i: number = 0; i < parts.length; i++) {
    if (parts[i] === '..') {
      return false;
    }
  }
  return true;
}

/** 选择一个当前不存在的临时文件名；全部占用时返回空串。 */
function pickTempPath(fs: StagingFileSystem, targetPath: string): string {
  for (let i: number = 0; i < TEMP_ATTEMPTS; i++) {
    const candidate: string = i === 0 ? `${targetPath}${TEMP_SUFFIX}` : `${targetPath}${TEMP_SUFFIX}${i}`;
    if (!fs.exists(candidate)) {
      return candidate;
    }
  }
  return '';
}

/** 把 bytes 全部写入，处理短写；连续零写入超过上限、返回值越界时失败。 */
function writeFully(writer: StagingWriter, bytes: Uint8Array, maxZeroWrites: number): void {
  let rest: Uint8Array = bytes;
  let zeroWrites: number = 0;
  while (rest.length > 0) {
    const count: number = writer.write(rest);
    if (!Number.isSafeInteger(count) || count > rest.length) {
      throw new ContainerError('writeFailed');
    }
    if (count <= 0) {
      zeroWrites++;
      if (zeroWrites > maxZeroWrites) {
        throw new ContainerError('shortWrite');
      }
      continue;
    }
    zeroWrites = 0;
    rest = rest.subarray(count);
  }
}

/** 把一个范围读者的全部字节物化到 targetPath。 */
export function materializeRange(range: VirtualFileRange, targetPath: string, fs: StagingFileSystem,
  options: MaterializeOptions): MaterializeResult {
  if (!isUsableTargetPath(targetPath)) {
    return failure('invalidTarget', targetPath);
  }
  if (!Number.isSafeInteger(options.chunkBytes) || options.chunkBytes < 1 ||
    !Number.isSafeInteger(options.maxBytes) || options.maxBytes < 0) {
    return failure('invalidOptions', targetPath);
  }
  const total: number = range.length;
  if (total > options.maxBytes) {
    return failure('entryTooLarge', targetPath);
  }
  if (fs.exists(targetPath)) {
    return failure('targetExists', targetPath);
  }
  const tempPath: string = pickTempPath(fs, targetPath);
  if (tempPath.length === 0) {
    return failure('tempUnavailable', targetPath);
  }

  let writer: StagingWriter | null = null;
  let tempCreated: boolean = false;
  let position: number = 0;
  let digestHex: string = '';
  try {
    const opened: StagingWriter = fs.createNew(tempPath);
    writer = opened;
    tempCreated = true;
    while (position < total) {
      const cancelled: (() => boolean) | null = options.isCancelled;
      if (cancelled !== null && cancelled()) {
        throw new ContainerError('cancelled');
      }
      const chunk: Uint8Array = range.readAt(position, Math.min(options.chunkBytes, total - position));
      if (chunk.length === 0) {
        throw new ContainerError('shortRead');
      }
      writeFully(opened, chunk, options.maxZeroWrites);
      if (options.digest !== null) {
        options.digest.update(chunk);
      }
      position += chunk.length;
      const progress: ((written: number, total: number) => void) | null = options.onProgress;
      if (progress !== null) {
        progress(position, total);
      }
    }
    if (position !== total) {
      throw new ContainerError('sizeMismatch');
    }
    opened.sync();
    writer = null;
    opened.close();
    // 写入期间目标可能被别的流程创建；仍然不覆盖。
    if (fs.exists(targetPath)) {
      throw new ContainerError('targetExists');
    }
    // 摘要收尾放在重命名之前，摘要异常时可清理临时文件而不暴露不完整目标。
    digestHex = options.digest !== null ? bytesToHex(options.digest.digest()) : '';
    fs.rename(tempPath, targetPath);
    tempCreated = false;
  } catch (error) {
    const code: string = containerErrorCode(error as Error, 'ioError');
    if (writer !== null) {
      try {
        writer.close();
      } catch (_closeError) {
        // 关闭失败不覆盖主错误。
      }
    }
    if (tempCreated) {
      try {
        fs.remove(tempPath);
      } catch (_removeError) {
        // 删除失败时临时文件留在调用方暂存目录内，由其清理策略处理。
      }
    }
    const failed: MaterializeResult = failure(code, targetPath);
    failed.bytesWritten = position;
    return failed;
  }

  const result: MaterializeResult = new MaterializeResult();
  result.ok = true;
  result.code = '';
  result.targetPath = targetPath;
  result.bytesWritten = position;
  result.digestHex = digestHex;
  return result;
}

/**
 * 把 MPKG 内一个条目物化到 targetPath。entryName 按精确名称或清单路径（大小写折叠）解析；
 * 范围来自已校验的索引（dataStart + dataOffset），不接受外部给出的偏移。
 */
export function materializeMpkgEntry(reader: MpkgReader, entryName: string, targetPath: string,
  fs: StagingFileSystem, options: MaterializeOptions): MaterializeResult {
  const entry: MpkgEntry | null = reader.resolveEntry(entryName);
  if (entry === null) {
    return failure('entryNotFound', targetPath);
  }
  const range: VirtualFileRange = reader.openEntryRange(entry, null);
  try {
    return materializeRange(range, targetPath, fs, options);
  } finally {
    range.close();
  }
}
