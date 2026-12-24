import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { loadEtsModule } from './ets-module.mjs';
const policy = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionExportPolicy.ets', import.meta.url).pathname);
const motion = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url).pathname);
const layout = await loadEtsModule(new URL('../../entry/src/main/ets/services/MovingPhotoLayout.ets', import.meta.url).pathname);
const plan = (overrides = {}) => motion.planMotionTimeline({ sourceDurationMs: 1000, mode: 'duration',
  totalDurationMs: 120000, repeatCount: 1, seam: 'cut', transitionMs: 100, quality: 'smooth60', ...overrides });

test('phone and tablet targets are independent and retain landscape on tablet', () => {
  assert.deepEqual(policy.motionScreenSize('phone', 2560, 1600), [1600, 2560]);
  assert.deepEqual(policy.motionScreenSize('tablet', 2560, 1600), [2560, 1600]);
  assert.deepEqual(policy.motionScreenSize('tablet', 1600, 2560), [1600, 2560]);
  assert.deepEqual(policy.motionScreenSize('tablet', NaN, 1600), [1080, 2330]);
});
test('users can force a portrait or landscape canvas on any device, including unfolded foldables', () => {
  // 折叠屏展开后系统仍报告手机：自动保持竖向，用户可改为横向。
  assert.deepEqual(policy.motionCanvasSize('phone', 2224, 2496, 'auto'), [2224, 2496]);
  assert.deepEqual(policy.motionCanvasSize('phone', 2224, 2496, 'landscape'), [2496, 2224]);
  assert.deepEqual(policy.motionCanvasSize('phone', 2560, 1600, 'portrait'), [1600, 2560]);
  assert.deepEqual(policy.motionCanvasSize('tablet', 2560, 1600, 'auto'), [2560, 1600]);
  assert.deepEqual(policy.motionCanvasSize('tablet', 2560, 1600, 'portrait'), [1600, 2560]);
  assert.deepEqual(policy.motionCanvasSize('2in1', 1600, 2560, 'landscape'), [2560, 1600]);
  assert.deepEqual(policy.motionCanvasSize('phone', NaN, 0, 'landscape'), [2330, 1080]);
  assert.equal(policy.motionCanvasIsLandscape([2496, 2224]), true);
  assert.equal(policy.motionCanvasIsLandscape([2000, 2000]), false);
  assert.equal(policy.parseMotionCanvasOrientation('landscape'), 'landscape');
  assert.equal(policy.parseMotionCanvasOrientation('portrait'), 'portrait');
  assert.equal(policy.parseMotionCanvasOrientation('sideways'), 'auto');
  // 横向选择最终得到横向导出画布（长边 1920）。
  const canvas = layout.lockscreenCanvas(...policy.motionCanvasSize('phone', 2224, 2496, 'landscape'));
  assert.equal(canvas[0], 1920); assert.ok(canvas[1] < canvas[0]);
});
test('both editors expose the shared orientation choice and remember it', () => {
  for (const page of ['MotionWallpaperPage', 'MovingPhotoEditorPage']) {
    const source = readFileSync(new URL(`../../entry/src/main/ets/pages/${page}.ets`, import.meta.url), 'utf8');
    assert.match(source, /labels: \['自动', '竖向', '横向'\]/, page);
    assert.match(source, /loadMotionCanvasOrientation\(this\.ctx\(\)\)/, page);
    assert.match(source, /saveMotionCanvasOrientation\(this\.ctx\(\), orientation\)/, page);
    assert.match(source, /motionCanvasSize\(type, /, page);
  }
});
test('120-second output samples just one exact 60-frame cycle without changing frame cadence', () => {
  const p = plan(); const s = policy.motionSamplingPlan(p);
  assert.equal(p.frameCount, 7200); assert.equal(s.frameCount, 60);
  assert.equal(s.durationMs, 1000); assert.equal(s.fps, p.fps);
  for (const t of [0, 17, 500, 999]) assert.deepEqual(motion.motionSampleAt(s, t), motion.motionSampleAt(p, t + 110000));
});
test('a materialized crossfade cycle has identical timing, blend positions and source range', () => {
  const p = plan({ sourceDurationMs: 4200, startMs: 200, endMs: 3200, totalDurationMs: 120000,
    seam: 'crossfade', transitionMs: 400 });
  const s = policy.motionSamplingPlan(p);
  assert.equal(s.frameCount, 156); assert.equal(s.durationMs, 2600);
  for (const t of [0, 100, 2100, 2250, 2599]) assert.deepEqual(motion.motionSampleAt(s, t), motion.motionSampleAt(p, t + 26000));
});
test('arbitrary endpoints use one quantized CFR cycle without lowering the selected rate', () => {
  const p = plan({ sourceDurationMs: 1234 });
  const s = policy.motionSamplingPlan(p);
  assert.equal(s.frameCount, 74);assert.equal(s.fps, 60);
  assert.equal(s.durationMs, 74 * 1000 / 60);
  assert.equal(p.sourceDurationMs, 1234);
  assert.throws(() => policy.motionSamplingPlan(plan({ sourceDurationMs: 11000 })), /完整周期/);
});
test('raw canvas stays within256MiB while retaining crop and bars across sizes/counts', () => {
  for (const [w, h] of [[2560, 1600], [1600, 2560], [1080, 2330], [3840, 2160]]) {
    for (const n of [60, 156, 600]) {
      const original = layout.computeFramingLayout(1920, 1080, w, h, 0.3, 0.2, 0.8);
      const out = policy.motionOutputLayout(original, w, h, n);
      assert(out.outW >= 64 && out.outH >= 64);assert.equal(out.outW % 2, 0);assert.equal(out.outH % 2, 0);
      assert(40 + out.outW * out.outH * 1.5 * n <= policy.MOTION_RAW_BYTES);
      assert.equal(out.srcX, original.srcX);assert.equal(out.srcW, original.srcW);
      assert(out.dstX + out.dstW <= out.outW && out.dstY + out.dstH <= out.outH);
      assert(Math.abs(out.outW / out.outH - w / h) < .015);
    }
  }
});

test('streamed animation retains a whole long cycle and the chosen HD canvas without a raw-cycle budget',()=>{
 const p=plan({sourceDurationMs:22500,seam:'crossfade',transitionMs:300});
 const one=policy.motionSamplingPlan(p,true);assert.equal(one.frameCount,1332);
 assert.equal(one.durationMs,22200);assert.equal(one.fps,60);
 assert.throws(()=>policy.motionSamplingPlan(p),/完整周期/);
 const out=policy.motionOutputLayout(layout.computeFramingLayout(2560,1600,2560,1600,1,.5,.5),2560,1600,0);
 assert.equal(out.outW,2560);assert.equal(out.outH,1600);
 for(const t of [0,1000,21950,22199])assert.deepEqual(motion.motionSampleAt(one,t),motion.motionSampleAt(p,t+22200));
});
function service(cancelled = () => false, sampleOk = true, encodedSize = null, reuseFailure = null) {
  const calls = { sample: [], native: [], removed: [] };
  const source = readFileSync(new URL('../../entry/src/main/ets/services/MotionTimelineExportService.ets', import.meta.url), 'utf8')
    .replace(/^import .*;\n/gm, '').replace('export async function', 'async function');
  const fn = runInNewContext(stripTypeScriptTypes(source + '\nexportMotionTimeline;'), {
    ...policy, ...layout, fileIo: { unlinkSync: name => calls.removed.push(name) },
    exportAnimatedImageMovingClip: async options => {
      calls.sample.push(options);
      const clip = sampleOk ? { ok: true, code: 'ok', message: 'sample', frames: options.timeline.frameCount,
        durationMs: options.timeline.durationMs, width: encodedSize?.[0] ?? options.layout.outW,
        height: encodedSize?.[1] ?? options.layout.outH, hasAudio: false } : null;
      return { ok: sampleOk, code: sampleOk ? 'ok' : 'decodeFailed', message: 'sample', clip };
    },
    exportMovingClip: async (...args) => {
      calls.native.push(args);
      if (args[15] && reuseFailure) return { ok: false, code: reuseFailure };
      return { ok: true, frames: 7200, durationMs: 120000 };
    },
  });
  const options = { sourcePath: '/own/input.gif', sequencePath: '/own/task.wpef', outputPath: '/own/final.mp4',
    sourceKind: 'animated', layout: policy.motionOutputLayout(layout.computeFramingLayout(1920,1080,2560,1600,1,.5,.5),2560,1600), cancelled };
  return { fn, calls, options };
}
test('long animation exports one cycle then repeats the generated full canvas and cleans cycle', async () => {
  const { fn, calls, options } = service(() => false, true, [2048, 1280]);
  const r = await fn(options, plan());
  assert.equal(r.frames, 7200);assert.equal(calls.sample[0].timeline.frameCount, 60);
  assert.equal(calls.native[0][0], '/own/final.mp4.cycle.mp4');
  assert.equal(calls.native[0][3], 1000);assert.equal(calls.native[0][7], 60);assert.equal(calls.native[0][8], 120000);
  assert.equal(calls.native[0][4].srcW, 2048);
  assert.equal(calls.native[0][4].srcH, 1280);
  assert.equal(calls.native[0][15], true, 'reuse the compressed cycle');
  assert.equal(calls.sample[0].streamFrames,true);assert.equal(calls.sample[0].layout.outW,2560);
  assert.deepEqual(calls.removed, ['/own/final.mp4.cycle.mp4']);
});
test('retry a non-reusable encoded cycle once, without retrying cancellation or the payload limit', async () => {
  for (const [code, shouldRetry] of [['repeatFailed', true], ['frameRateMismatch', true], ['resampleRequired', true],
    ['cancelled', false], ['outputLimit', false]]) {
    const { fn, calls, options } = service(() => false, true, null, code);
    const result = await fn(options, plan());
    assert.equal(result.ok, shouldRetry);
    assert.equal(calls.native.length, shouldRetry ? 2 : 1);
    if (shouldRetry) assert.equal(calls.native[1][15], undefined);
    assert.equal(calls.removed.length, 1);
  }
});

test('cancellation or decoding failure cannot produce or retain a repeat output', async () => {
  for (const [cancelled, ok] of [[() => true, true], [() => false, false]]) {
    const { fn, calls, options } = service(cancelled, ok);const r = await fn(options, plan());
    assert.equal(r.ok, false);assert.equal(calls.native.length, 0);assert.equal(calls.removed.length, 1);
  }
});
test('compatibility resampling preserves the target canvas and returns the true encoder size', async () => {
  const { fn, calls, options } = service(() => false, true, [2048, 1280]);
  options.sourceKind = 'video';
  const compatible = plan({ quality: 'compatibility', totalDurationMs: 30000 });
  const result = await fn(options, compatible);
  assert.equal(calls.sample.length, 1);
  assert.equal(calls.sample[0].layout.outW, 2560);
  assert.equal(calls.sample[0].layout.outH, 1600);
  assert.equal(calls.sample[0].streamFrames, true);
  assert.equal(calls.native.length, 0);
  assert.deepEqual([result.width, result.height], [2048, 1280]);
});

test('short timelines also reuse an exact quantized cycle with a partial final repetition', async () => {
  const { fn, calls, options } = service();const r = await fn(options, plan({ sourceDurationMs: 1234, totalDurationMs: 7000 }));
  assert.equal(r.frames, 7200);assert.equal(calls.native.length, 1);
  assert.equal(calls.sample[0].timeline.frameCount, 74);assert.equal(calls.native[0][8], 7000);
  assert.equal(calls.removed.length, 1);
});
test('preview fits both axes on portrait phones and landscape/portrait tablets without covering controls', () => {
  for (const [w,h,bw,bh] of [[1080,2330,390,300],[2560,1600,610,650],[1600,2560,610,650]]) {
    const [pw,ph] = policy.fitMotionPreview(w,h,bw,bh);
    assert(pw <= bw + 1e-9 && ph <= bh + 1e-9);assert(Math.abs(pw/ph - w/h) < 1e-9);
    assert(Math.abs(pw-bw) < 1e-9 || Math.abs(ph-bh) < 1e-9);
  }
});
test('loading-state layout stays empty instead of producing NaN geometry', () => {
  const empty = new layout.ClipLayout();assert.equal(policy.motionOutputLayout(empty,2560,1600),empty);
  assert.equal(empty.dstW,0);
});

test('streaming overlap budget depends on frame size, not the complete-cycle frame count', () => {
  assert.equal(policy.motionVideoTransitionLimit(2560,1600,60,22500),300);
  assert.equal(policy.motionVideoTransitionLimit(2560,1600,30,22500),600);
  for (const [w,h] of [[1080,2330],[2560,1600],[3840,2160],[4096,4096]]) for (const fps of [30,60]) {
    const t=policy.motionVideoTransitionLimit(w,h,fps,300000);
    const bytes=Math.ceil(w/64)*64*Math.ceil(h/16)*16*1.5;
    assert((t*fps/1000+2)*bytes<=128*1024*1024);
    assert(Number.isInteger(t*fps/1000));
  }
  assert.equal(policy.motionVideoTransitionLimit(NaN,1600,60,22500),0);
});

test('long video crossfade uses the full-size streaming path and cancellation prevents native work', async () => {
  const p=plan({sourceDurationMs:22500,seam:'crossfade',transitionMs:300,totalDurationMs:111000});
  assert(policy.motionVideoCrossfadeEligible(p));
  for (const cancelled of [false,true]) {
    const {fn,calls,options}=service(()=>cancelled);options.sourceKind='video';
    const r=await fn(options,p);
    assert.equal(r.ok,!cancelled);assert.equal(calls.sample.length,0);
    assert.equal(calls.native.length,cancelled?0:1);
    if (!cancelled) {
      const args=calls.native[0];assert.equal(args[4],options.layout);
      assert.equal(args[4].outW,2560);assert.equal(args[4].outH,1600);
      assert.equal(args[3],22500);assert.equal(args[7],60);assert.equal(args[8],111000);assert.equal(args[11],300);
    }
  }
  assert(!policy.motionVideoCrossfadeEligible({...p,transitionMs:301}));
});

test('non-grid video ranges retain the full-size streaming dissolve path', async () => {
  for (const quality of ['smooth30','smooth60']) for (const duration of [1234,3333,6667,10010,22501]) {
    const p=plan({quality,sourceDurationMs:duration,seam:'crossfade',transitionMs:301});
    assert(policy.motionVideoCrossfadeEligible(p));
    const {fn,calls,options}=service();options.sourceKind='video';await fn(options,p);
    assert.equal(calls.sample.length,0);assert.equal(calls.native.length,1);
    assert.equal(calls.native[0][4].outW,2560);assert.equal(calls.native[0][4].outH,1600);
    assert.equal(calls.native[0][7],quality==='smooth30'?30:60);
  }
});

test('one processed video cycle streams at full resolution without entering raw-frame repetition', async () => {
  const p=plan({sourceDurationMs:8042,mode:'count',repeatCount:1,seam:'crossfade',transitionMs:300});
  const {fn,calls,options}=service();options.sourceKind='video';await fn(options,p);
  assert.equal(p.frameCount,465);assert.equal(p.durationMs,7750);
  assert.equal(calls.sample.length,0);assert.equal(calls.native.length,1);
  assert.equal(calls.native[0][3],8042);assert.equal(calls.native[0][4].outW,2560);
  assert.equal(calls.native[0][4].outH,1600);assert.equal(calls.native[0][8],7750);
  assert.equal(calls.native[0][11],300);assert.equal(calls.removed.length,0);
});

test('video seam export forwards requested interpolation once and leaves animation resampling unchanged', async () => {
 const p=plan({sourceDurationMs:2000,mode:'count',repeatCount:3,seam:'crossfade',transitionMs:300});
 const {fn,calls,options}=service();options.sourceKind='video';options.motionInterpolation=true;
 await fn(options,p);
 assert.equal(calls.sample.length,0);assert.equal(calls.native.length,1);
 assert.equal(calls.native[0][8],5100);assert.equal(calls.native[0][11],300);assert.equal(calls.native[0][12],true);
 const animated=service();animated.options.motionInterpolation=true;
 await animated.fn(animated.options,plan());
 assert.equal(animated.calls.sample.length,1);
 assert.notEqual(animated.calls.native[0][12],true,'already sampled animation must not invent additional motion');
});
