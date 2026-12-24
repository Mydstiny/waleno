import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const source = readFileSync(new URL('../../entry/src/main/ets/model/StartupGuidePlan.ets', import.meta.url), 'utf8')
  .replace(/^import [\s\S]*?;\n/gm, '').replace(/^export /gm, '');
const api = runInNewContext(stripTypeScriptTypes(source) + '\n({ compareAppVersion, startupSteps, nextStartupStepIndex });', {});
const plain = (value) => JSON.parse(JSON.stringify(value));

test('fresh installs see intro, then capability', () => {
  assert.deepEqual(plain(api.startupSteps('full-intro', '', '1.0.0', true)), ['intro', 'capability']);
});

test('upgrades show release notes once per version, then capability when undetected', () => {
  assert.deepEqual(plain(api.startupSteps('capability-only', '', '1.0.0', true)), ['release', 'capability']);
  assert.deepEqual(plain(api.startupSteps('none', '0.1.0', '1.0.0', true)), ['release']);
  assert.deepEqual(plain(api.startupSteps('none', '1.0.0', '1.0.0', true)), []);
  assert.deepEqual(plain(api.startupSteps('none', '', '1.0.0', false)), []);
  assert.deepEqual(plain(api.startupSteps('none', '0.1.0', '1.0.0', true)), ['release']);
  assert.deepEqual(plain(api.startupSteps('capability-only', '1.0.0', '1.0.0', true)), ['capability']);
});

test('detected devices with a legacy record get one capability probe after the release notes', () => {
  assert.deepEqual(plain(api.startupSteps('none', '1.0.1', '1.0.2', true, true)), ['release', 'capability']);
  assert.deepEqual(plain(api.startupSteps('none', '1.0.2', '1.0.2', true, true)), ['capability']);
  assert.deepEqual(plain(api.startupSteps('none', '1.0.2', '1.0.2', true, false)), []);
  assert.deepEqual(plain(api.startupSteps('full-intro', '', '1.0.2', true, true)), ['intro', 'capability']);
});

test('the guide ends after the last step', () => {
  assert.equal(api.nextStartupStepIndex(['release', 'capability'], 1), 1);
  assert.equal(api.nextStartupStepIndex(['release', 'capability'], 2), -1);
});

test('version comparison treats unparsable values as equal so nothing pops up by mistake', () => {
  assert.equal(api.compareAppVersion('0.1.0', '1.0.0'), -1);
  assert.equal(api.compareAppVersion('1.0.0', '1.0.0'), 0);
  assert.equal(api.compareAppVersion('1.0.1', '1.0.0'), 1);
  assert.equal(api.compareAppVersion('1.0', '1.0.0'), 0);
  assert.equal(api.compareAppVersion('abc', '1.0.0'), 0);
});

test('device availability is shared by intro, capability check and release notes', () => {
  const registry = readEtsSource(new URL('../../entry/src/main/ets/services/DeviceSupportRegistry.ets', import.meta.url));
  for (const word of ['部分开放', '麒麟 9020', '探索中', '筹备中', '鸿蒙电脑']) { assert.ok(registry.includes(word), word); }
  const panel = readEtsSource(new URL('../../entry/src/main/ets/components/MotionCapabilityPanel.ets', import.meta.url));
  assert.match(panel, /DeviceSupportList\(\{ compact: true \}\)/);
  const intro = readEtsSource(new URL('../../entry/src/main/ets/services/AppIntroRegistry.ets', import.meta.url));
  assert.match(intro, /id: 'intro-motion'/);
  const notes = readEtsSource(new URL('../../entry/src/main/ets/services/ReleaseNotesRegistry.ets', import.meta.url));
  assert.match(notes, /rn-phone-motion[\s\S]*即将推出/);
  assert.match(notes, /rn-pc-motion[\s\S]*即将推出/);
});
