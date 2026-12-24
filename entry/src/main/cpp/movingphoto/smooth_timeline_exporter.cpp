/** Encode one silent H.264 cycle, then repeat its compressed samples with new
 * timestamps. This preserves source cadence and avoids repeated pixel decoding.
 * Finite MP4 repetition does not enable infinite system wallpaper playback.
 */
#include "clip_exporter.h"
#include "compact_mp4_repeat.h"
#include <algorithm>
#include <cmath>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/native_avsource.h>

namespace movingclip {
namespace {
constexpr int64_t kMaxBytes = 64LL * 1024 * 1024;
constexpr int64_t kMaxDurationMs = 86400000;
constexpr int kMaxFrames = 18000;
constexpr int kSystemFrameBudget = 60;

struct RepeatSession {
  int input = -1;
  int output = -1;
  OH_AVSource *source = nullptr;
  OH_AVDemuxer *demuxer = nullptr;
  OH_AVMuxer *muxer = nullptr;
  bool muxerStarted = false;
  OH_AVBuffer *buffer = nullptr;
  OH_AVFormat *track = nullptr;
  std::string path;
  bool retained = false;
  ~RepeatSession() {
    if (buffer) OH_AVBuffer_Destroy(buffer);
    if (muxer) {
      // 提前出错或取消路径若已启动封装器，先停止再销毁，防止内部状态未收敛。
      if (muxerStarted) {
        OH_AVMuxer_Stop(muxer);
      }
      OH_AVMuxer_Destroy(muxer);
    }
    if (demuxer) OH_AVDemuxer_Destroy(demuxer);
    if (source) OH_AVSource_Destroy(source);
    if (track) OH_AVFormat_Destroy(track);
    if (input >= 0) close(input);
    if (output >= 0) close(output);
    if (!retained && !path.empty()) unlink(path.c_str());
  }
};

ClipResult RepeatCycle(const ClipRequest &req, const std::string &cycle, const ClipResult &first) {
  ClipResult result;
  result.code = "repeatFailed";
  result.message = "无法复用编码片段，请缩短时长或改用兼容模式";
  RepeatSession s;
  s.input = open(cycle.c_str(), O_RDONLY | O_CLOEXEC);
  struct stat st {};
  if (s.input < 0 || fstat(s.input, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 1 || st.st_size > kMaxBytes) return result;
  s.source = OH_AVSource_CreateWithFD(s.input, 0, st.st_size);
  if (!s.source) return result;
  OH_AVFormat *sourceFormat = OH_AVSource_GetSourceFormat(s.source);
  int32_t count = 0;
  bool valid = sourceFormat && OH_AVFormat_GetIntValue(sourceFormat, OH_MD_KEY_TRACK_COUNT, &count) && count == 1;
  if (sourceFormat) OH_AVFormat_Destroy(sourceFormat);
  if (!valid) return result;
  s.track = OH_AVSource_GetTrackFormat(s.source, 0);
  const char *mime = nullptr;
  double fps = 0;
  int32_t type = -1;
  if (!s.track || !OH_AVFormat_GetStringValue(s.track, OH_MD_KEY_CODEC_MIME, &mime) || !mime ||
      std::string(mime) != OH_AVCODEC_MIMETYPE_VIDEO_AVC ||
      !OH_AVFormat_GetIntValue(s.track, OH_MD_KEY_TRACK_TYPE, &type) || type != MEDIA_TYPE_VID ||
      !OH_AVFormat_GetDoubleValue(s.track, OH_MD_KEY_FRAME_RATE, &fps) ||
      !std::isfinite(fps) || fps <= 0 || fps > 60) return result;
  if (req.reuseEncodedCycle) {
    int32_t width = 0;
    int32_t height = 0;
    if (!OH_AVFormat_GetIntValue(s.track, OH_MD_KEY_WIDTH, &width) ||
        !OH_AVFormat_GetIntValue(s.track, OH_MD_KEY_HEIGHT, &height) ||
        width != first.width || height != first.height) return result;
  }
  const bool fixedGrid = req.highFrameRate && !req.systemBudget;
  if (fixedGrid && std::abs(fps - req.maxFps) > 0.001) {
    result.code = "frameRateMismatch";result.message = "编码器输出帧率与所选档位不一致，未保留成品";return result;
  }
  const int outputFrames = fixedGrid ? static_cast<int>(std::llround(req.totalDurationMs * req.maxFps / 1000.0)) : 0;
  const int64_t periodMs = fixedGrid ? first.durationMs : req.crossfadeMs > 0 ? req.endMs - req.startMs - req.crossfadeMs :
    std::min(req.endMs - req.startMs, req.totalDurationMs);
  const int64_t periodUs = fixedGrid ? static_cast<int64_t>(std::llround(first.frames * 1000000.0 / fps)) : periodMs * 1000;
  const int64_t limitUs = req.totalDurationMs * 1000;
  const double cycleSamples = periodUs * fps / 1000000.0;
  const int64_t integralSamples = static_cast<int64_t>(std::llround(cycleSamples));
  // 每周期的抽样相位必须落在同一全局帧网格上；否则复用会增加帧数并在接缝处改变节奏。
  // 例如 700ms 片段/2fps 重复30秒会写86帧，而完整时间线应只有60帧。
  if ((!fixedGrid && std::abs(cycleSamples - integralSamples) > 0.000001) || integralSamples != first.frames) {
    result.code = "resampleRequired";
    result.message = "片段不能直接复用压缩帧，需按完整时间线重新采样（周期帧数 " +
      std::to_string(cycleSamples) + "，已编码 " + std::to_string(first.frames) + "）";
    return result;
  }
  const auto compact = CompactRepeatMp4(cycle, req.dstPath, req.totalDurationMs, fps,
    []() { return g_cancel.load(); }, first.frames, outputFrames);
  if (compact.status == CompactRepeatStatus::Ok) {
    result = first;result.frames = compact.frames;result.durationMs = compact.durationMs;
    result.hasAudio = false;g_progressPermille.store(1000);return result;
  }
  if (compact.status != CompactRepeatStatus::Unsupported) {
    result.code = compact.status == CompactRepeatStatus::Cancelled ? "cancelled" :
      compact.status == CompactRepeatStatus::Limit ? "outputLimit" : "repeatFailed";
    result.message = result.code == "cancelled" ? "已取消" : "压缩复用超过安全预算或写入失败，请缩短时长";
    return result;
  }
  if (req.totalDurationMs > 300000) {
    result.message = "当前编码格式不支持长周期压缩复用，请缩短至5分钟以内";return result;
  }
  s.demuxer = OH_AVDemuxer_CreateWithSource(s.source);
  if (!s.demuxer || OH_AVDemuxer_SelectTrackByID(s.demuxer, 0) != AV_ERR_OK) return result;
  // Only generated 1080p-class AVC is accepted here; oversized samples fail closed.
  s.buffer = OH_AVBuffer_Create(2 * 1024 * 1024);
  if (!s.buffer) return result;
  // Match the existing private-cache exporters: the system media player opens
  // this app-owned preview by path. The cache directory remains app-private.
  s.output = open(req.dstPath.c_str(), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0644);
  if (s.output < 0) return result;
  s.path = req.dstPath;
  s.muxer = OH_AVMuxer_Create(s.output, AV_OUTPUT_FORMAT_MPEG_4);
  int32_t outputTrack = -1;
  if (!s.muxer || OH_AVMuxer_AddTrack(s.muxer, &outputTrack, s.track) != AV_ERR_OK) return result;
  OH_AVFormat *meta = OH_AVFormat_Create();
  if (!meta) return result;
  OH_AVFormat_SetFloatValue(meta, "com.openharmony.covertime", 0);
  OH_AVFormat_SetStringValue(meta, "com.openharmony.starttime", std::to_string(req.startEpochMs).c_str());
  OH_AVFormat_SetStringValue(meta, "com.openharmony.videoId", req.videoId.c_str());
  valid = OH_AVMuxer_SetFormat(s.muxer, meta) == AV_ERR_OK;
  OH_AVFormat_Destroy(meta);
  if (!valid || OH_AVMuxer_Start(s.muxer) != AV_ERR_OK) return result;
  s.muxerStarted = true;
  const int64_t frameUs = static_cast<int64_t>(std::llround(1000000.0 / fps));
  if (std::abs(first.durationMs - periodMs) > (frameUs + 999) / 1000 + 1) return result;
  int64_t lastPts = -1;
  int64_t payloadBytes = 0;
  int frames = 0;
  bool done = false;
  for (int64_t cycleIndex = 0; !done; ++cycleIndex) {
    const int64_t base = fixedGrid ? static_cast<int64_t>(std::llround(cycleIndex * first.frames * 1000000.0 / fps)) : cycleIndex * periodUs;
    if (fixedGrid ? frames >= outputFrames : base >= limitUs) break;
    if (OH_AVDemuxer_SeekToTime(s.demuxer, 0, SEEK_MODE_PREVIOUS_SYNC) != AV_ERR_OK) return result;
    int cycleFrames = 0;
    int64_t previous = -1;
    for (int reads = 0; reads <= first.frames + 8; ++reads) {
      if (g_cancel.load()) {
        result.code = "cancelled";
        result.message = "已取消";
        return result;
      }
      if (OH_AVDemuxer_ReadSampleBuffer(s.demuxer, 0, s.buffer) != AV_ERR_OK) return result;
      OH_AVCodecBufferAttr attr {};
      if (OH_AVBuffer_GetBufferAttr(s.buffer, &attr) != AV_ERR_OK) return result;
      const bool eos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
      if (attr.size > 0 && attr.pts < periodUs) {
        // Own encoder outputs begin at a sync picture and have monotonic PTS.
        // Reject a reordered/trimmed stream instead of repeating its broken GOP.
        if (attr.offset < 0 || attr.size > OH_AVBuffer_GetCapacity(s.buffer) - attr.offset ||
            attr.pts < 0 || attr.pts <= previous ||
            (cycleFrames == 0 && (attr.pts != 0 || !(attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME)))) return result;
        // 允许毫秒量化误差；不把不均匀/VFR样本伪装成可直接循环的恒定帧率。
        const int64_t expectedPts = static_cast<int64_t>(std::llround(cycleFrames * 1000000.0 / fps));
        if (std::abs(attr.pts - expectedPts) > 1000) {
          result.code = "resampleRequired";
          result.message = "片段不能直接复用压缩帧，需按完整时间线重新采样";
          return result;
        }
        previous = attr.pts;
        attr.pts = fixedGrid ? static_cast<int64_t>(std::llround(frames * 1000000.0 / fps)) : attr.pts + base;
        if (fixedGrid ? frames >= outputFrames : attr.pts >= limitUs) { done = true; break; }
        const int frameLimit = req.systemBudget ? kSystemFrameBudget : kMaxFrames;
        if (attr.pts <= lastPts || ++frames > frameLimit || (payloadBytes += attr.size) > kMaxBytes - 1024 * 1024) {
          result.code = "outputLimit";
          result.message = "高帧率成品超过 64 MiB 上限，请减少重复次数或时长";
          return result;
        }
        attr.flags &= ~AVCODEC_BUFFER_FLAGS_EOS;
        if (OH_AVBuffer_SetBufferAttr(s.buffer, &attr) != AV_ERR_OK ||
            OH_AVMuxer_WriteSampleBuffer(s.muxer, outputTrack, s.buffer) != AV_ERR_OK) return result;
        lastPts = attr.pts;
        ++cycleFrames;
        g_progressPermille.store(500 + static_cast<int>(500.0 * attr.pts / limitUs));
      } else if (!eos) {
        return result;
      }
      if (eos) {
        if (cycleFrames != first.frames) return result;
        break;
      }
      if (reads == first.frames + 8) return result;
    }
  }
  if (!frames || (fixedGrid && frames != outputFrames)) return result;
  const int stopStatus = OH_AVMuxer_Stop(s.muxer);
  s.muxerStarted = false;
  if (stopStatus != AV_ERR_OK || fstat(s.output, &st) != 0 || st.st_size > kMaxBytes) return result;
  result = first;
  result.frames = frames;
  result.durationMs = std::min(limitUs, lastPts + frameUs) / 1000;
  result.hasAudio = false;
  s.retained = true;
  g_progressPermille.store(1000);
  return result;
}
}  // namespace

ClipResult ExportSmoothTimeline(const ClipRequest &req) {
  ClipResult bad;
  bad.code = "badRange";
  bad.message = "高帧率总时长需在 0.1 秒至24小时之间，源周期需在编码预算内";
  // 高帧率 30/60，或系统帧预算（0.5–30 fps、≤30 秒、≤60 帧）的原速重复。
  const bool smoothOk = req.highFrameRate && !req.systemBudget && (req.maxFps == 30 || req.maxFps == 60);
  const bool budgetOk = req.systemBudget && !req.highFrameRate && req.maxFps >= 0.5 && req.maxFps <= 30 &&
    req.totalDurationMs <= 30000 && req.totalDurationMs * req.maxFps / 1000.0 <= kSystemFrameBudget + 0.000001;
  if (req.motionInterpolation && (!smoothOk || req.keepAudio)) return bad;
  if ((!smoothOk && !budgetOk) || req.totalDurationMs < 100 ||
      req.totalDurationMs > kMaxDurationMs || req.startMs < 0 || req.startMs >= req.endMs ||
      req.endMs > 86400000 || req.srcPath.empty() || req.dstPath.empty() || req.srcPath == req.dstPath) return bad;
  if (req.crossfadeMs < 0 || req.crossfadeMs > 100000 || (req.crossfadeMs > 0 && (!smoothOk || req.keepAudio ||
      req.endMs - req.startMs > 300000 || std::llround(req.crossfadeMs * req.maxFps / 1000.0) >
        std::llround((req.endMs - req.startMs) * req.maxFps / 1000.0) / 3))) return bad;
  if (req.outW < 64 || req.outH < 64 || req.outW > 4096 || req.outH > 4096 ||
      req.outW % 2 || req.outH % 2 || req.dstX < 0 || req.dstY < 0 || req.dstW < 2 || req.dstH < 2 ||
      req.dstX > req.outW - req.dstW || req.dstY > req.outH - req.dstH ||
      !std::isfinite(req.srcX) || !std::isfinite(req.srcY) || !std::isfinite(req.srcW) || !std::isfinite(req.srcH) ||
      req.srcX < 0 || req.srcY < 0 || req.srcW <= 0 || req.srcH <= 0 || req.startEpochMs < 0) return bad;
  if (req.reuseEncodedCycle) {
    if (!smoothOk || req.keepAudio || req.startMs != 0 || req.crossfadeMs != 0 || req.motionInterpolation ||
        req.inputTimelineOffsetUs != 0 || req.endMs >= req.totalDurationMs || req.endMs > 300000 ||
        req.srcX != 0 || req.srcY != 0 || req.srcW != req.outW || req.srcH != req.outH ||
        req.dstX != 0 || req.dstY != 0 || req.dstW != req.outW || req.dstH != req.outH) return bad;
    ClipResult first;
    first.frames = static_cast<int>(std::llround(req.endMs * req.maxFps / 1000.0));
    if (first.frames < 2) return bad;
    first.ok = true;
    first.code = "ok";
    first.width = req.outW;
    first.height = req.outH;
    first.durationMs = req.endMs;
    return RepeatCycle(req, req.srcPath, first);
  }
  ClipRequest one = req;
  const std::string cycle = req.dstPath + ".cycle";
  struct Cleanup { std::string path; ~Cleanup() { unlink(path.c_str()); } } cleanup {cycle};
  one.dstPath = cycle;
  one.endMs = req.crossfadeMs > 0 ? req.endMs : std::min(req.endMs, req.startMs + req.totalDurationMs);
  if (smoothOk && one.endMs - one.startMs > 300000) return bad;
  // 共享压缩数据只存一轮；码率预算按实际编码周期计算，不按逻辑重复总时长降低画质。
  one.totalDurationMs = one.endMs - one.startMs - req.crossfadeMs;
  one.keepAudio = false;
  ClipResult first = ExportClip(one);
  if (!first.ok) return first;
  if (first.durationMs < (smoothOk ? 1 : 100) || first.frames < 2 || first.durationMs > kMaxDurationMs) return bad;
  return RepeatCycle(req, cycle, first);
}
}  // namespace movingclip
