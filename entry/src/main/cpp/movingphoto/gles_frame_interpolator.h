#ifndef MOVINGPHOTO_GLES_FRAME_INTERPOLATOR_H
#define MOVINGPHOTO_GLES_FRAME_INTERPOLATOR_H
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace movingclip {
enum class InterpolationStep { History, Frame, Unavailable, InvalidInput, Failed };
struct InterpolationResult {
  InterpolationStep step = InterpolationStep::Unavailable;
  int nativeCode = 0;
};

/** Thread-affine, bounded two-frame prediction for opaque, tightly packed RGBA.
 * Construct, open, push and destroy on the same worker. The first valid input
 * primes history; later outputs describe the midpoint of two adjacent inputs.
 * It neither schedules timestamps nor owns media files, windows or wallpaper.
 * It restores the worker's prior EGL context and never terminates a display
 * shared with other rendering components. Unsupported SDK/devices return
 * Unavailable so callers can retain their existing non-interpolating route. */
class GlesFrameInterpolator final {
 public:
  GlesFrameInterpolator();
  ~GlesFrameInterpolator();
  GlesFrameInterpolator(const GlesFrameInterpolator&) = delete;
  GlesFrameInterpolator& operator=(const GlesFrameInterpolator&) = delete;
  GlesFrameInterpolator(GlesFrameInterpolator&&) = delete;
  GlesFrameInterpolator& operator=(GlesFrameInterpolator&&) = delete;
  bool Open(int width, int height);
  bool Ready() const;
  const std::string& Error() const { return error_; }
  InterpolationResult Push(const uint8_t* rgba, size_t bytes, std::vector<uint8_t>& midpoint);
 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  std::string error_;
};
}  // namespace movingclip
#endif
