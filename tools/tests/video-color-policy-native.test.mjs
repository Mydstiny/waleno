import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('HDR preparation preserves source VFR times and rejects changed cadence, missing frames and unbounded preroll', () => {
  const dir=mkdtempSync(join(tmpdir(),'wpe-video-color-'));
  try {
    const input=join(dir,'test.cpp'),binary=join(dir,'test');
    writeFileSync(input,`
#include "video_color_policy.h"
#include <cassert>
#include <limits>
using namespace movingclip;
int main() {
 assert(ColorRangeValid(2301,4709));assert(ColorRangeValid(86100000,86400000));
 for (auto p: {std::pair<int64_t,int64_t>{-1,10},{100,100},{100,99},{0,300001},{86399999,86400001},
   {std::numeric_limits<int64_t>::min(),std::numeric_limits<int64_t>::max()}}) assert(!ColorRangeValid(p.first,p.second));
 ColorPtsLedger vfr;
 // Previous keyframe remains available; selected source starts between frames.
 for (int64_t t: {2002000,2035367,2068734,2135468,2168835,2202202,2302303,2402404})
   assert(vfr.Submit(t,2111000,2403000));
 assert(vfr.First()==2002000&&vfr.Last()==2402404&&vfr.Count()==8);
 assert(vfr.Accept(0));assert(vfr.Accept(33367));
 // Fabricating a uniform 60fps timeline must not be accepted.
 assert(!vfr.Accept(50000));assert(vfr.Written()==2);
 for (int64_t t: {66734,133468,166835,200202,300303,400404}) assert(vfr.Accept(t));
 assert(vfr.Complete());assert(!vfr.Accept(500000));
 ColorPtsLedger missing;assert(missing.Submit(100,100,1000));assert(!missing.Complete());
 assert(!missing.Submit(100,100,1000));assert(!missing.Submit(99,100,1000));
 assert(!missing.Submit(1000,100,1000));assert(missing.Accept(0));assert(missing.Complete());
 ColorPtsLedger preroll;assert(!preroll.Submit(0,30000001,31000000));
 assert(preroll.Submit(0,30000000,31000000));
 ColorPtsLedger cap;for (int64_t n=0;n<kColorFrameLimit;++n) assert(cap.Submit(n,0,100000));
 assert(!cap.Submit(kColorFrameLimit,0,100000));
 assert(ColorTimelineOffsetValid(-30000000)&&ColorTimelineOffsetValid(86400000000LL));
 assert(!ColorTimelineOffsetValid(-30000001)&&!ColorTimelineOffsetValid(86400000001LL));
 assert(ColorSourceEndUs(4709000,2833333,2000000)==4709000);
 assert(ColorSourceEndUs(4709000,2700000,2000000)==4700000);
 assert(ColorSourceEndUs(4709000,std::numeric_limits<int64_t>::max(),2000000)==4709000);
 assert(ColorSourceEndUs(4709000,std::numeric_limits<int64_t>::min(),2000000)==4709000);
 assert(ColorSourceEndUs(4709000,std::numeric_limits<int64_t>::max(),86400000000LL)==4709000);
}
`);
    const compiled=spawnSync('clang++',['-std=c++17','-O2','-Wall','-Wextra','-fsanitize=address,undefined',
      '-I',new URL('../../entry/src/main/cpp/movingphoto',import.meta.url).pathname,input,'-o',binary],
      {encoding:'utf8',timeout:30000});
    assert.equal(compiled.status,0,compiled.stderr);
    const result=spawnSync(binary,[],{encoding:'utf8',timeout:30000});assert.equal(result.status,0,result.stderr);
  } finally {rmSync(dir,{recursive:true,force:true});}
});
