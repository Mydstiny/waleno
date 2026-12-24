/**
 * clip_exporter.h — 动态照片视频片段导出接口。
 */
#ifndef MOVINGPHOTO_CLIP_EXPORTER_H
#define MOVINGPHOTO_CLIP_EXPORTER_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <string>

namespace movingclip {

/** 导出参数：源区域使用显示坐标（已考虑源视频旋转），画布为输出视频尺寸。 */
struct ClipRequest {
  std::string srcPath;
  std::string dstPath;
  int64_t startMs = 0;
  int64_t endMs = 0;
  double srcX = 0;
  double srcY = 0;
  double srcW = 0;
  double srcH = 0;
  int outW = 0;
  int outH = 0;
  int dstX = 0;
  int dstY = 0;
  int dstW = 0;
  int dstH = 0;
  bool keepAudio = false;
  /** 单 JPG 高帧率路线；paired 导出仍保留原有短片上限。 */
  bool highFrameRate = false;
  /** This app already encoded one silent constant-frame-rate cycle. */
  bool reuseEncodedCycle = false;
  double maxFps = 30.0;
  int64_t totalDurationMs = 0;
  /** 系统动态壁纸帧预算：按 maxFps（0.5–30）抽帧，最长 30 秒、最多 60 帧。 */
  bool systemBudget = false;
  /** 近无损画质：更高码率（仍受 64 MiB 载荷约束）；分辨率由 ArkTS 布局决定。 */
  bool highQuality = false;
  /** 帧融合（运动模糊）强度 0–1：每个输出帧平均其时间窗口前段该比例内的全部源帧；0 为只取窗口首帧。 */
  double motionBlur = 0;
  /** Silent 30/60fps streaming head/tail overlap; bounded separately from raw timelines. */
  int64_t crossfadeMs = 0;
  /** Explicit opt-in for compatible 2:1 SDR cadence; unsupported pairs retain
   * causal frame holds. This does not control system wallpaper looping. */
  bool motionInterpolation = false;
  /** Internal read-only capacity inspection. Never exposed as an export option. */
  bool inspectHead = false;
  /** Original source time = decoded PTS + this checked preparation offset. */
  int64_t inputTimelineOffsetUs = 0;
  /** Native-only recursion guard; not exposed as an ArkTS option. */
  bool colorPrepared = false;
  /** 封面在输出片段中的时间（毫秒），写入 moov 元数据 com.openharmony.covertime。 */
  double coverMs = 0;
  /** 与相机一致的 starttime（毫秒时间戳字符串）与 videoId（yyyyMMddHHmmssSSS）。 */
  int64_t startEpochMs = 0;
  std::string videoId;
};

struct ClipResult {
  bool ok = false;
  std::string code;
  std::string message;
  int frames = 0;
  int64_t durationMs = 0;
  int width = 0;
  int height = 0;
  bool hasAudio = false;
  bool hdrToneMapped = false;
  /** Emitted midpoint samples in the one physically encoded period, before
   * compressed repetition. Cached overlap-head frames are not counted twice. */
  int64_t encoderBitrate = 0;
  bool bitrateFallback = false;
  int interpolatedFrames = 0;
  std::string interpolationFallback;
  int maxTransitionMs = 0;
  int headFrames = 0;
  int inspectedFrames = 0;
  int cachedFrames = 0;
  int frameBytes = 0;
  int64_t headMemoryBytes = 0;
  int64_t headSpoolBytes = 0;
  bool headAnonymous = false;
  int headSpoolFallback = 0;
};

/**
 * 输入为应用私有的有界帧序列文件，而不是视频轨。
 *
 * 文件头由 ArkTS 写入：ASCII `WPEF`、version=1、width、height、stride、frameCount、
 * pixelFormat（1=NV12，2=RGBA_8888）、每帧 payload 字节数、4 字节保留字段，所有整数均为 little-endian。
 * 原生侧只读取这一临时文件并编码 H.264，不把帧序列当作系统壁纸能力。
 */
struct FrameSequenceRequest {
  std::string srcPath;
  std::string dstPath;
  int outW = 0;
  int outH = 0;
  int dstX = 0;
  int dstY = 0;
  int dstW = 0;
  int dstH = 0;
  double srcX = 0;
  double srcY = 0;
  double srcW = 0;
  double srcH = 0;
  double fps = 30.0;
  /** 单文件图片长周期路线：至多 60 帧、300 秒；不用于 paired MOVING_PHOTO 保存。 */
  bool extendedTimeline = false;
  bool highFrameRate = false;
  /** 近无损画质：更高码率（仍受 64 MiB 载荷约束）。 */
  bool highQuality = false;
  double coverMs = 0;
  int64_t startEpochMs = 0;
  std::string videoId;
};

extern std::atomic<bool> g_cancel;
extern std::atomic<int> g_progressPermille;

/** In-process, bounded producer. Header semantics match WPEF; no raw-cycle file. */
class FrameSequenceInput {
 public:
  virtual ~FrameSequenceInput() = default;
  virtual bool Read(void *destination, size_t bytes) = 0;
};

ClipResult ExportClip(const ClipRequest &req);
ClipResult ExportSmoothTimeline(const ClipRequest &req);
ClipResult ExportFrameSequence(const FrameSequenceRequest &req, FrameSequenceInput *stream = nullptr);

}  // namespace movingclip

#endif
