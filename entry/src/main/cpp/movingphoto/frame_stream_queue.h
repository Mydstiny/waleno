/** One queued NV12 frame; the producer waits for the encoder instead of
 * materializing a whole raw cycle. No SDK, filesystem, or wallpaper access. */
#ifndef MOVINGPHOTO_FRAME_STREAM_QUEUE_H
#define MOVINGPHOTO_FRAME_STREAM_QUEUE_H
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <vector>
#include <utility>
#include "clip_exporter.h"

namespace movingclip {
class FrameStreamQueue final : public FrameSequenceInput {
 public:
  explicit FrameStreamQueue(const uint8_t *header, size_t length) {
    if (!header || length != header_.size()) return;
    std::memcpy(header_.data(), header, length);
    const auto field = [&](size_t i) {
      const uint8_t *p = header_.data() + i;
      return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
    };
    const uint32_t w = field(8), h = field(12), stride = field(16);
    count_ = field(20);bytes_ = field(28);
    valid_ = std::memcmp(header_.data(), "WPEF", 4) == 0 && field(4) == 1 &&
      w >= 2 && h >= 2 && w <= 4096 && h <= 4096 && w % 2 == 0 && h % 2 == 0 &&
      stride == w && field(24) == 1 && field(32) == 0 && field(36) == 0 &&
      count_ >= 2 && count_ <= 18000 && bytes_ == uint64_t(w) * h * 3 / 2 &&
      bytes_ <= 32 * 1024 * 1024;
  }
  bool Valid() const { return valid_; }
  size_t FrameBytes() const { return bytes_; }
  uint32_t Count() const { return count_; }
  /** Reserve before copying an ArkTS buffer: at most one pending push exists. */
  bool Reserve(uint32_t index) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!valid_ || aborted_ || pending_ || index != accepted_ || accepted_ >= count_) return false;
    pending_ = true;return true;
  }
  void ReleaseReservation() {
    std::lock_guard<std::mutex> lock(mutex_);pending_ = false;cv_.notify_all();
  }
  /** 获取可复用的单帧缓冲，减少多 MiB 向量在每帧推流时的反复分配与缺页开销。 */
  std::vector<uint8_t> AcquireBuffer() {
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<uint8_t> reused;
    if (!aborted_ && !spare_.empty()) {
      reused = std::move(spare_);
    }
    return reused;
  }
  void ReturnBuffer(std::vector<uint8_t> &&buffer) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!aborted_ && consumed_ < count_ && spare_.empty() && buffer.capacity() >= bytes_) {
      spare_ = std::move(buffer);
    }
  }
  bool Push(std::vector<uint8_t> &&frame, const std::atomic<bool> &cancelled) {
    std::unique_lock<std::mutex> lock(mutex_);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
    while (!aborted_ && !cancelled.load() && !slot_.empty()) {
      if (cv_.wait_until(lock, std::min(deadline, std::chrono::steady_clock::now() +
          std::chrono::milliseconds(50))) == std::cv_status::timeout &&
          std::chrono::steady_clock::now() >= deadline) { aborted_ = true;cv_.notify_all(); }
    }
    if (!pending_ || aborted_ || cancelled.load() || frame.size() != bytes_ || accepted_ >= count_) return false;
    slot_ = std::move(frame);++accepted_;cv_.notify_all();return true;
  }
  bool Read(void *destination, size_t bytes) override {
    std::unique_lock<std::mutex> lock(mutex_);
    if (!valid_ || !destination || aborted_ || g_cancel.load()) return false;
    if (headerRead_ < header_.size()) {
      if (bytes > header_.size() - headerRead_) return false;
      std::memcpy(destination, header_.data() + headerRead_, bytes);headerRead_ += bytes;return true;
    }
    if (bytes != bytes_ || consumed_ >= count_) return false;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
    while (!aborted_ && !g_cancel.load() && slot_.empty()) {
      if (cv_.wait_until(lock, std::min(deadline, std::chrono::steady_clock::now() +
          std::chrono::milliseconds(50))) == std::cv_status::timeout &&
          std::chrono::steady_clock::now() >= deadline) { aborted_ = true;cv_.notify_all(); }
    }
    if (aborted_ || g_cancel.load() || slot_.size() != bytes_) return false;
    std::memcpy(destination, slot_.data(), bytes);
    ++consumed_;
    if (consumed_ < count_ && spare_.empty()) {
      // 归还到单槽缓冲池供下一帧复用，避免每帧重新分配大缓冲。
      spare_ = std::move(slot_);
    } else {
      std::vector<uint8_t>().swap(slot_);
    }
    if (consumed_ >= count_) {
      std::vector<uint8_t>().swap(spare_);
    }
    cv_.notify_all();return true;
  }
  void Abort() {
    std::lock_guard<std::mutex> lock(mutex_);aborted_ = true;
    std::vector<uint8_t>().swap(slot_);
    std::vector<uint8_t>().swap(spare_);
    cv_.notify_all();
  }
 private:
  std::array<uint8_t, 40> header_ {};
  size_t headerRead_ = 0, bytes_ = 0;
  uint32_t count_ = 0, accepted_ = 0, consumed_ = 0;
  bool valid_ = false, aborted_ = false, pending_ = false;
  std::mutex mutex_;
  std::condition_variable cv_;
  std::vector<uint8_t> slot_;
  std::vector<uint8_t> spare_;
};
}  // namespace movingclip
#endif
