import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEtsModule } from './ets-module.mjs';

const { claimDeviceSpace, DeviceSpaceSlot, hasDeviceSpace, pendingDeviceBytes } =
  await loadEtsModule(new URL('../../entry/src/main/ets/model/DeviceSpaceLedger.ets', import.meta.url).pathname);

test('two tasks that fit alone cannot both take the same free space', () => {
  const first = claimDeviceSpace(100, 60, 10);
  assert.ok(first);
  assert.equal(claimDeviceSpace(100, 60, 10), null);
  first.release();
  const second = claimDeviceSpace(100, 60, 10);
  assert.ok(second);
  second.release();
  assert.equal(pendingDeviceBytes(), 0);
});

test('bytes already on disk are not reserved twice', () => {
  let done = 0;
  const claim = claimDeviceSpace(100, 60, 0, () => done);
  done = 50;
  // 系统剩余空间已经因写入降到 50，只应再扣未写的 10。
  assert.equal(pendingDeviceBytes(), 10);
  assert.equal(hasDeviceSpace(50, 40, 0), true);
  assert.equal(hasDeviceSpace(50, 41, 0), false);
  done = 80;
  assert.equal(pendingDeviceBytes(), 0);
  claim.release();
});

test('space is decided to the byte and unknown space is never treated as unlimited', () => {
  assert.equal(hasDeviceSpace(70, 60, 10), true);
  assert.equal(hasDeviceSpace(69, 60, 10), false);
  for (const free of [-1, NaN, Infinity]) { assert.equal(claimDeviceSpace(free, 1, 0), null); }
  assert.equal(claimDeviceSpace(100, NaN, 0), null);
  assert.equal(pendingDeviceBytes(), 0);
});

test('unreadable progress counts as unwritten and release is idempotent', () => {
  const claim = claimDeviceSpace(100, 60, 0, () => { throw new Error('gone'); });
  assert.equal(pendingDeviceBytes(), 60);
  claim.release();
  claim.release();
  assert.equal(pendingDeviceBytes(), 0);
});

test('a slot never leaks the claim it replaces', () => {
  const slot = new DeviceSpaceSlot();
  assert.equal(slot.hold(claimDeviceSpace(100, 60, 0)), true);
  assert.equal(slot.hold(null), false);
  assert.equal(pendingDeviceBytes(), 0);
  slot.release();
});
