#include "video_encoder_config.h"
#include "output_bitrate.h"

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avformat.h>

#include <numeric>
#include <vector>

namespace movingclip {
namespace {

constexpr int kMinOutputEdge = 64;

int CodecAlignment(OH_AVCapability *capability, bool horizontal) {
  int32_t value = 0;
  if (capability != nullptr) {
    const auto status = horizontal ? OH_AVCapability_GetVideoWidthAlignment(capability, &value)
                                   : OH_AVCapability_GetVideoHeightAlignment(capability, &value);
    if (status == AV_ERR_OK && value > 0 && value <= 4096) return std::lcm(2, value);
  }
  return 2;
}

EncoderSize AlignedSize(EncoderSize size, int longEdge, int xAlignment, int yAlignment) {
  const int requestedLongEdge = std::max(size.width, size.height);
  return {size.width * longEdge / requestedLongEdge / xAlignment * xAlignment,
          size.height * longEdge / requestedLongEdge / yAlignment * yAlignment};
}

std::vector<EncoderSize> EncoderSizes(EncoderSize requested, double fps, OH_AVCapability *capability) {
  const int xAlignment = CodecAlignment(capability, true);
  const int yAlignment = CodecAlignment(capability, false);
  const int longEdge = std::max(requested.width, requested.height);
  std::vector<EncoderSize> sizes {requested};
  const auto add = [&](EncoderSize size) {
    if (size.width >= kMinOutputEdge && size.height >= kMinOutputEdge &&
        std::find(sizes.begin(), sizes.end(), size) == sizes.end()) {
      sizes.push_back(size);
    }
  };
  // An even size can be accepted by Configure even when the capability reports stricter alignment.
  add(AlignedSize(requested, longEdge, xAlignment, yAlignment));
  if (capability != nullptr) {
    OH_AVRange width {};
    OH_AVRange height {};
    if (OH_AVCapability_GetVideoWidthRange(capability, &width) == AV_ERR_OK &&
        OH_AVCapability_GetVideoHeightRange(capability, &height) == AV_ERR_OK &&
        width.minVal > 0 && width.minVal <= requested.width &&
        height.minVal > 0 && height.minVal <= requested.height) {
      const int minWidth = std::max(kMinOutputEdge, width.minVal);
      const int minHeight = std::max(kMinOutputEdge, height.minVal);
      const auto firstAlignedEdge = [longEdge](int minimum, int step, int requestedAxis) {
        const int aligned = (minimum + step - 1) / step * step;
        return (aligned * longEdge + requestedAxis - 1) / requestedAxis;
      };
      int low = std::max(firstAlignedEdge(minWidth, xAlignment, requested.width),
                         firstAlignedEdge(minHeight, yAlignment, requested.height));
      int high = longEdge;
      EncoderSize best;
      // Within the valid aligned range, reducing the picture area reduces the AVC throughput required.
      while (low <= high) {
        const int edge = (low + high) / 2;
        const EncoderSize size = AlignedSize(requested, edge, xAlignment, yAlignment);
        if (OH_AVCapability_AreVideoSizeAndFrameRateSupported(capability, size.width, size.height, fps)) {
          best = size;
          low = edge + 1;
        } else {
          high = edge - 1;
        }
      }
      add(best);
    }
  }
  // Some firmware advertises sizes it rejects at startup, or supplies no capability data.
  // Keep the fallback bounded and retain the selected frame grid and aspect ratio.
  for (int edge : {3840, 3200, 2880, 2560, 2160, 1920, 1600, 1440, 1280, 960, 720, 540, 360}) {
    if (edge < longEdge) add(AlignedSize(requested, edge, xAlignment, yAlignment));
  }
  // Sort fallback sizes so an optimistic capability query cannot skip a larger valid preset
  // and a pessimistic query cannot push a smaller result ahead of it.
  std::stable_sort(sizes.begin() + 1, sizes.end(), [](EncoderSize a, EncoderSize b) {
    return a.width * a.height > b.width * b.height;
  });
  return sizes;
}

bool IsParameterError(int code) {
  return code == AV_ERR_INVALID_VAL || code == AV_ERR_UNSUPPORT || code == AV_ERR_UNSUPPORTED_FORMAT;
}

int ConfigureEncoder(OH_AVCodec *encoder, EncoderSize size, double fps, int64_t bitRate,
                     bool vbr, const EncoderColor &color) {
  OH_AVFormat *format = OH_AVFormat_Create();
  if (format == nullptr) return AV_ERR_NO_MEMORY;
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, size.width);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, size.height);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
  OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, fps);
  OH_AVFormat_SetLongValue(format, OH_MD_KEY_BITRATE, bitRate);
  if (vbr) OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENCODE_BITRATE_MODE, VBR);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_I_FRAME_INTERVAL, 1000);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_RANGE_FLAG, color.range);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_MATRIX_COEFFICIENTS, color.matrix);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_COLOR_PRIMARIES, color.primaries);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_TRANSFER_CHARACTERISTICS, color.transfer);
  const int status = OH_VideoEncoder_Configure(encoder, format);
  OH_AVFormat_Destroy(format);
  return status;
}

}  // namespace

std::vector<EncoderSize> MotionEncoderCandidateSizes(EncoderSize requested, double fps) {
  return EncoderSizes(requested, fps, OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_AVC, true));
}

OH_AVCodec *StartMotionEncoder(EncoderSize &size, const EncoderSettings &settings,
                               const EncoderColor &color, ClipResult &result) {
  OH_AVCapability *capability = OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_AVC, true);
  const bool vbr = capability == nullptr || OH_AVCapability_IsEncoderBitrateModeSupported(capability, BITRATE_MODE_VBR);
  OH_AVRange bitrateRange {};
  const bool boundedByCodec = capability != nullptr &&
    OH_AVCapability_GetEncoderBitrateRange(capability, &bitrateRange) == AV_ERR_OK &&
    bitrateRange.minVal >= 0 && bitrateRange.maxVal > 0 && bitrateRange.minVal <= bitrateRange.maxVal;
  int status = AV_ERR_INVALID_VAL;
  int bitrateRetries = 2;
  for (const EncoderSize candidate : EncoderSizes(size, settings.fps, capability)) {
    const double pixels = candidate.width * static_cast<double>(candidate.height) * settings.pictureFraction;
    const auto bitrate = [&](bool highQuality) {
      int64_t value = EncodeBitrate(pixels, settings.fps, settings.bitrateFloor, highQuality, settings.durationMs);
      if (settings.boundPayload) value = PayloadBoundBitrate(value, settings.durationMs);
      if (boundedByCodec) value = std::clamp<int64_t>(value, bitrateRange.minVal, bitrateRange.maxVal);
      return value;
    };
    const int64_t preferred = bitrate(settings.highQuality);
    const int64_t standard = bitrate(false);
    for (const int64_t target : {preferred, standard}) {
      if (g_cancel.load()) {
        result.code = "cancelled"; result.message = "已取消";
        return nullptr;
      }
      OH_AVCodec *encoder = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
      if (encoder == nullptr) {
        result.code = "encoderUnavailable"; result.message = "设备没有可用的 H.264 编码器";
        return nullptr;
      }
      const int configured = ConfigureEncoder(encoder, candidate, settings.fps, target, vbr, color);
      const int prepared = configured == AV_ERR_OK ? OH_VideoEncoder_Prepare(encoder) : configured;
      status = prepared == AV_ERR_OK ? OH_VideoEncoder_Start(encoder) : prepared;
      if (status == AV_ERR_OK && !g_cancel.load()) {
        result.encoderBitrate = target;
        result.bitrateFallback = target != preferred;
        size = candidate;
        OH_LOG_INFO(LOG_APP, "encoder size=%{public}dx%{public}d fps=%{public}.3f bitrate=%{public}lld",
          size.width, size.height, settings.fps, static_cast<long long>(target));
        return encoder;
      }
      if (status == AV_ERR_OK) OH_VideoEncoder_Stop(encoder);
      OH_VideoEncoder_Destroy(encoder);
      OH_LOG_WARN(LOG_APP, "encoder startup size=%{public}dx%{public}d fps=%{public}.3f stage=%{public}d code=%{public}d",
        candidate.width, candidate.height, settings.fps, configured != AV_ERR_OK ? 1 : prepared != AV_ERR_OK ? 2 : 3, status);
      if (!IsParameterError(status) && status != AV_ERR_UNKNOWN) break;
      // Preserve spatial detail if high bitrate was rejected. Never retry an identical format.
      if (preferred <= standard || target == standard || bitrateRetries == 0 ||
          (!(candidate == size) && capability != nullptr &&
           !OH_AVCapability_IsVideoSizeSupported(capability, candidate.width, candidate.height))) break;
      --bitrateRetries;
    }
    if (g_cancel.load() || (!IsParameterError(status) && status != AV_ERR_UNKNOWN)) break;
  }
  if (g_cancel.load()) {
    result.code = "cancelled"; result.message = "已取消";
  } else if (IsParameterError(status)) {
    result.code = "encoderParametersUnsupported";
    result.message = "当前设备无法按所选画幅和帧率编码，请调整帧率或画布方向";
  } else {
    result.code = "encoderStartFailed"; result.message = "视频编码器启动失败，请稍后重试";
  }
  return nullptr;
}

}  // namespace movingclip
