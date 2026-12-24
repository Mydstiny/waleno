/**
 * ProxyModels.ets — 应用内代理公开模型。
 *
 * 这里禁止出现任何代理密钥、登录凭据或鉴权字段。
 */
export enum ProxyRuntimeStatus {
  Disabled = 'disabled',
  Starting = 'starting',
  Running = 'running',
  Stopping = 'stopping',
  Failed = 'failed',
}

export enum ProxyErrorCode {
  None = '',
  NotConfigured = 'NOT_CONFIGURED',
  InvalidConfig = 'INVALID_CONFIG',
  NativeUnavailable = 'NATIVE_UNAVAILABLE',
  StateReadFailed = 'STATE_READ_FAILED',
  PortInUse = 'PORT_IN_USE',
  StartFailed = 'START_FAILED',
  StopFailed = 'STOP_FAILED',
  HttpProxyUnsupported = 'HTTP_PROXY_UNSUPPORTED',
  WebProxyUnsupported = 'WEB_PROXY_UNSUPPORTED',
  SubscriptionFetchFailed = 'SUBSCRIPTION_FETCH_FAILED',
  SubscriptionParseFailed = 'SUBSCRIPTION_PARSE_FAILED',
}

export interface ProxyNodePublic {
  id: string;
  name: string;
  /** clash-rs 配置内部使用的唯一名称；旧数据缺失时回退到展示名。 */
  runtimeName?: string;
  type: string;
  serverMasked: string;
  port: number;
  delayMs: number;
  selected: boolean;
  subscriptionId: string;
  subscriptionName: string;
}

export interface ProxySubscriptionPublic {
  id: string;
  name: string;
  urlHostMasked: string;
  lastUpdatedAt: number;
  nodeCount: number;
  refreshIntervalMinutes: number;
  lastStatus: string;
  lastMessage: string;
}

export interface ProxyRuntimeSnapshot {
  status: ProxyRuntimeStatus;
  listenHost: string;
  listenPort: number;
  selectedNodeName: string;
  lastErrorCode: ProxyErrorCode;
  lastErrorMessage: string;
}

export interface ProxyStartRequest {
  configPath: string;
  workDir: string;
  logPath: string;
  listenHost: string;
  listenPort: number;
}

export function defaultProxyRuntimeSnapshot(): ProxyRuntimeSnapshot {
  return {
    status: ProxyRuntimeStatus.Disabled,
    listenHost: '127.0.0.1',
    listenPort: 7897,
    selectedNodeName: '',
    lastErrorCode: ProxyErrorCode.None,
    lastErrorMessage: '',
  };
}
