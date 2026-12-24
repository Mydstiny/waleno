import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

const native = resolve('entry/src/main/cpp/movingphoto');
function run(command, args, options = {}) {
  const result = spawnSync(command, args, { encoding: 'utf8', timeout: 30000, ...options });
  assert.equal(result.status, 0, result.stderr || result.error?.message);
  return result;
}

test('stream midpoint timing rejects gaps/high-rate/off-phase inputs and unavailable backends preserve fallback', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-stream-midpoint-'));
  try {
    const main = join(dir, 'main.cpp');
    writeFileSync(main, `#include "stream_frame_interpolator.h"
#include <cassert>
#include <vector>
#include <limits>
int main() {
 using namespace movingclip;
 for(int output : {30,60}) {
  const int input=output/2;int generated=0;
  for(int n=1;n<2*input;n++) {
   const auto a=std::llround((n-1)*1000000.0/input),b=std::llround(n*1000000.0/input);
   const int expected=n*2-1;
   assert(MidpointGridIndex(a,b,0,output,expected,2*output)==expected);++generated;
  }
  // No synthetic future endpoint is supplied at EOS. The final half-period
  // stays a hold, giving exactly2*output samples rather than an extra frame.
  assert(generated==2*input-1);
 }
 assert(MidpointGridIndex(0,33333,17000,60,0,60)==0); // pre-roll pair crosses selection start
 assert(MidpointGridIndex(1000000,1033333,1000000,60,1,60)==1);
 // A selected one-second range inside a longer source has a real lookahead
 // endpoint, unlike true EOF: its final midpoint still belongs to the cut.
 assert(MidpointGridIndex(966667,1000000,0,60,59,60)==59);
 assert(MidpointGridIndex(0,33333,10000,60,0,60)==-1); // midpoint is off the selected grid
 assert(MidpointGridIndex(0,33333,0,60,2,60)==-1); // already consumed
 assert(MidpointGridIndex(0,33333,0,60,0,1)==-1);
 assert(MidpointGridIndex(0,33333,0,59.94,0,60)==-1);
 assert(MidpointGridIndex(0,16667,0,60,0,60)==-1); // native60fps, no duplicate prediction
 assert(MidpointGridIndex(0,100000,0,60,0,60)==-1); // sparse VFR
 assert(MidpointGridIndex(33333,33333,0,60,0,60)==-1);
 assert(MidpointGridIndex(-1,33333,0,60,0,60)==-1);
 assert(MidpointGridIndex(0,std::numeric_limits<int64_t>::max(),0,60,0,60)==-1);
 // A long clip does not allocate a timeline; only current compatible endpoints.
 assert(MidpointGridIndex(299933333,299966667,0,60,17997,18000)==17997);
 std::vector<uint8_t> endpoints(16*16*3/2,128);
 StreamFrameInterpolator missing(16,16,16,16,Nv12Matrix::Bt709,false,true);
 assert(missing.Between(endpoints.data(),endpoints.data(),0,33333,0,60,1,60)==-1);
 assert(!missing.Midpoint() && missing.FallbackReason()=="gpuUnavailable");
 assert(missing.Between(endpoints.data(),endpoints.data(),33333,66667,0,60,3,60)==-1);
 StreamFrameInterpolator hdr(16,16,16,16,Nv12Matrix::Bt709,false,false);
 assert(hdr.Between(endpoints.data(),endpoints.data(),0,33333,0,60,1,60)==-1);
 assert(hdr.FallbackReason()=="colorUnsupported");
 StreamFrameInterpolator oversized(4096,4096,4096,4096,Nv12Matrix::Bt709,false,true);
 assert(oversized.FallbackReason()=="interpolationBudget");
}
`);
    run(process.env.CXX || 'c++', ['-std=c++17', '-pthread', '-fsanitize=address,undefined', '-DWPE_HAS_GRAPHICS_ACCELERATE=0', '-I', native,
      main, join(native, 'gles_frame_interpolator.cpp'), '-o', join(dir, 'test')]);
    run(join(dir, 'test'), []);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('SDR NV12 matrix/range conversion matches independent FFmpeg with codec padding and guarded capacities', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-nv12-color-'));
  try {
    const main = join(dir, 'color.cpp');
    writeFileSync(main, `#include "nv12_color_convert.h"
#include <fstream>
#include <iterator>
#include <vector>
#include <cassert>
#include <string>
std::vector<uint8_t> Read(const char* p) {std::ifstream f(p,std::ios::binary);return {std::istreambuf_iterator<char>(f),{}};}
void Write(const std::string& p,const std::vector<uint8_t>& b) {std::ofstream f(p,std::ios::binary);f.write((const char*)b.data(),b.size());}
int main(int argc,char** argv) {
 assert(argc==6);using namespace movingclip;
 auto rgba=Read(argv[3]),nv=Read(argv[4]);assert(rgba.size()==1024&&nv.size()==384);
 Nv12ColorConverter c(std::string(argv[1])=="709"?Nv12Matrix::Bt709:Nv12Matrix::Bt601,std::string(argv[2])=="1");
 const int w=16,h=16,stride=24,slice=20;const size_t bytes=stride*slice*3/2;
 std::vector<uint8_t> padded(bytes+16,0xee),roundtrip(1024+16,0xab),encoded(bytes+16,0xab);
 for(int y=0;y<h;y++)std::memcpy(padded.data()+y*stride,nv.data()+y*w,w);
 for(int y=0;y<h/2;y++)std::memcpy(padded.data()+stride*slice+y*stride,nv.data()+w*h+y*w,w);
 assert(!c.ToRgba(padded.data(),bytes-1,w,h,stride,slice,roundtrip.data(),1024));
 assert(roundtrip[0]==0xab);
 assert(!c.FromRgba(rgba.data(),1023,w,h,stride,slice,encoded.data(),bytes));assert(encoded[0]==0xab);
 assert(Nv12ColorConverter::Bytes(16,16,15,20)==0);
 assert(Nv12ColorConverter::Bytes(16,16,24,19)==0);
 assert(c.ToRgba(padded.data(),bytes,w,h,stride,slice,roundtrip.data(),1024));
 assert(c.FromRgba(rgba.data(),rgba.size(),w,h,stride,slice,encoded.data(),bytes));
 for(size_t i=1024;i<roundtrip.size();i++)assert(roundtrip[i]==0xab);
 for(size_t i=bytes;i<encoded.size();i++)assert(encoded[i]==0xab);
 std::vector<uint8_t> packed(384);
 for(int y=0;y<h;y++)std::memcpy(packed.data()+y*w,encoded.data()+y*stride,w);
 for(int y=0;y<h/2;y++)std::memcpy(packed.data()+w*h+y*w,encoded.data()+stride*slice+y*stride,w);
 roundtrip.resize(1024);Write(std::string(argv[5])+".rgba",roundtrip);Write(std::string(argv[5])+".nv12",packed);
}
`);
    run(process.env.CXX || 'c++', ['-std=c++17', '-fsanitize=address,undefined', '-I', native, main, '-o', join(dir, 'color')]);
    const rgb = Buffer.alloc(16 * 16 * 4);
    const colors = [[0, 0, 0], [255, 255, 255], [255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0], [0, 255, 255], [255, 0, 255],
      [32, 64, 128], [128, 64, 32], [40, 180, 90], [180, 40, 90], [64, 64, 64], [128, 128, 128], [192, 192, 192], [20, 20, 20]];
    for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) {
      const p = (y * 16 + x) * 4, color = colors[Math.floor(y / 4) * 4 + Math.floor(x / 4)];
      for (let c = 0; c < 3; c++) rgb[p + c] = color[c];
      rgb[p + 3] = 255;
    }
    writeFileSync(join(dir, 'input.rgba'), rgb);
    for (const matrix of ['601', '709']) for (const full of [false, true]) {
      const prefix = join(dir, `${matrix}-${full}`), range = full ? 'pc' : 'tv', coefficients = matrix === '709' ? 'bt709' : 'smpte170m';
      run('ffmpeg', ['-y', '-v', 'error', '-threads', '1', '-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', '16x16', '-i', join(dir, 'input.rgba'),
        '-vf', `scale=in_range=pc:out_range=${range}:out_color_matrix=${coefficients}:flags=neighbor+accurate_rnd`, '-pix_fmt', 'nv12', '-frames:v', '1', '-f', 'rawvideo', `${prefix}.reference.nv12`]);
      run('ffmpeg', ['-y', '-v', 'error', '-threads', '1', '-f', 'rawvideo', '-pixel_format', 'nv12', '-video_size', '16x16', '-i', `${prefix}.reference.nv12`,
        '-vf', `scale=in_range=${range}:out_range=pc:in_color_matrix=${coefficients}:flags=neighbor+accurate_rnd`, '-pix_fmt', 'rgba', '-frames:v', '1', '-f', 'rawvideo', `${prefix}.reference.rgba`]);
      run(join(dir, 'color'), [matrix, full ? '1' : '0', join(dir, 'input.rgba'), `${prefix}.reference.nv12`, prefix]);
      for (const format of ['nv12', 'rgba']) {
        const actual = readFileSync(`${prefix}.${format}`), expected = readFileSync(`${prefix}.reference.${format}`);
        assert.equal(actual.length, expected.length);
        let sum = 0, max = 0;
        for (let i = 0; i < actual.length; i++) {
          const delta = Math.abs(actual[i] - expected[i]); sum += delta; max = Math.max(max, delta);
        }
        assert.ok(max <= (format === 'nv12' ? 2 : 4), `${matrix}/${range}/${format} max=${max}`);
        assert.ok(sum / actual.length <= 1.5, `${matrix}/${range}/${format} MAE=${sum / actual.length}`);
      }
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
