#ifndef WPE_COMPACT_MP4_REPEAT_H
#define WPE_COMPACT_MP4_REPEAT_H
#include <cstdint>
#include <functional>
#include <string>
namespace movingclip {
enum class CompactRepeatStatus { Ok, Unsupported, Limit, Cancelled, IoError };
struct CompactRepeatResult {
  CompactRepeatStatus status = CompactRepeatStatus::Unsupported;
  int frames = 0;
  int64_t durationMs = 0;
};
// Own silent, closed-GOP CFR AVC only. Logical sample tables reuse one physical payload.
// This creates a finite MP4; it does not request a system replay policy.
CompactRepeatResult CompactRepeatMp4(const std::string &source, const std::string &destination,
  int64_t durationMs, double expectedFps, const std::function<bool()> &cancelled,
  int expectedSourceFrames = 0, int expectedOutputFrames = 0);
}
#endif
