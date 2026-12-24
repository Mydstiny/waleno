#ifndef MOVINGPHOTO_PACKED_PIXEL_CONVERT_H
#define MOVINGPHOTO_PACKED_PIXEL_CONVERT_H
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
namespace movingclip {
// Match blendMotionRgba, including half-up rounding and opaque output.
// The binding validates equally sized, nonempty packed inputs and finite mix.
// Sources are borrowed only for this synchronous call and are never modified.
inline void BlendPackedRgba(const uint8_t *first, const uint8_t *second, size_t bytes,
                            double mix, uint8_t *out) {
  const double ratio = std::clamp(mix, 0.0, 1.0);
  const double inverse = 1.0 - ratio;
  for (size_t p = 0; p < bytes; p += 4) {
    for (size_t c = 0; c < 3; ++c) {
      const double firstTerm = first[p + c] * inverse;
      const double secondTerm = second[p + c] * ratio;
      out[p + c] = static_cast<uint8_t>(std::floor(firstTerm + secondTerm + 0.5));
    }
    out[p + 3] = 255;
  }
}

// mode0=opaque, mode1=premultiplied, mode2=straight alpha. Match the existing JS black composition exactly.
inline void NormalizePackedRgba(uint8_t *rgba, size_t bytes, int mode) {
  for (size_t p = 0; p < bytes; p += 4) {
    const int alpha = mode == 0 ? 255 : rgba[p + 3];
    if (alpha == 0) { rgba[p] = rgba[p + 1] = rgba[p + 2] = 0; }
    else if (mode == 2) {
      rgba[p] = (rgba[p] * alpha + 127) / 255;
      rgba[p + 1] = (rgba[p + 1] * alpha + 127) / 255;
      rgba[p + 2] = (rgba[p + 2] * alpha + 127) / 255;
    }
    rgba[p + 3] = 255;
  }
}
// Packed, already black-composited RGBA -> BT.601 limited-range NV12.
// The caller validates even dimensions, input length and destination capacity.
inline void ConvertPackedRgbaToNv12(const uint8_t *rgba, int width, int height, uint8_t *out) {
  const size_t pixels = static_cast<size_t>(width) * height;
  auto byte = [](int value) { return static_cast<uint8_t>(std::clamp(value, 0, 255)); };
  for (size_t i = 0; i < pixels; ++i) {
    const uint8_t *p = rgba + i * 4;
    out[i] = byte(((66 * p[0] + 129 * p[1] + 25 * p[2] + 128) >> 8) + 16);
  }
  size_t uv = pixels;
  for (int y = 0; y < height; y += 2) for (int x = 0; x < width; x += 2) {
    int u = 0, v = 0;
    for (int dy = 0; dy < 2; ++dy) for (int dx = 0; dx < 2; ++dx) {
      const uint8_t *p = rgba + (static_cast<size_t>(y + dy) * width + x + dx) * 4;
      u += ((-38 * p[0] - 74 * p[1] + 112 * p[2] + 128) >> 8) + 128;
      v += ((112 * p[0] - 94 * p[1] - 18 * p[2] + 128) >> 8) + 128;
    }
    out[uv++] = byte(u >> 2);out[uv++] = byte(v >> 2);
  }
}
}  // namespace movingclip
#endif
