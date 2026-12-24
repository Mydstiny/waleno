/** Public VPE HDR -> BT.709 SDR preparation. The returned file is temporary,
 * not a wallpaper. Original source coordinates/times remain the caller's contract. */
#ifndef WPE_VIDEO_COLOR_PREPARE_H
#define WPE_VIDEO_COLOR_PREPARE_H
#include <cstdint>
#include <string>

namespace movingclip {
struct VideoColorRequest {
  std::string srcPath, dstPath;
  int64_t startMs = 0, endMs = 0;
  bool keepAudio = false;
};
struct VideoColorResult {
  bool ok = false, prepared = false, hasAudio = false;
  std::string code, message;
  // Add this to a prepared file's PTS to recover original source time.
  int64_t timelineOffsetUs = 0;
  int64_t sourceDurationUs = 0, firstSourcePtsUs = 0, lastSourcePtsUs = 0;
  int frames = 0, width = 0, height = 0, rotation = 0;
  int matrix = -1, primaries = -1, transfer = -1, range = 0, nativeFormat = -1;
  double fps = 0;
  int stage = 0, nativeError = 0, cleanupError = 0;
  int surfaceFrames = 0, zeroSizedSurfaceFrames = 0, convertedFrames = 0, encodedFrames = 0;
};
// Uses the existing native job's g_cancel. Only the job owner resets cancellation.
// SDR returns prepared=false without creating dstPath. On HDR success the caller
// owns exactly dstPath and must unlink it after all consumers have completed.
VideoColorResult PrepareVideoColor(const VideoColorRequest &request);
}
#endif
