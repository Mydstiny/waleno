import proxynapi from 'libproximodule.so';

/** clash-rs NAPI 返回值。message 必须是脱敏后的用户可读信息。 */
export interface ClashRsNativeResult {
  ok: boolean;
  code: string;
  message: string;
}

/** clash-rs 启动参数。configPath 指向应用沙箱内配置文件。 */
export interface ClashRsStartOptions {
  configPath: string;
  workDir: string;
  logPath: string;
  listenHost: string;
  listenPort: number;
}

export function startClashRs(options: ClashRsStartOptions): ClashRsNativeResult {
  return proxynapi.startClashRs(JSON.stringify(options)) as ClashRsNativeResult;
}

export function stopClashRs(): ClashRsNativeResult {
  return proxynapi.stopClashRs() as ClashRsNativeResult;
}

export function getClashRsStatus(): ClashRsNativeResult {
  return proxynapi.getClashRsStatus() as ClashRsNativeResult;
}

export function testClashRsConfig(configPath: string): ClashRsNativeResult {
  return proxynapi.testClashRsConfig(configPath) as ClashRsNativeResult;
}
