import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const policy = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionExportPolicy.ets', import.meta.url).pathname);
const access = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionAccessPolicy.ets', import.meta.url).pathname);
const timeline = await loadEtsModule(new URL('../../entry/src/main/ets/model/MotionTimeline.ets', import.meta.url).pathname);
const source = readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets', import.meta.url));
const signatures = ['private blocked(): boolean {', 'private sourceEnd(): number {',
  'private seamStep(): number {', 'private maxSeamMs(): number {',
  'private clampPlay(value: number): number {', 'private maxPlayMs(): number {',
  'private audioRoute(): boolean {', 'private countPlan(count: number): MotionTimelinePlan {',
  'private allowedRepeatCount(): number {', 'private maxRepeatCount(): number {', 'private syncPlayLength(): void {',
  'private setQuality(quality: MotionQuality): void {', 'private setLengthMode(mode: MotionLengthMode): void {', 'private setRepeatCount(value: number): void {',
  'private clipLengthMs(): number {', 'private needsRepeat(): boolean {', 'private maxStartMs(): number {',
  'private plan(): MotionTimelinePlan {', 'private setPlay(value: number): void {',
  'private setSeam(value: number): void {', 'private setKeepAudio(on: boolean): void {',
  'private singleCycleSeamAvailable(): boolean {', 'private setSingleCycleSeam(on: boolean): void {',
  'private onSourceProgress(seconds: number): void {', 'private capabilityChanged(): void {',
  'private setStart(value: number): void {', 'private setSourceEnd(value: number, snap: boolean = true): void {'];
const executable = stripTypeScriptTypes(`class Page { ${signatures.map(s => methodBody(source, s)).join('\n')} }\nnew Page();`);
function pageState(overrides = {}) {
  const page = runInNewContext(executable, { ...timeline, ...policy, ...access, MIN_PLAY_MS: 100, MAX_PLAY_MS: 30000, MAX_CLIP_MS: 2900,
    motionCapabilitySnapshot: () => ({ access: { forced: false } }) });
  const calls = { invalidated: 0, sought: 0 };
  Object.assign(page, {advancedMotion:true,sourceKind: 'video', sourceHasAudio: false, keepAudio: false,
    sourceDuration: 6000, startMs: 2000, sourceEndMs: 5000, playMs: 4000,
    quality: 'compatibility', lengthMode: 'duration', repeatCount: 1, seamMs: 0, singleCycleSeam: false,
    clipPath: '', coverOffsetMs: 0,
    stage: 'edit', saving: false, analyzingSeam: false,
    layout: () => ({ outW: 2560, outH: 1600 }),
    invalidateOutput: () => { calls.invalidated++; }, seekPreview: () => { calls.sought++; }, ...overrides });
  return { page, calls };
}

test('count controls repeat the selected range at original source speed and share the exact export duration', () => {
  const { page, calls } = pageState(); page.setLengthMode('count'); page.setRepeatCount(3);
  const p = page.plan();
  assert.equal(page.playMs, 9000); assert.equal(p.durationMs, page.playMs);
  assert.equal(p.repeatCount, 3); assert.equal(p.frameCount, 60); assert.equal(page.needsRepeat(), true);
  for (const [time, position] of [[0, 2000], [700, 2700], [3000, 2000], [8999, 4999]]) {
    assert.equal(timeline.motionSampleAt(p, time).firstMs, position);
  }
  assert.equal(calls.invalidated, 2);
});

test('the count ceiling never truncates a cycle and range changes clamp count instead', () => {
  const { page } = pageState(); assert.equal(page.maxRepeatCount(), 3);
  page.setRepeatCount(999); assert.equal(page.repeatCount, 3); assert.equal(page.playMs, 9000);
  page.setSourceEnd(6000); assert.equal(page.repeatCount, 3); assert.equal(page.playMs, 12000);
  assert.equal(page.plan().durationMs, 3 * 4000);
});

test('crossfade count follows the actual overlapping cycle and preserves source movement rate', () => {
  const { page } = pageState(); page.setRepeatCount(3); assert.equal(page.playMs, 9000);
  page.setSeam(400); const p = page.plan();
  assert.equal(page.playMs, p.cycleDurationMs * 3); assert.equal(p.repeatCount, 3);
  assert(p.durationMs < 9000 && p.durationMs > 6000);
  assert.equal(timeline.motionSampleAt(p, 300).firstMs - timeline.motionSampleAt(p, 200).firstMs, 100);
  assert(p.transitionMs * p.frameCount / p.durationMs >= 2);
});

test('one repetition preserves the complete range without applying an unused seam', () => {
  const { page } = pageState({ seamMs: 1500 }); page.setRepeatCount(1);
  assert.equal(page.playMs, 3000); assert.equal(page.plan().seam, 'cut');
  assert.equal(page.needsRepeat(), false); assert.equal(page.seamMs, 1500);
});

test('explicit single-cycle blending retains the source range and exports only its processed period', () => {
  const { page } = pageState({ quality: 'smooth60' });page.setRepeatCount(1);
  assert.equal(page.plan().frameCount, 180);
  page.setSingleCycleSeam(true);const p = page.plan();
  assert.equal(page.singleCycleSeam, true);assert.equal(page.needsRepeat(), false);
  assert.equal(p.seam, 'crossfade');assert.equal(p.sourceStartMs, 2000);assert.equal(p.sourceDurationMs, 3000);
  assert.equal(p.transitionMs, 300);assert.equal(p.repeatCount, 1);
  assert.equal(p.frameCount, 162);assert.equal(p.durationMs, 2700);assert.equal(p.cycleDurationMs, 2700);
  assert(policy.motionVideoCrossfadeEligible(p));
  assert.equal(timeline.motionSampleAt(p, 0).firstMs, 2300);
  assert.deepEqual(timeline.motionSampleAt(p, 2680), timeline.motionSampleAt(p, 5380));
  page.setSingleCycleSeam(false);assert.equal(page.plan().seam, 'cut');assert.equal(page.playMs, 3000);
});

test('single-cycle preparation preserves non-grid endpoints and source-based free limits', () => {
  const { page } = pageState({ quality: 'smooth60',sourceDuration:8042,startMs:0,sourceEndMs:8042 });
  page.setRepeatCount(1);page.setSingleCycleSeam(true);const p=page.plan();
  assert.equal(p.sourceDurationMs,8042);assert.equal(p.frameCount,465);assert.equal(p.durationMs,7750);
  assert.equal(p.repeatCount,1);access.assertMotionPlanLimits(p);
  const {page:long} = pageState({quality:'smooth60',sourceDuration:10100,startMs:0,sourceEndMs:10100});
  assert.equal(long.sourceEnd(),10000);
  assert.throws(()=>access.assertMotionPlanLimits({...p,sourceDurationMs:10100}),/最多 10 秒/);
  assert.throws(()=>access.assertMotionPlanLimits({...p,repeatCount:4}),/最多 10 秒/);
});

test('switching away from one cycle clears its opt-in without changing ordinary repeat behavior', () => {
  const {page}=pageState({quality:'smooth60'});page.setRepeatCount(1);page.setSingleCycleSeam(true);
  page.setRepeatCount(2);assert.equal(page.singleCycleSeam,false);assert.equal(page.plan().seam,'crossfade');
  page.setRepeatCount(1);assert.equal(page.plan().seam,'cut');assert.equal(page.playMs,3000);
  page.setSingleCycleSeam(true);page.setLengthMode('duration');assert.equal(page.singleCycleSeam,false);
  page.setRepeatCount(1);page.setSingleCycleSeam(true);page.setPlay(2000);assert.equal(page.singleCycleSeam,false);
  assert.equal(page.plan().seam,'cut');assert.equal(page.plan().durationMs,2000);
});

test('single-cycle controls respect audio, job, range and budget guards and clear an unusable seam', () => {
  for (const extra of [{ stage:'busy' },{saving:true},{analyzingSeam:true},
    {sourceHasAudio:true,keepAudio:true},{sourceDuration:500,sourceEndMs:500,startMs:0}]) {
    const {page,calls}=pageState({quality:'smooth60',lengthMode:'count',...extra});
    page.setSingleCycleSeam(true);assert.equal(page.singleCycleSeam,false);assert.equal(calls.invalidated,0);
  }
  const {page}=pageState({quality:'smooth60'});page.setRepeatCount(1);page.setSingleCycleSeam(true);
  page.setSourceEnd(2500);assert.equal(page.singleCycleSeam,false);assert.equal(page.plan().seam,'cut');
  page.setSourceEnd(5000);page.setSingleCycleSeam(true);page.setSeam(0);assert.equal(page.singleCycleSeam,false);
  page.sourceHasAudio=true;page.setSingleCycleSeam(true);page.setKeepAudio(true);assert.equal(page.singleCycleSeam,false);
});

test('editing a processed single cycle previews the whole selected source before output playback takes over', () => {
  const {page,calls}=pageState({quality:'smooth60'});page.setRepeatCount(1);page.setSingleCycleSeam(true);
  const before=calls.sought;page.onSourceProgress(4.8);assert.equal(calls.sought,before);
  page.onSourceProgress(4.96);assert.equal(calls.sought,before+1);
  page.clipPath='/own/processed.mp4';page.onSourceProgress(6);assert.equal(calls.sought,before+1);
});

test('retaining audio exits repeat mode and enforces the short nonrepeating route', () => {
  const { page } = pageState({ sourceHasAudio: true }); page.setRepeatCount(3);
  page.setKeepAudio(true);
  assert.equal(page.lengthMode, 'duration'); assert.equal(page.playMs, 2900);
  assert.equal(page.maxRepeatCount(), 0); assert.equal(page.needsRepeat(), false);
  page.setRepeatCount(10); page.setLengthMode('count'); assert.equal(page.lengthMode, 'duration');
  page.setKeepAudio(false); assert.equal(page.lengthMode, 'duration');
  assert.equal(page.sourceEndMs, 5000);
});

test('duration and count modes can be switched without stale plans or cover offsets', () => {
  const { page } = pageState(); page.setRepeatCount(3); page.coverOffsetMs = 8900;
  page.setRepeatCount(1); assert.equal(page.coverOffsetMs, 2950);
  page.setLengthMode('duration'); page.setPlay(7200);
  assert.equal(page.plan().durationMs, 7200); assert.equal(page.plan().repeatCount, 2.4);
  page.setLengthMode('count'); assert.equal(page.repeatCount, 2); assert.equal(page.playMs, 6000);
});

test('long sources offer a 10s window and count mode works inside it', () => {
  const { page } = pageState({ sourceDuration: 90000, startMs: 0, sourceEndMs: 0 });
  assert.equal(page.sourceEnd(), 10000); assert.equal(page.maxRepeatCount(), 3);
  page.setRepeatCount(3); assert.equal(page.playMs, 30000);
  page.setSourceEnd(50000); assert.equal(page.sourceEnd(), 10000); assert(page.playMs <= 30000);
});

test('an exact seam suggestion recomputes count duration without rounding the analyzed endpoint', () => {
  const { page } = pageState(); page.setRepeatCount(2); page.setSourceEnd(4577, false);
  assert.equal(page.sourceEnd(), 4577); assert.equal(page.playMs, 5154);
  assert.equal(page.plan().sourceDurationMs, 2577); assert.equal(page.plan().durationMs, 5154);
});
test('slider endpoints preserve an arbitrary final source timestamp and the last selectable start', () => {
 for(const quality of ['smooth30','smooth60']) {
  const {page}=pageState({quality,sourceDuration:8010,startMs:0,sourceEndMs:5000});
  page.setSourceEnd(8010);assert.equal(page.sourceEnd(),8010);
  page.setRepeatCount(2);assert.equal(page.plan().sourceDurationMs,8010);
  const rate=quality==='smooth30'?30:60;
  assert.equal(page.plan().frameCount,2*Math.round(8010*rate/1000));
  page.setStart(7910);assert.equal(page.startMs,7910);assert.equal(page.sourceEnd(),8010);
 }
});

test('busy, save and analysis guards prevent count edits, and invalid numeric input cannot poison a plan', () => {
  for (const guard of [{ stage: 'busy' }, { saving: true }, { analyzingSeam: true }]) {
    const { page, calls } = pageState(guard); page.setRepeatCount(3); page.setLengthMode('count');
    assert.equal(page.lengthMode, 'duration'); assert.equal(page.playMs, 4000); assert.equal(calls.invalidated, 0);
  }
  const { page } = pageState();
  for (const value of [NaN, Infinity, -Infinity]) page.setRepeatCount(value);
  assert.equal(page.lengthMode, 'duration'); assert.equal(page.playMs, 4000);
});

test('all offered count values have valid bounded plans for short, fractional and crossfade cycles', () => {
  for (const range of [1000, 1234, 3000, 15777, 30000]) {
    for (const seamMs of [0, 100, 700, 1500]) {
      const { page } = pageState({ sourceDuration: range, startMs: 0, sourceEndMs: 0, seamMs });
      const maximum = page.maxRepeatCount(); assert(maximum >= 1 && maximum <= 60);
      for (let count = 1; count <= maximum; count++) {
        page.setRepeatCount(count); const p = page.plan();
        assert(p.durationMs <= 30000 && p.frameCount <= 60);
        assert.equal(page.repeatCount, count); assert.equal(page.playMs, p.durationMs);
        assert.equal(p.repeatCount, count);
      }
    }
  }
});

test('60fps quality keeps the repeat limit and switching back preserves the source crop', () => {
  const { page } = pageState();page.setQuality('smooth60');page.setRepeatCount(100);
  assert.equal(page.repeatCount, 3);assert.equal(page.playMs, 9000);assert.equal(page.plan().frameCount, 540);
  assert.equal(page.plan().fps, 60);assert.equal(page.sourceEnd(), 5000);
  page.setQuality('compatibility');assert.equal(page.repeatCount, 3);assert.equal(page.playMs, 9000);
  assert.equal(page.plan().frameCount, 60);assert.equal(page.sourceEnd(), 5000);
});
test('audio and busy states do not permit quality changes', () => {
  for (const extra of [{ keepAudio: true, sourceHasAudio: true }, { stage: 'busy' }, { saving: true }]) {
    const { page, calls } = pageState(extra);page.setQuality('smooth60');
    assert.equal(page.quality, 'compatibility');assert.equal(calls.invalidated, 0);
  }
});

test('free controls permit any10s source window, at most3 repeats and30s output', () => {
  const {page} = pageState({sourceDuration:90000, sourceEndMs:0,startMs:0});
  assert.equal(page.sourceEnd(),10000);assert.equal(page.maxRepeatCount(),3);
  page.setRepeatCount(999);assert.equal(page.repeatCount,3);assert.equal(page.playMs,30000);
  page.setStart(50000);assert.equal(page.startMs,50000);assert.equal(page.sourceEnd(),60000);
  page.setSourceEnd(89000);assert.equal(page.sourceEnd(),60000);
  page.setPlay(300000);assert.equal(page.playMs,30000);
  access.assertMotionPlanLimits(page.plan());
});
test('free crossfade maximum is checked on the real overlapping plan for both length modes', () => {
 for (const quality of ['compatibility','smooth30','smooth60']) for (const seamMs of [0,100,1500]) {
  const {page} = pageState({sourceDuration:90000,sourceEndMs:0,startMs:0,quality,seamMs});
  page.setRepeatCount(999);access.assertMotionPlanLimits(page.plan());
  assert(page.repeatCount<=3);page.setLengthMode('duration');page.setPlay(999999);
  access.assertMotionPlanLimits(page.plan());assert(page.playMs<=30000);
 }
});

test('subsecond animated cycles still allow exactly three free repetitions',()=>{
 const {page}=pageState({sourceKind:'animated',sourceDuration:500,startMs:0,sourceEndMs:0});
 page.setRepeatCount(3);assert.equal(page.repeatCount,3);assert.equal(page.plan().durationMs,1500);
 access.assertMotionPlanLimits(page.plan());
});
test('a routed preview offset arriving before source metadata cannot crash loading UI',()=>{
 const {page}=pageState({sourceDuration:0,startMs:22500,sourceEndMs:0});
 assert.equal(page.sourceEnd(),0);assert.equal(page.maxStartMs(),0);assert.equal(page.maxRepeatCount(),0);
 assert(Number.isFinite(page.maxPlayMs()));
 page.sourceDuration=22500;page.startMs=22501;assert.equal(page.sourceEnd(),22500);
});
test('devices without long-motion capability keep only compatibility output and fall back when access is withdrawn', () => {
  const { page, calls } = pageState({ advancedMotion: false });
  page.setQuality('smooth60');
  assert.equal(page.quality, 'compatibility');
  assert.equal(calls.invalidated, 0);
  const capable = pageState({ quality: 'smooth60', motionInterpolation: true });
  capable.page.advancedMotion = false;
  capable.page.capabilityChanged();
  assert.equal(capable.page.quality, 'compatibility');
  assert.equal(capable.page.motionInterpolation, false);
  assert.equal(capable.calls.invalidated, 1);
});
