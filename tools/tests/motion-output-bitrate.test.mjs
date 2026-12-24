import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
const compiler = ['clang++','g++'].find(c => spawnSync(c,['--version']).status === 0);
test('finite output bitrate fits long-duration payload budget and preserves short exports', { skip: !compiler }, () => {
  const dir = mkdtempSync(join(tmpdir(),'wpe-rate-'));
  try {
    writeFileSync(join(dir,'test.cpp'), `#include "output_bitrate.h"
#include <cassert>
int main() {
  using movingclip::PayloadBoundBitrate;
  assert(PayloadBoundBitrate(4000000, 2900) == 4000000);
  assert(PayloadBoundBitrate(4000000, 30000) == 4000000);
  assert(PayloadBoundBitrate(20000000, 30000) * 30000 / 8000 < 64LL * 1024 * 1024);
  for (long long duration : {60000LL, 120000LL, 300000LL}) {
    auto bps = PayloadBoundBitrate(20000000, duration);
    assert(bps >= 128000 && bps <= 20000000);
    assert(bps * duration / 8000 < 64LL * 1024 * 1024);
    assert(PayloadBoundBitrate(128000, duration) == 128000);
  }
  assert(PayloadBoundBitrate(4000000, 300000) < 1500000);
  using movingclip::EncodeBitrate;
  // 一般压缩与改动前公式逐位一致：1080×2330@30 ≈ 10.6 Mbps，大画幅 20 Mbps 封顶。
  assert(EncodeBitrate(1080.0 * 2330, 30, 4000000, false, 2900) == static_cast<long long>(1080.0 * 2330 * 30 * 0.14));
  assert(EncodeBitrate(2560.0 * 1600, 60, 4000000, false, 2900) == 20000000);
  assert(EncodeBitrate(64.0 * 64, 2, 1500000, false, 30000) == 1500000);
  // 近无损：Mate 80 原生 1320×2848@30 约 33.8 Mbps，60fps 封顶 50 Mbps，且始终高于一般压缩。
  auto lossless = EncodeBitrate(1320.0 * 2848, 30, 4000000, true, 2900);
  assert(lossless > 30000000 && lossless < 40000000);
  assert(EncodeBitrate(1320.0 * 2848, 60, 4000000, true, 2900) == 50000000);
  assert(EncodeBitrate(1080.0 * 2330, 30, 4000000, true, 2900) > EncodeBitrate(1080.0 * 2330, 30, 4000000, false, 2900));
  // 近无损任意时长都不超过 64 MiB 载荷（含 30 秒以内的高帧率片段）。
  for (long long duration : {2900LL, 10000LL, 30000LL, 60000LL, 300000LL}) {
    auto bps = EncodeBitrate(2560.0 * 1600, 60, 4000000, true, duration);
    assert(bps >= 128000 && bps <= 50000000);
    assert(bps * duration / 8000 < 64LL * 1024 * 1024);
  }
}`);
    const include = fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto/',import.meta.url));
    const build = spawnSync(compiler,['-std=c++17','-Wall','-Wextra','-I',include,join(dir,'test.cpp'),'-o',join(dir,'test')],{encoding:'utf8'});
    assert.equal(build.status,0,build.stderr);
    const run = spawnSync(join(dir,'test'),[],{encoding:'utf8'});assert.equal(run.status,0,run.stderr);
  } finally { rmSync(dir,{recursive:true,force:true}); }
});
