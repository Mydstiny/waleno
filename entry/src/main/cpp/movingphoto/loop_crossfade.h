/** Bounded streaming NV12 overlap. A cycle starts after its cached head and
 * ends by dissolving into that head; the next cycle continues from there.
 * Only the overlap is retained, irrespective of source-cycle length.
 * Zero overlap also provides the same global CFR grid for ordinary video cuts. */
#ifndef MOVINGPHOTO_LOOP_CROSSFADE_H
#define MOVINGPHOTO_LOOP_CROSSFADE_H
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <memory>
#include <new>
#include "head_frame_store.h"

namespace movingclip {
/** Metadata exposes duration in whole milliseconds. Keep that logical frame
 * grid when the actual container end differs only by this rounding interval. */
inline int64_t CfrSourceDurationUs(int64_t startUs, int64_t actualEndUs, int64_t selectedEndMs) {
  if (startUs < 0 || actualEndUs <= startUs || selectedEndMs < 0 || selectedEndMs > 86400000) return 0;
  const int64_t selectedEndUs = selectedEndMs * 1000;
  if (selectedEndUs < actualEndUs || selectedEndUs - actualEndUs > 1000) return 0;
  return selectedEndUs - startUs;
}
class LoopCrossfade {
 public:
  bool Configure(int64_t sourceUs, int64_t overlapMs, double fps, size_t frameBytes, bool reuseHeldFrames = false,
      const HeadSpoolOptions *spool = nullptr) {
    if (count_ != 0 || sourceUs < 50000 || sourceUs > 300000000 || overlapMs < 0 ||
        overlapMs > 100000 || (fps != 30 && fps != 60) ||
        frameBytes == 0 || frameBytes > kCrossfadeBytes / 5) return false;
    const double n = sourceUs * fps / 1000000.0, l = overlapMs * fps / 1000.0;
    const int count = std::max(2, static_cast<int>(std::llround(n))), overlap = static_cast<int>(std::llround(l));
    if (count > 18000 || (overlap != 0 && overlap < 3) || overlap > count / 3) return false;
    if (overlap > 0) {
      mixed_.reset(new (std::nothrow) uint8_t[frameBytes]);
      if (!mixed_ || !head_.Configure(overlap, frameBytes, reuseHeldFrames, spool)) { mixed_.reset();return false; }
    }
    count_ = count;overlap_ = overlap;bytes_ = frameBytes;fps_ = fps;
    return true;
  }
  int SourceFrames() const { return count_; }
  int OutputFrames() const { return count_ - overlap_; }
  int Next() const { return next_; }
  int HeadFrames() const { return overlap_; }
  int CachedHeadFrames() const { return static_cast<int>(head_.Cached()); }
  size_t HeadStorageBytes() const { return head_.Cached() * bytes_; }
  size_t HeadMemoryBytes() const { return head_.MemoryBytes(); }
  size_t HeadSpoolBytes() const { return head_.SpoolBytes(); }
  bool HeadAnonymous() const { return head_.Anonymous(); }
  int HeadSpoolFallback() const { return head_.SpoolFallback(); }
  bool Failed() const { return head_.Failure() != 0; }
  bool CapacityExceeded() const { return head_.Failure() == 1; }
  bool StorageFailed() const { return head_.Failure() == 3; }
  int64_t SourceTimeUs() const { return std::llround(next_ * 1000000.0 / fps_); }
  bool Due(int64_t relativePtsUs) const {
    return relativePtsUs >= 0 && next_ < count_ &&
      (SourceTimeUs() <= relativePtsUs || SourceTimeUs() - relativePtsUs <= 1);
  }
  int64_t OutputTimeUs() const { return std::llround((next_ - overlap_ - 1) * 1000000.0 / fps_); }
  /** A nullptr is either a retained head or a failure; callers must check Failed().
   * A nonnegative generation identifies one unchanged rendered decoder picture.
   * Both the generation and every byte must match before storage is shared. */
  const uint8_t *Consume(const uint8_t *frame, int64_t generation = -1) {
    if (!frame || !count_ || Failed() || next_ >= count_) return nullptr;
    const int index = next_;
    if (index < overlap_) {
      if (!head_.Append(frame, generation)) return nullptr;
      ++next_;return nullptr;
    }
    if (index < count_ - overlap_) { ++next_;return frame; }
    const int headIndex = index - (count_ - overlap_);
    const double t = headIndex / static_cast<double>(overlap_);
    const uint32_t mix = static_cast<uint32_t>(std::llround(t * t * (3 - 2 * t) * 65536));
    const uint8_t *head = head_.At(headIndex);
    if (!head) return nullptr;
    ++next_;
    for (size_t i = 0; i < bytes_; ++i) {
      mixed_[i] = static_cast<uint8_t>((frame[i] * (65536 - mix) + head[i] * mix + 32768) >> 16);
    }
    return mixed_.get();
  }
 private:
  int count_ = 0, overlap_ = 0, next_ = 0;
  size_t bytes_ = 0;
  double fps_ = 30;
  HeadFrameStore head_;
  std::unique_ptr<uint8_t[]> mixed_;
};
}  // namespace movingclip
#endif
