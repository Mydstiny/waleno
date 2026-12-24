import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('streaming NV12 crossfade preserves source phase, bytes and CFR without caching the full cycle', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-stream-crossfade-'));
  try {
    const source = join(dir, 'test.cpp'), exe = join(dir, 'test');
    const native = new URL('../../entry/src/main/cpp/movingphoto', import.meta.url).pathname;
    writeFileSync(source, `
#include "loop_crossfade.h"
#include <cassert>
#include <vector>
#include <limits>
int main() {
  // 241 frames at30000/1001 last8041.366ms. The metadata ceiling is8042ms;
  // re-deriving the grid from the exact end would lose one frame per period.
  auto duration=movingclip::CfrSourceDurationUs(0,8041366,8042);
  assert(duration==8042000);
  movingclip::LoopCrossfade rounded;assert(rounded.Configure(duration,0,60,96));assert(rounded.SourceFrames()==483);
  assert(movingclip::CfrSourceDurationUs(1000000,8041366,8042)==7042000);
  assert(movingclip::CfrSourceDurationUs(0,8040000,8042)==0);
  assert(movingclip::CfrSourceDurationUs(0,8043000,8042)==0);
  assert(movingclip::CfrSourceDurationUs(-1,8041366,8042)==0);
  assert(movingclip::CfrSourceDurationUs(0,8041366,std::numeric_limits<int64_t>::max())==0);
  // Upsampling holds existing frames. Downsampling/VFR all use one CFR grid;
  // no inferred motion or optical interpolation is inserted.
  for (double inputRate : {24.0,25.0,29.97,30.0,60.0,120.0}) for (int rate : {30,60}) {
    movingclip::LoopCrossfade grid;assert(grid.Configure(2000000,0,rate,96));
    std::vector<int> chosen;
    unsigned char frame[96]{};int last=-1;
    for(int k=0;std::llround(k*1000000.0/inputRate)<2000000;k++) {
      const auto pts=std::llround(k*1000000.0/inputRate);
      while(last>=0 && grid.Due(pts-501)) { assert(grid.Consume(frame)==frame);chosen.push_back(last); }
      last=k;
      while(grid.Due(pts)) {
        assert(grid.Consume(frame)==frame);chosen.push_back(k);
        assert(grid.OutputTimeUs()==std::llround((chosen.size()-1)*1000000.0/rate));
      }
    }
    while(grid.Next()<grid.SourceFrames()) { assert(grid.Consume(frame)==frame);chosen.push_back(last); }
    assert(chosen.size()==size_t(2*rate));
    for(size_t j=0;j<chosen.size();j++) {
      const auto target=std::llround(j*1000000.0/rate);
      int reference=last;while(reference>0 && std::llround(reference*1000000.0/inputRate)>target+500) --reference;
      assert(chosen[j]==reference);
    }
  }
  for(int rate : {30,60}) {
    movingclip::LoopCrossfade grid;assert(grid.Configure(2000000,0,rate,96));
    const std::vector<int64_t> pts={0,100000,900000,1700000};std::vector<int> picked;unsigned char frame[96]{};
    for(int k=0;k<4;k++) {
      while(k>0 && grid.Due(pts[k]-501)) { grid.Consume(frame);picked.push_back(k-1); }
      while(grid.Due(pts[k])) { grid.Consume(frame);picked.push_back(k); }
    }
    while(grid.Next()<grid.SourceFrames()) {grid.Consume(frame);picked.push_back(3);}
    for(size_t j=0;j<picked.size();j++) {
      int ref=3;while(ref>0 && pts[ref]>std::llround(j*1000000.0/rate)+500)--ref;
      assert(picked[j]==ref);
    }
  }
  for (int fps : {30,60}) for (int duration : {1000,22500,300000}) {
    movingclip::LoopCrossfade c;
    const int n=duration*fps/1000, l=300*fps/1000;
    assert(c.Configure(duration*1000LL,300,fps,96));
    std::vector<unsigned char> frame(96);
    int outputs=0;
    for (int k=0;k<n;k++) {
      assert(c.SourceTimeUs()==std::llround(k*1000000.0/fps));
      for (int j=0;j<96;j++) frame[j]=(k*7+j*3)%256;
      const auto *out=c.Consume(frame.data());
      if (k<l) { assert(!out);continue; }
      assert(out);assert(c.OutputTimeUs()==std::llround(outputs*1000000.0/fps));
      for (int j=0;j<96;j++) {
        double ref=frame[j];
        if (k>=n-l) {
          const int h=k-(n-l);const double t=double(h)/l, mix=t*t*(3-2*t);
          ref=frame[j]*(1-mix)+((h*7+j*3)%256)*mix;
        }
        assert(std::abs(int(out[j])-int(std::round(ref)))<=1);
      }
      ++outputs;
    }
    assert(outputs==n-l);assert(outputs==c.OutputFrames());assert(!c.Consume(frame.data()));
  }
  // Full Pad frame buffers stay bounded even for a five-minute source.
  movingclip::LoopCrossfade pad;
  assert(pad.Configure(300000000,300,60,2560ULL*1600*3/2));
  for (int mode=0;mode<7;mode++) {
    movingclip::LoopCrossfade bad;
    assert(!bad.Configure(mode==0?300000001:22500000,
      mode==1?std::numeric_limits<int64_t>::max():mode==2?34:mode==3?10:mode==4?10000:300,
      mode==5?59.94:60,mode==6?2560ULL*1600*3:96));
  }
  // Arbitrary millisecond ranges and rounded fractional-frame overlaps use the
  // same nearest-frame period as the UI planner, without caching the whole clip.
  for(int rate : {30,60}) for(int sourceMs : {101,1234,3333,6667,10010,22501,299999}) {
    movingclip::LoopCrossfade c;const int overlapMs=sourceMs<300?0:301;
    const int n=std::max(2,int(std::llround(sourceMs*rate/1000.0)));
    const int l=std::min(n/3,overlapMs?std::max(3,int(std::llround(overlapMs*rate/1000.0))):0);
    const int roundedOverlap=int(std::llround(l*1000.0/rate));
    assert(c.Configure(sourceMs*1000LL,roundedOverlap,rate,96));
    assert(c.SourceFrames()==n);assert(c.OutputFrames()==n-l);
    unsigned char frame[96]{};int written=0;
    for(int j=0;j<n;j++) {if(c.Consume(frame)) {assert(c.OutputTimeUs()==std::llround(written*1000000.0/rate));++written;}}
    assert(written==n-l);
  }
}
`);
    const compile = spawnSync('clang++', ['-std=c++17', '-Wall', '-Wextra', '-fsanitize=address,undefined', '-I', native, source, '-o', exe], { encoding: 'utf8', timeout: 30000 });
    assert.equal(compile.status, 0, compile.stderr);
    const run = spawnSync(exe, [], { encoding: 'utf8', timeout: 30000 });
    assert.equal(run.status, 0, run.stderr);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('held decoder pictures share bounded head storage without changing a sample or reusing changed pixels', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-held-head-'));
  try {
    const source=join(dir,'test.cpp'),exe=join(dir,'test');
    writeFileSync(source, `
#include "loop_crossfade.h"
#include <cassert>
#include <vector>
#include <cstring>
int main() {
 for(int rate:{30,60})for(double input:{24.,25.,29.97,30.,60.,120.})for(int ms:{100,300,600}) {
  movingclip::LoopCrossfade old,reused;assert(old.Configure(5000000,ms,rate,96));assert(reused.Configure(5000000,ms,rate,96,true));
  std::vector<uint8_t> frame(96);int out=0;
  for(int i=0;i<old.SourceFrames();++i) {
   auto key=static_cast<int64_t>(std::floor(i*input/rate));
   for(int j=0;j<96;++j)frame[j]=(key*17+j*23)%256;
   auto a=old.Consume(frame.data()),b=reused.Consume(frame.data(),key);assert(!reused.Failed());
   assert(bool(a)==bool(b));if(a){assert(!std::memcmp(a,b,96));assert(old.OutputTimeUs()==reused.OutputTimeUs());++out;}
  }
  assert(out==old.OutputFrames()&&out==reused.OutputFrames());
  assert(reused.CachedHeadFrames()<=old.CachedHeadFrames());
  if(input==30&&rate==60)assert(reused.CachedHeadFrames()*2==reused.HeadFrames());
 }
 // Even a repeated key cannot alias different bytes. Unknown keys also never share storage.
 for(bool unknown:{false,true}) {
  movingclip::LoopCrossfade c;assert(c.Configure(1000000,100,60,96,true));uint8_t frame[96]{};
  for(int i=0;i<c.HeadFrames();++i) {std::memset(frame,i,96);assert(!c.Consume(frame,unknown?-1:7));}
  assert(c.CachedHeadFrames()==c.HeadFrames()&&!c.Failed());
 }
 const size_t bytes=2560ULL*1600*3/2;
 {
  movingclip::LoopCrossfade legacy;assert(!legacy.Configure(5000000,600,60,bytes));
  movingclip::LoopCrossfade c;assert(c.Configure(5000000,600,60,bytes,true));std::vector<uint8_t> frame(bytes);
  for(int i=0;i<c.HeadFrames();++i) {if(i%2==0)std::memset(frame.data(),i/2,bytes);assert(!c.Consume(frame.data(),i/2));assert(!c.Failed());}
  assert(c.CachedHeadFrames()==18&&c.HeadStorageBytes()==18*bytes);
  assert(c.HeadStorageBytes()+2*bytes+36*(sizeof(uint16_t)+sizeof(std::unique_ptr<uint8_t[]>))<=movingclip::kCrossfadeBytes);
 }
 {
  movingclip::LoopCrossfade c;assert(c.Configure(5000000,600,60,bytes,true));std::vector<uint8_t> frame(bytes);
  for(int i=0;i<36&&!c.Failed();++i){std::memset(frame.data(),i,bytes);c.Consume(frame.data(),i);}
  assert(c.Failed()&&c.CapacityExceeded()&&c.CachedHeadFrames()==19&&c.Next()==19);
  const auto used=c.HeadStorageBytes();for(int i=0;i<10;++i)assert(!c.Consume(frame.data(),100+i));assert(c.HeadStorageBytes()==used&&c.Next()==19);
 }
}
`);
    const compile=spawnSync('clang++',['-std=c++17','-O2','-Wall','-Wextra','-fsanitize=address,undefined',
      '-I',new URL('../../entry/src/main/cpp/movingphoto',import.meta.url).pathname,source,'-o',exe],{encoding:'utf8',timeout:30000});
    assert.equal(compile.status,0,compile.stderr);
    const run=spawnSync(exe,[],{encoding:'utf8',timeout:30000});assert.equal(run.status,0,run.stderr);
  } finally {rmSync(dir,{recursive:true,force:true});}
});
