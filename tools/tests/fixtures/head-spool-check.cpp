#include "loop_crossfade.h"
#include <cassert>
#include <fstream>
#include <vector>

using movingclip::LoopCrossfade;
using movingclip::HeadSpoolOptions;
static int opens = 0, closes = 0, writes = 0, reads = 0, lastFd = -1;
static int writeMode = 0, readMode = 0;
static bool cancelNow = false, noSpace = false, denyUnlink = false;
static int SpyOpen(const char *path) { ++opens;return lastFd = movingclip::OpenHeadFile(path); }
static int SpyClose(int fd) { ++closes;return ::close(fd); }
static int SpyUnlink(const char *path) { if (denyUnlink) { errno = EACCES;return -1; }return ::unlink(path); }
static uint64_t Free(int fd) { return noSpace ? 0 : movingclip::HeadFreeBytes(fd); }
static bool Cancelled() { return cancelNow; }
static void Anonymous(int fd) { struct stat s {};assert(::fstat(fd, &s) == 0 && S_ISREG(s.st_mode) && s.st_nlink == 0); }
static ssize_t Write(int fd, const void *data, size_t size, off_t offset) {
  Anonymous(fd);assert(size <= 256 * 1024);++writes;
  if (writeMode == 1) { errno = EIO;return -1; }
  if (writeMode == 2 && writes == 1) { errno = EINTR;return -1; }
  if (writeMode == 3) cancelNow = true;
  return ::pwrite(fd, data, writeMode == 2 ? std::min(size, size_t(7)) : size, offset);
}
static ssize_t Read(int fd, void *data, size_t size, off_t offset) {
  Anonymous(fd);assert(size <= 256 * 1024);++reads;
  if (readMode == 1) return 0;
  if (readMode == 2 && reads == 1) { errno = EINTR;return -1; }
  return ::pread(fd, data, readMode == 2 ? std::min(size, size_t(9)) : size, offset);
}
static void Reset() { opens = closes = writes = reads = 0;lastFd = -1;writeMode = readMode = 0;cancelNow = noSpace = denyUnlink = false; }
static HeadSpoolOptions Options(const std::string &path, bool small = true) {
  HeadSpoolOptions options;options.path = path;options.cancelled = Cancelled;
  options.io.open = SpyOpen;options.io.unlink = SpyUnlink;options.io.close = SpyClose;
  options.io.read = Read;options.io.write = Write;options.io.freeBytes = Free;
  if (small) { options.limits.memoryBytes = 8192;options.limits.spoolBytes = 65536;options.limits.diskReserveBytes = 0; }
  return options;
}
static void Closed(int fd) { if (fd >= 0) { errno = 0;assert(::fcntl(fd, F_GETFD) == -1 && errno == EBADF); } }
static void Compare(const std::string &path, int outputRate, double inputRate, bool unknown) {
  auto options = Options(path);int fd = -1;
  {
    LoopCrossfade reference, disk;assert(reference.Configure(5000000,600,outputRate,512));
    assert(disk.Configure(5000000,600,outputRate,512,true,&options));
    std::vector<uint8_t> frame(512);int output = 0;
    for (int i = 0; i < reference.SourceFrames(); ++i) {
      const auto key = static_cast<int64_t>(std::floor(i * inputRate / outputRate));
      for (size_t j = 0; j < frame.size(); ++j) frame[j] = (key * 17 + j * 23) % 256;
      const auto a = reference.Consume(frame.data()), b = disk.Consume(frame.data(), unknown ? -1 : key);
      assert(!disk.Failed() && bool(a) == bool(b));
      if (a) { assert(!std::memcmp(a,b,frame.size()));assert(reference.OutputTimeUs() == disk.OutputTimeUs());++output; }
      if (disk.HeadAnonymous()) { assert(::access(path.c_str(),F_OK) != 0);Anonymous(lastFd); }
    }
    assert(output == reference.OutputFrames() && disk.HeadAnonymous());
    assert(disk.HeadMemoryBytes() == 512 && disk.HeadSpoolBytes() == size_t(disk.CachedHeadFrames()) * 512);
    assert(disk.HeadSpoolBytes() <= options.limits.spoolBytes);fd = lastFd;
  }
  Closed(fd);assert(opens == closes && ::access(path.c_str(),F_OK) != 0);
}
static void Equivalent(const std::string &path) {
  for (int output : {30,60}) for (double input : {24.,25.,29.97,30.,60.,120.}) for (bool unknown : {false,true}) {
    Reset();Compare(path,output,input,unknown);
  }
  Reset();auto options = Options(path,false);const size_t bytes = 2560ULL * 1600 * 3 / 2;int fd = -1;
  {
    LoopCrossfade disk;assert(disk.Configure(5000000,600,60,bytes,true,&options));std::vector<uint8_t> frame(bytes);
    int outputs = 0;
    for (int i = 0; i < disk.SourceFrames(); ++i) {
      std::memset(frame.data(),i%256,bytes);const auto out = disk.Consume(frame.data(),i);assert(!disk.Failed());
      if (out) {
        if (i >= disk.SourceFrames() - disk.HeadFrames()) {
          const int h = i - (disk.SourceFrames() - disk.HeadFrames());const double t = double(h)/disk.HeadFrames();
          const uint32_t mix = std::llround(t*t*(3-2*t)*65536);
          const uint8_t expected = ((i%256)*(65536-mix)+(h%256)*mix+32768)>>16;
          for (size_t j = 0; j < bytes; ++j) assert(out[j] == expected);
        }
        ++outputs;
      }
    }
    assert(outputs == 264 && disk.HeadAnonymous() && disk.CachedHeadFrames() == 36);
    assert(disk.HeadMemoryBytes() == bytes && disk.HeadSpoolBytes() == 221184000);
    assert(disk.HeadMemoryBytes()+2*bytes+36*10+movingclip::kHeadMetadataReserve <= movingclip::kCrossfadeBytes);
    struct stat s {};assert(::fstat(lastFd,&s)==0 && s.st_size==221184000 && s.st_nlink==0);fd=lastFd;
  }
  Closed(fd);assert(opens==closes && ::access(path.c_str(),F_OK)!=0);
}
static void Failures(const std::string &path) {
  // Short reads/writes and EINTR preserve every sample, not just the endpoints.
  Reset();writeMode = readMode = 2;Compare(path,60,60,false);
  for (int mode = 0; mode < 5; ++mode) {
    Reset();noSpace = mode==0;writeMode = mode==1 ? 1 : mode==3 ? 3 : 0;readMode = mode==2 ? 1 : 0;denyUnlink = mode==4;
    auto options=Options(path);int fd=-1;
    {
      LoopCrossfade c;assert(c.Configure(5000000,600,60,512,true,&options));uint8_t frame[512]{};
      for(int i=0;i<c.SourceFrames()&&!c.Failed();++i){std::memset(frame,i,512);c.Consume(frame,i);}
      assert(c.Failed());const int next=c.Next();for(int i=0;i<10;++i)assert(!c.Consume(frame,1000+i));assert(c.Next()==next);
      if(mode==0||mode==4){assert(c.CapacityExceeded() && next==5 && writes==0 && !c.HeadAnonymous());}
      if(mode==1||mode==2)assert(c.StorageFailed()&&!c.CapacityExceeded());
      if(mode==3)assert(cancelNow&&!c.CapacityExceeded()&&!c.StorageFailed());
      fd=lastFd;
    }
    Closed(fd);assert(opens==closes);
    if(mode==4){struct stat s {};assert(::stat(path.c_str(),&s)==0&&s.st_size==0);assert(::unlink(path.c_str())==0);}
    assert(::access(path.c_str(),F_OK)!=0);
    Reset();Compare(path,60,60,false); // Same process and same path after every failure.
  }
  Reset();{std::ofstream s(path);s<<"untouched";}
  {
    auto options=Options(path);LoopCrossfade c;assert(c.Configure(5000000,600,60,512,true,&options));uint8_t frame[512]{};
    for(int i=0;i<36&&!c.Failed();++i){std::memset(frame,i,512);c.Consume(frame,i);}
    assert(c.CapacityExceeded()&&c.HeadSpoolFallback()==2&&writes==0);
  }
  {std::ifstream s(path);std::string value;s>>value;assert(value=="untouched");}assert(::unlink(path.c_str())==0);
  Reset();
  {
    auto options=Options(path);options.limits.spoolBytes=4096;
    LoopCrossfade c;assert(c.Configure(5000000,600,60,512,true,&options));uint8_t frame[512]{};
    for(int i=0;i<36&&!c.Failed();++i){std::memset(frame,i,512);c.Consume(frame,i);}
    assert(c.CapacityExceeded() && c.CachedHeadFrames()==8 && c.Next()==8 && c.HeadSpoolBytes()==4096);
  }
  assert(opens==closes && ::access(path.c_str(),F_OK)!=0);
  Reset();
  {
    auto options=Options(path);options.limits.memoryBytes=movingclip::kCrossfadeBytes+1;
    LoopCrossfade c;assert(!c.Configure(5000000,600,60,512,true,&options));
    options.limits.memoryBytes=8192;options.limits.spoolBytes=movingclip::kHeadSpoolBytes+1;
    assert(!c.Configure(5000000,600,60,512,true,&options));assert(opens==0);
  }
}
int main(int argc,char**argv) {
  assert(argc==3);const std::string path=std::string(argv[1])+"/owned.headcache";
  if(std::string(argv[2])=="equivalent")Equivalent(path);else Failures(path);
}
