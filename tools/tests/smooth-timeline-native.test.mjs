import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { before, after, test } from 'node:test';

const native = fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto', import.meta.url));
const harness = fileURLToPath(new URL('./smooth-timeline-native-harness.cpp', import.meta.url));
const compiler = ['clang++', 'g++'].find(c => spawnSync(c, ['--version']).status === 0);
let scratch, executable, input;
before(() => {
  if (!compiler) return;
  scratch = mkdtempSync(join(tmpdir(), 'wpe-smooth-native-'));
  for (const file of ['native_avbuffer.h', 'native_avcodec_base.h', 'native_avdemuxer.h',
    'native_averrors.h', 'native_avformat.h', 'native_avmuxer.h', 'native_avsource.h']) {
    const target = join(scratch, 'include/multimedia/player_framework', file);
    mkdirSync(dirname(target), { recursive: true });
    writeFileSync(target, '// Host SDK shim.\n');
  }
  executable = join(scratch, 'test');
  const result = spawnSync(compiler, ['-std=c++17', '-Wall', '-Wextra', '-I', join(scratch, 'include'),
    '-I', native, harness, join(native, 'compact_mp4_repeat.cpp'), '-o', executable], { encoding: 'utf8', timeout: 30000 });
  assert.equal(result.status, 0, result.stderr);
  input = join(scratch, 'source.mp4'); writeFileSync(input, 'source');
});
after(() => { if (scratch) rmSync(scratch, { recursive: true, force: true }); });
for (const scenario of ['normal', 'duration_rounddown', 'combined_eos', 'invalid_duration', 'encode_failure', 'extra_track', 'wrong_codec',
  'seek_error', 'read_error', 'non_sync', 'non_monotonic', 'bad_offset', 'payload_limit', 'cancel',
  'metadata_error', 'write_error', 'stop_error', 'budget', 'budget_too_long', 'budget_bad_fps', 'budget_with_smooth',
  'unaligned_budget', 'off_grid_sample', 'budget_over_frames', 'cadence_60', 'crossfade_60', 'bad_crossfade', 'audio_crossfade', 'fractional_30', 'fractional_60', 'overflow_crossfade', 'wrong_generated_fps']) {
  test(`compressed sample repetition: ${scenario}`, { skip: !compiler }, () => {
    const output = join(scratch, `${scenario}.mp4`);
    const run = spawnSync(executable, [scenario, input, output], { encoding: 'utf8', timeout: 5000 });
    assert.equal(run.status, 0, run.stderr);
    const result = JSON.parse(run.stdout);
    const fractional=scenario.startsWith('fractional_');
    const success = fractional || ['normal', 'duration_rounddown', 'combined_eos', 'budget', 'cadence_60', 'crossfade_60'].includes(scenario);
    assert.equal(result.ok, success, run.stdout);
    assert.equal(result.live, 0);
    assert.equal(existsSync(output), success);
    assert.equal(existsSync(`${output}.cycle`), false);
    if (success) {
      assert.equal(result.encodes, 1, 'one encode serves all repeats');
      const fps = scenario==='fractional_30'?30:['cadence_60','crossfade_60','fractional_60'].includes(scenario) ? 60 : 2;
      const frames=fractional?Math.round(1234*fps/1000)*2:fps*5;
      assert.equal(result.frames, frames);
      assert.equal(result.durationMs, fractional?2466:5000);
      assert.deepEqual(result.timestamps, Array.from({ length: frames }, (_, i) => Math.round(i * 1000000 / fps)));
    }
    if (['invalid_duration', 'budget_too_long', 'budget_bad_fps', 'budget_with_smooth', 'budget_over_frames', 'bad_crossfade', 'audio_crossfade','overflow_crossfade'].includes(scenario)) {
      assert.equal(result.encodes, 0);
      assert.equal(result.code, 'badRange');
    }
    if (scenario === 'cancel') assert.equal(result.code, 'cancelled');
    if (scenario === 'payload_limit') assert.equal(result.code, 'outputLimit');
    if (['unaligned_budget', 'off_grid_sample'].includes(scenario)) assert.equal(result.code, 'resampleRequired');
    if (scenario === 'wrong_generated_fps') assert.equal(result.code, 'frameRateMismatch');
  });
}
for (const [scenario, code] of [['encoded_reuse', 'ok'], ['encoded_wrong_size', 'repeatFailed'],
  ['encoded_cropped', 'badRange']]) {
  test(`retains compressed frames from the encoded source: ${scenario}`, { skip: !compiler }, () => {
    const output = join(scratch, `${scenario}.mp4`);
    const run = spawnSync(executable, [scenario, input, output], { encoding: 'utf8', timeout: 5000 });
    assert.equal(run.status, 0, run.stderr);
    const result = JSON.parse(run.stdout);
    assert.equal(result.encodes, 0);
    assert.equal(result.live, 0);
    assert.equal(result.code, code, run.stdout);
    assert.equal(existsSync(output), code === 'ok');
    assert.equal(existsSync(input), true);
    if (code === 'ok') {
      assert.equal(result.frames, 150);
      assert.deepEqual(result.timestamps, Array.from({ length: 150 }, (_, i) => Math.round(i * 1e6 / 30)));
    }
  });
}

test('selected rate determines the target sample count despite tiny generated-track metadata rounding', { skip: !compiler }, () => {
  const output=join(scratch,'near-rate.mp4');
  const run=spawnSync(executable,['near_rate',input,output],{encoding:'utf8',timeout:5000});
  assert.equal(run.status,0,run.stderr);const r=JSON.parse(run.stdout);
  assert.equal(r.ok,true,run.stdout);assert.equal(r.frames,15001);assert.equal(r.encodes,1);assert.equal(r.live,0);
  assert.equal(r.timestamps.length,15001);assert.equal(existsSync(output+'.cycle'),false);
});
