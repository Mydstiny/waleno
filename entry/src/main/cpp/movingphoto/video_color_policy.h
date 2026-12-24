#ifndef WPE_VIDEO_COLOR_POLICY_H
#define WPE_VIDEO_COLOR_POLICY_H
#include <algorithm>
#include <cstdint>
#include <vector>

namespace movingclip {
constexpr int64_t kColorWorkBytes = 256LL * 1024 * 1024;
constexpr int64_t kColorSpaceReserve = 32LL * 1024 * 1024;
constexpr int64_t kColorPrerollUs = 30000000;
constexpr int kColorFrameLimit = 80000;

inline bool ColorRangeValid(int64_t startMs, int64_t endMs) {
  return startMs >= 0 && endMs > startMs && endMs <= 86400000 && endMs - startMs <= 300000;
}
inline bool ColorTimelineOffsetValid(int64_t offsetUs) {
  return offsetUs >= -kColorPrerollUs && offsetUs <= 86400000000LL;
}
// The selected end and preparation offset are already bounded. Compare in
// local time before adding: a malformed source duration may be INT64_MAX.
inline int64_t ColorSourceEndUs(int64_t selectedEndUs, int64_t durationUs, int64_t offsetUs) {
  return durationUs > 0 && durationUs < selectedEndUs - offsetUs ? durationUs + offsetUs : selectedEndUs;
}

// A surface encoder must preserve every submitted presentation timestamp. A
// fresh CFR timeline is not a substitute for the user's selected VFR interval.
class ColorPtsLedger {
 public:
  bool Submit(int64_t sourcePts, int64_t startUs, int64_t endUs) {
    if (sourcePts < startUs - kColorPrerollUs || sourcePts >= endUs ||
        values_.size() >= kColorFrameLimit || (!values_.empty() && sourcePts <= values_.back())) return false;
    values_.push_back(sourcePts);return true;
  }
  bool Accept(int64_t encodedPts) {
    if (written_ >= values_.size() || encodedPts != values_[written_] - values_.front()) return false;
    ++written_;return true;
  }
  bool Complete() const { return !values_.empty() && written_ == values_.size(); }
  int Count() const { return static_cast<int>(values_.size()); }
  int Written() const { return static_cast<int>(written_); }
  int64_t First() const { return values_.empty() ? 0 : values_.front(); }
  int64_t Last() const { return values_.empty() ? 0 : values_.back(); }
  int64_t RelativeLast() const { return Last() - First(); }
 private:
  std::vector<int64_t> values_;
  std::size_t written_ = 0;
};
}
#endif
