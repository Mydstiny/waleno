#ifndef MOVINGPHOTO_OUTPUT_BITRATE_H
#define MOVINGPHOTO_OUTPUT_BITRATE_H
#include <algorithm>
#include <cstdint>

namespace movingclip {
// Reserve container overhead and VBR headroom for one physically encoded video.
inline int64_t PayloadBoundBitrate(int64_t requested, int64_t durationMs) {
  if (durationMs <= 0) return requested;
  constexpr int64_t payloadBits = (64LL * 1024 * 1024 - 512 * 1024) * 8;
  const int64_t target = payloadBits * 4 / 5 * 1000 / durationMs;
  return std::min(requested, std::max<int64_t>(128000, target));
}

// 画质档位：一般压缩保持原有 0.14 bit/像素/帧、20 Mbps 上限；
// 近无损为 0.30 bit/像素/帧、下限翻倍、50 Mbps 上限，再按载荷与设备能力封顶。
inline int64_t EncodeBitrate(double pixels, double fps, double floorBps, bool highQuality, int64_t durationMs) {
  const double perPixel = highQuality ? 0.30 : 0.14;
  const double ceiling = highQuality ? 50000000.0 : 20000000.0;
  const double floor = highQuality ? floorBps * 2 : floorBps;
  const int64_t requested = static_cast<int64_t>(std::min(ceiling, std::max(floor, pixels * fps * perPixel)));
  return highQuality ? PayloadBoundBitrate(requested, durationMs) : requested;
}
}  // namespace movingclip
#endif
