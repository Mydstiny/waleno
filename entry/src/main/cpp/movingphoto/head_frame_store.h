/** Immutable, bounded overlap storage. Large heads spill to an unlinked private
 * file before any frame bytes are written. Closing the FD, including process
 * exit, reclaims the working data; this never creates a retained video asset. */
#ifndef MOVINGPHOTO_HEAD_FRAME_STORE_H
#define MOVINGPHOTO_HEAD_FRAME_STORE_H
#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <memory>
#include <new>
#include <string>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

namespace movingclip {
constexpr size_t kCrossfadeBytes = 128ULL * 1024 * 1024;
constexpr size_t kHeadSpoolBytes = 256ULL * 1024 * 1024;
constexpr size_t kHeadMetadataReserve = 4096;
inline int OpenHeadFile(const char *path) { return ::open(path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600); }
inline uint64_t HeadFreeBytes(int fd) {
  struct statvfs s {};
  if (::fstatvfs(fd, &s) != 0) return 0;
  const uint64_t block = s.f_frsize ? s.f_frsize : s.f_bsize, count = s.f_bavail;
  return !block ? 0 : count > std::numeric_limits<uint64_t>::max() / block
    ? std::numeric_limits<uint64_t>::max() : count * block;
}
struct HeadFileIO {
  int (*open)(const char *) = OpenHeadFile;
  int (*unlink)(const char *) = ::unlink;
  int (*close)(int) = ::close;
  ssize_t (*read)(int, void *, size_t, off_t) = ::pread;
  ssize_t (*write)(int, const void *, size_t, off_t) = ::pwrite;
  uint64_t (*freeBytes)(int) = HeadFreeBytes;
};
struct HeadStoreLimits {
  size_t memoryBytes = kCrossfadeBytes;
  size_t spoolBytes = kHeadSpoolBytes;
  uint64_t diskReserveBytes = 32ULL * 1024 * 1024;
};
struct HeadSpoolOptions {
  std::string path;
  bool (*cancelled)() = nullptr;
  HeadStoreLimits limits;
  HeadFileIO io;
};

class HeadFrameStore {
 public:
  ~HeadFrameStore() {
    if (fd_ >= 0) io_.close(fd_);
    // Only an empty, exclusively created name can remain after unlink failed.
    if (ownsName_) io_.unlink(path_.c_str());
  }
  bool Configure(size_t logical, size_t bytes, bool reuse, const HeadSpoolOptions *options) {
    if (logical_ || logical == 0 || logical > 6000 || bytes == 0 || bytes > kCrossfadeBytes / 5) return false;
    path_.clear();cancelled_ = nullptr;io_ = HeadFileIO{};failure_ = 0;spoolFallback_ = 0;
    const HeadStoreLimits limits = options ? options->limits : HeadStoreLimits{};
    if (limits.memoryBytes > kCrossfadeBytes || limits.spoolBytes > kHeadSpoolBytes) return false;
    const size_t metadata = kHeadMetadataReserve + logical * (sizeof(uint16_t) + sizeof(std::unique_ptr<uint8_t[]>));
    if (metadata >= limits.memoryBytes) return false;
    const size_t slots = (limits.memoryBytes - metadata) / bytes;
    if (slots <= 2) return false;
    capacity_ = std::min(logical, slots - 2);
    if (options) {
      if (options->path.size() > 3072 || !options->io.open || !options->io.unlink || !options->io.close ||
          !options->io.read || !options->io.write || !options->io.freeBytes) return false;
      try { path_ = options->path; } catch (const std::bad_alloc&) { failure_ = 2;return false; }
      cancelled_ = options->cancelled;io_ = options->io;
    }
    if (!reuse && logical > capacity_ && (path_.empty() || limits.spoolBytes / bytes < logical)) return false;
    memory_.reset(new (std::nothrow) std::unique_ptr<uint8_t[]>[capacity_]);
    index_.reset(new (std::nothrow) uint16_t[logical]);
    if (!memory_ || !index_) { memory_.reset();index_.reset();return false; }
    logical_ = logical;bytes_ = bytes;reuse_ = reuse;limits_ = limits;return true;
  }
  bool Append(const uint8_t *frame, int64_t generation) {
    if (!frame || !logical_ || failure_ || next_ >= logical_) return false;
    if (Cancelled()) return false;
    const uint8_t *last = cached_ ? (spooled_ ? buffer_.get() : memory_[cached_ - 1].get()) : nullptr;
    const bool same = reuse_ && generation >= 0 && generation == generation_ && last &&
      std::memcmp(last, frame, bytes_) == 0;
    if (!same) {
      if (!spooled_ && cached_ >= capacity_ && !Spill()) {
        if (!failure_) failure_ = 1;return false;
      }
      if (spooled_) {
        if (cached_ >= diskCapacity_) { failure_ = 1;return false; }
        if (!Write(frame, cached_ * bytes_, bytes_)) return false;
        if (frame != buffer_.get()) std::memcpy(buffer_.get(), frame, bytes_);
        loaded_ = cached_;
      } else {
        memory_[cached_].reset(new (std::nothrow) uint8_t[bytes_]);
        if (!memory_[cached_]) { failure_ = 2;return false; }
        std::memcpy(memory_[cached_].get(), frame, bytes_);
      }
      ++cached_;
    }
    index_[next_++] = static_cast<uint16_t>(cached_ - 1);generation_ = generation;return true;
  }
  const uint8_t *At(size_t logicalIndex) {
    if (failure_ || next_ != logical_ || logicalIndex >= next_ || index_[logicalIndex] >= cached_) {
      if (!failure_) failure_ = 3;return nullptr;
    }
    const size_t physical = index_[logicalIndex];
    if (!spooled_) return memory_[physical].get();
    if (loaded_ != physical && !Read(buffer_.get(), physical * bytes_, bytes_)) return nullptr;
    loaded_ = physical;return buffer_.get();
  }
  size_t Cached() const { return cached_; }
  size_t MemoryBytes() const { return (spooled_ ? 1 : cached_) * bytes_; }
  size_t SpoolBytes() const { return spooled_ ? cached_ * bytes_ : 0; }
  bool Anonymous() const { return spooled_; }
  int SpoolFallback() const { return spoolFallback_; }
  int Failure() const { return failure_; }
 private:
  bool Cancelled() {
    if (cancelled_ && cancelled_()) { failure_ = 4;return true; }return false;
  }
  bool Write(const uint8_t *data, size_t offset, size_t size) {
    int interrupts = 0;
    while (size) {
      if (Cancelled()) return false;
      const size_t n = std::min(size, size_t(256 * 1024));
      const ssize_t wrote = io_.write(fd_, data, n, static_cast<off_t>(offset));
      if (wrote < 0 && errno == EINTR && ++interrupts <= 16) continue;
      if (wrote <= 0 || static_cast<size_t>(wrote) > n) { failure_ = 3;return false; }
      interrupts = 0;data += wrote;offset += wrote;size -= wrote;
    }
    return true;
  }
  bool Read(uint8_t *data, size_t offset, size_t size) {
    int interrupts = 0;
    while (size) {
      if (Cancelled()) return false;
      const size_t n = std::min(size, size_t(256 * 1024));
      const ssize_t got = io_.read(fd_, data, n, static_cast<off_t>(offset));
      if (got < 0 && errno == EINTR && ++interrupts <= 16) continue;
      if (got <= 0 || static_cast<size_t>(got) > n) { failure_ = 3;return false; }
      interrupts = 0;data += got;offset += got;size -= got;
    }
    return true;
  }
  bool Spill() {
    if (Cancelled()) return false;
    if (path_.empty() || limits_.spoolBytes / bytes_ <= cached_) { spoolFallback_ = 1;return false; }
    const int opened = io_.open(path_.c_str());
    if (opened < 0) { spoolFallback_ = 2;return false; }
    ownsName_ = true;
    // No frame data is written under a persistent directory name.
    if (io_.unlink(path_.c_str()) != 0) { io_.close(opened);spoolFallback_ = 3;return false; }
    ownsName_ = false;
    struct stat st {};
    const uint64_t free = io_.freeBytes(opened);
    if (::fstat(opened, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 0 || free <= limits_.diskReserveBytes) {
      io_.close(opened);spoolFallback_ = 4;return false;
    }
    diskCapacity_ = std::min<uint64_t>(logical_, std::min<uint64_t>(limits_.spoolBytes / bytes_,
      (free - limits_.diskReserveBytes) / bytes_));
    if (diskCapacity_ <= cached_) { io_.close(opened);spoolFallback_ = 5;return false; }
    fd_ = opened;
    for (size_t i = 0; i < cached_; ++i) if (!Write(memory_[i].get(), i * bytes_, bytes_)) return false;
    // Reuse an existing allocation, so migration never adds another large buffer.
    buffer_ = std::move(memory_[cached_ - 1]);
    memory_.reset();loaded_ = cached_ - 1;spooled_ = true;return true;
  }
  size_t logical_ = 0, next_ = 0, cached_ = 0, bytes_ = 0, capacity_ = 0, diskCapacity_ = 0, loaded_ = 0;
  int64_t generation_ = -1;
  int failure_ = 0, fd_ = -1, spoolFallback_ = 0;
  bool reuse_ = false, spooled_ = false, ownsName_ = false;
  bool (*cancelled_)() = nullptr;
  std::string path_;
  HeadStoreLimits limits_;
  HeadFileIO io_;
  std::unique_ptr<std::unique_ptr<uint8_t[]>[]> memory_;
  std::unique_ptr<uint16_t[]> index_;
  std::unique_ptr<uint8_t[]> buffer_;
};
}  // namespace movingclip
#endif
