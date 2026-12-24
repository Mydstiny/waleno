/**
 * ProxyRuntimeConfigBuilder.ets — clash-rs 运行时配置收敛器。
 *
 * 输入可以是用户订阅 YAML；输出必须固定为应用本地 HTTP 代理入口。
 * 订阅自带的 dns 段一律丢弃，dns 由本应用固定。域名策略（nameserver-policy）由应用单独保存在 dns-policy.yaml，
 * 只用于预解析节点域名，不写入内核配置：clash-rs v0.10.7 只接受每个域名模式一个地址，列表写法会被判为 INVALID_CONFIG。
 */

const SELECTOR_NAME = 'WallpaperEngineSelected';
const MANAGED_SCALAR_KEYS: string[] = [
  'port',
  'socks-port',
  'redir-port',
  'tproxy-port',
  'mixed-port',
  'bind-address',
  'allow-lan',
  'mode',
  'log-level',
  'external-controller',
  'external-controller-tls',
  'external-controller-cors',
  'secret',
  'unified-delay',
];
const MANAGED_SECTION_KEYS: string[] = [
  'dns',
  'proxy-groups',
  'rules',
];

export function buildRuntimeConfig(rawYaml: string, selectedNodeName: string, listenHost: string, listenPort: number,
  controllerHost: string = '127.0.0.1', controllerPort: number = 9097): string {
  const safeHost = listenHost === '127.0.0.1' ? listenHost : '127.0.0.1';
  const safePort = Number.isInteger(listenPort) && listenPort >= 1 && listenPort <= 65535 ? listenPort : 7897;
  const safeControllerHost = controllerHost === '127.0.0.1' ? controllerHost : '127.0.0.1';
  const safeControllerPort = Number.isInteger(controllerPort) && controllerPort >= 1 && controllerPort <= 65535 ? controllerPort : 9097;
  const cleaned = stripManagedTopLevelEntries(rawYaml).trim();
  const selectedName = selectedNodeName.trim();

  const parts: string[] = [
    `mixed-port: ${safePort}`,
    `bind-address: ${safeHost}`,
    `external-controller: ${safeControllerHost}:${safeControllerPort}`,
    `secret: ''`,
    'allow-lan: false',
    'mode: rule',
    'unified-delay: true',
    'log-level: error',
    'dns:',
    '  enable: true',
    '  ipv6: false',
    '  use-hosts: true',
    '  nameserver:',
    '    - 223.5.5.5',
    '    - 119.29.29.29',
    '  default-nameserver:',
    '    - 223.5.5.5',
    '    - 119.29.29.29',
    '  proxy-server-nameserver:',
    '    - 223.5.5.5',
    '    - 119.29.29.29',
  ];
  if (cleaned.length > 0) {
    parts.push('');
    parts.push(cleaned);
  }

  if (selectedName.length > 0) {
    parts.push('');
    parts.push('proxy-groups:');
    parts.push(`  - name: ${quoteYamlScalar(SELECTOR_NAME)}`);
    parts.push('    type: select');
    parts.push('    proxies:');
    parts.push(`      - ${quoteYamlScalar(selectedName)}`);
    parts.push('');
    parts.push('rules:');
    parts.push(`  - MATCH,${SELECTOR_NAME}`);
  }

  return `${parts.join('\n')}\n`;
}

function stripManagedTopLevelEntries(rawYaml: string): string {
  const lines = rawYaml.replace(/^\uFEFF/, '').split('\n');
  const kept: string[] = [];
  let skipSection = false;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].replace(/\r$/, '');
    const key = topLevelKey(line);
    if (key.length > 0) {
      skipSection = MANAGED_SECTION_KEYS.includes(key);
      if (skipSection || MANAGED_SCALAR_KEYS.includes(key)) {
        continue;
      }
    }
    if (skipSection) {
      continue;
    }
    kept.push(line);
  }

  return kept.join('\n');
}

function topLevelKey(line: string): string {
  if (line.length === 0 || line.startsWith(' ') || line.startsWith('\t') || line.trim().startsWith('#')) {
    return '';
  }
  const idx = line.indexOf(':');
  if (idx <= 0) {
    return '';
  }
  return line.substring(0, idx).trim();
}

function quoteYamlScalar(value: string): string {
  // 剔除换行与空字符，防止节点名注入多行 YAML 字段。
  const safe: string = value.replace(/[\r\n\u0000]+/g, ' ');
  return `'${safe.replace(/'/g, "''")}'`;
}
