/** 一次视频取样任务内的有界CPU像素缓存。仅收录计划中会重复请求的解码时间点。 */
export interface MotionCachedFrame {
  bytes: ArrayBuffer;
  width: number;
  height: number;
  stride: number;
  format: number;
}

export class MotionFrameCache {
  private readonly allowed: Set<number>;
  private readonly frames: Map<number, MotionCachedFrame> = new Map<number, MotionCachedFrame>();
  private readonly maxBytes: number;
  private readonly maxFrames: number;
  private used: number = 0;
  private disabled: boolean = false;
  constructor(keys: number[], maxBytes: number = 32 * 1024 * 1024, maxFrames: number = 96) {
    this.allowed = new Set<number>(keys);
    this.maxBytes = maxBytes;
    this.maxFrames = maxFrames;
  }
  get(key: number): MotionCachedFrame | null {
    if (this.disabled) { return null; }
    const frame: MotionCachedFrame | undefined = this.frames.get(key);
    try { return frame === undefined ? null : this.copy(frame); }
    catch (_error) { this.clear();this.disabled = true;return null; }
  }
  put(key: number, frame: MotionCachedFrame): void {
    if (this.disabled || !Number.isSafeInteger(key) || key < 0 || !this.allowed.has(key) || this.frames.has(key) ||
        frame.bytes.byteLength < 1 || frame.bytes.byteLength > this.maxBytes - this.used ||
        this.frames.size >= this.maxFrames) { return; }
    try { this.frames.set(key, this.copy(frame));this.used += frame.bytes.byteLength; }
    catch (_error) { this.clear();this.disabled = true; }
  }
  clear(): void { this.frames.clear();this.used = 0;this.disabled = false; }
  get byteLength(): number { return this.used; }
  private copy(frame: MotionCachedFrame): MotionCachedFrame {
    return { bytes: frame.bytes.slice(0), width: frame.width, height: frame.height,
      stride: frame.stride, format: frame.format };
  }
}
