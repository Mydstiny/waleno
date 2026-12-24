#ifndef MOVINGPHOTO_VIDEO_ENCODER_CONFIG_H
#define MOVINGPHOTO_VIDEO_ENCODER_CONFIG_H

#include "clip_exporter.h"

#include <algorithm>
#include <cmath>
#include <vector>

struct OH_AVCodec;

namespace movingclip {

struct EncoderSize {
  int width = 0;
  int height = 0;

  bool operator==(const EncoderSize &other) const {
    return width == other.width && height == other.height;
  }
};

std::vector<EncoderSize> MotionEncoderCandidateSizes(EncoderSize requested, double fps);

struct EncoderSettings {
  double fps;
  double pictureFraction;
  double bitrateFloor;
  bool highQuality;
  int64_t durationMs;
  bool boundPayload;
};

struct EncoderColor {
  int range;
  int matrix;
  int primaries;
  int transfer;
};

/** Returns a started synchronous NV12 AVC encoder. The caller owns it. */
OH_AVCodec *StartMotionEncoder(EncoderSize &size, const EncoderSettings &settings,
                               const EncoderColor &color, ClipResult &result);

/** Keep the selected source rectangle, fitting the original canvas uniformly into the aligned size. */
template <typename Request>
void ResizeEncoderCanvas(Request &req, EncoderSize size) {
  if (size.width == req.outW && size.height == req.outH) return;
  const double scale = std::min(static_cast<double>(size.width) / req.outW,
                                static_cast<double>(size.height) / req.outH);
  const double left = (size.width - req.outW * scale) / 2;
  const double top = (size.height - req.outH * scale) / 2;
  const auto evenRound = [](double value) { return 2 * static_cast<int>(std::lround(value / 2)); };
  req.dstW = std::clamp(evenRound(req.dstW * scale), 2, size.width);
  req.dstH = std::clamp(evenRound(req.dstH * scale), 2, size.height);
  req.dstX = std::clamp(evenRound(left + req.dstX * scale), 0, size.width - req.dstW);
  req.dstY = std::clamp(evenRound(top + req.dstY * scale), 0, size.height - req.dstH);
  req.outW = size.width;
  req.outH = size.height;
}

}  // namespace movingclip
#endif
