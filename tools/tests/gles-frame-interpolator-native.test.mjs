import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

test('native interpolation core builds without Huawei SDK and rejects invalid dimensions before fallback', () => {
  const work = mkdtempSync(join(tmpdir(), 'wpe-gles-fallback-'));
  try {
    const main = join(work, 'main.cpp');
    writeFileSync(main, `#include "gles_frame_interpolator.h"
#include <cassert>
#include <vector>
int main() {
  using namespace movingclip;
  GlesFrameInterpolator bad;
  assert(!bad.Open(4098,1600) && bad.Error()=="badDimensions");
  assert(!bad.Open(2560,1601) && bad.Error()=="badDimensions");
  assert(!bad.Open(0,0) && bad.Error()=="badDimensions");
  assert(!bad.Ready());
  // A missing optional SDK/backend remains a usable, explicit fallback result.
  GlesFrameInterpolator missing;
  assert(!missing.Open(2560,1600) && missing.Error()=="gpuUnavailable");
  assert(!missing.Ready());
  std::vector<unsigned char> output{9,8,7};
  auto status=missing.Push(nullptr,0,output);
  assert(status.step==InterpolationStep::Unavailable && output.empty());
  assert(!missing.Open(2560,1600) && missing.Error()=="alreadyOpened");
}
`);
    const root = resolve('entry/src/main/cpp/movingphoto');
    const built = spawnSync(process.env.CXX || 'c++', ['-std=c++17', '-pthread', '-DWPE_HAS_GRAPHICS_ACCELERATE=0', '-I', root,
      main, join(root, 'gles_frame_interpolator.cpp'), '-o', join(work, 'fallback')], { encoding: 'utf8', timeout: 30000 });
    assert.equal(built.status, 0, built.stderr);
    const ran = spawnSync(join(work, 'fallback'), [], { encoding: 'utf8', timeout: 10000 });
    assert.equal(ran.status, 0, ran.stderr);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});
