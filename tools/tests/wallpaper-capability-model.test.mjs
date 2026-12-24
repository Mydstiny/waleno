import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

// 分层能力模型是 WallpaperApplyService 里的纯函数块；按 BEGIN/END 标记截取原始源码，只擦除类型后执行，
// 与 HAP 编译共用同一份实现（计划第14节、T47）。
const source = readFileSync(
  new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url), 'utf8');
const begin = source.indexOf('// ==== 分层能力模型 BEGIN');
const end = source.indexOf('// ==== 分层能力模型 END ====');
assert.ok(begin >= 0 && end > begin, 'capability model markers must exist');
const block = stripTypeScriptTypes(source.slice(begin, end)).replace(/^export /gm, '');
const { deriveWallpaperChannelCapabilities, summarizeWritePermission } = runInNewContext(
  `${block}\n({ deriveWallpaperChannelCapabilities, summarizeWritePermission });`, {});

const evidence = (overrides = {}) => ({
  wallpaperSyscap: 'yes',
  writePermission: 'permitted',
  writePermissionDetail: '无错误',
  appProvisionType: 'debug',
  deviceSdkApi: 24,
  ...overrides,
});
const byChannel = (channels) => Object.fromEntries(channels.map((c) => [c.channel, c]));

test('each channel reports five separate layers and never claims guaranteed support', () => {
  const channels = deriveWallpaperChannelCapabilities(evidence());
  assert.equal(JSON.stringify(channels.map((c) => c.channel)), JSON.stringify(['static-system', 'static-lockscreen', 'video', 'live-scene']));
  for (const c of channels) {
    for (const layer of ['sdkLayer', 'deviceLayer', 'identityLayer', 'backendLayer', 'operationLayer']) {
      assert.ok(c[layer].length > 0, `${c.channel}.${layer}`);
    }
    assert.notEqual(c.state, 'available');
  }
  const map = byChannel(channels);
  // 静态通道前置条件满足也只是“待实际设置验证”，不是已确认生效。
  assert.equal(map['static-system'].state, 'verificationPending');
  assert.equal(map['static-lockscreen'].state, 'verificationPending');
  assert.match(map['static-system'].deviceLayer, /API 24/);
  assert.match(map['static-system'].identityLayer, /debug/);
});

test('video and live channels stay unavailable even when the device and identity look permissive', () => {
  const map = byChannel(deriveWallpaperChannelCapabilities(evidence({ deviceSdkApi: 26 })));
  assert.equal(map.video.state, 'unavailableCapability');
  assert.match(map.video.sdkLayer, /setVideo/);
  assert.match(map.video.backendLayer, /未实现/);
  assert.equal(map['live-scene'].state, 'unavailableCapability');
  assert.match(map['live-scene'].sdkLayer, /仅系统应用/);
});

test('device, identity and unknown evidence each change the static result independently', () => {
  assert.equal(byChannel(deriveWallpaperChannelCapabilities(evidence({ wallpaperSyscap: 'no' })))['static-system'].state,
    'unavailableCapability');
  assert.equal(byChannel(deriveWallpaperChannelCapabilities(evidence({ writePermission: 'denied' })))['static-system'].state,
    'permissionRequired');
  assert.equal(byChannel(deriveWallpaperChannelCapabilities(evidence({ wallpaperSyscap: 'unknown' })))['static-system'].state,
    'unknown');
  assert.equal(byChannel(deriveWallpaperChannelCapabilities(evidence({ writePermission: 'unknown' })))['static-lockscreen'].state,
    'unknown');
});

test('write permission summary requires both callbacks and maps 201/202 to denied', () => {
  const ok = (operation) => ({ ok: true, operation, errorCode: 0, errorMessage: '', rawError: '' });
  const fail = (operation, errorCode, errorMessage = '') => ({ ok: false, operation, errorCode, errorMessage, rawError: '' });
  assert.equal(summarizeWritePermission([ok('getFile'), ok('isChangePermitted'), ok('isOperationAllowed')]), 'permitted');
  assert.equal(summarizeWritePermission([ok('isChangePermitted'), fail('isOperationAllowed', 202)]), 'denied');
  assert.equal(summarizeWritePermission([fail('isChangePermitted', -1, '系统返回不允许当前操作')]), 'denied');
  assert.equal(summarizeWritePermission([ok('isChangePermitted'), fail('isOperationAllowed', -1, '系统权限查询超时')]), 'unknown');
  assert.equal(summarizeWritePermission([ok('getFile')]), 'unknown');
});

test('probe wires runtime evidence instead of fixed API 23 conclusions', () => {
  assert.doesNotMatch(source, /API 23/);
  assert.match(source, /canIUse\('SystemCapability\.MiscServices\.Wallpaper'\)/);
  assert.match(source, /bundleManager\.getBundleInfoForSelfSync\(/);
  assert.match(source, /const channels: WallpaperChannelCapability\[\] = deriveWallpaperChannelCapabilities\(\{/);
  assert.match(source, /const dynamicWallpaperSupported: boolean = dynamicChannels\.some\(/);
  // 静态设置路径保持不变。
  assert.match(source, /async function setWallpaperFromOwnedFile\(/);
  assert.match(source, /await wallpaper\.setWallpaper\(croppedPixelMap, wallpaperType\);/);
  const page = readFileSync(new URL('../../entry/src/main/ets/pages/WallpaperProbePage.ets', import.meta.url), 'utf8');
  assert.match(page, /ForEach\(this\.capability\.channels,/);
  assert.match(page, /待实际设置验证/);
});
