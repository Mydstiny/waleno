import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const service = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url),
  'utf8',
);
const page = readEtsSource(new URL('../../entry/src/main/ets/pages/WallpaperProbePage.ets', import.meta.url),
  'utf8',
);

test('wallpaper capability probe treats false permission callbacks as failures', () => {
  assert.match(service, /const WALLPAPER_CALLBACK_TIMEOUT_MS: number = 5000;/);
  assert.match(service, /callback timed out/);
  assert.match(service, /系统权限查询超时/);
  assert.match(service, /try \{[\s\S]*fn\(\(error: BusinessError/);
  assert.match(service, /typeof data === 'boolean' && !data/);
  assert.match(service, /系统返回不允许当前操作/);
  assert.match(service, /探针完成: \$\{allOk\}\/\$\{totalApi\} 项检查通过/);
  assert.match(page, /运行时探测结果/);
  assert.match(page, /result\.ok \? 'OK' : 'ERR'/);
  assert.match(page, /private probeTimer: number = -1;/);
  assert.match(page, /private probeSequence: number = 0;/);
  assert.match(page, /@StorageProp\('appInBackground'\) appInBackground: boolean = false;/);
  // 后台不再取消或清空探测；探测结果回到前台时直接可见。
  assert.doesNotMatch(page, /probePaused|onAppBackgroundChange|能力探测已暂停/);
  assert.match(page, /!this\.isActive \|\| this\.appInBackground \|\| this\.isRunning/);
  assert.match(page, /aboutToDisappear\(\): void[\s\S]*this\.probeSequence \+= 1;[\s\S]*this\.clearProbeTimer\(\);/);
  assert.match(page, /if \(!this\.isActive \|\| sequence !== this\.probeSequence\)/);
  assert.match(page, /private clearProbeTimer\(\): void/);
  assert.match(page, /accessibilityText\(this\.isRunning \? '探测中，请稍候' : '开始探测'\)/);
  assert.match(page, /accessibilityText\('重新探测'\)/);
});
