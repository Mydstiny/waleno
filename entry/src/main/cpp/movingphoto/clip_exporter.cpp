/**
 * clip_exporter.cpp — 动态照片视频片段导出（原生）。
 *
 * 流水线（同步模式编解码，API 20+）：
 *   OH_AVSource/OH_AVDemuxer 读取源视频 → 定位到开始时间之前的关键帧 → OH_VideoDecoder（NV12 缓冲输出）
 *   → 丢弃开始时间之前的帧、按 30fps 上限抽帧 → 按“源区域（显示坐标）→ 画布目标区域”双线性缩放并处理旋转
 *   （画布其余部分填黑）→ OH_VideoEncoder（H.264，NV12 缓冲输入）→ OH_AVMuxer 写 MP4。
 *   可选：把源 AAC 音轨中位于片段内的样本按新时间戳直接复制到输出（不重新编码）。
 * 输出视频方向已经摆正（不写旋转元数据），封面由 ArkTS 侧从输出视频中取帧，保证与视频画面一致。
 *
 * 线程：exportClip 在 napi 异步工作线程执行；进度与取消通过原子变量与 ArkTS 交互。
 */
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>
#include "video_encoder_config.h"
#include "loop_crossfade.h"
#include "decoder_startup.h"
#include "decoder_codec_config.h"
#include <native_buffer/native_buffer.h>
#include "stream_frame_interpolator.h"
#include "video_color_prepare.h"
#include "video_color_policy.h"

#include <hilog/log.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/native_avsource.h>

#include "clip_exporter.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0013
#define LOG_TAG "MovingClip"

namespace movingclip {

std::atomic<bool> g_cancel{false};
std::atomic<int> g_progressPermille{0};

namespace {

constexpr int64_t kMaxClipUs = 3000000;       // paired 导出的保守短片 profile；不是平台通用上限
constexpr int kMaxFrames = 90;
constexpr double kMaxOutputFps = 30.0;
constexpr int64_t kMaxSmoothClipUs = 300000000;
constexpr int kMaxSmoothFrames = 18000;
constexpr int64_t kMaxSystemClipUs = 30000000;  // 旧兼容档的保守策略；不是已验证高清流式路线的平台上限
constexpr int kMaxSystemFrames = 60;
constexpr int64_t kQueryTimeoutUs = 10000;
constexpr int kMaxIdleLoops = 3000;           // 约 30 秒没有任何进展视为卡死
constexpr int kMaxOutputDimension = 4096;

std::atomic<uint64_t> g_tempFileSeq{0};

std::string UniqueTempPath(const std::string &basePath, const char *tag, const char *ext) {
  const uint64_t seq = g_tempFileSeq.fetch_add(1, std::memory_order_relaxed);
  return basePath + tag + "." + std::to_string(static_cast<long long>(getpid())) + "." + std::to_string(seq) + ext;
}

struct Plane {
  const uint8_t *data = nullptr;
  int stride = 0;
};

/** 输出像素到源原始帧坐标的映射表（含旋转），分别对应输出的列和行。 */
struct AxisMap {
  std::vector<int32_t> index0;   // 采样位置整数部分
  std::vector<uint16_t> frac;    // 小数部分（0..256）
};

int64_t FormatLong(OH_AVFormat *fmt, const char *key, int64_t def) {
  int64_t v = 0;
  return (fmt != nullptr && OH_AVFormat_GetLongValue(fmt, key, &v)) ? v : def;
}

int32_t FormatInt(OH_AVFormat *fmt, const char *key, int32_t def) {
  int32_t v = 0;
  return (fmt != nullptr && OH_AVFormat_GetIntValue(fmt, key, &v)) ? v : def;
}

double FormatDouble(OH_AVFormat *fmt, const char *key, double def) {
  double v = 0;
  return (fmt != nullptr && OH_AVFormat_GetDoubleValue(fmt, key, &v)) ? v : def;
}

std::string FormatString(OH_AVFormat *fmt, const char *key) {
  const char *v = nullptr;
  if (fmt != nullptr && OH_AVFormat_GetStringValue(fmt, key, &v) && v != nullptr) {
    return std::string(v);
  }
  return std::string();
}

void SetProgress(double p) {
  g_progressPermille.store(static_cast<int>(std::max(0.0, std::min(1.0, p)) * 1000.0));
}

/** 资源统一清理。 */
struct Session {
  int srcFd = -1;
  int dstFd = -1;
  OH_AVSource *source = nullptr;
  OH_AVDemuxer *demuxer = nullptr;
  OH_AVCodec *decoder = nullptr;
  OH_AVCodec *encoder = nullptr;
  OH_AVMuxer *muxer = nullptr;
  bool muxerStarted = false;
  OH_AVBuffer *audioBuffer = nullptr;
  bool heldDecoderOutput = false;
  uint32_t heldDecoderIndex = 0;
  std::string discardPath;

  bool CloseSource() {
    bool decoderClosed = true;
    if (decoder != nullptr) {
      if (heldDecoderOutput) { OH_VideoDecoder_FreeOutputBuffer(decoder, heldDecoderIndex);heldDecoderOutput = false; }
      OH_VideoDecoder_Stop(decoder);
      decoderClosed = OH_VideoDecoder_Destroy(decoder) == AV_ERR_OK;
      // 无论销毁是否返回错误都立即置空，保证幂等，防止 ~Session 再次销毁同一句柄。
      decoder = nullptr;
    }
    if (demuxer != nullptr) { OH_AVDemuxer_Destroy(demuxer);demuxer = nullptr; }
    if (source != nullptr) { OH_AVSource_Destroy(source);source = nullptr; }
    if (srcFd >= 0) { close(srcFd);srcFd = -1; }
    // Decoder input buffers already own copied samples. A codec shutdown error
    // must not strand our independently owned demuxer, source and descriptor.
    return decoderClosed;
  }

  ~Session() {
    CloseSource();
    if (encoder != nullptr) {
      OH_VideoEncoder_Stop(encoder);
      OH_VideoEncoder_Destroy(encoder);
    }
    if (muxer != nullptr) {
      if (muxerStarted) {
        OH_AVMuxer_Stop(muxer);
      }
      OH_AVMuxer_Destroy(muxer);
    }
    if (audioBuffer != nullptr) {
      OH_AVBuffer_Destroy(audioBuffer);
    }
    if (dstFd >= 0) {
      close(dstFd);
    }
    if (!discardPath.empty()) unlink(discardPath.c_str());
  }
};

/** 把显示坐标映射回原始帧坐标：显示 = 原始帧顺时针旋转 rotation 度。 */
void BuildMaps(const ClipRequest &req, int rotation, int rawW, int rawH, AxisMap &colMap, AxisMap &rowMap,
               bool &swapAxes) {
  // 显示坐标系中的采样位置：dx = srcX + (ox - dstX + 0.5) * srcW / dstW - 0.5
  const double sx = req.srcW / std::max(1.0, static_cast<double>(req.dstW));
  const double sy = req.srcH / std::max(1.0, static_cast<double>(req.dstH));
  swapAxes = (rotation == 90 || rotation == 270);
  auto fill = [](AxisMap &map, int count, double origin, double scale, bool flip, int limit) {
    map.index0.resize(count);
    map.frac.resize(count);
    for (int i = 0; i < count; ++i) {
      double d = origin + (i + 0.5) * scale - 0.5;
      if (flip) {
        d = (limit - 1) - d;
      }
      d = std::max(0.0, std::min(static_cast<double>(limit - 1), d));
      int base = static_cast<int>(std::floor(d));
      if (base >= limit - 1) {
        base = std::max(0, limit - 2);
      }
      double f = d - base;
      map.index0[i] = base;
      map.frac[i] = static_cast<uint16_t>(std::lround(std::min(1.0, std::max(0.0, f)) * 256.0));
    }
  };
  // 输出列 ox 对应显示 dx；输出行 oy 对应显示 dy。
  // r=0:   rawCol=dx,        rawRow=dy
  // r=90:  rawCol=dy,        rawRow=rawH-1-dx
  // r=180: rawCol=rawW-1-dx, rawRow=rawH-1-dy
  // r=270: rawCol=rawW-1-dy, rawRow=dx
  if (rotation == 90) {
    fill(colMap, req.dstW, req.srcX, sx, true, rawH);   // ox → rawRow
    fill(rowMap, req.dstH, req.srcY, sy, false, rawW);  // oy → rawCol
  } else if (rotation == 270) {
    fill(colMap, req.dstW, req.srcX, sx, false, rawH);  // ox → rawRow
    fill(rowMap, req.dstH, req.srcY, sy, true, rawW);   // oy → rawCol
  } else if (rotation == 180) {
    fill(colMap, req.dstW, req.srcX, sx, true, rawW);
    fill(rowMap, req.dstH, req.srcY, sy, true, rawH);
  } else {
    fill(colMap, req.dstW, req.srcX, sx, false, rawW);
    fill(rowMap, req.dstH, req.srcY, sy, false, rawH);
  }
}

inline uint8_t Bilinear(const uint8_t *p, int stride, int x, int y, int fx, int fy) {
  const uint8_t *r0 = p + static_cast<size_t>(y) * stride + x;
  const uint8_t *r1 = r0 + stride;
  int top = r0[0] * (256 - fx) + r0[1] * fx;
  int bottom = r1[0] * (256 - fx) + r1[1] * fx;
  return static_cast<uint8_t>((top * (256 - fy) + bottom * fy + 32768) >> 16);
}

/** 把一帧 NV12 源画面渲染到 NV12 画布（画布外区域填黑）。 */
void RenderFrame(const Plane &srcY, const Plane &srcUV, uint8_t *dst, int dstStride, int dstSlice,
                 const ClipRequest &req, const AxisMap &colMap, const AxisMap &rowMap, bool swapAxes, uint8_t blackY) {
  uint8_t *dstY = dst;
  uint8_t *dstUV = dst + static_cast<size_t>(dstStride) * dstSlice;
  // 仅当目标未覆盖完整画布时填黑（黑色随视频范围取 Y=0/16，UV=128）。
  if (!(req.dstX == 0 && req.dstY == 0 && req.dstW == req.outW && req.dstH == req.outH)) {
    for (int y = 0; y < req.outH; ++y) {
      std::memset(dstY + static_cast<size_t>(y) * dstStride, blackY, req.outW);
    }
    for (int y = 0; y < req.outH / 2; ++y) {
      std::memset(dstUV + static_cast<size_t>(y) * dstStride, 128, req.outW);
    }
  }
  const int32_t *colIdx = colMap.index0.data();
  const uint16_t *colFrac = colMap.frac.data();
  const int32_t *rowIdx = rowMap.index0.data();
  const uint16_t *rowFrac = rowMap.frac.data();
  // 将 swapAxes 判断提到像素内循环外，减少逐像素分支开销。
  if (swapAxes) {
    for (int oy = 0; oy < req.dstH; ++oy) {
      uint8_t *row = dstY + static_cast<size_t>(req.dstY + oy) * dstStride + req.dstX;
      const int col = rowIdx[oy];
      const int fx = rowFrac[oy];
      for (int ox = 0; ox < req.dstW; ++ox) {
        row[ox] = Bilinear(srcY.data, srcY.stride, col, colIdx[ox], fx, colFrac[ox]);
      }
    }
    // 色度：半分辨率最近邻采样。
    for (int oy = 0; oy < req.dstH / 2; ++oy) {
      uint8_t *row = dstUV + static_cast<size_t>((req.dstY / 2) + oy) * dstStride + (req.dstX & ~1);
      const int my = std::min(req.dstH - 1, oy * 2);
      const int colEven = rowIdx[my] & ~1;
      for (int ox = 0; ox < req.dstW / 2; ++ox) {
        const int mx = std::min(req.dstW - 1, ox * 2);
        const uint8_t *s = srcUV.data + static_cast<size_t>(colIdx[mx] / 2) * srcUV.stride + colEven;
        row[ox * 2] = s[0];
        row[ox * 2 + 1] = s[1];
      }
    }
  } else {
    for (int oy = 0; oy < req.dstH; ++oy) {
      uint8_t *row = dstY + static_cast<size_t>(req.dstY + oy) * dstStride + req.dstX;
      const int line = rowIdx[oy];
      const int fy = rowFrac[oy];
      const uint8_t *srcRow0 = srcY.data + static_cast<size_t>(line) * srcY.stride;
      const uint8_t *srcRow1 = srcRow0 + srcY.stride;
      for (int ox = 0; ox < req.dstW; ++ox) {
        const int col = colIdx[ox];
        const int fx = colFrac[ox];
        const int top = srcRow0[col] * (256 - fx) + srcRow0[col + 1] * fx;
        const int bottom = srcRow1[col] * (256 - fx) + srcRow1[col + 1] * fx;
        row[ox] = static_cast<uint8_t>((top * (256 - fy) + bottom * fy + 32768) >> 16);
      }
    }
    // 色度：半分辨率最近邻采样。
    for (int oy = 0; oy < req.dstH / 2; ++oy) {
      uint8_t *row = dstUV + static_cast<size_t>((req.dstY / 2) + oy) * dstStride + (req.dstX & ~1);
      const int my = std::min(req.dstH - 1, oy * 2);
      const uint8_t *uvLine = srcUV.data + static_cast<size_t>(rowIdx[my] / 2) * srcUV.stride;
      for (int ox = 0; ox < req.dstW / 2; ++ox) {
        const int mx = std::min(req.dstW - 1, ox * 2);
        const uint8_t *s = uvLine + (colIdx[mx] & ~1);
        row[ox * 2] = s[0];
        row[ox * 2 + 1] = s[1];
      }
    }
  }
}

}  // namespace

ClipResult ExportClip(const ClipRequest &requested) {
  ClipRequest req = requested;
  ClipResult result;
  g_progressPermille.store(0);
  if (req.startMs < 0 || req.endMs <= req.startMs || req.endMs > 86400000 ||
      !ColorTimelineOffsetValid(req.inputTimelineOffsetUs)) {
    result.code = "badRange";result.message = "源时间范围或预处理时间偏移无效";return result;
  }
  const bool crossfade = req.crossfadeMs > 0;
  const bool streaming = req.highFrameRate && !req.systemBudget;
  if (req.inspectHead && (!streaming || req.keepAudio || req.crossfadeMs <= 0 || req.crossfadeMs > 1500)) {
    result.code = "badRange";result.message = "过渡容量检查参数无效";return result;
  }
  if (req.motionInterpolation && (!streaming || req.keepAudio)) {
    result.code = "badRange";result.message = "运动补帧需要无声30/60fps视频导出";return result;
  }
  if (req.crossfadeMs < 0 || (crossfade && (!req.highFrameRate || req.systemBudget || req.keepAudio ||
      req.startMs < 0 || req.endMs > 86400000 || req.startMs >= req.endMs ||
      req.endMs - req.startMs > 300000))) {
    result.code = "badRange";result.message = "首尾溶解需要无声30/60fps及5分钟以内的源周期";return result;
  }
  if (req.highFrameRate && (req.maxFps != 30.0 && req.maxFps != 60.0)) {
    result.code = "badRange";
    result.message = "高帧率导出请选择 30 或 60 fps";
    return result;
  }
  if (req.systemBudget && (req.highFrameRate || !(req.maxFps >= 0.5 && req.maxFps <= kMaxOutputFps))) {
    result.code = "badRange";
    result.message = "系统帧预算模式的帧率需在 0.5–30 fps";
    return result;
  }
  const int64_t clipLimit = req.highFrameRate ? kMaxSmoothClipUs : (req.systemBudget ? kMaxSystemClipUs : kMaxClipUs);
  const int frameLimit = req.highFrameRate ? kMaxSmoothFrames : (req.systemBudget ? kMaxSystemFrames : kMaxFrames);
  Session s;

  s.srcFd = open(req.srcPath.c_str(), O_RDONLY | O_CLOEXEC);
  if (s.srcFd < 0) {
    result.code = "sourceUnreadable";
    result.message = "无法读取源视频";
    return result;
  }
  struct stat st {};
  if (fstat(s.srcFd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
    result.code = "sourceUnreadable";
    result.message = "源视频文件无效或不可读取";
    return result;
  }
  s.source = OH_AVSource_CreateWithFD(s.srcFd, 0, st.st_size);
  if (s.source == nullptr) {
    result.code = "sourceUnreadable";
    result.message = "源视频格式无法解析";
    return result;
  }
  s.demuxer = OH_AVDemuxer_CreateWithSource(s.source);
  if (s.demuxer == nullptr) {
    result.code = "sourceUnreadable";
    result.message = "无法创建视频解封装器";
    return result;
  }
  OH_AVFormat *srcFmt = OH_AVSource_GetSourceFormat(s.source);
  int trackCount = FormatInt(srcFmt, OH_MD_KEY_TRACK_COUNT, 0);
  int64_t durationUs = FormatLong(srcFmt, OH_MD_KEY_DURATION, 0);
  if (srcFmt != nullptr) {
    OH_AVFormat_Destroy(srcFmt);
  }
  int videoTrack = -1;
  int audioTrack = -1;
  std::string videoMime;
  int rawW = 0;
  int rawH = 0;
  int rotation = 0;
  double fps = 30.0;
  int colorMatrix = -1;
  int colorPrimaries = -1;
  int colorTransfer = -1;
  int colorRange = 0;
  for (int i = 0; i < trackCount; ++i) {
    OH_AVFormat *tf = OH_AVSource_GetTrackFormat(s.source, i);
    int type = FormatInt(tf, OH_MD_KEY_TRACK_TYPE, -1);
    if (type == MEDIA_TYPE_VID && videoTrack < 0) {
      videoTrack = i;
      videoMime = FormatString(tf, OH_MD_KEY_CODEC_MIME);
      rawW = FormatInt(tf, OH_MD_KEY_WIDTH, 0);
      rawH = FormatInt(tf, OH_MD_KEY_HEIGHT, 0);
      rotation = ((FormatInt(tf, OH_MD_KEY_ROTATION, 0) % 360) + 360) % 360;
      fps = FormatDouble(tf, OH_MD_KEY_FRAME_RATE, 30.0);
      colorMatrix = FormatInt(tf, OH_MD_KEY_MATRIX_COEFFICIENTS, -1);
      colorPrimaries = FormatInt(tf, OH_MD_KEY_COLOR_PRIMARIES, -1);
      colorTransfer = FormatInt(tf, OH_MD_KEY_TRANSFER_CHARACTERISTICS, -1);
      colorRange = FormatInt(tf, OH_MD_KEY_RANGE_FLAG, 0);
    } else if (type == MEDIA_TYPE_AUD && audioTrack < 0) {
      std::string mime = FormatString(tf, OH_MD_KEY_CODEC_MIME);
      if (mime == OH_AVCODEC_MIMETYPE_AUDIO_AAC) {
        audioTrack = i;
      }
    }
    if (tf != nullptr) {
      OH_AVFormat_Destroy(tf);
    }
  }
  if (videoTrack < 0 || rawW < 2 || rawH < 2 || videoMime.empty()) {
    result.code = "noVideo";
    result.message = "源文件没有可用的视频轨";
    return result;
  }
  if (rotation != 0 && rotation != 90 && rotation != 180 && rotation != 270) {
    rotation = 0;
  }

  // 片段范围校验：开始 < 结束，不超过源时长，不超过 3 秒。
  int64_t startUs = std::max<int64_t>(0, req.startMs * 1000);
  int64_t endUs = req.endMs * 1000;
  if (durationUs > 0) {
    endUs = ColorSourceEndUs(endUs, durationUs, req.inputTimelineOffsetUs);
  }
  if (endUs - startUs > clipLimit) {
    endUs = startUs + clipLimit;
  }
  if (endUs < startUs + (streaming ? 50000 : 100000)) {
    result.code = "badRange";
    result.message = "片段太短或范围无效";
    return result;
  }
  const int64_t gridSourceUs = streaming ? CfrSourceDurationUs(startUs, endUs, req.endMs) : endUs - startUs;
  if (streaming && gridSourceUs <= 0) {
    result.code = "sourceRangeChanged";result.message = "源视频时长已变化，请重新打开转换页";return result;
  }
  if (req.outW < 64 || req.outH < 64 || req.outW > kMaxOutputDimension || req.outH > kMaxOutputDimension ||
      req.outW % 2 != 0 || req.outH % 2 != 0 || req.dstW < 2 || req.dstH < 2 ||
      req.dstX < 0 || req.dstY < 0 || req.dstW > req.outW || req.dstH > req.outH ||
      req.dstX > req.outW - req.dstW || req.dstY > req.outH - req.dstH ||
      !std::isfinite(req.srcX) || !std::isfinite(req.srcY) || !std::isfinite(req.srcW) || !std::isfinite(req.srcH) ||
      req.srcX < 0 || req.srcY < 0 || req.srcW <= 0 || req.srcH <= 0) {
    result.code = "badLayout";
    result.message = "画面参数无效";
    return result;
  }

  OH_AVDemuxer_SelectTrackByID(s.demuxer, videoTrack);
  bool keepAudio = req.keepAudio && audioTrack >= 0;
  if (keepAudio) {
    OH_AVDemuxer_SelectTrackByID(s.demuxer, audioTrack);
  }
  OH_AVDemuxer_SeekToTime(s.demuxer, std::max<int64_t>(0, (startUs - req.inputTimelineOffsetUs) / 1000), SEEK_MODE_PREVIOUS_SYNC);

  // 解码器：同步模式，NV12 缓冲输出。
  s.decoder = OH_VideoDecoder_CreateByMime(videoMime.c_str());
  if (s.decoder == nullptr) {
    result.code = "codecUnsupported";
    result.message = "设备不支持解码该视频编码";
    return result;
  }
  OH_AVFormat *decFmt = OH_AVFormat_Create();
  if (decFmt == nullptr) {
    result.code = "codecUnsupported";
    result.message = "无法创建视频解码格式对象";
    return result;
  }
  OH_AVFormat_SetIntValue(decFmt, OH_MD_KEY_WIDTH, rawW);
  OH_AVFormat_SetIntValue(decFmt, OH_MD_KEY_HEIGHT, rawH);
  OH_AVFormat_SetIntValue(decFmt, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
  OH_AVFormat_SetIntValue(decFmt, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
  if (!CopyDecoderCodecConfig(s.source, videoTrack, decFmt)) {
    OH_AVFormat_Destroy(decFmt);result.code = "sourceUnreadable";result.message = "视频解码初始化数据不完整";return result;
  }
  int decCfg = OH_VideoDecoder_Configure(s.decoder, decFmt);
  OH_AVFormat_Destroy(decFmt);
  if (decCfg != AV_ERR_OK || OH_VideoDecoder_Prepare(s.decoder) != AV_ERR_OK ||
      OH_VideoDecoder_Start(s.decoder) != AV_ERR_OK) {
    result.code = "codecUnsupported";
    result.message = "视频解码器启动失败";
    return result;
  }

  // The demuxer can omit VUI colors. Decode first, retain that first buffer,
  // and configure the encoder from the actual NV12 output description.
  const DecoderStartup primed = PrimeVideoDecoder(s.decoder, s.demuxer, videoTrack, endUs - req.inputTimelineOffsetUs, g_cancel);
  if (primed.status != DecoderStartStatus::Ok) {
    result.code = primed.status == DecoderStartStatus::Cancelled ? "cancelled" : "sourceUnreadable";
    result.message = primed.status == DecoderStartStatus::Cancelled ? "已取消" : "无法读取源视频的首帧，请重试或更换来源";
    return result;
  }
  s.heldDecoderOutput = true;s.heldDecoderIndex = primed.outputIndex;
  if (primed.matrix > 0 && primed.matrix != 2) colorMatrix = primed.matrix;
  if (primed.primaries > 0 && primed.primaries != 2) colorPrimaries = primed.primaries;
  if (primed.transfer > 0 && primed.transfer != 2) colorTransfer = primed.transfer;
  if (primed.range == 0 || primed.range == 1) colorRange = primed.range;
  if (colorTransfer == TRANSFER_CHARACTERISTIC_PQ || colorTransfer == TRANSFER_CHARACTERISTIC_HLG) {
    if (req.colorPrepared || !s.CloseSource()) {
      result.code = "colorPrepareFailed";result.message = "无法安全切换HDR颜色转换流程";return result;
    }
    const std::string temporary = UniqueTempPath(req.dstPath, ".sdr-source", ".mp4");
    VideoColorRequest color; color.srcPath = req.srcPath;color.dstPath = temporary;
    color.startMs = std::max<int64_t>(0, (startUs - req.inputTimelineOffsetUs) / 1000);
    const int64_t rawEndMs = (endUs - req.inputTimelineOffsetUs + 999) / 1000;
    color.endMs = std::min<int64_t>({rawEndMs, color.startMs + 300000, 86400000});
    if (color.endMs <= color.startMs) {
      result.code = "badRange";result.message = "HDR 转换时间范围无效";return result;
    }
    color.keepAudio = req.keepAudio;
    const auto prepared = PrepareVideoColor(color);
    if (!prepared.ok || !prepared.prepared) {
      result.code = prepared.ok ? "sourceRangeChanged" : prepared.code;
      result.message = prepared.ok ? "源视频色彩已变化，请重新打开转换页" : prepared.message;return result;
    }
    struct RemovePrepared { std::string path;~RemovePrepared() { unlink(path.c_str()); } } owned {temporary};
    ClipRequest child = req;child.srcPath = temporary;child.colorPrepared = true;
    const bool turned = prepared.rotation == 90 || prepared.rotation == 270;
    const double scaleX = turned ? prepared.height / static_cast<double>(rawH) : prepared.width / static_cast<double>(rawW);
    const double scaleY = turned ? prepared.width / static_cast<double>(rawW) : prepared.height / static_cast<double>(rawH);
    child.srcX *= scaleX;child.srcW *= scaleX;
    child.srcY *= scaleY;child.srcH *= scaleY;
    child.inputTimelineOffsetUs += prepared.timelineOffsetUs;
    result = ExportClip(child);result.hdrToneMapped = result.ok;return result;
  }
  const uint8_t blackY = colorRange == 1 ? 0 : 16;
  OH_AVBuffer *firstBuffer = OH_VideoDecoder_GetOutputBuffer(s.decoder, primed.outputIndex);
  OH_NativeBuffer *firstNative = firstBuffer ? OH_AVBuffer_GetNativeBuffer(firstBuffer) : nullptr;
  if (firstNative) {
    OH_NativeBuffer_Config config {};OH_NativeBuffer_GetConfig(firstNative, &config);
    OH_NativeBuffer_Unreference(firstNative);
    if (config.format != NATIVEBUFFER_PIXEL_FMT_YCBCR_420_SP) {
      result.code = "colorSourceUnsupported";result.message = "解码像素格式不受支持，未生成颜色错误的成品";return result;
    }
  }

  // Preserve the frame grid and source crop if the device needs an aligned or smaller canvas.
  const double outFps = streaming ? req.maxFps :
    std::min(req.highFrameRate || req.systemBudget ? req.maxFps : kMaxOutputFps, fps > 1.0 ? fps : 30.0);
  const bool hd = rawW >= 1280 || rawH >= 720;
  const bool knownMatrix = colorMatrix == MATRIX_COEFFICIENT_BT709 || colorMatrix == MATRIX_COEFFICIENT_BT601_625 ||
    colorMatrix == MATRIX_COEFFICIENT_BT601_525;
  const int matrix = knownMatrix ? colorMatrix : (hd ? MATRIX_COEFFICIENT_BT709 : MATRIX_COEFFICIENT_BT601_525);
  const bool is709 = matrix == MATRIX_COEFFICIENT_BT709;
  const bool knownPrimaries = colorPrimaries == COLOR_PRIMARY_BT709 || colorPrimaries == COLOR_PRIMARY_BT601_625 ||
    colorPrimaries == COLOR_PRIMARY_BT601_525;
  const bool knownTransfer = colorTransfer == TRANSFER_CHARACTERISTIC_BT709 || colorTransfer == TRANSFER_CHARACTERISTIC_BT601;
  const EncoderColor color {colorRange == 1 ? 1 : 0, matrix,
    knownPrimaries ? colorPrimaries : (is709 ? COLOR_PRIMARY_BT709 : COLOR_PRIMARY_BT601_525),
    knownTransfer ? colorTransfer : (is709 ? TRANSFER_CHARACTERISTIC_BT709 : TRANSFER_CHARACTERISTIC_BT601)};
  const double pictureFraction = req.highFrameRate ?
    (req.dstW * static_cast<double>(req.dstH)) / (req.outW * static_cast<double>(req.outH)) : 1.0;
  const int64_t encodedMs = std::max<int64_t>(1, (gridSourceUs + 999) / 1000 - req.crossfadeMs);
  EncoderSize size {req.outW, req.outH};
  s.encoder = StartMotionEncoder(size, {outFps, pictureFraction, req.systemBudget ? 1500000.0 : 4000000.0,
    req.highQuality, encodedMs, streaming}, color, result);
  if (s.encoder == nullptr) return result;
  ResizeEncoderCanvas(req, size);
  OH_AVFormat *encIn = OH_VideoEncoder_GetInputDescription(s.encoder);
  int encStride = FormatInt(encIn, OH_MD_KEY_VIDEO_STRIDE, req.outW);
  int encSlice = FormatInt(encIn, OH_MD_KEY_VIDEO_SLICE_HEIGHT, req.outH);
  if (encIn != nullptr) {
    OH_AVFormat_Destroy(encIn);
  }
  encStride = std::max(encStride, req.outW);
  encSlice = std::max(encSlice, req.outH);
  const size_t frameBytes = static_cast<size_t>(encStride) * encSlice * 3 / 2;
  LoopCrossfade overlap;
  HeadSpoolOptions headSpool;
  headSpool.path = UniqueTempPath(req.dstPath, ".headcache", "");
  headSpool.cancelled = []() { return g_cancel.load(); };
  if (streaming && !overlap.Configure(gridSourceUs, req.crossfadeMs, outFps, frameBytes, true, &headSpool)) {
    result.code = crossfade ? "crossfadeLimit" : "resampleRequired";
    result.message = "当前周期超出帧缓存或帧网格预算，请缩短过渡或调整源区间";return result;
  }

  // 封装器。
  s.dstFd = open(req.dstPath.c_str(), O_CREAT | O_TRUNC | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0644);
  if (s.dstFd < 0) {
    result.code = "storage";
    result.message = "无法创建输出文件";
    return result;
  }
  // 所有导出模式在未完成封装前均注册清理路径，避免失败或取消残留损坏文件。
  s.discardPath = req.dstPath;
  s.muxer = OH_AVMuxer_Create(s.dstFd, AV_OUTPUT_FORMAT_MPEG_4);
  if (s.muxer == nullptr) {
    result.code = "storage";
    result.message = "无法创建 MP4 封装";
    return result;
  }
  int32_t muxVideo = -1;
  OH_AVFormat *vfmt = OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, req.outW, req.outH);
  if (vfmt == nullptr) {
    result.code = "storage";
    result.message = "无法创建视频轨格式对象";
    return result;
  }
  OH_AVFormat_SetDoubleValue(vfmt, OH_MD_KEY_FRAME_RATE, outFps);
  int addV = OH_AVMuxer_AddTrack(s.muxer, &muxVideo, vfmt);
  OH_AVFormat_Destroy(vfmt);
  if (addV != AV_ERR_OK) {
    result.code = "storage";
    result.message = "无法写入视频轨";
    return result;
  }
  int32_t muxAudio = -1;
  if (keepAudio) {
    OH_AVFormat *af = OH_AVSource_GetTrackFormat(s.source, audioTrack);
    if (af == nullptr || OH_AVMuxer_AddTrack(s.muxer, &muxAudio, af) != AV_ERR_OK) {
      keepAudio = false;   // 音轨格式不被接受时生成无声视频，不报错。
      muxAudio = -1;
    }
    if (af != nullptr) {
      OH_AVFormat_Destroy(af);
    }
  }
  // 与相机动态照片一致的文件级元数据（真机对比：相机视频带 moov 级 mdta 键 com.openharmony.covertime，
  // 系统壁纸编辑器的“慢动作/动态照片”离线算法读不到封面时间就放弃动态效果，只显示静态封面）。
  OH_AVMuxer_SetRotation(s.muxer, 0);
  OH_AVFormat *meta = OH_AVFormat_Create();
  if (meta != nullptr) {
    double coverRel = std::max(0.0, std::min(req.coverMs, static_cast<double>(endUs - startUs) / 1000.0 - 1.0));
    OH_AVFormat_SetFloatValue(meta, "com.openharmony.covertime", static_cast<float>(coverRel));
    OH_AVFormat_SetStringValue(meta, "com.openharmony.starttime", std::to_string(req.startEpochMs).c_str());
    OH_AVFormat_SetStringValue(meta, "com.openharmony.videoId", req.videoId.c_str());
    int metaRet = OH_AVMuxer_SetFormat(s.muxer, meta);
    OH_LOG_INFO(LOG_APP, "moov meta covertime=%{public}f ret=%{public}d", coverRel, metaRet);
    OH_AVFormat_Destroy(meta);
  }
  if (OH_AVMuxer_Start(s.muxer) != AV_ERR_OK) {
    result.code = "storage";
    result.message = "无法开始写入 MP4";
    return result;
  }
  s.muxerStarted = true;

  AxisMap colMap;
  AxisMap rowMap;
  bool swapAxes = false;
  BuildMaps(req, rotation, rawW, rawH, colMap, rowMap, swapAxes);

  int decStride = std::max(rawW, primed.stride);
  int decSlice = std::max(rawH, primed.slice);
  bool inputEos = primed.inputEos;
  bool decoderDone = false;
  bool encoderEosSent = false;
  bool encoderDone = false;
  int64_t nextKeepUs = startUs;
  const int64_t frameUs = static_cast<int64_t>(1000000.0 / outFps);
  int framesWritten = 0;
  int idleLoops = 0;
  int64_t lastOutPts = -1;
  // 帧融合：在输出分辨率上累加窗口内的源帧，窗口结束时求平均再编码。
  const bool blending = req.systemBudget && std::isfinite(req.motionBlur) && req.motionBlur > 0.001;
  const int64_t blendUs = blending ? static_cast<int64_t>(std::min(1.0, req.motionBlur) * frameUs) : 0;
  std::vector<uint8_t> scratch(blending || streaming ? frameBytes : 0);
  std::unique_ptr<StreamFrameInterpolator> interpolation;
  std::vector<uint8_t> incomingFrame;
  if (req.motionInterpolation) {
    const bool supportedColor = (colorMatrix == MATRIX_COEFFICIENT_BT709 || colorMatrix == MATRIX_COEFFICIENT_BT601_525 ||
      colorMatrix == MATRIX_COEFFICIENT_BT601_625) &&
      (colorTransfer == TRANSFER_CHARACTERISTIC_BT709 || colorTransfer == TRANSFER_CHARACTERISTIC_BT601);
    try {
      interpolation.reset(new StreamFrameInterpolator(req.outW, req.outH, encStride, encSlice,
        colorMatrix == MATRIX_COEFFICIENT_BT709 ? Nv12Matrix::Bt709 : Nv12Matrix::Bt601, colorRange == 1, supportedColor));
      // 仅在补帧器处于启用态时分配第二帧缓冲，避免禁用时浪费整帧内存。
      if (interpolation->Enabled()) {
        incomingFrame.resize(frameBytes);
      }
    } catch (const std::bad_alloc&) {
      interpolation.reset();
      std::vector<uint8_t>().swap(incomingFrame);
      result.interpolationFallback = "interpolationMemory";
    }
  }
  // 使用 uint32_t 累加器，防止长融合窗口（>257 帧）时 uint16_t 溢出。
  std::vector<uint32_t> acc(blending ? frameBytes : 0);
  int accCount = 0;
  int windowsStarted = 0;
  int64_t accPts = 0;
  int64_t accEndUs = 0;
  bool renderedCrossfade = false;
  int prerollFrames = 0;
  int64_t previousDecodedPts = -1;
  int64_t previousRenderedPts = -1;
  int64_t renderedGeneration = 0;
  bool writeFailed = false;
  bool outputWritten = false;
  bool inspectionReady = false;
  bool reportedHeadSpool = false;
  // 统一校验解码输出缓冲：先判空指针再加 offset，防止非法偏移或缓冲越界。
  const auto validDecodedBuffer = [&](OH_AVBuffer *buf, const OH_AVCodecBufferAttr &attr, const uint8_t *&baseOut) -> bool {
    baseOut = nullptr;
    if (buf == nullptr || attr.offset < 0 || decStride < rawW || decSlice < rawH) {
      return false;
    }
    const uint8_t *rawBase = OH_AVBuffer_GetAddr(buf);
    const int32_t capacity = OH_AVBuffer_GetCapacity(buf);
    const int64_t needed = static_cast<int64_t>(decStride) * decSlice * 3 / 2;
    if (rawBase == nullptr || capacity <= 0 || attr.offset > capacity || needed <= 0 ||
        needed > static_cast<int64_t>(capacity) - static_cast<int64_t>(attr.offset)) {
      return false;
    }
    baseOut = rawBase + attr.offset;
    return true;
  };
  // 把一帧已渲染的 NV12 画布送入编码器；等待输入缓冲时同时排空输出，避免互相等待。
  auto pushRendered = [&](const uint8_t *data, int64_t outPtsIn) -> bool {
    uint32_t eidx = 0;
    int waits = 0;
    int eq = AV_ERR_TRY_AGAIN_LATER;
    while ((eq = OH_VideoEncoder_QueryInputBuffer(s.encoder, &eidx, kQueryTimeoutUs)) != AV_ERR_OK &&
           waits < 500 && !g_cancel.load()) {
      ++waits;
      uint32_t x = 0;
      if (OH_VideoEncoder_QueryOutputBuffer(s.encoder, &x, 0) == AV_ERR_OK) {
        OH_AVBuffer *eb = OH_VideoEncoder_GetOutputBuffer(s.encoder, x);
        if (eb != nullptr) {
          OH_AVCodecBufferAttr eattr {};
          if (OH_AVBuffer_GetBufferAttr(eb, &eattr) == AV_ERR_OK &&
              (eattr.flags & AVCODEC_BUFFER_FLAGS_EOS) == 0 && eattr.size > 0) {
            if (OH_AVMuxer_WriteSampleBuffer(s.muxer, muxVideo, eb) != AV_ERR_OK) writeFailed = true;
            else outputWritten = true;
          }
        }
        OH_VideoEncoder_FreeOutputBuffer(s.encoder, x);
      }
    }
    if (eq != AV_ERR_OK || writeFailed) {
      return false;
    }
    OH_AVBuffer *ib = OH_VideoEncoder_GetInputBuffer(s.encoder, eidx);
    uint8_t *ibAddr = ib != nullptr ? OH_AVBuffer_GetAddr(ib) : nullptr;
    if (ib == nullptr || ibAddr == nullptr ||
        OH_AVBuffer_GetCapacity(ib) < static_cast<int32_t>(frameBytes)) {
      if (ib != nullptr && ibAddr != nullptr) {
        OH_AVCodecBufferAttr iattr {};
        OH_AVBuffer_SetBufferAttr(ib, &iattr);
        OH_VideoEncoder_PushInputBuffer(s.encoder, eidx);
      }
      return false;
    }
    std::memcpy(ibAddr, data, frameBytes);
    int64_t outPts = outPtsIn <= lastOutPts ? lastOutPts + 1 : outPtsIn;
    lastOutPts = outPts;
    OH_AVCodecBufferAttr iattr {};
    iattr.pts = outPts;
    iattr.size = static_cast<int32_t>(frameBytes);
    iattr.offset = 0;
    iattr.flags = AVCODEC_BUFFER_FLAGS_NONE;
    if (OH_AVBuffer_SetBufferAttr(ib, &iattr) != AV_ERR_OK ||
        OH_VideoEncoder_PushInputBuffer(s.encoder, eidx) != AV_ERR_OK) return false;
    ++framesWritten;
    return true;
  };
  auto flushBlend = [&]() -> bool {
    if (accCount <= 0) {
      return true;
    }
    const uint32_t half = static_cast<uint32_t>(accCount) / 2;
    for (size_t i = 0; i < frameBytes; ++i) {
      scratch[i] = static_cast<uint8_t>((acc[i] + half) / static_cast<uint32_t>(accCount));
    }
    accCount = 0;
    return pushRendered(scratch.data(), accPts);
  };
  auto overlapFailure = [&](const char *code, const char *message) {
    if (req.inspectHead && !g_cancel.load() && (inspectionReady || overlap.CapacityExceeded())) {
      result.ok = true;result.code = "headInspected";result.message.clear();
      result.maxTransitionMs = static_cast<int>(std::min<int64_t>(req.crossfadeMs,
        static_cast<int64_t>(std::floor(overlap.Next() * 1000.0 / outFps))));
      result.headFrames = overlap.HeadFrames();result.inspectedFrames = overlap.Next();
      result.cachedFrames = overlap.CachedHeadFrames();result.frameBytes = static_cast<int>(frameBytes);
      result.headMemoryBytes = overlap.HeadMemoryBytes();result.headSpoolBytes = overlap.HeadSpoolBytes();
      result.headAnonymous = overlap.HeadAnonymous();result.headSpoolFallback = overlap.HeadSpoolFallback();
      result.width = req.outW;result.height = req.outH;
      OH_LOG_INFO(LOG_APP, "head inspected maxMs=%{public}d logical=%{public}d cached=%{public}d frameBytes=%{public}d memoryBytes=%{public}lld spoolBytes=%{public}lld anonymous=%{public}d spoolFallback=%{public}d",
        result.maxTransitionMs, result.inspectedFrames, result.cachedFrames, result.frameBytes,
        static_cast<long long>(result.headMemoryBytes), static_cast<long long>(result.headSpoolBytes),
        result.headAnonymous, result.headSpoolFallback);
      return;
    }
    result.code = g_cancel.load() ? "cancelled" : overlap.CapacityExceeded() ? "crossfadeLimit" :
      overlap.StorageFailed() ? "headStorageFailed" :
      overlap.Failed() ? "frameAllocationFailed" : code;
    result.message = g_cancel.load() ? "已取消" : overlap.CapacityExceeded() ?
      "当前过渡需要的独立帧超出缓存预算，请缩短过渡" : overlap.StorageFailed() ?
      "过渡工作文件读写失败，请清理空间后重试" : overlap.Failed() ? "过渡帧分配失败，请稍后重试" : message;
  };
  auto consumeOverlap = [&](const uint8_t *midpoint = nullptr) -> bool {
    if (g_cancel.load()) return false;
    // Stop before the first output sample. Session owns and removes the small
    // temporary muxer file; no encoded result or user asset is retained.
    if (req.inspectHead && overlap.Next() >= overlap.HeadFrames()) { inspectionReady = true;return false; }
    const uint8_t *frame = overlap.Consume(midpoint ? midpoint : scratch.data(), midpoint ? -1 : renderedGeneration);
    if (!reportedHeadSpool && overlap.HeadAnonymous()) {
      reportedHeadSpool = true;
      OH_LOG_INFO(LOG_APP, "head spool active memoryBytes=%{public}lld spoolBytes=%{public}lld anonymous=1",
        static_cast<long long>(overlap.HeadMemoryBytes()), static_cast<long long>(overlap.HeadSpoolBytes()));
    }
    if (overlap.Failed()) return false;
    if (!frame) return true;
    if (!pushRendered(frame, overlap.OutputTimeUs())) return false;
    if (midpoint) ++result.interpolatedFrames;
    return true;
  };

  while (!encoderDone) {
    if (g_cancel.load()) {
      result.code = "cancelled";
      result.message = "已取消";
      return result;
    }
    // 仅在写入过编码样本后再执行 fstat 检查大小上限，避免空转时高频系统调用。
    if (req.highFrameRate && outputWritten) {
      outputWritten = false;
      struct stat outputStat {};
      if (fstat(s.dstFd, &outputStat) != 0 || outputStat.st_size > 63LL * 1024 * 1024) {
        result.code = "outputLimit";
        result.message = "高帧率片段超过 64 MiB 上限，请缩短时长";
        return result;
      }
    }
    bool progressed = false;

    // 1. 送入压缩数据。
    if (!inputEos) {
      uint32_t idx = 0;
      if (OH_VideoDecoder_QueryInputBuffer(s.decoder, &idx, 0) == AV_ERR_OK) {
        OH_AVBuffer *buf = OH_VideoDecoder_GetInputBuffer(s.decoder, idx);
        if (buf == nullptr) {
          result.code = "sourceUnreadable";
          result.message = "无法获取视频解码器输入缓冲";
          return result;
        }
        OH_AVCodecBufferAttr attr {};
        bool eos = true;
        const int read = OH_AVDemuxer_ReadSampleBuffer(s.demuxer, videoTrack, buf);
        if (streaming && (read != AV_ERR_OK || OH_AVBuffer_GetBufferAttr(buf, &attr) != AV_ERR_OK)) {
          result.code = "sourceUnreadable";result.message = "读取源视频样本失败";return result;
        }
        if (read == AV_ERR_OK) {
          if (OH_AVBuffer_GetBufferAttr(buf, &attr) == AV_ERR_OK) {
            eos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || attr.pts + req.inputTimelineOffsetUs > endUs + 500000;
          }
        }
        if (eos) {
          attr.size = 0;
          attr.offset = 0;
          attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
          if (OH_AVBuffer_SetBufferAttr(buf, &attr) != AV_ERR_OK) {
            result.code = "sourceUnreadable";
            result.message = "设置解码结束标记失败";
            return result;
          }
          inputEos = true;
        }
        if (OH_VideoDecoder_PushInputBuffer(s.decoder, idx) != AV_ERR_OK) {
          result.code = "sourceUnreadable";
          result.message = "向解码器提交样本失败";
          return result;
        }
        progressed = true;
      }
    }

    // 2. 取出解码帧 → 渲染 → 送编码器。
    if (!decoderDone) {
      uint32_t oidx = 0;
      int q = AV_ERR_OK;
      if (s.heldDecoderOutput) { oidx = s.heldDecoderIndex;s.heldDecoderOutput = false; }
      else { q = OH_VideoDecoder_QueryOutputBuffer(s.decoder, &oidx, kQueryTimeoutUs); }
      if (q == AV_ERR_STREAM_CHANGED) {
        OH_AVFormat *of = OH_VideoDecoder_GetOutputDescription(s.decoder);
        decStride = std::max(FormatInt(of, OH_MD_KEY_VIDEO_STRIDE, rawW), rawW);
        decSlice = std::max(FormatInt(of, OH_MD_KEY_VIDEO_SLICE_HEIGHT, rawH), rawH);
        if (of != nullptr) {
          OH_AVFormat_Destroy(of);
        }
        progressed = true;
      } else if (q == AV_ERR_OK) {
        progressed = true;
        OH_AVBuffer *ob = OH_VideoDecoder_GetOutputBuffer(s.decoder, oidx);
        OH_AVCodecBufferAttr oattr {};
        if (ob != nullptr) {
          if (OH_AVBuffer_GetBufferAttr(ob, &oattr) != AV_ERR_OK && streaming) {
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            result.code = "sourceUnreadable";result.message = "读取解码帧失败";return result;
          }
        }
        oattr.pts += req.inputTimelineOffsetUs;
        const bool inBlend = blending && accCount > 0 && oattr.pts < accEndUs;
        if (streaming) {
          bool valid = ob != nullptr;
          const bool interpActive = interpolation && interpolation->Enabled() && !incomingFrame.empty();
          // One real look-ahead picture can supply a midpoint still inside an
          // arbitrary selection. No picture outside the selected grid is sent.
          const bool interpolationLookahead = interpActive && renderedCrossfade && previousRenderedPts < endUs &&
            oattr.pts >= endUs && oattr.pts <= endUs + 100000;
          if (valid && (oattr.pts < endUs || interpolationLookahead) && oattr.size > 0) {
            if (oattr.pts < previousDecodedPts || (oattr.pts < startUs && ++prerollFrames > kMaxSmoothFrames)) {
              OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
              result.code = "frameOrderUnsupported";result.message = "源视频的帧顺序或关键帧预读超出预算";return result;
            }
            previousDecodedPts = oattr.pts;
            const uint8_t *srcBase = nullptr;
            valid = validDecodedBuffer(ob, oattr, srcBase);
            if (valid) {
              Plane py {srcBase, decStride};
              Plane puv {srcBase + static_cast<size_t>(decStride) * decSlice, decStride};
              int midpointIndex = -1;
              if (interpActive) {
                RenderFrame(py, puv, incomingFrame.data(), encStride, encSlice, req, colMap, rowMap, swapAxes, blackY);
                if (renderedCrossfade && !g_cancel.load()) {
                  midpointIndex = interpolation->Between(scratch.data(), incomingFrame.data(), previousRenderedPts,
                    oattr.pts, startUs, outFps, overlap.Next(), overlap.SourceFrames());
                }
              }
              // Hold the preceding picture until the new timestamp (500us codec rounding tolerance).
              // A compatible midpoint replaces only its checked grid sample;
              // sparse VFR gaps never fill backwards with the incoming picture.
              while (renderedCrossfade && overlap.Due(oattr.pts - startUs - 501)) {
                const uint8_t *midpoint = midpointIndex == overlap.Next() ? interpolation->Midpoint() : nullptr;
                if (!consumeOverlap(midpoint)) { valid = false;break; }
              }
              if (!valid) {
                OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
                overlapFailure("frameTimelineFailed", "视频时间线编码失败");return result;
              }
              if (interpActive) {
                scratch.swap(incomingFrame);
                if (!interpolation->Enabled()) {
                  std::vector<uint8_t>().swap(incomingFrame);
                }
              } else {
                RenderFrame(py, puv, scratch.data(), encStride, encSlice, req, colMap, rowMap, swapAxes, blackY);
              }
              ++renderedGeneration;
              renderedCrossfade = true;
              previousRenderedPts = oattr.pts;
              // Existing endpoints retain their original rendered NV12 bytes.
              while (overlap.Due(oattr.pts - startUs)) {
                if (!consumeOverlap()) { valid = false;break; }
              }
              SetProgress(0.92 * overlap.Next() / overlap.SourceFrames());
            }
          }
          decoderDone = !ob || (oattr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || oattr.pts >= endUs ||
            overlap.Next() >= overlap.SourceFrames();
          if (!valid) {
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            overlapFailure("crossfadeFailed", "视频处理失败，未保留不完整成品");return result;
          }
        } else if (ob == nullptr || (oattr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || oattr.pts >= endUs ||
            framesWritten >= frameLimit || (blending && windowsStarted >= frameLimit && !inBlend)) {
          decoderDone = true;
        } else if (blending && oattr.pts >= startUs && oattr.size > 0 && (oattr.pts >= nextKeepUs || inBlend)) {
          const uint8_t *src = nullptr;
          if (!validDecodedBuffer(ob, oattr, src)) {
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            result.code = "sourceUnreadable";
            result.message = "解码帧缓冲无效或越界";
            return result;
          }
          if (oattr.pts >= nextKeepUs) {
            if (!flushBlend()) {
              OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
              result.code = g_cancel.load() ? "cancelled" : (writeFailed ? "storage" : "encodeFailed");
              result.message = g_cancel.load() ? "已取消" : (writeFailed ? "写入视频失败" : "帧融合编码失败");
              return result;
            }
            nextKeepUs = std::max(nextKeepUs + frameUs, oattr.pts + frameUs / 2);
            accPts = oattr.pts - startUs;
            accEndUs = oattr.pts + blendUs;
            ++windowsStarted;
          }
          Plane py {src, decStride};
          Plane puv {src + static_cast<size_t>(decStride) * decSlice, decStride};
          RenderFrame(py, puv, scratch.data(), encStride, encSlice, req, colMap, rowMap, swapAxes, blackY);
          if (accCount == 0) {
            for (size_t i = 0; i < frameBytes; ++i) { acc[i] = scratch[i]; }
          } else {
            for (size_t i = 0; i < frameBytes; ++i) { acc[i] += scratch[i]; }
          }
          ++accCount;
          SetProgress(0.92 * static_cast<double>(oattr.pts - startUs) / static_cast<double>(endUs - startUs));
        } else if (oattr.pts >= startUs && oattr.pts >= nextKeepUs && oattr.size > 0) {
          const uint8_t *src = nullptr;
          if (!validDecodedBuffer(ob, oattr, src)) {
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            result.code = "sourceUnreadable";
            result.message = "解码帧缓冲无效或越界";
            return result;
          }
          nextKeepUs = std::max(nextKeepUs + frameUs, oattr.pts + frameUs / 2);
          // 等待编码器输入缓冲。
          uint32_t eidx = 0;
          int waits = 0;
          int eq = AV_ERR_TRY_AGAIN_LATER;
          while ((eq = OH_VideoEncoder_QueryInputBuffer(s.encoder, &eidx, kQueryTimeoutUs)) != AV_ERR_OK &&
                 waits < 500 && !g_cancel.load()) {
            ++waits;
            // 同时排空编码输出，避免互相等待。
            uint32_t x = 0;
            if (OH_VideoEncoder_QueryOutputBuffer(s.encoder, &x, 0) == AV_ERR_OK) {
              OH_AVBuffer *eb = OH_VideoEncoder_GetOutputBuffer(s.encoder, x);
              if (eb != nullptr) {
                OH_AVCodecBufferAttr eattr {};
                if (OH_AVBuffer_GetBufferAttr(eb, &eattr) == AV_ERR_OK &&
                    (eattr.flags & AVCODEC_BUFFER_FLAGS_EOS) == 0 && eattr.size > 0) {
                  if (OH_AVMuxer_WriteSampleBuffer(s.muxer, muxVideo, eb) != AV_ERR_OK) writeFailed = true;
                  else outputWritten = true;
                }
              }
              OH_VideoEncoder_FreeOutputBuffer(s.encoder, x);
            }
          }
          if (eq != AV_ERR_OK || writeFailed) {
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            result.code = g_cancel.load() ? "cancelled" : (writeFailed ? "storage" : "stalled");
            result.message = g_cancel.load() ? "已取消" : (writeFailed ? "写入视频失败" : "编码器等待超时");
            return result;
          }
          OH_AVBuffer *ib = OH_VideoEncoder_GetInputBuffer(s.encoder, eidx);
          uint8_t *ibAddr = ib != nullptr ? OH_AVBuffer_GetAddr(ib) : nullptr;
          size_t needed = static_cast<size_t>(encStride) * encSlice * 3 / 2;
          if (ib != nullptr && ibAddr != nullptr && OH_AVBuffer_GetCapacity(ib) >= static_cast<int32_t>(needed)) {
            Plane py {src, decStride};
            Plane puv {src + static_cast<size_t>(decStride) * decSlice, decStride};
            RenderFrame(py, puv, ibAddr, encStride, encSlice, req, colMap, rowMap, swapAxes, blackY);
            int64_t outPts = oattr.pts - startUs;
            if (outPts <= lastOutPts) {
              outPts = lastOutPts + 1;
            }
            lastOutPts = outPts;
            OH_AVCodecBufferAttr iattr {};
            iattr.pts = outPts;
            iattr.size = static_cast<int32_t>(needed);
            iattr.offset = 0;
            iattr.flags = AVCODEC_BUFFER_FLAGS_NONE;
            if (OH_AVBuffer_SetBufferAttr(ib, &iattr) != AV_ERR_OK ||
                OH_VideoEncoder_PushInputBuffer(s.encoder, eidx) != AV_ERR_OK) {
              OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
              result.code = "encodeFailed";
              result.message = "视频编码器提交帧失败";
              return result;
            }
            ++framesWritten;
            SetProgress(0.92 * static_cast<double>(oattr.pts - startUs) / static_cast<double>(endUs - startUs));
          } else {
            if (ib != nullptr && ibAddr != nullptr) {
              OH_AVCodecBufferAttr iattr {};
              OH_AVBuffer_SetBufferAttr(ib, &iattr);
              OH_VideoEncoder_PushInputBuffer(s.encoder, eidx);
            }
            OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
            result.code = "encodeFailed";
            result.message = "视频编码器输入缓冲不可用";
            return result;
          }
        }
        OH_VideoDecoder_FreeOutputBuffer(s.decoder, oidx);
      }
    }

    // 3. 解码结束后先送出最后一个融合窗口，再给编码器送结束标记。
    if (streaming && decoderDone && !encoderEosSent) {
      if (!renderedCrossfade) { result.code = "noFrames";result.message = "选定片段没有可用画面";return result; }
      while (overlap.Next() < overlap.SourceFrames()) {
        if (!consumeOverlap()) {
          overlapFailure("crossfadeFailed", "视频编码失败");return result;
        }
      }
    }
    if (decoderDone && !encoderEosSent && accCount > 0) {
      if (!flushBlend()) {
        result.code = g_cancel.load() ? "cancelled" : (writeFailed ? "storage" : "encodeFailed");
        result.message = g_cancel.load() ? "已取消" : (writeFailed ? "写入视频失败" : "帧融合编码失败");
        return result;
      }
    }
    if (decoderDone && !encoderEosSent) {
      uint32_t eidx = 0;
      if (OH_VideoEncoder_QueryInputBuffer(s.encoder, &eidx, kQueryTimeoutUs) == AV_ERR_OK) {
        OH_AVBuffer *ib = OH_VideoEncoder_GetInputBuffer(s.encoder, eidx);
        if (ib == nullptr || OH_AVBuffer_GetAddr(ib) == nullptr) {
          result.code = "encodeFailed";
          result.message = "视频编码器结束缓冲不可用";
          return result;
        }
        OH_AVCodecBufferAttr eattr {};
        eattr.pts = lastOutPts + frameUs;
        eattr.flags = AVCODEC_BUFFER_FLAGS_EOS;
        if (OH_AVBuffer_SetBufferAttr(ib, &eattr) != AV_ERR_OK ||
            OH_VideoEncoder_PushInputBuffer(s.encoder, eidx) != AV_ERR_OK) {
          result.code = "encodeFailed";
          result.message = "视频编码器发送结束标记失败";
          return result;
        }
        encoderEosSent = true;
        progressed = true;
      }
    }

    // 4. 排空编码输出写入 MP4。
    uint32_t x = 0;
    while (OH_VideoEncoder_QueryOutputBuffer(s.encoder, &x, encoderEosSent ? kQueryTimeoutUs : 0) == AV_ERR_OK) {
      progressed = true;
      OH_AVBuffer *eb = OH_VideoEncoder_GetOutputBuffer(s.encoder, x);
      OH_AVCodecBufferAttr eattr {};
      if (eb != nullptr) {
        if (OH_AVBuffer_GetBufferAttr(eb, &eattr) != AV_ERR_OK) {
          writeFailed = true;
        } else if ((eattr.flags & AVCODEC_BUFFER_FLAGS_EOS) == 0 && eattr.size > 0) {
          if (OH_AVMuxer_WriteSampleBuffer(s.muxer, muxVideo, eb) != AV_ERR_OK) writeFailed = true;
          else outputWritten = true;
        }
      }
      OH_VideoEncoder_FreeOutputBuffer(s.encoder, x);
      if ((eattr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
        encoderDone = true;
        break;
      }
    }

    idleLoops = progressed ? 0 : idleLoops + 1;
    if (writeFailed) { result.code = "storage";result.message = "写入视频失败";return result; }
    if (idleLoops > kMaxIdleLoops) {
      result.code = "stalled";
      result.message = "视频处理没有进展，可能是编码不兼容";
      return result;
    }
  }

  if (framesWritten == 0) {
    result.code = "noFrames";
    result.message = "选定片段内没有可用的画面";
    return result;
  }

  // 5. 复制片段内的 AAC 音频样本（时间戳平移到片段起点）。
  bool audioWritten = false;
  if (keepAudio && muxAudio >= 0) {
    s.audioBuffer = OH_AVBuffer_Create(1024 * 1024);
    if (s.audioBuffer != nullptr) {
      OH_AVDemuxer_SeekToTime(s.demuxer, std::max<int64_t>(0, (startUs - req.inputTimelineOffsetUs) / 1000), SEEK_MODE_PREVIOUS_SYNC);
      for (int guard = 0; guard < 200000 && !g_cancel.load(); ++guard) {
        if (OH_AVDemuxer_ReadSampleBuffer(s.demuxer, audioTrack, s.audioBuffer) != AV_ERR_OK) {
          break;
        }
        OH_AVCodecBufferAttr a {};
        if (OH_AVBuffer_GetBufferAttr(s.audioBuffer, &a) != AV_ERR_OK) {
          break;
        }
        a.pts += req.inputTimelineOffsetUs;
        if ((a.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || a.pts >= endUs) {
          break;
        }
        if (a.pts < startUs || a.size <= 0) {
          continue;
        }
        a.pts -= startUs;
        if (OH_AVBuffer_SetBufferAttr(s.audioBuffer, &a) != AV_ERR_OK) {
          break;
        }
        if (OH_AVMuxer_WriteSampleBuffer(s.muxer, muxAudio, s.audioBuffer) == AV_ERR_OK) {
          audioWritten = true;
        }
      }
    }
  }
  if (g_cancel.load()) {
    result.code = "cancelled";
    result.message = "已取消";
    return result;
  }

  const int stopResult = OH_AVMuxer_Stop(s.muxer);
  s.muxerStarted = false;
  if (stopResult != AV_ERR_OK || writeFailed) {
    result.code = streaming ? "crossfadeFailed" : "storage";
    result.message = "视频未完整封装";
    return result;
  }
  if (streaming && framesWritten != overlap.OutputFrames()) {
    result.code = "crossfadeFailed";result.message = "视频未完整封装";return result;
  }
  if (req.highFrameRate) {
    struct stat outputStat {};
    if (fstat(s.dstFd, &outputStat) != 0 || outputStat.st_size > 63LL * 1024 * 1024) {
      result.code = "outputLimit";
      result.message = "高帧率片段超过 64 MiB 上限，请缩短时长";
      return result;
    }
  }
  s.discardPath.clear();
  SetProgress(1.0);
  result.ok = true;
  result.code = "ok";
  result.frames = framesWritten;
  result.durationMs = streaming ? static_cast<int64_t>(std::llround(framesWritten * 1000.0 / outFps)) :
    (lastOutPts + frameUs) / 1000;
  result.width = req.outW;
  result.height = req.outH;
  result.hasAudio = audioWritten;
  if (interpolation) result.interpolationFallback = interpolation->FallbackReason();
  if (streaming && overlap.HeadFrames() > 0) {
    OH_LOG_INFO(LOG_APP, "headFrames=%{public}d cachedHeadFrames=%{public}d headBytes=%{public}d memoryBytes=%{public}lld spoolBytes=%{public}lld anonymous=%{public}d spoolFallback=%{public}d",
      overlap.HeadFrames(), overlap.CachedHeadFrames(), static_cast<int>(overlap.HeadStorageBytes()),
      static_cast<long long>(overlap.HeadMemoryBytes()), static_cast<long long>(overlap.HeadSpoolBytes()),
      overlap.HeadAnonymous(), overlap.HeadSpoolFallback());
  }
  OH_LOG_INFO(LOG_APP, "clip exported frames=%{public}d durMs=%{public}lld audio=%{public}d",
              framesWritten, static_cast<long long>(result.durationMs), audioWritten ? 1 : 0);
  return result;
}

}  // namespace movingclip
