#include "compact_mp4_repeat.h"
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <stdexcept>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace movingclip {
namespace {
using Bytes = std::vector<uint8_t>;
constexpr size_t kBytes = 64 * 1024 * 1024;
constexpr uint32_t kSourceSamples = 18000, kSamples = 5184000;
struct Failure { CompactRepeatStatus status; };
void Require(bool ok, CompactRepeatStatus status = CompactRepeatStatus::Unsupported) {
  if (!ok) throw Failure{status};
}
uint32_t U32(const Bytes &d, size_t p) {
  Require(p <= d.size() && d.size() - p >= 4);
  return uint32_t(d[p]) << 24 | uint32_t(d[p+1]) << 16 | uint32_t(d[p+2]) << 8 | d[p+3];
}
uint64_t U64(const Bytes &d, size_t p) { return uint64_t(U32(d,p)) << 32 | U32(d,p+4); }
void Add32(Bytes &d, uint32_t n) { for (int i=3;i>=0;--i) d.push_back(uint8_t(n >> (i*8))); }
void Add64(Bytes &d, uint64_t n) { Add32(d,uint32_t(n>>32));Add32(d,uint32_t(n)); }
void Append(Bytes &d, const Bytes &b) {
  Require(b.size() <= kBytes && d.size() <= kBytes - b.size(), CompactRepeatStatus::Limit);
  d.insert(d.end(),b.begin(),b.end());
}
struct Box { std::string type;Bytes data; };
std::vector<Box> Boxes(const Bytes &d, bool skipMdat = false) {
  std::vector<Box> out;
  for (size_t p=0;p<d.size();) {
    Require(out.size()<65536 && d.size()-p>=8);
    uint64_t n=U32(d,p);size_t header=8;
    if (n==1) { n=U64(d,p+8);header=16; }
    if (n==0) n=d.size()-p;
    Require(n>=header && n<=d.size()-p);
    const std::string type(d.begin()+p+4,d.begin()+p+8);
    out.push_back({type,skipMdat && type=="mdat"?Bytes{}:Bytes(d.begin()+p+header,d.begin()+p+size_t(n))});p+=size_t(n);
  }
  return out;
}
const Box &One(const std::vector<Box> &v, const std::string &t) {
  const Box *found=nullptr;
  for (const auto &b:v) if (b.type==t) { Require(!found);found=&b; }
  Require(found);return *found;
}
bool Has(const std::vector<Box> &v, const std::string &t) {
  return std::any_of(v.begin(),v.end(),[&](const Box &b){return b.type==t;});
}
Bytes Pack(const Box &b) {
  Require(b.type.size()==4 && b.data.size()<=kBytes-8, CompactRepeatStatus::Limit);
  Bytes out;out.reserve(b.data.size()+8);Add32(out,uint32_t(b.data.size()+8));out.insert(out.end(),b.type.begin(),b.type.end());Append(out,b.data);return out;
}
Bytes Concat(const std::vector<Box> &v) { Bytes d;for(const auto &b:v) Append(d,Pack(b));return d; }
Box Table(const std::string &t, const Bytes &data) { Bytes d(4,0);Append(d,data);return {t,std::move(d)}; }
uint32_t Scale(const Box &b) { Require(!b.data.empty() && b.data[0]<=1);return U32(b.data,b.data[0]?20:12); }
Box Duration(const Box &b, uint64_t ticks) {
  Bytes d=b.data;Require(d.size()>=24 && d[0]<=1);
  bool track=b.type=="tkhd";size_t offset=d[0]?(track?28:24):(track?20:16);
  Require(d.size()>=offset+(d[0]?8:4));
  if (!d[0] && ticks>UINT32_MAX) {
    Bytes n={1,d[1],d[2],d[3]};Add64(n,U32(d,4));Add64(n,U32(d,8));
    n.insert(n.end(),d.begin()+12,d.begin()+(track?20:16));Add64(n,ticks);
    n.insert(n.end(),d.begin()+(track?24:20),d.end());return {b.type,std::move(n)};
  }
  Bytes value;if(d[0]) Add64(value,ticks);else Add32(value,uint32_t(ticks));
  std::copy(value.begin(),value.end(),d.begin()+offset);return {b.type,std::move(d)};
}
bool IsQuantizedCfr(const Bytes &table, uint32_t samples, uint32_t scale, uint32_t fps) {
  const uint32_t runs = U32(table, 4);
  if (runs == 0 || runs > samples || table.size() != 8 + size_t(runs) * 8 || scale < fps) return false;
  uint32_t checked = 0;
  uint64_t ticks = 0;
  for (uint32_t run = 0; run < runs; ++run) {
    const uint32_t count = U32(table, 8 + run * 8);
    const uint32_t delta = U32(table, 12 + run * 8);
    if (count == 0 || count > samples - checked || delta < scale / fps ||
        uint64_t(delta) > (uint64_t(scale) + fps - 1) / fps) return false;
    for (uint32_t i = 0; i < count; ++i) {
      // Muxers quantize a constant frame grid to the nearest media tick.
      if (ticks != (uint64_t(checked) * scale + fps / 2) / fps) return false;
      ticks += delta;
      ++checked;
    }
  }
  const uint64_t expectedEnd = (uint64_t(samples) * scale + fps / 2) / fps;
  return checked == samples && ticks + 1 >= expectedEnd && ticks <= expectedEnd + 1;
}

Box MediaDuration(const Box &box, uint64_t duration, uint32_t scale) {
  Box result = Duration(box, duration);
  Bytes scaleBytes;
  Add32(scaleBytes, scale);
  std::copy(scaleBytes.begin(), scaleBytes.end(), result.data.begin() + (result.data[0] ? 20 : 12));
  return result;
}

struct File {
  int fd=-1;explicit File(int value):fd(value){}~File(){if(fd>=0)close(fd);}
};
struct Temp {
  std::string path;bool owned=false;
  ~Temp(){if(owned)unlink(path.c_str());}
};
std::atomic<uint64_t> g_compactTempSeq{0};

void Write(int fd,const Bytes &b) {
  size_t p=0;
  while(p<b.size()) {
    ssize_t n=write(fd,b.data()+p,b.size()-p);
    if(n<0 && errno==EINTR) continue;
    Require(n>0,CompactRepeatStatus::IoError);
    p+=size_t(n);
  }
}
} // namespace

CompactRepeatResult CompactRepeatMp4(const std::string &source,const std::string &destination,
  int64_t durationMs,double expectedFps,const std::function<bool()> &cancelled,int expectedSourceFrames,int expectedOutputFrames) {
  CompactRepeatResult result;
  try {
    Require(source!=destination && !source.empty() && !destination.empty() && durationMs>=100 && durationMs<=86400000 &&
      std::isfinite(expectedFps) && expectedFps>=0.5 && expectedFps<=60);
    const auto check=[&](){Require(!cancelled || !cancelled(),CompactRepeatStatus::Cancelled);};check();
    File input(open(source.c_str(),O_RDONLY|O_CLOEXEC));struct stat st{};
    Require(input.fd>=0 && fstat(input.fd,&st)==0 && S_ISREG(st.st_mode) && st.st_size>=8 && st.st_size<=int64_t(kBytes));
    Bytes data(size_t(st.st_size));size_t readAt=0;
    while(readAt<data.size()) {
      check();
      ssize_t n=read(input.fd,data.data()+readAt,data.size()-readAt);
      if(n<0 && errno==EINTR) continue;
      Require(n>0,CompactRepeatStatus::IoError);
      readAt+=size_t(n);
    }
    const auto top=Boxes(data,true);const Box &ftyp=One(top,"ftyp");const Box &moov=One(top,"moov");One(top,"mdat");Require(!Has(top,"moof"));
    // Retain the original offset range to validate every sample before copying it.
    size_t mdatStart=0,mdatEnd=0;
    for(size_t p=0;p<data.size();) { uint64_t n=U32(data,p);size_t h=8;if(n==1){n=U64(data,p+8);h=16;}if(n==0)n=data.size()-p;
      if(std::memcmp(data.data()+p+4,"mdat",4)==0){mdatStart=p+h;mdatEnd=p+size_t(n);}p+=size_t(n); }
    const auto movie=Boxes(moov.data);const uint32_t movieScale=Scale(One(movie,"mvhd"));Require(movieScale>0);
    const auto track=Boxes(One(movie,"trak").data);const auto media=Boxes(One(track,"mdia").data);
    const Box &mdhd=One(media,"mdhd");const uint32_t scale=Scale(mdhd);Require(scale>0);
    const auto &handler=One(media,"hdlr").data;Require(handler.size()>=12 && std::memcmp(handler.data()+8,"vide",4)==0);
    if(Has(track,"edts")) { const auto edits=Boxes(One(track,"edts").data);const auto &e=One(edits,"elst").data;
      Require(e.size()>=20 && e[0]<=1 && U32(e,4)==1);
      Require(e[0]? (e.size()==28 && U64(e,16)==0 && U32(e,24)==65536): (e.size()==20 && U32(e,12)==0 && U32(e,16)==65536)); }
    const auto minf=Boxes(One(media,"minf").data);const auto tables=Boxes(One(minf,"stbl").data);
    for(const auto &b:tables) Require(b.type=="stsd"||b.type=="stts"||b.type=="stsc"||b.type=="stco"||b.type=="co64"||b.type=="stsz"||b.type=="stss");
    const auto &desc=One(tables,"stsd").data;Require(desc.size()>=16 && U32(desc,4)==1);
    const auto descriptions=Boxes(Bytes(desc.begin()+8,desc.end()));const Box &avc=One(descriptions,"avc1");Require(avc.data.size()>=78);
    const auto avcChildren=Boxes(Bytes(avc.data.begin()+78,avc.data.end()));One(avcChildren,"avcC");
    const auto &sizes=One(tables,"stsz").data;const uint32_t n=U32(sizes,8),fixed=U32(sizes,4);
    Require(n>0 && n<=kSourceSamples && sizes.size()==(fixed?12:12+size_t(n)*4));
    // Do not silently shorten a cycle if a codec dropped an accepted input frame.
    Require(expectedSourceFrames>=0 && (!expectedSourceFrames || n==uint32_t(expectedSourceFrames)));
    const auto &times = One(tables, "stts").data;
    uint32_t outScale = scale;
    uint32_t delta = 0;
    if (times.size() == 16 && U32(times, 4) == 1 && U32(times, 8) == n) {
      delta = U32(times, 12);
    }
    if (delta == 0 || std::abs(double(scale) / delta - expectedFps) >= 0.01) {
      const uint32_t wholeFps = uint32_t(std::round(expectedFps));
      Require(expectedSourceFrames > 0 && expectedOutputFrames > 0 && expectedFps == wholeFps &&
        wholeFps > 0 && IsQuantizedCfr(times, n, scale, wholeFps));
      outScale = wholeFps * 1000;
      delta = 1000;
    }
    Require(expectedOutputFrames>=0 && (expectedOutputFrames==0 ||
      std::abs(expectedOutputFrames*1000.0/expectedFps-durationMs)<=1));
    // Integer milliseconds cannot express every30/60fps endpoint. A planner's
    // checked frame count prevents ceil(ms*fps) from adding a spurious frame.
    const uint64_t total=expectedOutputFrames?uint64_t(expectedOutputFrames):
      (uint64_t(durationMs)*outScale+uint64_t(delta)*1000-1)/(uint64_t(delta)*1000);
    Require(total>0 && total<=kSamples,CompactRepeatStatus::Limit);
    const auto &keys=One(tables,"stss").data;const uint32_t keyCount=U32(keys,4);
    Require(keyCount>0 && keyCount<=n && keys.size()==8+size_t(keyCount)*4 && U32(keys,8)==1);
    uint32_t previous=0;
    for(uint32_t i=0;i<keyCount;i++){uint32_t k=U32(keys,8+i*4);Require(k>previous && k<=n);previous=k;}
    Require(Has(tables,"stco")!=Has(tables,"co64"));const bool wide=Has(tables,"co64");
    const auto &offsets=One(tables,wide?"co64":"stco").data;const uint32_t chunks=U32(offsets,4);
    Require(chunks>0 && chunks<=n && offsets.size()==8+size_t(chunks)*(wide?8:4));
    const auto &mapping=One(tables,"stsc").data;const uint32_t entries=U32(mapping,4);
    Require(entries>0 && entries<=chunks && mapping.size()==8+size_t(entries)*12 && U32(mapping,8)==1);
    for(uint32_t i=0;i<entries;i++) Require(U32(mapping,8+i*12)<=chunks && U32(mapping,12+i*12)>0 && U32(mapping,16+i*12)==1 &&
      (i==0 || U32(mapping,8+i*12)>U32(mapping,8+(i-1)*12)));
    Bytes payload;
    payload.reserve(std::min<size_t>(kBytes,mdatEnd-mdatStart));
    std::vector<uint32_t> sampleSizes;sampleSizes.reserve(n);uint32_t sample=0,entry=0;
    for(uint32_t c=0;c<chunks;c++) {
      check();while(entry+1<entries && U32(mapping,8+(entry+1)*12)<=c+1) ++entry;
      uint32_t count=U32(mapping,12+entry*12);Require(count<=n-sample);
      uint64_t pos=wide?U64(offsets,8+c*8):U32(offsets,8+c*4);
      for(uint32_t j=0;j<count;j++) { uint32_t size=fixed?fixed:U32(sizes,12+sample*4);
        Require(size>0 && size<=2*1024*1024 && pos>=mdatStart && pos<=mdatEnd && size<=mdatEnd-pos);
        Require(size<=kBytes && payload.size()<=kBytes-size,CompactRepeatStatus::Limit);
        // 直接区间插入，避免逐样本构造临时 vector 造成重复堆分配。
        payload.insert(payload.end(),data.begin()+size_t(pos),data.begin()+size_t(pos)+size);
        sampleSizes.push_back(size);pos+=size;++sample;
      }
    }
    Require(sample==n);Bytes().swap(data);check();
    const uint32_t cycles=uint32_t(total/n),tail=uint32_t(total%n),outChunks=cycles+(tail?1:0);
    Bytes tt;Add32(tt,1);Add32(tt,uint32_t(total));Add32(tt,delta);
    Bytes sz;Add32(sz,0);Add32(sz,uint32_t(total));sz.reserve(8+size_t(total)*4);
    Bytes co;Add32(co,outChunks);const uint32_t offset=uint32_t(Pack(ftyp).size()+8);
    Bytes ss;uint32_t finalKeys=cycles*keyCount;
    for(uint32_t i=0;i<keyCount;i++) if(U32(keys,8+i*4)<=tail) ++finalKeys;
    Add32(ss,finalKeys);
    for(uint32_t c=0;c<outChunks;c++) { check();Add32(co,offset);const uint32_t count=c<cycles?n:tail;
      for(uint32_t j=0;j<count;j++) Add32(sz,sampleSizes[j]);
      for(uint32_t j=0;j<keyCount;j++) {uint32_t k=U32(keys,8+j*4);if(k<=count)Add32(ss,c*n+k);}
    }
    Bytes sc;const bool partial=tail>0 && cycles>0;Add32(sc,partial?2:1);
    Add32(sc,1);Add32(sc,cycles?n:tail);Add32(sc,1);
    if(partial){Add32(sc,cycles+1);Add32(sc,tail);Add32(sc,1);}
    const std::vector<Box> replacements={One(tables,"stsd"),Table("stts",tt),Table("stsc",sc),Table("stsz",sz),Table("stco",co),Table("stss",ss)};
    const uint64_t mediaTicks=total*delta;
    Require(mediaTicks <= (UINT64_MAX - outScale/2) / movieScale);
    const uint64_t movieTicks=(mediaTicks*movieScale+outScale/2)/outScale;
    const auto rewrite=[&](const auto &self,const Box &b,int depth)->Box {
      Require(depth<=5);
      if(b.type=="mvhd"||b.type=="tkhd")return Duration(b,movieTicks);
      if(b.type=="mdhd")return MediaDuration(b,mediaTicks,outScale);
      if(b.type=="stbl")return {b.type,Concat(replacements)};
      if(b.type=="moov"||b.type=="trak"||b.type=="mdia"||b.type=="minf") {
        auto children=Boxes(b.data);std::vector<Box> out;
        for(const auto &child:children)if(child.type!="edts")out.push_back(self(self,child,depth+1));
        return {b.type,Concat(out)};
      }
      return b;
    };
    const Bytes prefix=Pack(ftyp),metadata=Pack(rewrite(rewrite,moov,0));
    Require(payload.size()+prefix.size()+metadata.size()+8<=kBytes,CompactRepeatStatus::Limit);
    Bytes mdatHeader;Add32(mdatHeader,uint32_t(payload.size()+8));mdatHeader.insert(mdatHeader.end(),{'m','d','a','t'});check();
    // 若目标路径已存在遗留 .compact.tmp 则拒绝覆写；否则附加进程号与递增序号生成唯一临时路径。
    struct stat legacyTmp {};
    Require(lstat((destination+".compact.tmp").c_str(),&legacyTmp)!=0 && errno==ENOENT,CompactRepeatStatus::IoError);
    const uint64_t tempSeq=g_compactTempSeq.fetch_add(1,std::memory_order_relaxed);
    Temp temp{destination+".compact.tmp."+std::to_string(static_cast<long long>(getpid()))+"."+std::to_string(tempSeq),false};
    File target(open(temp.path.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0644));
    Require(target.fd>=0,CompactRepeatStatus::IoError);temp.owned=true;
    Write(target.fd,prefix);Write(target.fd,mdatHeader);Write(target.fd,payload);Write(target.fd,metadata);Require(fsync(target.fd)==0,CompactRepeatStatus::IoError);check();
    Require(rename(temp.path.c_str(),destination.c_str())==0,CompactRepeatStatus::IoError);temp.owned=false;
    result.status=CompactRepeatStatus::Ok;result.frames=int(total);result.durationMs=int64_t(mediaTicks*1000/outScale);
  } catch(const Failure &f) { result.status=f.status; }
    catch(const std::bad_alloc &) { result.status=CompactRepeatStatus::Limit; }
    catch(...) { result.status=CompactRepeatStatus::Unsupported; }
  return result;
}
} // namespace movingclip
