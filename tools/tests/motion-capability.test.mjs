import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const source = readFileSync(new URL('../../entry/src/main/ets/model/MotionCapability.ets', import.meta.url), 'utf8');
const api = runInNewContext(stripTypeScriptTypes(source.replace(/^export /gm, ''))
  + '\n({ evaluateAutoCapability, createAutoRecord, createManualRecord, serializeMotionCapability,'
  + ' parseMotionCapability, motionCapabilityAccess, motionOnboardingKind, isFreshInstall, motionCapabilityBasisText,'
  + ' motionDeviceProfile, motionDeviceProfileText, motionProbeStale });',
  { JSON, Number, Math });
const plain = (value) => JSON.parse(JSON.stringify(value));

test('tablets pass unless their camera uses moving-photo processing; phones never pass automatically', () => {
  assert.deepEqual(plain(api.evaluateAutoCapability('tablet', 'unsupported', 'supported')),
    { verdict: 'supported', basis: 'tablet-no-camera-moving-photo' });
  assert.deepEqual(plain(api.evaluateAutoCapability('Tablet', 'unknown')), { verdict: 'unsupported', basis: 'tablet' });
  assert.deepEqual(plain(api.evaluateAutoCapability('tablet', 'supported')),
    { verdict: 'unsupported', basis: 'tablet-camera-moving-photo' });
  assert.deepEqual(plain(api.evaluateAutoCapability('phone', 'unknown')), { verdict: 'unsupported', basis: 'phone' });
  assert.deepEqual(plain(api.evaluateAutoCapability('phone', 'unsupported')), { verdict: 'unsupported', basis: 'phone' });
  assert.equal(api.evaluateAutoCapability('2in1', 'unknown').verdict, 'unsupported');
  assert.equal(api.evaluateAutoCapability('', 'unknown').basis, 'other-device');
});

test('the playback probe identifies the Pad case: plays moving photos without camera processing', () => {
  assert.equal(api.motionDeviceProfile('tablet', 'supported', 'unsupported'), 'play-without-processing');
  assert.equal(api.motionDeviceProfile('tablet', 'supported', 'unknown'), 'unknown');
  assert.equal(api.motionDeviceProfile('tablet', 'supported', 'supported'), 'play-with-processing');
  // Mate 80 实测：未开相机会话时相机实况查询回答不支持，手机仍按会处理判断。
  assert.equal(api.motionDeviceProfile('phone', 'supported', 'unsupported'), 'play-with-processing');
  assert.equal(api.motionDeviceProfile('tablet', 'unsupported', 'unsupported'), 'no-playback');
  assert.equal(api.motionDeviceProfile('2in1', 'supported', 'unsupported'), 'unknown');
  assert.equal(api.motionDeviceProfile('tablet', 'unknown', 'unknown'), 'unknown');
  for (const profile of ['play-without-processing', 'play-with-processing', 'no-playback', 'unknown']) {
    assert.ok(api.motionDeviceProfileText(profile).length > 12, profile);
  }
  assert.match(api.motionDeviceProfileText('play-without-processing'), /实际播放由系统决定/);
  // 播放失败时任何设备都不开放长周期；其余情况保持原有判定。
  assert.deepEqual(plain(api.evaluateAutoCapability('tablet', 'unsupported', 'unsupported')),
    { verdict: 'unsupported', basis: 'no-moving-photo-playback' });
  assert.deepEqual(plain(api.evaluateAutoCapability('tablet', 'unsupported', 'supported')),
    { verdict: 'supported', basis: 'tablet-no-camera-moving-photo' });
  assert.equal(api.evaluateAutoCapability('phone', 'supported', 'supported').verdict, 'unsupported');
});

test('playback results persist, old records are re-probed once, and manual results are kept', () => {
  const record = api.createAutoRecord('tablet', 'unsupported', 'os', '1.0.2', 9, 'supported');
  assert.equal(record.movingPhotoPlayback, 'supported');
  assert.equal(api.parseMotionCapability(api.serializeMotionCapability(record)).movingPhotoPlayback, 'supported');
  assert.equal(api.motionProbeStale(record), false);
  const legacy = { ...plain(record) }; delete legacy.movingPhotoPlayback;
  const parsedLegacy = api.parseMotionCapability(JSON.stringify(legacy));
  assert.ok(parsedLegacy !== null);
  assert.equal(parsedLegacy.movingPhotoPlayback, undefined);
  assert.equal(api.motionProbeStale(parsedLegacy), true);
  assert.equal(api.parseMotionCapability(JSON.stringify({ ...legacy, movingPhotoPlayback: 'maybe' })), null);
  const manual = api.createManualRecord(true, 'tablet', 'unknown', 'os', '1.0.0', 5);
  assert.equal(api.motionProbeStale(manual), false);
  assert.equal(api.motionProbeStale(null), false);
  assert.equal(api.createManualRecord(true, 'tablet', 'unknown', 'os', '1.0.0', 5, 'supported').movingPhotoPlayback,
    'supported');
});

test('the capability panel probes playback in the sandbox without touching Gallery', () => {
  const panel = readEtsSource(new URL('../../entry/src/main/ets/components/MotionCapabilityPanel.ets', import.meta.url));
  assert.match(panel, /loadProbeMovingPhoto\(ctx\)/);
  assert.match(panel, /MovingPhotoView\(\{ movingPhoto:/);
  assert.match(panel, /\.onStart\(\(\): void => \{ this\.playing = true; this\.settlePlayback\('supported'\); \}\)/);
  assert.match(panel, /\.onError\(\(\): void => \{ this\.playing = false; this\.settlePlayback\('unsupported'\); \}\)/);
  assert.match(panel, /runAutoMotionDetection\(ctx, playback\)/);
  const probe = readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoPlaybackProbe.ets', import.meta.url));
  assert.match(probe, /MediaAssetManager\.loadMovingPhoto/);
  assert.doesNotMatch(probe, /saveMovingPhoto|createAsset|getPhotoAccessHelper/);
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url));
  assert.match(index, /const probeStale: boolean = kind === 'none' && pendingPlaybackProbe\(\);/);
  assert.match(index, /step === 'capability' && this\.onboardingProbeToRecord[\s\S]*markPlaybackProbeOffered\(\)/);
});

test('records round-trip and malformed or foreign records are rejected instead of guessed', () => {
  const record = api.createAutoRecord('tablet', 'unknown', 'OpenHarmony-7.0.0.105', '1.0.0', 1000);
  assert.deepEqual(plain(api.parseMotionCapability(api.serializeMotionCapability(record))), plain(record));
  const manual = api.createManualRecord(false, 'phone', 'unknown', 'os', '1.0.0', 5);
  assert.equal(manual.verdict, 'unsupported');
  assert.equal(manual.source, 'manual');
  assert.equal(api.parseMotionCapability(''), null);
  assert.equal(api.parseMotionCapability('{'), null);
  assert.equal(api.parseMotionCapability('null'), null);
  assert.equal(api.parseMotionCapability(JSON.stringify({ ...record, schema: 2 })), null);
  assert.equal(api.parseMotionCapability(JSON.stringify({ ...record, verdict: 'maybe' })), null);
  assert.equal(api.parseMotionCapability(JSON.stringify({ ...record, detectedAtMs: 'x' })), null);
  assert.equal(api.parseMotionCapability('x'.repeat(5000)), null);
});

test('force unlocks advanced motion only and only matters on unsupported devices', () => {
  const phone = api.createAutoRecord('phone', 'unknown', 'os-a', '1.0.0', 1);
  const pad = api.createAutoRecord('tablet', 'unsupported', 'os-a', '1.0.0', 1, 'supported');
  assert.deepEqual(plain(api.motionCapabilityAccess(phone, false, 'os-a')), { detected: true, supported: false,
    forced: false, advancedMotion: false, osChanged: false });
  assert.deepEqual(plain(api.motionCapabilityAccess(phone, true, 'os-a')), { detected: true, supported: false,
    forced: true, advancedMotion: true, osChanged: false });
  assert.deepEqual(plain(api.motionCapabilityAccess(pad, true, 'os-a')), { detected: true, supported: true,
    forced: false, advancedMotion: true, osChanged: false });
  const none = api.motionCapabilityAccess(null, false, 'os-a');
  assert.equal(none.detected, false);
  assert.equal(none.advancedMotion, false);
});

test('a manual moving result overrides a failed automatic phone verdict', () => {
  const manual = api.createManualRecord(true, 'phone', 'unknown', 'os-a', '1.0.0', 9);
  const access = api.motionCapabilityAccess(manual, false, 'os-a');
  assert.equal(access.supported, true);
});

test('system updates keep the stored verdict but ask for re-detection', () => {
  const pad = api.createAutoRecord('tablet', 'unsupported', 'os-a', '1.0.0', 1, 'supported');
  const access = api.motionCapabilityAccess(pad, false, 'os-b');
  assert.equal(access.supported, false);
  assert.equal(access.advancedMotion, false);
  assert.equal(access.osChanged, true);
  assert.equal(api.motionCapabilityAccess(pad, false, '').osChanged, false);
});

test('onboarding shows the full intro for fresh installs and only the check page for upgrades', () => {
  assert.equal(api.motionOnboardingKind(false, false, true), 'full-intro');
  assert.equal(api.motionOnboardingKind(false, false, false), 'capability-only');
  assert.equal(api.motionOnboardingKind(true, false, true), 'none');
  assert.equal(api.motionOnboardingKind(false, true, false), 'none');
  assert.equal(api.isFreshInstall(1000, 1000), true);
  assert.equal(api.isFreshInstall(1000, 1500), true);
  assert.equal(api.isFreshInstall(1000, 90000), false);
  assert.equal(api.isFreshInstall(0, 0), false);
  assert.equal(api.isFreshInstall(Number.NaN, 5), false);
});

test('every basis code has an explanation', () => {
  for (const basis of ['tablet-no-camera-moving-photo', 'tablet', 'tablet-camera-moving-photo', 'phone',
    'manual-moving', 'manual-static', 'other-device', 'no-moving-photo-playback']) {
    assert.ok(api.motionCapabilityBasisText(basis).length > 8, basis);
  }
});

test('startup loads capability first, and the shell hides long motion when not allowed', () => {
  const entry = readEtsSource(new URL('../../entry/src/main/ets/entryability/EntryAbility.ets', import.meta.url));
  assert.ok(entry.indexOf('loadMotionCapability(') > 0);
  assert.ok(entry.indexOf('loadMotionCapability(') < entry.indexOf('loadContent('));
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url));
  assert.match(index, /this\.scheduleMotionOnboarding\(\);/);
  assert.match(index, /SETTINGS_SHEET_ONBOARDING/);
  assert.match(index, /MotionCapabilityPanel\(\{ autoDetect: true/);
  assert.match(index, /MotionCapabilityTest\(\{/);
  const page = readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets', import.meta.url));
  assert.match(page, /this\.advancedMotion \? \['compatibility', 'smooth30', 'smooth60'\] : \['compatibility'\]/);
  assert.match(page, /if \(!capability\.supported\) \{ this\.quality = 'compatibility'; \}/);
});

test('unknown camera or unverified playback never inherits an old automatic approval', () => {
  for (const [cam, play] of [['unknown','unknown'],['unknown','supported'],['unsupported','unknown']]) {
    const rec=api.createAutoRecord('tablet',cam,'v1','1.0.4',1,play);
    assert.equal(rec.verdict,'unsupported');
    rec.verdict='supported';
    assert.equal(api.motionCapabilityAccess(rec,false,'v1').advancedMotion,false);
    assert.equal(api.motionCapabilityAccess(rec,true,'v1').supported,false);
  }
});

test('lock and home feedback commute and retain distinct trigger and replay observations',()=>{
 const m=runInNewContext(stripTypeScriptTypes(source.replace(/^export /gm,''))+
   '\n({emptyMotionObservations,targetObservation,readMotionObservations})');
 const first=m.emptyMotionObservations('fixture','v1');
 const lock=obs=>m.targetObservation(obs,true,true,2,true);
 const home=obs=>m.targetObservation(obs,false,false,3,false);
 const both=home(lock(first));
 assert.deepEqual(plain(both),plain(lock(home(first))));
 assert.equal(both.desktop,'failed');
 assert.equal(both.lockScreen,'passed');
 assert.equal(both.lockRepeated,true);
 assert.equal(both.homeRepeated,false);
 assert.equal(first.lockScreen,'unknown');
 const json=JSON.stringify(both);
 assert.equal(m.readMotionObservations(json,'fixture','v2'),null);
 assert.equal(m.readMotionObservations(json,'fixture','v1').lockTrigger,2);
});
