import assert from 'node:assert/strict';
import test from 'node:test';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';
const { rgbaToNv12 } = await loadEtsModule(new URL('../../entry/src/main/ets/model/PixelConvert.ets',import.meta.url).pathname);
const cc = ['clang++','g++'].find(c => spawnSync(c,['--version']).status === 0);
test('native packed conversion matches the existing JS reference byte for byte across color/chroma patterns', {skip: !cc}, () => {
  const dir = mkdtempSync(join(tmpdir(),'wpe-packed-'));
  try {
    writeFileSync(join(dir,'test.cpp'), `#include "packed_pixel_convert.h"
#include <fstream>
#include <vector>
#include <cstdlib>
int main(int argc,char**argv) {
 if(argc != 5 && argc != 6) return 2;int w=std::atoi(argv[1]),h=std::atoi(argv[2]);
 std::vector<uint8_t> rgba(w*h*4),out(w*h*3/2);
 std::ifstream f(argv[3],std::ios::binary);if(!f.read(reinterpret_cast<char*>(rgba.data()),rgba.size()))return 3;
 if(argc == 6) { movingclip::NormalizePackedRgba(rgba.data(),rgba.size(),std::atoi(argv[5]));out=rgba; }
 else movingclip::ConvertPackedRgbaToNv12(rgba.data(),w,h,out.data());
 std::ofstream o(argv[4],std::ios::binary);o.write(reinterpret_cast<char*>(out.data()),out.size());
}`);
    const build = spawnSync(cc,['-std=c++17','-O2','-Wall','-Wextra','-I',fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto/',import.meta.url)),join(dir,'test.cpp'),'-o',join(dir,'test')],{encoding:'utf8'});
    assert.equal(build.status,0,build.stderr);
    for (const [w,h] of [[2,2],[4,6],[64,48],[1280,800]]) {
      const rgba = Buffer.alloc(w*h*4);
      for(let i=0;i<rgba.length;i++)rgba[i]=(i*13+(i>>>7)*31+47)&255;
      const input=join(dir,'rgba'),out=join(dir,'nv12');writeFileSync(input,rgba);
      const run=spawnSync(join(dir,'test'),[String(w),String(h),input,out],{encoding:'utf8'});assert.equal(run.status,0,run.stderr);
      assert.deepEqual(readFileSync(out),Buffer.from(rgbaToNv12(rgba,w,h)));
      for(const mode of [0,1,2]) {
        const expected=Buffer.from(rgba);
        for(let p=0;p<expected.length;p+=4) {
          const alpha=mode===0?255:expected[p+3];
          if(alpha===0)expected[p]=expected[p+1]=expected[p+2]=0;
          else if(mode===2)for(let c=0;c<3;c++)expected[p+c]=Math.round(expected[p+c]*alpha/255);
          expected[p+3]=255;
        }
        const normalized=spawnSync(join(dir,'test'),[String(w),String(h),input,out,String(mode)],{encoding:'utf8'});
        assert.equal(normalized.status,0,normalized.stderr);assert.deepEqual(readFileSync(out),expected);
      }

    }
  } finally { rmSync(dir,{recursive:true,force:true}); }
});
