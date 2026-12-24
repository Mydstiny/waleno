/**
 * ContainerIo.ets — 只读字节源与虚拟文件范围（纯函数，无平台依赖）
 *
 * ByteSource 是定位读取接口：每次读取都带明确的 position，不依赖共享文件游标。
 * VirtualFileRange 把一段字节源包装成独立读者：每个读者有自己的逻辑位置，
 * 播放器、图片和脚本互不移动同一个底层游标（对应规范 R18/R19）。
 *
 * 平台侧实现见 MpkgFileIo.ets（fileIo.readSync 显式传文件位置）；测试侧用内存数组实现。
 *
 * ArkTS strict mode: 禁止 any
 */

export interface ByteSource {
  /** 字节源总长度（字节）。 */
  readonly length: number;
  /**
   * 从 position 开始读取 length 字节，返回实际读到的字节。
   * 调用方必须先检查范围；读取失败时抛出异常，不返回残缺结果冒充成功。
   */
  readAt(position: number, length: number): Uint8Array;
}

/** 内存字节源：用于测试与已经完整读入内存的小对象。 */
export class ArrayByteSource implements ByteSource {
  readonly length: number;
  private readonly bytes: Uint8Array;

  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
    this.length = bytes.length;
  }

  readAt(position: number, length: number): Uint8Array {
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0) {
      throw new ContainerError('invalidRange');
    }
    if (position + length > this.bytes.length) {
      throw new ContainerError('outOfBounds');
    }
    return this.bytes.subarray(position, position + length);
  }
}

/** 范围读取的错误分类，用于诊断而不是拼接文案。 */
export class ContainerError extends Error {
  readonly code: string;

  constructor(code: string) {
    super(code);
    this.code = code;
  }
}

/** 从任意异常中取出容器错误码；非容器错误返回 fallback。 */
export function containerErrorCode(error: Error, fallback: string): string {
  if (error instanceof ContainerError) {
    return error.code;
  }
  return fallback;
}

/**
 * 返回不与其它数据共享底层缓冲的字节。内存字节源返回的是整个包的子视图，
 * 调用方可通过 .buffer 看到相邻条目；交给范围读者的使用方之前必须隔离（R18）。
 */
export function isolateBytes(bytes: Uint8Array): Uint8Array {
  if (bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength) {
    return bytes;
  }
  return bytes.slice();
}

/**
 * 指向底层字节源某一段 [start, start + length) 的独立读者。
 * 读取只能落在范围之内：跨越末尾的读取被裁剪，从末尾或之后开始的读取返回空（EOF）；
 * seek 只接受 [0, length]。返回的字节不共享底层缓冲，不能借此看到相邻条目。
 * close 之后任何读取都失败；onClose 只调用一次，平台层用它释放对底层包的引用。
 */
export class VirtualFileRange {
  private readonly source: ByteSource;
  private readonly start: number;
  private readonly rangeLength: number;
  private readonly onClose: (() => void) | null;
  private cursor: number = 0;
  private closed: boolean = false;

  constructor(source: ByteSource, start: number, length: number, onClose: (() => void) | null = null) {
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(length) || start < 0 || length < 0) {
      throw new ContainerError('invalidRange');
    }
    if (start + length > source.length) {
      throw new ContainerError('outOfBounds');
    }
    this.source = source;
    this.start = start;
    this.rangeLength = length;
    this.onClose = onClose;
  }

  get length(): number {
    return this.rangeLength;
  }

  get position(): number {
    return this.cursor;
  }

  get remaining(): number {
    return this.rangeLength - this.cursor;
  }

  get isClosed(): boolean {
    return this.closed;
  }

  /** 底层字节源中的绝对起点，供 FD+offset+length 类后端使用；不是可信任的外部输入。 */
  get absoluteStart(): number {
    return this.start;
  }

  private ensureOpen(): void {
    if (this.closed) {
      throw new ContainerError('rangeClosed');
    }
  }

  /** 绝对定位到范围内的 position（0 ≤ position ≤ length）。 */
  seek(position: number): void {
    this.ensureOpen();
    if (!Number.isSafeInteger(position) || position < 0 || position > this.rangeLength) {
      throw new ContainerError('seekOutOfRange');
    }
    this.cursor = position;
  }

  /** 从指定相对位置读取，不改变本读者的游标。 */
  readAt(relative: number, maxLength: number): Uint8Array {
    this.ensureOpen();
    if (!Number.isSafeInteger(relative) || !Number.isSafeInteger(maxLength) || relative < 0 || maxLength < 0) {
      throw new ContainerError('invalidRange');
    }
    if (relative >= this.rangeLength || maxLength === 0) {
      return new Uint8Array(0);
    }
    const count: number = Math.min(maxLength, this.rangeLength - relative);
    const bytes: Uint8Array = this.source.readAt(this.start + relative, count);
    if (bytes.length > count) {
      // 字节源违反契约多给了数据：只保留范围内部分。
      return bytes.slice(0, count);
    }
    return isolateBytes(bytes);
  }

  /** 从当前游标读取并推进游标。 */
  read(maxLength: number): Uint8Array {
    const bytes: Uint8Array = this.readAt(this.cursor, maxLength);
    this.cursor += bytes.length;
    return bytes;
  }

  /** 精确读取 [relative, relative + length)；范围不足时失败，不返回被裁剪的字节。 */
  readExactAt(relative: number, length: number): Uint8Array {
    if (!Number.isSafeInteger(relative) || !Number.isSafeInteger(length) || relative < 0 || length < 0 ||
      relative + length > this.rangeLength) {
      throw new ContainerError('outOfBounds');
    }
    const out: Uint8Array = new Uint8Array(length);
    let filled: number = 0;
    while (filled < length) {
      const bytes: Uint8Array = this.readAt(relative + filled, length - filled);
      if (bytes.length === 0) {
        throw new ContainerError('shortRead');
      }
      out.set(bytes, filled);
      filled += bytes.length;
    }
    return out;
  }

  /** 关闭读者；重复关闭无副作用。 */
  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    if (this.onClose !== null) {
      this.onClose();
    }
  }
}

/**
 * 把范围读者适配为字节源（例如 MPKG 内的一张纹理）。读取越界时直接失败，
 * 不返回被裁剪的字节冒充完整读取，供 TexReader 这类定位读取解析器使用。
 * ArkTS 不允许用对象字面量初始化带方法的接口，因此用具名类实现。
 */
export class RangeByteSource implements ByteSource {
  readonly length: number;
  private readonly range: VirtualFileRange;

  constructor(range: VirtualFileRange) {
    this.range = range;
    this.length = range.length;
  }

  readAt(position: number, length: number): Uint8Array {
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
      position + length > this.length) {
      throw new ContainerError('outOfBounds');
    }
    const bytes: Uint8Array = this.range.readAt(position, length);
    if (bytes.length !== length) {
      // 底层短读时补读到精确长度；仍不足则失败。
      return this.range.readExactAt(position, length);
    }
    return bytes;
  }
}

export function rangeAsByteSource(range: VirtualFileRange): ByteSource {
  return new RangeByteSource(range);
}
