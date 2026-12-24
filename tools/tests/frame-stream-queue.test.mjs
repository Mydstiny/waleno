import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
test('bounded native queue preserves720 frames, backpressure, order and cancellation under ASan/UBSan',()=>{
 const compiler=['clang++','g++'].find(c=>spawnSync(c,['--version']).status===0);assert(compiler);
 const dir=mkdtempSync(join(tmpdir(),'wpe-stream-queue-'));
 try {
  const exe=join(dir,'queue');const compile=spawnSync(compiler,['-std=c++17','-Wall','-Wextra','-pthread',
   '-fsanitize=address,undefined','-fno-omit-frame-pointer','-I',fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto',import.meta.url)),
   fileURLToPath(new URL('./frame-stream-queue-harness.cpp',import.meta.url)),'-o',exe],{encoding:'utf8',timeout:30000});
  assert.equal(compile.status,0,compile.stderr);
  const run=spawnSync(exe,[],{encoding:'utf8',timeout:10000});assert.equal(run.status,0,run.stderr);
  assert.match(run.stdout,/QUEUE_BACKPRESSURE_ORDER_ABORT_CANCEL_AND_BOUNDS_PASS/);
 } finally {rmSync(dir,{recursive:true,force:true});}
});
