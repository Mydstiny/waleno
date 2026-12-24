/**
 * frame_sequence_exporter.cpp — 有界图片帧序列 → H.264 MP4。
 *
 * 这是动图进入 MOVING_PHOTO 的桥接层：ArkTS ImageKit 负责 GIF/WebP/APNG 等格式解码，
 * 按帧通过有界通道或私有临时序列供给；这里接收 NV12/RGBA_8888，完成裁切/缩放及
 * H.264/MP4 封装。短片、兼容、原始帧文件和逐帧通道分别执行自身的帧数/时长/大小预算。
 */
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <unistd.h>
#include <vector>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avmuxer.h>

#include "clip_exporter.h"
#include "video_encoder_config.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0013
#define LOG_TAG "MovingFrames"

namespace movingclip {
namespace {

constexpr uint32_t kHeaderVersion = 1;
constexpr uint32_t kPixelFormatNv12 = 1;
constexpr uint32_t kPixelFormatRgba8888 = 2;
constexpr uint32_t kMaxFrames = 90;
constexpr int64_t kMaxDurationUs = 3000000;
constexpr int64_t kMaxExtendedDurationUs = 300000000;
constexpr uint32_t kMaxExtendedFrames = 60;
constexpr uint32_t kMaxSmoothFrames = 600;
constexpr uint64_t kMaxPayloadBytes = 256ULL * 1024ULL * 1024ULL;
constexpr int kMaxOutputDimension = 4096;
constexpr int64_t kQueryTimeoutUs = 10000;
constexpr int kMaxIdleLoops = 3000;
constexpr int kMaxInputWaitLoops = 500;

int32_t FormatInt(OH_AVFormat *format, const char *key, int32_t fallback) {
  int32_t value = 0;
  return format != nullptr && OH_AVFormat_GetIntValue(format, key, &value) ? value : fallback;
}

struct AxisMap {
  std::vector<int32_t> index0;
  std::vector<uint16_t> frac;
};

struct InputReader {
  int fd;
  FrameSequenceInput *stream;
  void Close() { if (fd >= 0) { close(fd);fd = -1; } }
  ~InputReader() { Close(); }
};

bool ReadExact(InputReader &input, void *dst, size_t size) {
  if (input.stream) return input.stream->Read(dst, size);
  uint8_t *out = static_cast<uint8_t *>(dst);
  size_t done = 0;
  while (done < size) {
    ssize_t n = read(input.fd, out + done, size - done);
    if (n < 0 && errno == EINTR) {
      continue;
    }
    if (n <= 0) {
      return false;
    }
    done += static_cast<size_t>(n);
  }
  return true;
}

bool ReadU32(InputReader &input, uint32_t &value) {
  uint8_t bytes[4] {};
  if (!ReadExact(input, bytes, sizeof(bytes))) {
    return false;
  }
  value = static_cast<uint32_t>(bytes[0]) |
    (static_cast<uint32_t>(bytes[1]) << 8) |
    (static_cast<uint32_t>(bytes[2]) << 16) |
    (static_cast<uint32_t>(bytes[3]) << 24);
  return true;
}

bool ReadU64(InputReader &input, uint64_t &value) {
  uint8_t bytes[8] {};
  if (!ReadExact(input, bytes, sizeof(bytes))) {
    return false;
  }
  value = 0;
  for (int i = 0; i < 8; ++i) {
    value |= static_cast<uint64_t>(bytes[i]) << (i * 8);
  }
  return true;
}

inline uint8_t ClampByte(int value) {
  return static_cast<uint8_t>(std::max(0, std::min(255, value)));
}

inline uint8_t Bilinear(const uint8_t *p, int stride, int x, int y, int fx, int fy) {
  const uint8_t *r0 = p + static_cast<size_t>(y) * stride + x;
  const uint8_t *r1 = r0 + stride;
  const int top = r0[0] * (256 - fx) + r0[1] * fx;
  const int bottom = r1[0] * (256 - fx) + r1[1] * fx;
  return static_cast<uint8_t>((top * (256 - fy) + bottom * fy + 32768) >> 16);
}

void BuildMaps(const FrameSequenceRequest &req, int rawW, int rawH, AxisMap &colMap, AxisMap &rowMap) {
  const double sx = req.srcW / std::max(1.0, static_cast<double>(req.dstW));
  const double sy = req.srcH / std::max(1.0, static_cast<double>(req.dstH));
  auto fill = [](AxisMap &map, int count, double origin, double scale, int limit) {
    map.index0.resize(count);
    map.frac.resize(count);
    for (int i = 0; i < count; ++i) {
      double d = origin + (i + 0.5) * scale - 0.5;
      d = std::max(0.0, std::min(static_cast<double>(limit - 1), d));
      int base = static_cast<int>(std::floor(d));
      if (base >= limit - 1) {
        base = std::max(0, limit - 2);
      }
      map.index0[i] = base;
      map.frac[i] = static_cast<uint16_t>(std::lround(std::max(0.0, std::min(1.0, d - base)) * 256.0));
    }
  };
  fill(colMap, req.dstW, req.srcX, sx, rawW);
  fill(rowMap, req.dstH, req.srcY, sy, rawH);
}

void RgbaToNv12(const std::vector<uint8_t> &rgba, int width, int height, int stride,
                std::vector<uint8_t> &nv12) {
  const size_t yBytes = static_cast<size_t>(width) * height;
  nv12.assign(yBytes + yBytes / 2, 128);
  uint8_t *yPlane = nv12.data();
  uint8_t *uvPlane = nv12.data() + yBytes;
  for (int y = 0; y < height; ++y) {
    const uint8_t *row = rgba.data() + static_cast<size_t>(y) * stride;
    for (int x = 0; x < width; ++x) {
      const uint8_t *px = row + static_cast<size_t>(x) * 4;
      const int r = px[0];
      const int g = px[1];
      const int b = px[2];
      yPlane[static_cast<size_t>(y) * width + x] = ClampByte(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16);
    }
  }
  for (int y = 0; y < height; y += 2) {
    for (int x = 0; x < width; x += 2) {
      int sumU = 0;
      int sumV = 0;
      int count = 0;
      for (int dy = 0; dy < 2 && y + dy < height; ++dy) {
        const uint8_t *row = rgba.data() + static_cast<size_t>(y + dy) * stride;
        for (int dx = 0; dx < 2 && x + dx < width; ++dx) {
          const uint8_t *px = row + static_cast<size_t>(x + dx) * 4;
          const int r = px[0];
          const int g = px[1];
          const int b = px[2];
          sumU += ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
          sumV += ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
          ++count;
        }
      }
      const size_t uv = static_cast<size_t>(y / 2) * width + x;
      uvPlane[uv] = ClampByte(sumU / std::max(1, count));
      if (x + 1 < width) {
        uvPlane[uv + 1] = ClampByte(sumV / std::max(1, count));
      }
    }
  }
}

void RenderFrame(const uint8_t *src, int srcStride, int srcHeight, const FrameSequenceRequest &req,
                 const AxisMap &colMap, const AxisMap &rowMap, std::vector<uint8_t> &dst,
                 int dstStride, int dstSlice) {
  const size_t yBytes = static_cast<size_t>(dstStride) * dstSlice;
  const size_t uvBytes = yBytes / 2;
  const size_t totalBytes = yBytes + uvBytes;
  const bool fullCanvas = req.dstX == 0 && req.dstY == 0 && req.dstW == req.outW && req.dstH == req.outH;
  const bool fullBuffer = fullCanvas && dstStride == req.outW && dstSlice == req.outH;
  const bool needsInit = dst.size() != totalBytes;
  if (fullBuffer) {
    // 目标区域完全覆盖整个输出缓冲，跳过整帧填黑，直接覆写像素。
    dst.resize(totalBytes);
  } else if (fullCanvas) {
    if (needsInit) {
      // 目标覆盖完整有效画布：首次分配时仅初始化 stride/slice 边界填充区，后续帧零冗余清零。
      dst.resize(totalBytes);
      uint8_t *initY = dst.data();
      uint8_t *initUV = initY + yBytes;
      if (dstStride > req.outW) {
        const size_t padX = static_cast<size_t>(dstStride - req.outW);
        for (int row = 0; row < req.outH; ++row) {
          std::memset(initY + static_cast<size_t>(row) * dstStride + req.outW, 16, padX);
        }
        for (int row = 0; row < req.outH / 2; ++row) {
          std::memset(initUV + static_cast<size_t>(row) * dstStride + req.outW, 128, padX);
        }
      }
      if (dstSlice > req.outH) {
        const size_t tailYOffset = static_cast<size_t>(req.outH) * dstStride;
        const size_t tailUvOffset = static_cast<size_t>(req.outH / 2) * dstStride;
        std::memset(initY + tailYOffset, 16, yBytes - tailYOffset);
        std::memset(initUV + tailUvOffset, 128, uvBytes - tailUvOffset);
      }
    }
  } else if (needsInit) {
    dst.assign(totalBytes, 128);
    std::memset(dst.data(), 16, yBytes);
  }
  uint8_t *dstY = dst.data();
  uint8_t *dstUV = dst.data() + yBytes;
  // ImageKit already cropped/scaled streamed animation frames to this region.
  // Preserve those pixels with row copies, including stride/slice padding and
  // letterboxes, rather than resampling every HD pixel at scale1.
  const bool copyRegion = req.srcW == req.dstW && req.srcH == req.dstH &&
    req.srcX == std::floor(req.srcX) && req.srcY == std::floor(req.srcY) &&
    static_cast<int>(req.srcX) % 2 == 0 && static_cast<int>(req.srcY) % 2 == 0 &&
    req.dstX % 2 == 0 && req.dstY % 2 == 0 && req.dstW % 2 == 0 && req.dstH % 2 == 0;
  if (copyRegion) {
    const int x = static_cast<int>(req.srcX), y = static_cast<int>(req.srcY);
    for (int row = 0; row < req.dstH; ++row) {
      std::memcpy(dstY + static_cast<size_t>(req.dstY + row) * dstStride + req.dstX,
        src + static_cast<size_t>(y + row) * srcStride + x, req.dstW);
    }
    const uint8_t *srcUV = src + static_cast<size_t>(srcStride) * srcHeight;
    for (int row = 0; row < req.dstH / 2; ++row) {
      std::memcpy(dstUV + static_cast<size_t>(req.dstY / 2 + row) * dstStride + req.dstX,
        srcUV + static_cast<size_t>(y / 2 + row) * srcStride + x, req.dstW);
    }
    return;
  }
  for (int oy = 0; oy < req.dstH; ++oy) {
    uint8_t *row = dstY + static_cast<size_t>(req.dstY + oy) * dstStride + req.dstX;
    for (int ox = 0; ox < req.dstW; ++ox) {
      row[ox] = Bilinear(src, srcStride, colMap.index0[ox], rowMap.index0[oy],
                         colMap.frac[ox], rowMap.frac[oy]);
    }
  }
  for (int oy = 0; oy < req.dstH / 2; ++oy) {
    uint8_t *row = dstUV + static_cast<size_t>(req.dstY / 2 + oy) * dstStride + (req.dstX & ~1);
    for (int ox = 0; ox < req.dstW / 2; ++ox) {
      const int mx = std::min(req.dstW - 1, ox * 2);
      const int my = std::min(req.dstH - 1, oy * 2);
      const uint8_t *uvPlane = src + static_cast<size_t>(srcStride) * srcHeight;
      const uint8_t *s = uvPlane + static_cast<size_t>(rowMap.index0[my] / 2) * srcStride +
                         static_cast<size_t>(colMap.index0[mx] & ~1);
      row[ox * 2] = s[0];
      row[ox * 2 + 1] = s[1];
    }
  }
}

// Round each timestamp independently; repeated truncation would drift the cycle clock.
int64_t FrameTimeUs(int frames, double fps) {
  return static_cast<int64_t>(std::llround(frames * 1000000.0 / fps));
}

struct EncoderOutputState {
  bool eosSeen = false;
  int samplesWritten = 0;
  int submittedFrames = 0;
  double fps = 0;
  uint64_t bytesWritten = 0;
  uint64_t maxBytes = UINT64_MAX;
  std::vector<bool> pictureSeen;
};

bool DrainEncoder(OH_AVCodec *encoder, OH_AVMuxer *muxer, int32_t track, bool waitForEos,
                  EncoderOutputState &state) {
  const auto deadline = std::chrono::steady_clock::now() +
    std::chrono::microseconds(kQueryTimeoutUs * kMaxIdleLoops);
  const int attemptsLimit = kMaxIdleLoops + state.submittedFrames;
  int idleLoops = 0;
  for (int attempts = 0; attempts < attemptsLimit && idleLoops < kMaxIdleLoops && !g_cancel.load(); ++attempts) {
    if (state.eosSeen) {
      return true;
    }
    if (std::chrono::steady_clock::now() >= deadline) {
      return false;
    }
    uint32_t index = 0;
    const OH_AVErrCode queried = OH_VideoEncoder_QueryOutputBuffer(encoder, &index,
      waitForEos ? kQueryTimeoutUs : 0);
    if (queried == AV_ERR_TRY_AGAIN_LATER) {
      ++idleLoops;
      if (!waitForEos) {
        return true;
      }
      continue;
    }
    if (queried == AV_ERR_STREAM_CHANGED) {
      ++idleLoops;
      OH_AVFormat *description = OH_VideoEncoder_GetOutputDescription(encoder);
      if (description == nullptr) {
        return false;
      }
      OH_AVFormat_Destroy(description);
      continue;
    }
    if (queried != AV_ERR_OK) {
      OH_LOG_INFO(LOG_APP, "output query failed code=%{public}d waitEos=%{public}d",
        static_cast<int>(queried), static_cast<int>(waitForEos));
      return false;
    }
    OH_AVBuffer *buffer = OH_VideoEncoder_GetOutputBuffer(encoder, index);
    OH_AVCodecBufferAttr attr {};
    const int attrCode = buffer != nullptr ? static_cast<int>(OH_AVBuffer_GetBufferAttr(buffer, &attr)) : -1;
    bool ok = attrCode == AV_ERR_OK && attr.size >= 0;
    // Flags 是位掩码：一个 Annex-B sample 可以同时包含 SPS/PPS 与关键帧。
    // 仅 CODEC_DATA 的配置缓冲不计帧，CODEC_DATA | SYNC_FRAME 必须计入画面。
    const bool picture = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) == 0 ||
      (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0;
    const int64_t windowEndUs = FrameTimeUs(state.submittedFrames, state.fps);
    // 部分设备会让额外的空 EOS 输入带回旧像素编码出的 payload。它的 PTS 不属于
    // 已提交的图像帧，不能写入 MP4；窗内携带最后一幅图像的 EOS 仍正常处理。
    const bool terminalOnly = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 && attr.pts >= windowEndUs;
    const bool writeSample = attr.size > 0 && !terminalOnly;
    int pictureIndex = -1;
    if (ok && writeSample && picture) {
      if (state.fps <= 0 || attr.pts < 0 || attr.pts >= windowEndUs) {
        ok = false;
      } else {
        pictureIndex = static_cast<int>(std::llround(attr.pts * state.fps / 1000000.0));
        ok = FrameTimeUs(pictureIndex, state.fps) == attr.pts &&
          static_cast<size_t>(pictureIndex) < state.pictureSeen.size() && !state.pictureSeen[pictureIndex];
      }
    }
    OH_LOG_INFO(LOG_APP, "output index=%{public}u attrCode=%{public}d flags=%{public}u "
      "size=%{public}d offset=%{public}d pts=%{public}lld picture=%{public}d terminalOnly=%{public}d windowEnd=%{public}lld",
      index, attrCode, attr.flags, attr.size, attr.offset, static_cast<long long>(attr.pts),
      static_cast<int>(picture && writeSample), static_cast<int>(terminalOnly), static_cast<long long>(windowEndUs));
    if (ok && writeSample) {
      const bool withinBudget = static_cast<uint64_t>(attr.size) <= state.maxBytes - state.bytesWritten;
      const OH_AVErrCode written = withinBudget ? OH_AVMuxer_WriteSampleBuffer(muxer, track, buffer) : AV_ERR_INVALID_VAL;
      ok = written == AV_ERR_OK;
      if (ok) state.bytesWritten += static_cast<uint64_t>(attr.size);
      if (!ok) {
        OH_LOG_INFO(LOG_APP, "mux sample failed code=%{public}d", static_cast<int>(written));
      }
      if (ok && picture) {
        state.pictureSeen[pictureIndex] = true;
        ++state.samplesWritten;
      }
    }
    const OH_AVErrCode freed = OH_VideoEncoder_FreeOutputBuffer(encoder, index);
    if (!ok || freed != AV_ERR_OK) {
      OH_LOG_INFO(LOG_APP, "output failed valid=%{public}d freeCode=%{public}d",
        static_cast<int>(ok), static_cast<int>(freed));
      return false;
    }
    if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
      state.eosSeen = true;
      return true;
    }
  }
  return false;
}

bool WaitForEncoderInput(OH_AVCodec *encoder, OH_AVMuxer *muxer, int32_t track,
                         EncoderOutputState &state, uint32_t &index) {
  const auto deadline = std::chrono::steady_clock::now() +
    std::chrono::microseconds(kQueryTimeoutUs * kMaxInputWaitLoops);
  for (int attempts = 0; attempts < kMaxInputWaitLoops && !g_cancel.load() && !state.eosSeen; ++attempts) {
    if (std::chrono::steady_clock::now() >= deadline) {
      return false;
    }
    const OH_AVErrCode queried = OH_VideoEncoder_QueryInputBuffer(encoder, &index, kQueryTimeoutUs);
    if (queried == AV_ERR_OK) {
      return !g_cancel.load();
    }
    if (queried != AV_ERR_TRY_AGAIN_LATER || !DrainEncoder(encoder, muxer, track, false, state)) {
      return false;
    }
  }
  return false;
}

}  // namespace

ClipResult ExportFrameSequence(const FrameSequenceRequest &requested, FrameSequenceInput *stream) {
  FrameSequenceRequest req = requested;
  ClipResult result;
  InputReader input {stream ? -1 : open(req.srcPath.c_str(), O_RDONLY | O_CLOEXEC), stream};
  if (!stream && input.fd < 0) {
    result.code = "sourceUnreadable";
    result.message = "无法读取帧序列";
    return result;
  }
  char magic[4] {};
  uint32_t version = 0;
  uint32_t rawW = 0;
  uint32_t rawH = 0;
  uint32_t rawStride = 0;
  uint32_t frameCount = 0;
  uint32_t pixelFormat = 0;
  uint64_t frameBytes = 0;
  uint32_t reserved = 0;
  if (!ReadExact(input, magic, sizeof(magic)) || std::memcmp(magic, "WPEF", 4) != 0 ||
      !ReadU32(input, version) || !ReadU32(input, rawW) || !ReadU32(input, rawH) || !ReadU32(input, rawStride) ||
      !ReadU32(input, frameCount) || !ReadU32(input, pixelFormat) || !ReadU64(input, frameBytes) ||
      !ReadU32(input, reserved)) {
    input.Close();
    result.code = "badFrameSequence";
    result.message = "帧序列头无效";
    return result;
  }
  const bool nv12 = pixelFormat == kPixelFormatNv12;
  const bool rgba = pixelFormat == kPixelFormatRgba8888;
  const bool strideValid = nv12
    ? (rawStride >= rawW && rawStride % 2 == 0)
    : (rgba && static_cast<uint64_t>(rawStride) >= static_cast<uint64_t>(rawW) * 4 && rawStride % 4 == 0);
  if (version != kHeaderVersion || rawW < 2 || rawH < 2 || rawW > 4096 || rawH > 4096 ||
      rawW % 2 != 0 || rawH % 2 != 0 || !strideValid || rawStride > 16384) {
    input.Close();
    result.code = "badFrameSequence";
    result.message = "帧序列尺寸或步长无效";
    return result;
  }
  const uint64_t expectedFrameBytes = nv12 ? static_cast<uint64_t>(rawStride) * rawH * 3 / 2
                                           : static_cast<uint64_t>(rawStride) * rawH;
  const double outFps = req.extendedTimeline ? req.fps : std::min(30.0, std::max(1.0, req.fps));
  const bool smooth = req.extendedTimeline && req.highFrameRate;
  if (!std::isfinite(outFps) || outFps < 0.2 || outFps > (smooth ? 60.0 : 30.0)) {
    input.Close();
    result.code = "badFrameSequence";
    result.message = "帧率超出安全范围";
    return result;
  }
  const bool finiteRequest = std::isfinite(req.srcX) && std::isfinite(req.srcY) &&
    std::isfinite(req.srcW) && std::isfinite(req.srcH) && std::isfinite(req.fps) &&
    std::isfinite(req.coverMs);
  OH_LOG_INFO(LOG_APP, "WPEF raw=%{public}ux%{public}u stride=%{public}u format=%{public}u "
    "frameBytes=%{public}llu expectedBytes=%{public}llu frames=%{public}u fps=%{public}.3f "
    "out=%{public}dx%{public}d dst=%{public}d,%{public}d,%{public}d,%{public}d "
    "src=%{public}.3f,%{public}.3f,%{public}.3f,%{public}.3f",
    rawW, rawH, rawStride, pixelFormat, static_cast<unsigned long long>(frameBytes),
    static_cast<unsigned long long>(expectedFrameBytes), frameCount, req.fps,
    req.outW, req.outH, req.dstX, req.dstY, req.dstW, req.dstH, req.srcX, req.srcY, req.srcW, req.srcH);
  const uint32_t frameLimit = smooth ? (stream ? 18000 : kMaxSmoothFrames) : req.extendedTimeline ? kMaxExtendedFrames : kMaxFrames;
  const int64_t durationLimit = req.extendedTimeline ? kMaxExtendedDurationUs : kMaxDurationUs;
  const bool streamFpsValid = !smooth || outFps == 30 || outFps == 60;
  if (frameCount < 2 || frameCount > frameLimit || (!nv12 && !rgba) || frameBytes != expectedFrameBytes ||
      frameBytes > kMaxPayloadBytes || (!stream && frameBytes > (kMaxPayloadBytes - 40) / frameCount) ||
      (stream && (!req.extendedTimeline || !nv12 || rawStride != rawW ||
        frameBytes > 32 * 1024 * 1024 || !streamFpsValid)) ||
      FrameTimeUs(frameCount, outFps) > durationLimit || !finiteRequest ||
      req.startEpochMs < 0 ||
      req.outW < 64 || req.outH < 64 || req.outW > kMaxOutputDimension || req.outH > kMaxOutputDimension ||
      req.outW % 2 != 0 || req.outH % 2 != 0 || req.dstW < 2 || req.dstH < 2 ||
      req.dstX < 0 || req.dstY < 0 || req.dstX > req.outW - req.dstW || req.dstY > req.outH - req.dstH ||
      req.srcW <= 0 || req.srcH <= 0 || req.srcX < 0 || req.srcY < 0 ||
      req.srcX > rawW - req.srcW || req.srcY > rawH - req.srcH) {
    input.Close();
    result.code = "badFrameSequence";
    result.message = "帧序列尺寸、格式或时长超出安全范围";
    return result;
  }

  EncoderSize size {req.outW, req.outH};
  // Sequence frames are converted to limited-range BT.601 NV12 before encoding.
  const EncoderColor color {0, MATRIX_COEFFICIENT_BT601_525, COLOR_PRIMARY_BT709, TRANSFER_CHARACTERISTIC_BT709};
  OH_AVCodec *encoder = StartMotionEncoder(size, {outFps, 1.0, 4000000.0, req.highQuality,
    (FrameTimeUs(frameCount, outFps) + 999) / 1000, stream != nullptr}, color, result);
  if (encoder == nullptr) {
    input.Close();
    return result;
  }
  ResizeEncoderCanvas(req, size);
  OH_AVFormat *inDesc = OH_VideoEncoder_GetInputDescription(encoder);
  const int encStride = std::max(static_cast<int>(FormatInt(inDesc, OH_MD_KEY_VIDEO_STRIDE, req.outW)), req.outW);
  const int encSlice = std::max(static_cast<int>(FormatInt(inDesc, OH_MD_KEY_VIDEO_SLICE_HEIGHT, req.outH)), req.outH);
  if (inDesc != nullptr) {
    OH_AVFormat_Destroy(inDesc);
  }

  int outFd = open(req.dstPath.c_str(), O_CREAT | O_TRUNC | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0644);
  if (outFd < 0) {
    OH_VideoEncoder_Stop(encoder);
    OH_VideoEncoder_Destroy(encoder);
    input.Close();
    result.code = "storage";
    result.message = "无法创建输出文件";
    return result;
  }
  OH_AVMuxer *muxer = OH_AVMuxer_Create(outFd, AV_OUTPUT_FORMAT_MPEG_4);
  int32_t videoTrack = -1;
  OH_AVFormat *vfmt = OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, req.outW, req.outH);
  if (vfmt != nullptr) OH_AVFormat_SetDoubleValue(vfmt, OH_MD_KEY_FRAME_RATE, outFps);
  const bool trackOk = muxer != nullptr && vfmt != nullptr && OH_AVMuxer_AddTrack(muxer, &videoTrack, vfmt) == AV_ERR_OK;
  if (vfmt != nullptr) OH_AVFormat_Destroy(vfmt);
  if (!trackOk) {
    if (muxer != nullptr) {
      OH_AVMuxer_Destroy(muxer);
    }
    close(outFd);
    unlink(req.dstPath.c_str());
    OH_VideoEncoder_Stop(encoder);
    OH_VideoEncoder_Destroy(encoder);
    input.Close();
    result.code = "storage";
    result.message = "无法创建 MP4 视频轨";
    return result;
  }
  OH_AVFormat *meta = OH_AVFormat_Create();
  bool metadataOk = false;
  if (meta != nullptr) {
    const double cover = std::max(0.0, std::min(req.coverMs, FrameTimeUs(frameCount, outFps) / 1000.0 - 1.0));
    OH_AVFormat_SetFloatValue(meta, "com.openharmony.covertime", static_cast<float>(cover));
    OH_AVFormat_SetStringValue(meta, "com.openharmony.starttime", std::to_string(req.startEpochMs).c_str());
    OH_AVFormat_SetStringValue(meta, "com.openharmony.videoId", req.videoId.c_str());
    metadataOk = OH_AVMuxer_SetFormat(muxer, meta) == AV_ERR_OK;
    OH_AVFormat_Destroy(meta);
  }
  if (!metadataOk || OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
    OH_AVMuxer_Destroy(muxer);
    close(outFd);
    unlink(req.dstPath.c_str());
    OH_VideoEncoder_Stop(encoder);
    OH_VideoEncoder_Destroy(encoder);
    input.Close();
    result.code = "storage";
    result.message = "无法开始写入 MP4";
    return result;
  }

  bool failed = false;
  int framesWritten = 0;
  EncoderOutputState output;
  output.fps = outFps;
  output.maxBytes = stream ? 64ULL * 1024 * 1024 : UINT64_MAX;
  try {
  AxisMap colMap;
  AxisMap rowMap;
  BuildMaps(req, rawW, rawH, colMap, rowMap);
  std::vector<uint8_t> payload(static_cast<size_t>(frameBytes));
  std::vector<uint8_t> sourceNv12;
  std::vector<uint8_t> rendered;
  output.pictureSeen.resize(frameCount, false);
  for (uint32_t i = 0; i < frameCount && !g_cancel.load(); ++i) {
    if (!ReadExact(input, payload.data(), payload.size())) {
      failed = true;
      break;
    }
    const uint8_t *source = payload.data();
    if (rgba) {
      RgbaToNv12(payload, static_cast<int>(rawW), static_cast<int>(rawH), static_cast<int>(rawStride), sourceNv12);
      source = sourceNv12.data();
    }
    const int sourceStride = rgba ? static_cast<int>(rawW) : static_cast<int>(rawStride);
    RenderFrame(source, sourceStride, static_cast<int>(rawH), req,
                colMap, rowMap, rendered, encStride, encSlice);
    uint32_t eidx = 0;
    if (!WaitForEncoderInput(encoder, muxer, videoTrack, output, eidx)) {
      failed = true;
      break;
    }
    OH_AVBuffer *input = OH_VideoEncoder_GetInputBuffer(encoder, eidx);
    const size_t needed = static_cast<size_t>(encStride) * encSlice * 3 / 2;
    if (input == nullptr || OH_AVBuffer_GetCapacity(input) < static_cast<int32_t>(needed) ||
        OH_AVBuffer_GetAddr(input) == nullptr) {
      failed = true;
      break;
    }
    std::memcpy(OH_AVBuffer_GetAddr(input), rendered.data(), needed);
    OH_AVCodecBufferAttr attr {};
    attr.pts = FrameTimeUs(i, outFps);
    attr.offset = 0;
    attr.size = static_cast<int32_t>(needed);
    attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
    if (OH_AVBuffer_SetBufferAttr(input, &attr) != AV_ERR_OK ||
        OH_VideoEncoder_PushInputBuffer(encoder, eidx) != AV_ERR_OK) {
      failed = true;
      break;
    }
    ++framesWritten;
    output.submittedFrames = framesWritten;
    if (!DrainEncoder(encoder, muxer, videoTrack, false, output)) {
      failed = true;
      break;
    }
    g_progressPermille.store(static_cast<int>((i + 1) * 900 / frameCount));
  }
  if (!failed && !g_cancel.load() && framesWritten == static_cast<int>(frameCount)) {
    uint32_t eidx = 0;
    OH_AVBuffer *input = WaitForEncoderInput(encoder, muxer, videoTrack, output, eidx)
      ? OH_VideoEncoder_GetInputBuffer(encoder, eidx) : nullptr;
    if (input == nullptr) {
      failed = true;
    } else {
      OH_AVCodecBufferAttr attr {};
      attr.pts = FrameTimeUs(framesWritten, outFps);
      attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
      failed = OH_AVBuffer_SetBufferAttr(input, &attr) != AV_ERR_OK ||
        OH_VideoEncoder_PushInputBuffer(encoder, eidx) != AV_ERR_OK ||
        !DrainEncoder(encoder, muxer, videoTrack, true, output);
    }
  }
  } catch (...) { failed = true; }
  const OH_AVErrCode muxerStopped = OH_AVMuxer_Stop(muxer);
  OH_AVMuxer_Destroy(muxer);
  close(outFd);
  const OH_AVErrCode encoderStopped = OH_VideoEncoder_Stop(encoder);
  OH_VideoEncoder_Destroy(encoder);
  input.Close();
  OH_LOG_INFO(LOG_APP, "encode complete submitted=%{public}d expected=%{public}u samples=%{public}d "
    "eos=%{public}d failed=%{public}d cancelled=%{public}d muxStop=%{public}d encoderStop=%{public}d",
    framesWritten, frameCount, output.samplesWritten, static_cast<int>(output.eosSeen),
    static_cast<int>(failed), static_cast<int>(g_cancel.load()), static_cast<int>(muxerStopped),
    static_cast<int>(encoderStopped));
  if (failed || g_cancel.load() || framesWritten != static_cast<int>(frameCount) ||
      !output.eosSeen || output.samplesWritten != framesWritten ||
      muxerStopped != AV_ERR_OK || encoderStopped != AV_ERR_OK) {
    unlink(req.dstPath.c_str());
    result.code = g_cancel.load() ? "cancelled" : "encodeFailed";
    result.message = g_cancel.load() ? "已取消" : "帧序列编码失败";
    return result;
  }
  g_progressPermille.store(1000);
  result.ok = true;
  result.code = "ok";
  result.message = "帧序列已编码为 H.264";
  result.frames = framesWritten;
  result.durationMs = FrameTimeUs(framesWritten, outFps) / 1000;
  result.width = req.outW;
  result.height = req.outH;
  result.hasAudio = false;
  OH_LOG_INFO(LOG_APP, "frame sequence exported frames=%{public}d durationMs=%{public}lld",
              framesWritten, static_cast<long long>(result.durationMs));
  return result;
}

}  // namespace movingclip
