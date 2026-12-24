import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { APNG_MAX_BYTES, APNG_MAX_PIXEL_WORK, APNG_MAX_PIXELS, ApngCompositor, ApngDocument, ApngFrame,
  apngFramePng, checkApngCancelled, isPngSignature, parseApng } from '../model/ApngDecoder';

async function readExactBytes(fd: number, offset: number, length: number,
  cancelled?: () => boolean): Promise<Uint8Array | null> {
  const out: Uint8Array = new Uint8Array(length);
  let received: number = 0;
  while (received < length) {
    checkApngCancelled(cancelled);
    const part: ArrayBuffer = new ArrayBuffer(length - received);
    const read: number = await fileIo.read(fd, part, { offset: offset + received, length: part.byteLength });
    checkApngCancelled(cancelled);
    if (read <= 0) { return null; }
    if (read > part.byteLength) { throw new Error('APNG_FILE_READ'); }
    out.set(new Uint8Array(part, 0, read), received);
    received += read;
  }
  return out;
}

/** 仅扫描 IDAT 之前的块头，确认存在 acTL 后再加载整文件，避免静态大图被整份读入内存。 */
async function hasActlBeforeIdat(fd: number, fileSize: number, cancelled?: () => boolean): Promise<boolean> {
  let offset: number = 8;
  let chunkCount: number = 0;
  while (chunkCount < 100000) {
    chunkCount++;
    const header: Uint8Array | null = await readExactBytes(fd, offset, 8, cancelled);
    if (header === null) { return false; }
    const length: number = ((header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3]) >>> 0;
    const type: string = String.fromCharCode(header[4], header[5], header[6], header[7]);
    if (!/^[A-Za-z]{2}[A-Z][A-Za-z]$/.test(type)) { return false; }
    if (type === 'acTL') { return true; }
    if (type === 'IDAT' || type === 'IEND') { return false; }
    const nextOffset: number = offset + 12 + length;
    if (!Number.isSafeInteger(nextOffset) || nextOffset <= offset || nextOffset > fileSize) { return false; }
    offset = nextOffset;
  }
  return false;
}

/** Signature based, so animated PNGs with a .png filename work too. No global decoded-frame cache. */
export async function readApngDocument(path: string, cancelled?: () => boolean): Promise<ApngDocument | null> {
  checkApngCancelled(cancelled);
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const signature: Uint8Array | null = await readExactBytes(file.fd, 0, 8, cancelled);
    if (signature === null || !isPngSignature(signature)) { return null; }
    const size: number = fileIo.statSync(file.fd).size;
    if (!Number.isInteger(size) || size < 33) { return null; }
    if (!await hasActlBeforeIdat(file.fd, size, cancelled)) { return null; }
    if (size > APNG_MAX_BYTES) { throw new Error('APNG_BYTE_BUDGET'); }
    const bytes: Uint8Array = new Uint8Array(size);
    let position: number = 0;
    while (position < size) {
      checkApngCancelled(cancelled);
      const buffer: ArrayBuffer = new ArrayBuffer(Math.min(1024 * 1024, size - position));
      const count: number = await fileIo.read(file.fd, buffer, { offset: position, length: buffer.byteLength });
      if (count <= 0 || count > buffer.byteLength) { throw new Error('APNG_TRUNCATED_FILE'); }
      bytes.set(new Uint8Array(buffer, 0, count), position);
      position += count;
    }
    checkApngCancelled(cancelled);
    return parseApng(bytes, cancelled);
  } finally {
    if (file !== null) { fileIo.closeSync(file); }
  }
}

async function releaseMap(map: image.PixelMap | null): Promise<void> {
  if (map !== null) {
    try { await map.release(); } catch (_error) { /* Already released. */ }
  }
}

/** Keep a session for sequential export. Backwards seeks replay from a transparent canvas. */
export class ApngDecodeSession {
  readonly width: number;
  readonly height: number;
  readonly frameCount: number;
  readonly delays: number[];
  private document: ApngDocument | null;
  private compositor: ApngCompositor;
  private index: number = -1;
  private pixelWork: number = 0;
  private busy: boolean = false;
  private cancelled: (() => boolean) | undefined;

  constructor(document: ApngDocument, cancelled?: () => boolean) {
    this.cancelled = cancelled;
    this.document = document;
    this.width = document.width;
    this.height = document.height;
    this.frameCount = document.frames.length;
    this.delays = document.frames.map((frame: ApngFrame): number => frame.delayMs);
    this.compositor = new ApngCompositor(document.width, document.height);
  }

  private checkActive(): void {
    checkApngCancelled(this.cancelled);
    if (this.document === null) { throw new Error('APNG_SESSION_CLOSED'); }
  }

  close(): void {
    this.document = null;
    this.compositor.clear();
  }

  /** Independent sequential compositor for overlap-head reads; compressed
   * source bytes are shared, so alternating head/tail never replays the whole source. */
  fork(): ApngDecodeSession {
    this.checkActive();
    return new ApngDecodeSession(this.document as ApngDocument, this.cancelled);
  }

  /** 预算只读预检；不解码、不重置、不增加额度。仅接受当前画布之后的有序帧。 */
  canDecodeForwardFrames(indices: number[]): boolean {
    this.checkActive();
    if (this.busy || indices.length === 0) { return false; }
    const document: ApngDocument = this.document as ApngDocument;
    let previous: number = this.index;
    let work: number = this.pixelWork;
    for (const index of indices) {
      if (!Number.isInteger(index) || index < 0 || index < previous || index >= this.frameCount) { return false; }
      for (let i: number = previous + 1; i <= index; i++) {
        work += document.frames[i].width * document.frames[i].height;
      }
      work += this.width * this.height;
      if (work > APNG_MAX_PIXEL_WORK) { return false; }
      previous = index;
    }
    return true;
  }

  private spendPixels(pixels: number): void {
    this.pixelWork += pixels;
    if (this.pixelWork > APNG_MAX_PIXEL_WORK) { throw new Error('APNG_PIXEL_WORK_BUDGET'); }
  }

  private async applyFrame(document: ApngDocument, index: number): Promise<void> {
    this.checkActive();
    const frame: ApngFrame = document.frames[index];
    this.spendPixels(frame.width * frame.height);
    let source: image.ImageSource | null = null;
    let map: image.PixelMap | null = null;
    try {
      source = image.createImageSource(apngFramePng(document, index));
      map = await source.createPixelMap({ desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
      this.checkActive();
      const info: image.ImageInfo = await map.getImageInfo();
      const size: number = map.getPixelBytesNumber();
      const packedStride: number = frame.width * 4;
      if (info.size.width !== frame.width || info.size.height !== frame.height ||
        info.pixelFormat !== image.PixelMapFormat.RGBA_8888 || info.isHdr ||
        !Number.isInteger(size) || size < packedStride * frame.height || size > APNG_MAX_PIXELS * 8) {
        hilog.warn(0x0013, 'ApngDecode', 'layout expected=%{public}dx%{public}d actual=%{public}dx%{public}d stride=%{public}d bytes=%{public}d format=%{public}d alpha=%{public}d',
          frame.width, frame.height, info.size.width, info.size.height, info.stride, size, info.pixelFormat, info.alphaType);
        throw new Error('APNG_DECODED_LAYOUT');
      }
      const rgba: ArrayBuffer = new ArrayBuffer(size);
      await map.readPixelsToBuffer(rgba);
      this.checkActive();
      // ReadPixels(bufferSize, dst) strips internal rowStride padding. Its output
      // is contiguous RGBA even when ImageInfo.stride describes a DMA allocation.
      this.compositor.compose(frame, new Uint8Array(rgba), packedStride, info.alphaType, this.cancelled);
    } finally {
      await releaseMap(map);
      if (source !== null) {
        try { await source.release(); } catch (_error) { /* Release must not hide the decode error. */ }
      }
    }
  }

  async decodeFrame(index: number, maxEdge: number = 0): Promise<image.PixelMap> {
    this.checkActive();
    if (this.busy) { throw new Error('APNG_SESSION_BUSY'); }
    if (!Number.isInteger(index) || index < 0 || index >= this.frameCount || !Number.isFinite(maxEdge) || maxEdge < 0) {
      throw new Error('APNG_FRAME_INDEX');
    }
    this.busy = true;
    let output: image.PixelMap | null = null;
    try {
      const document: ApngDocument | null = this.document;
      if (document === null) { throw new Error('APNG_SESSION_CLOSED'); }
      if (index < this.index) { this.compositor.reset(); this.index = -1; }
      while (this.index < index) {
        // Give cancellation/page lifecycle callbacks a chance between native decodes.
        await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
        this.checkActive();
        await this.applyFrame(document, this.index + 1);
        this.checkActive();
        this.index++;
      }
      this.spendPixels(this.width * this.height);
      const pixels: Uint8Array = this.compositor.snapshot();
      output = await image.createPixelMap(pixels.buffer, { size: { width: this.width, height: this.height },
        srcPixelFormat: image.PixelMapFormat.RGBA_8888, pixelFormat: image.PixelMapFormat.RGBA_8888,
        alphaType: image.AlphaType.PREMUL, editable: true });
      this.checkActive();
      if (maxEdge > 0 && Math.max(this.width, this.height) > maxEdge) {
        const scale: number = maxEdge / Math.max(this.width, this.height);
        const width: number = Math.max(1, Math.round(this.width * scale));
        const height: number = Math.max(1, Math.round(this.height * scale));
        await output.scale(width / this.width, height / this.height);
        this.checkActive();
      }
      const result: image.PixelMap = output;
      output = null;
      return result;
    } catch (error) {
      // A partially advanced canvas cannot safely service a subsequent request.
      this.close();
      throw error as Error;
    } finally {
      this.busy = false;
      await releaseMap(output);
    }
  }
}

export async function openApngDecodeSession(path: string,
  cancelled?: () => boolean): Promise<ApngDecodeSession | null> {
  const document: ApngDocument | null = await readApngDocument(path, cancelled);
  checkApngCancelled(cancelled);
  return document === null ? null : new ApngDecodeSession(document, cancelled);
}
