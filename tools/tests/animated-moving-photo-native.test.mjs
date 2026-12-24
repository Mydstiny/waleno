import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';

const nativeDir = fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto', import.meta.url));
const harness = fileURLToPath(new URL('./animated-moving-photo-native-harness.cpp', import.meta.url));
const compiler = process.platform === 'win32' ? undefined : [process.env.CXX, 'clang++', 'g++']
  .filter(Boolean).find((candidate) => spawnSync(candidate, ['--version']).status === 0);
let scratch;
let executable;
let sequence;
let deviceSequence;

before(() => {
  if (!compiler) return;
  scratch = mkdtempSync(join(tmpdir(), 'wpe-animated-native-'));
  const shimDir = join(scratch, 'include');
  for (const header of ['hilog/log.h', ...['native_avbuffer.h', 'native_avcodec_base.h',
    'native_avcapability.h', 'native_avcodec_videoencoder.h', 'native_averrors.h', 'native_avformat.h', 'native_avmuxer.h']
    .map((name) => `multimedia/player_framework/${name}`)]) {
    const path = join(shimDir, header);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, '// SDK calls are provided by the host harness.\n');
  }
  executable = join(scratch, 'native-test');
  // The 18,000-frame stream runs the real pixel conversion loop alongside other native suites.
  const compiled = spawnSync(compiler, ['-std=c++17', '-O2', '-Wall', '-Wextra', '-I', shimDir,
    '-I', nativeDir, harness, '-o', executable], { encoding: 'utf8', timeout: 30_000 });
  assert.equal(compiled.status, 0, compiled.stderr || compiled.error?.message);
  sequence = join(scratch, 'frames.wpef');
  const bytes = Buffer.alloc(52); // Two 2×2 NV12 frames, six bytes each.
  bytes.write('WPEF');
  [1, 2, 2, 2, 2, 1, 6, 0, 0].forEach((value, index) => bytes.writeUInt32LE(value, 4 + index * 4));
  writeFileSync(sequence, bytes);
  deviceSequence = join(scratch, 'device-29-frames.wpef');
  const deviceBytes = Buffer.alloc(40 + 29 * 6);
  bytes.copy(deviceBytes, 0, 0, 40);
  deviceBytes.writeUInt32LE(29, 20);
  writeFileSync(deviceSequence, deviceBytes);
});
after(() => { if (scratch) rmSync(scratch, { recursive: true, force: true }); });

test('native region copy preserves NV12 chroma, cropped regions, padded strides/slices and black bars; scaled/fractional/odd layouts retain resampling', { skip: !compiler }, () => {
  const run = spawnSync(executable, ['render_regions', sequence, join(scratch, 'unused.mp4')], { encoding: 'utf8', timeout: 5000 });
  assert.equal(run.status, 0, run.stdout + run.stderr);
  assert.deepEqual(JSON.parse(run.stdout), { full: 1, crop: 1, fractional: 1, scale: 1, oddBox: 1 });
});

for (const [frames, fps, profile, expected] of [[60, 2, 'extended', true], [60, 0.2, 'extended', true],
  [60, 2, 'compat_stream', true], [61, 2, 'compat_stream', false],
  [12, 6.25, 'compat_stream', true], [61, 2, 'extended', false], [60, 0.19, 'extended', false], [60, 31, 'extended', false], [60, 2, 'legacy', false],
  [600, 60, 'smooth', true], [600, 30, 'smooth', true], [601, 60, 'smooth', false], [180, 61, 'smooth', false],
  [720, 60, 'stream', true], [18000, 60, 'stream', true], [9000, 30, 'stream', true],
  [18001, 60, 'stream', false], [9001, 30, 'stream', false], [720, 24, 'stream', false]]) {
  test(`native timeline guard: ${frames} frames, ${fps} fps, ${profile}`, { skip: !compiler }, () => {
    const path = join(scratch, `sequence-${frames}.wpef`);
    const bytes = Buffer.alloc(40 + frames * 6);
    bytes.write('WPEF');
    [1, 2, 2, 2, frames, 1, 6, 0, 0].forEach((value, index) => bytes.writeUInt32LE(value, 4 + index * 4));
    writeFileSync(path, bytes);
    const output = join(scratch, `long-${frames}-${fps}-${profile}.mp4`);
    const run = spawnSync(executable, ['normal', path, output, profile, String(fps)], { encoding: 'utf8', timeout: 5000 });
    assert.equal(run.status, 0, run.error?.message || run.stderr);
    const result = JSON.parse(run.stdout);
    assert.equal(result.ok, expected, run.stdout);
    assert.equal(result.liveEncoders, 0);
    assert.equal(result.liveMuxers, 0);
    assert.equal(existsSync(output), expected);
    if (expected) {
      assert.equal(result.frames, frames);
      assert.equal(result.durationMs, Math.floor(Math.round(frames * 1e6 / fps) / 1000));
      assert.equal(result.lastWrittenPts, Math.round((frames - 1) * 1e6 / fps));
    } else {
      assert.equal(result.code, 'badFrameSequence');
      assert.equal(result.inputQueries, 0);
    }
  });
}

for (const [scenario, width, height, fps, code, attempts] of [
  ['keep_exact', 1320, 2848, 30, 'ok', 1],
  ['align', 1312, 2848, 30, 'ok', 3],
  ['size_rate', 960, 2080, 60, 'ok', null],
  ['bitrate_retry', 1320, 2848, 30, 'ok', 2],
  ['bitrate_prepare', 1320, 2848, 30, 'ok', 2],
  ['bitrate_start', 1320, 2848, 30, 'ok', 2],
  ['rejected', 0, 0, 0, 'encoderParametersUnsupported', null],
  ['service_died', 0, 0, 0, 'encoderStartFailed', 1],
  ['cancelled', 0, 0, 30, 'cancelled', 1],
]) {
  test(`AVC startup: ${scenario}`, { skip: !compiler }, () => {
    const output = join(scratch, `encoder-${scenario}.mp4`);
    const run = spawnSync(executable, [`encoder_config_${scenario}`, sequence, output],
      { encoding: 'utf8', timeout: 5000 });
    assert.equal(run.status, 0, run.stderr);
    const result = JSON.parse(run.stdout);
    assert.equal(result.code, code, run.stdout);
    assert.deepEqual([result.width, result.height], [width, height]);
    assert.deepEqual([result.muxWidth, result.muxHeight], [width, height]);
    assert.equal(result.fps, fps);
    assert.equal(result.liveEncoders, 0);
    assert.equal(result.liveMuxers, 0);
    assert.equal(existsSync(output), code === 'ok');
    if (attempts !== null) assert.equal(result.attempts, attempts);
    else assert.ok(result.attempts > 1 && result.attempts <= 15);
    if (code === 'ok') {
      assert.equal(result.lastWrittenPts, Math.round(1e6 / fps));
      assert.ok(result.bitrate > 0 && result.bitrate <= 16000000);
    }
  });
}

const cases = ['normal', 'input_retry', 'eos_payload', 'config_sync_frame', 'config_sync_dropped_sample',
  'device_eos_outside_window', 'device_eos_sync_outside_window', 'eos_outside_dropped_sample', 'duplicate_pts', 'unexpected_pts', 'non_eos_outside_window',
  'missing_eos', 'dropped_sample',
  'write_error', 'push_error', 'eos_push_error', 'input_attr_error', 'output_attr_error',
  'free_output_error', 'mux_stop_error', 'encoder_stop_error', 'input_error', 'output_error',
  'description_error', 'input_stall', 'stream_changed_stall', 'cancel_drain', 'cancel_eos_input', 'metadata_error'];
for (const scenario of cases) {
  test(`animated native exporter: ${scenario}`, { skip: !compiler && 'host C++ compiler unavailable' }, () => {
    const output = join(scratch, `${scenario}.mp4`);
    const deviceCase = scenario === 'device_eos_outside_window';
    const run = spawnSync(executable, [scenario, deviceCase ? deviceSequence : sequence, output],
      { encoding: 'utf8', timeout: 5_000 });
    assert.equal(run.status, 0, run.stderr || run.error?.message);
    const result = JSON.parse(run.stdout);
    const successful = ['normal', 'input_retry', 'eos_payload', 'config_sync_frame', 'device_eos_outside_window',
      'device_eos_sync_outside_window'].includes(scenario);
    assert.equal(result.ok, successful, run.stdout);
    assert.equal(result.liveEncoders, 0);
    assert.equal(result.liveMuxers, 0);
    assert.equal(result.freedOutputs, result.acquiredOutputs, 'every acquired output is returned on failure too');
    assert.ok(result.inputQueries <= 502 && result.outputQueries <= 3502, 'waits remain bounded');
    assert.equal(existsSync(output), successful, 'failed output is removed');
    if (successful) {
      assert.equal(result.frames, deviceCase ? 29 : 2);
      assert.equal(result.mediaWrites, deviceCase ? 29 : 2);
      assert.equal(result.lastWrittenPts, deviceCase ? 2_800_000 : 500_000,
        'EOS at the duration boundary is never written, while a valid last-frame EOS is preserved');
      assert.equal(result.configWrites, 1, 'codec configuration is written; only a combined SYNC_FRAME also counts as video');
      assert.equal(result.descriptionReads, 1, 'stream changes obtain and release the description');
    }
    if (scenario.startsWith('cancel_')) {
      assert.equal(result.code, 'cancelled');
      assert.ok(result.inputQueries + result.outputQueries < 10, 'cancellation stops the active wait promptly');
    }
    if (scenario === 'input_error') assert.equal(result.inputQueries, 1, 'fatal errors are not retried');
  });
}

for (const scenario of ['stream_budget_single', 'stream_budget_total']) {
  test(`native stream rejects ${scenario} without leaking buffers or a partial output`, { skip: !compiler }, () => {
    const output = join(scratch, `${scenario}.mp4`);
    const run = spawnSync(executable, [scenario, sequence, output, 'stream', '60'], { encoding: 'utf8', timeout: 5000 });
    assert.equal(run.status, 0, run.stderr);
    const result = JSON.parse(run.stdout);
    assert.equal(result.ok, false);
    assert.equal(result.code, 'encodeFailed');
    assert.equal(result.configWrites, scenario === 'stream_budget_single' ? 0 : 1);
    assert.equal(result.mediaWrites, 0);
    assert.equal(result.acquiredOutputs, result.freedOutputs);
    assert.equal(result.liveEncoders + result.liveMuxers, 0);
    assert.equal(existsSync(output), false);
  });
}
