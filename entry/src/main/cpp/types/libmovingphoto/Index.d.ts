/** libmovingphoto.so：动态照片视频片段导出。 */
export interface ClipOptions {
  srcPath: string;
  dstPath: string;
  startMs: number;
  endMs: number;
  /** 源画面区域（显示坐标，已考虑旋转）。 */
  srcX: number;
  srcY: number;
  srcW: number;
  srcH: number;
  /** 输出画布尺寸（偶数）。 */
  outW: number;
  outH: number;
  /** 源区域在画布中的目标位置（其余部分填黑）。 */
  dstX: number;
  dstY: number;
  dstW: number;
  dstH: number;
  keepAudio: boolean;
  highFrameRate?: boolean;
  maxFps?: number;
  totalDurationMs?: number;
  reuseEncodedCycle?: boolean;
  systemBudget?: boolean;
  /** 近无损画质：更高码率（仍受 64 MiB 载荷约束）；分辨率由 ArkTS 布局决定。 */
  highQuality?: boolean;
  motionBlur?: number;
  crossfadeMs?: number;
  /** Opt-in midpoint generation for compatible 2:1 SDR video cadence. */
  motionInterpolation?: boolean;
  inputTimelineOffsetUs?: number;
  /** 封面在片段中的时间（毫秒）。 */
  coverMs: number;
  startEpochMs: number;
  videoId: string;
}

export interface ClipResult {
  ok: boolean;
  code: string;
  message: string;
  frames: number;
  durationMs: number;
  width: number;
  height: number;
  hasAudio: boolean;
  hdrToneMapped?: boolean;
  /** New midpoint samples in one physically encoded cycle. */
  interpolatedFrames?: number;
  interpolationFallback?: string;
}

/** App-private WPEF v1 sequence (NV12 or RGBA_8888) to H.264 MP4. */
export interface FrameSequenceOptions {
  srcPath: string;
  dstPath: string;
  outW: number;
  outH: number;
  dstX: number;
  dstY: number;
  dstW: number;
  dstH: number;
  srcX: number;
  srcY: number;
  srcW: number;
  srcH: number;
  fps: number;
  extendedTimeline?: boolean;
  highFrameRate?: boolean;
  /** 近无损画质：更高码率（仍受 64 MiB 载荷约束）。 */
  highQuality?: boolean;
  coverMs: number;
  startEpochMs: number;
  videoId: string;
}

export const exportClip: (options: ClipOptions) => Promise<ClipResult>;
export interface VideoColorOptions {
  srcPath: string;
  dstPath: string;
  startMs: number;
  endMs: number;
  keepAudio: boolean;
}
export interface VideoColorResult {
  ok: boolean;
  prepared: boolean;
  code: string;
  message: string;
  timelineOffsetUs: number;
  sourceDurationUs: number;
  firstSourcePtsUs: number;
  lastSourcePtsUs: number;
  frames: number;
  width: number;
  height: number;
  rotation: number;
  fps: number;
  hasAudio: boolean;
  matrix: number;
  primaries: number;
  transfer: number;
  range: number;
  nativeFormat: number;
  stage: number;
  nativeError: number;
  cleanupError: number;
  surfaceFrames: number;
  zeroSizedSurfaceFrames: number;
  convertedFrames: number;
  encodedFrames: number;
}
/** Owned temporary SDR source; original times = prepared PTS + timelineOffsetUs. */
export const prepareVideoColor: (options: VideoColorOptions) => Promise<VideoColorResult>;
export interface MotionCanvasOptions {
  width: number;
  height: number;
  fps: number;
  durationMs: number;
  highQuality: boolean;
}
export interface MotionCanvasResult {
  ok: boolean;
  width: number;
  height: number;
}
export const probeMotionCanvas: (options: MotionCanvasOptions) => Promise<MotionCanvasResult>;
export interface VideoHeadInspection {
  ok: boolean;
  code: string;
  message: string;
  maxTransitionMs: number;
  headFrames: number;
  inspectedFrames: number;
  cachedFrames: number;
  frameBytes: number;
  headMemoryBytes?: number;
  headSpoolBytes?: number;
  headAnonymous?: boolean;
  headSpoolFallback?: number;
  width: number;
  height: number;
}
/** Uses the exact export decoder/layout and bounded head cache; retains no media. */
export const inspectVideoHead: (options: ClipOptions) => Promise<VideoHeadInspection>;
export const exportFrameSequence: (options: FrameSequenceOptions) => Promise<ClipResult>;
/** One-frame backpressure. Native completion resolves even on cancellation. */
export interface FrameStreamSession {
  id: number;
  completion: Promise<ClipResult>;
}
export const beginFrameStream: (options: FrameSequenceOptions, header: ArrayBuffer) => FrameStreamSession;
export const pushFrameStream: (id: number, index: number, frame: ArrayBuffer) => Promise<boolean>;
export const cancelFrameStream: (id: number) => void;
/** Bounded packed-pixel conversion; no system wallpaper or file access. */
export const convertPackedRgbaToNv12: (rgba: ArrayBuffer, width: number, height: number) => ArrayBuffer;
/** New packed RGBA result; both source buffers remain unchanged, at most64MiB each. */
export const blendPackedRgba: (first: ArrayBuffer, second: ArrayBuffer, mix: number) => ArrayBuffer;
/** In-place black composition:0opaque,1premultiplied,2straight alpha. */
export const normalizePackedRgba: (rgba: ArrayBuffer, alphaMode: number) => void;
export const cancelExport: () => void;
export const exportProgress: () => number;
/** Explicit probe of the runtime-only system wallpaper.setVideo export. */
export const probeHiddenSetVideo: (source: string, wallpaperType: number) => Promise<void>;
