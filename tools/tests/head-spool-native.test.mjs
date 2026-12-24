import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

function run(mode) {
  const dir=mkdtempSync(join(tmpdir(),'wpe-head-spool-'));
  try {
    const binary=join(dir,'check');
    const compile=spawnSync('clang++',['-std=c++17','-O2','-Wall','-Wextra','-fsanitize=address,undefined',
      '-I',new URL('../../entry/src/main/cpp/movingphoto',import.meta.url).pathname,
      new URL('./fixtures/head-spool-check.cpp',import.meta.url).pathname,'-o',binary],{encoding:'utf8',timeout:30000});
    assert.equal(compile.status,0,compile.stderr);
    const result=spawnSync(binary,[dir,mode],{encoding:'utf8',timeout:60000});
    assert.equal(result.status,0,result.stderr);
  } finally {rmSync(dir,{recursive:true,force:true});}
}
test('anonymous head spill preserves every pixel and PTS and admits36 distinct full Pad frames',()=>run('equivalent'));
test('bounded head file handles partial IO, EINTR, no space, collision, cancellation and retries without retaining data',()=>run('failures'));
