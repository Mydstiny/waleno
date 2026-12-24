import assert from 'node:assert/strict';
import test from 'node:test';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const timeline = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url)));
const binding = readFileSync(new URL('../../entry/src/main/cpp/movingphoto/napi_moving_photo.cpp', import.meta.url), 'utf8')
  .match(/napi_value BlendPackedPixels\([\s\S]*?\n}\n/)[0];
const cc = ['clang++', 'g++'].find(c => spawnSync(c, ['--version']).status === 0);

test('actual native blend and binding preserve all channel pairs, timing weights, immutable inputs and bounded failures', { skip: !cc }, t => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-blend-'));
  try {
    const harness = `#include "packed_pixel_convert.h"
#include <cassert>
#include <memory>
#include <fstream>
#include <vector>
#include <cstdlib>
struct Value { int kind=0;void *data=nullptr;size_t bytes=0;double number=0;std::vector<uint8_t> storage; };
struct Env { bool raised=false,failAllocation=false;std::unique_ptr<Value> output; };
struct Info { std::vector<Value*> args;bool fail=false; };
using napi_env=Env*;using napi_callback_info=Info*;using napi_value=Value*;
enum napi_status { napi_ok,napi_invalid_arg };
napi_status napi_get_cb_info(Env*,Info*info,size_t*count,Value**args,void*,void*) {
 if(info->fail)return napi_invalid_arg;size_t n=std::min(*count,info->args.size());
 for(size_t i=0;i<n;++i)args[i]=info->args[i];*count=n;return napi_ok;
}
napi_status napi_get_arraybuffer_info(Env*,Value*v,void**data,size_t*bytes) {
 if(!v||v->kind!=0)return napi_invalid_arg;*data=v->data;*bytes=v->bytes;return napi_ok;
}
napi_status napi_get_value_double(Env*,Value*v,double*out) {
 if(!v||v->kind!=1)return napi_invalid_arg;*out=v->number;return napi_ok;
}
napi_status napi_create_arraybuffer(Env*e,size_t bytes,void**data,Value**v) {
 if(e->failAllocation)return napi_invalid_arg;e->output=std::make_unique<Value>();
 e->output->storage.resize(bytes);e->output->data=e->output->storage.data();e->output->bytes=bytes;
 *data=e->output->data;*v=e->output.get();return napi_ok;
}
void napi_throw_type_error(Env*e,const char*,const char*) { e->raised=true; }
void napi_throw_error(Env*e,const char*,const char*) { e->raised=true; }
${binding}
void guards() {
 uint8_t a[]={0,23,255,0,254,50,1,120},b[]={255,24,0,3,253,190,2,255};
 const std::vector<uint8_t> beforeA(a,a+8),beforeB(b,b+8);
 Value first,second,mix,bad;first.data=a;first.bytes=8;second.data=b;second.bytes=8;mix.kind=1;mix.number=.5;bad.kind=2;
 auto invalid=[&](std::vector<Value*> args,bool failAllocation=false,bool failInfo=false) {
  Env e;e.failAllocation=failAllocation;Info info{args,failInfo};assert(BlendPackedPixels(&e,&info)==nullptr&&e.raised&&!e.output);
 };
 invalid({});invalid({&first});invalid({&first,&second});invalid({&bad,&second,&mix});invalid({&first,&bad,&mix});invalid({&first,&second,&bad});
 for(double v:{NAN,INFINITY,-INFINITY}) {mix.number=v;invalid({&first,&second,&mix});}mix.number=.5;
 for(size_t bytes:{size_t(0),size_t(1),size_t(3),size_t(5),size_t(64)*1024*1024+4}) {
  first.bytes=second.bytes=bytes;invalid({&first,&second,&mix});
 }first.bytes=second.bytes=8;
 second.bytes=4;invalid({&first,&second,&mix});second.bytes=8;
 first.data=nullptr;invalid({&first,&second,&mix});first.data=a;
 second.data=nullptr;invalid({&first,&second,&mix});second.data=b;
 invalid({&first,&second,&mix},true);invalid({&first,&second,&mix},false,true);
 for(double v:{-2.,0.,.5,1.,2.}) {
  mix.number=v;Env e;Info info{{&first,&second,&mix}};auto out=BlendPackedPixels(&e,&info);
  assert(out&&!e.raised&&out->bytes==8&&out->storage[3]==255&&out->storage[7]==255);
  if(v<=0)assert(out->storage[0]==a[0]);if(v>=1)assert(out->storage[0]==b[0]);
 }
 assert(std::vector<uint8_t>(a,a+8)==beforeA&&std::vector<uint8_t>(b,b+8)==beforeB);
}
int main(int argc,char**argv) {
 guards();if(argc!=6)return 2;size_t n=std::strtoull(argv[1],nullptr,10);
 std::vector<uint8_t>a(n),b(n);std::ifstream fa(argv[2],std::ios::binary),fb(argv[3],std::ios::binary);
 if(!fa.read(reinterpret_cast<char*>(a.data()),n)||!fb.read(reinterpret_cast<char*>(b.data()),n))return 3;
 const auto beforeA=a,beforeB=b;std::ifstream weights(argv[4],std::ios::binary);std::ofstream out(argv[5],std::ios::binary);double value;
 while(weights.read(reinterpret_cast<char*>(&value),sizeof(value))) {
  Value first,second,mix;first.data=a.data();first.bytes=n;second.data=b.data();second.bytes=n;mix.kind=1;mix.number=value;
  Env e;Info info{{&first,&second,&mix}};auto result=BlendPackedPixels(&e,&info);if(!result||e.raised)return 4;
  out.write(reinterpret_cast<const char*>(result->data),result->bytes);
 }
 assert(a==beforeA&&b==beforeB);return out.good()?0:5;
}`;
    writeFileSync(join(dir, 'test.cpp'), harness);
    const build = spawnSync(cc, ['-std=c++17', '-O2', '-fsanitize=address,undefined', '-fno-omit-frame-pointer',
      '-I', fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto/', import.meta.url)),
      join(dir, 'test.cpp'), '-o', join(dir, 'test')], { encoding: 'utf8' });
    assert.equal(build.status, 0, build.stderr);
    const values = new Set([-1, 0, .1, .2, .5, .5000000000000001, 1, 2]);
    for (const fps of [30, 60]) for (let transitionMs = 100; transitionMs <= 600; transitionMs += fps === 60 ? 50 : 100) {
      const plan = timeline.planMotionTimeline({ sourceDurationMs: 5000, mode: 'count', repeatCount: 1,
        totalDurationMs: 5000, quality: fps === 60 ? 'smooth60' : 'smooth30', seam: 'crossfade', transitionMs });
      for (let i = 0; i < plan.frameCount; i++) values.add(timeline.motionSampleAt(plan, i * 1000 / fps).mix);
    }
    const weights = [...values], packed = Buffer.alloc(weights.length * 8);
    weights.forEach((value, i) => packed.writeDoubleLE(value, i * 8));
    const first = Buffer.alloc(256 * 256 * 4), second = Buffer.alloc(first.length);
    for (let a = 0; a < 256; a++) for (let b = 0; b < 256; b++) {
      const offset = (a * 256 + b) * 4;
      first.set([a, b, (a * 17 + b * 31) & 255, a], offset);
      second.set([b, a, (a * 7 + b * 13) & 255, b], offset);
    }
    writeFileSync(join(dir, 'a'), first);writeFileSync(join(dir, 'b'), second);writeFileSync(join(dir, 'weights'), packed);
    const run = spawnSync(join(dir, 'test'), [String(first.length), join(dir, 'a'), join(dir, 'b'), join(dir, 'weights'), join(dir, 'out')],
      { encoding: 'utf8', timeout: 60000 });
    assert.equal(run.status, 0, run.stderr);
    const output = readFileSync(join(dir, 'out'));assert.equal(output.length, weights.length * first.length);
    for (let i = 0; i < weights.length; i++) {
      assert.deepEqual(output.subarray(i * first.length, (i + 1) * first.length),
        Buffer.from(timeline.blendMotionRgba(first, second, weights[i])), 'mix=' + weights[i]);
    }
    t.diagnostic(`${weights.length} actual timeline/clamped weights x65536channel pairs; ASan/UBSan binding guards and immutable input checks pass`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
