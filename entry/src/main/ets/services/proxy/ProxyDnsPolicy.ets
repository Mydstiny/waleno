/**
 * ProxyDnsPolicy.ets — 订阅 DNS 域名策略（dns.nameserver-policy）的解析与 DoH 报文工具。
 *
 * 服务商节点域名（如 *.ctcxianyu.com）的正确地址只在服务商自己的 DoH 上有记录：公共 DNS 会返回
 * 过期 IP 或 NXDOMAIN，系统 DNS 有时返回路由器的假 IP（198.18.0.0/15）。Clash Verge/mihomo 按订阅里的
 * nameserver-policy 把这些域名交给服务商 DoH 解析，这里保持同样的行为。
 * 本模块只做纯解析与报文编解码，不保存订阅链接或密钥；DoH 请求由 ProxyRuntimeService 发起。
 */

/** 一条域名策略：域名模式（+.example.com、*.example.com 或精确域名）对应的 DoH 解析地址列表。 */
export interface ProxyNameserverRule {
  pattern: string;
  servers: string[];
}

/** DNS 应答解析结果：rcode 为 0 表示成功；addresses 只包含 IPv4 A 记录。 */
export interface ProxyDnsWireAnswer {
  rcode: number;
  addresses: string[];
}

const NAMESERVER_POLICY_KEY = 'nameserver-policy:';
const DNS_HEADER_LENGTH = 12;
const DNS_TYPE_A = 1;
const DNS_CLASS_IN = 1;
const DNS_FLAG_RECURSION_DESIRED_HIGH_BYTE = 0x01;
const BASE64URL_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

/** 198.18.0.0/15 是测试网段，路由器或代理的 fake-ip DNS 用它伪造解析结果，不是节点的真实地址。 */
export function isFakeIpAddress(ip: string): boolean {
  const match = /^(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/.exec(ip.trim());
  if (match === null) {
    return false;
  }
  const second = Number(match[2]);
  return Number(match[1]) === 198 && (second === 18 || second === 19);
}

/** 从订阅或运行配置文本中取出全部 nameserver-policy，同一模式的服务器合并去重；只保留 https DoH 地址。 */
export function parseNameserverPolicy(text: string): ProxyNameserverRule[] {
  const cleanText: string = text.replace(/^\uFEFF/, '');
  const lines: string[] = cleanText.split('\n');
  const groups: ProxyNameserverRule[][] = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].replace(/\r$/, '');
    const keyAt = line.indexOf(NAMESERVER_POLICY_KEY);
    if (keyAt < 0 || line.substring(0, keyAt).trim().length > 0) {
      continue;
    }
    const rest = line.substring(keyAt + NAMESERVER_POLICY_KEY.length).trim();
    if (rest.length > 0) {
      groups.push(parseFlowPolicy(rest));
    } else {
      groups.push(parseBlockPolicy(lines, i));
    }
  }
  return mergeNameserverRules(groups);
}

/** 生成运行配置 dns 段里的 nameserver-policy 行（2 空格缩进、单行 flow 写法）；没有策略时返回空串。 */
export function nameserverPolicyLine(rules: ProxyNameserverRule[]): string {
  if (rules.length === 0) {
    return '';
  }
  const entries: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const servers: string[] = rules[i].servers.map((server: string): string => quoteScalar(server));
    entries.push(`${quoteScalar(rules[i].pattern)}: [${servers.join(', ')}]`);
  }
  return `  ${NAMESERVER_POLICY_KEY} { ${entries.join(', ')} }`;
}

/** 合并多组策略（多个订阅）：同一域名模式的服务器取并集，保持首次出现的顺序。 */
export function mergeNameserverRules(groups: ProxyNameserverRule[][]): ProxyNameserverRule[] {
  const byPattern: Map<string, ProxyNameserverRule> = new Map<string, ProxyNameserverRule>();
  const order: string[] = [];
  for (let g = 0; g < groups.length; g++) {
    for (let r = 0; r < groups[g].length; r++) {
      const rule: ProxyNameserverRule = groups[g][r];
      let target: ProxyNameserverRule | undefined = byPattern.get(rule.pattern);
      if (target === undefined) {
        target = { pattern: rule.pattern, servers: [] };
        byPattern.set(rule.pattern, target);
        order.push(rule.pattern);
      }
      for (let s = 0; s < rule.servers.length; s++) {
        if (target.servers.indexOf(rule.servers[s]) < 0) {
          target.servers.push(rule.servers[s]);
        }
      }
    }
  }
  const merged: ProxyNameserverRule[] = [];
  for (let i = 0; i < order.length; i++) {
    const rule: ProxyNameserverRule | undefined = byPattern.get(order[i]);
    if (rule !== undefined) {
      merged.push(rule);
    }
  }
  return merged;
}

/** 按域名找最具体的策略：精确域名优先，其次是 +. 与 *. 中后缀更长的规则。没有匹配时返回 null。 */
export function matchNameserverRule(host: string, rules: ProxyNameserverRule[]): ProxyNameserverRule | null {
  const name: string = host.trim().toLowerCase().replace(/\.$/, '');
  let best: ProxyNameserverRule | null = null;
  let bestScore = -1;
  for (let i = 0; i < rules.length; i++) {
    const pattern: string = rules[i].pattern;
    let score = -1;
    if (pattern.startsWith('+.')) {
      const base: string = pattern.substring(2);
      if (name === base || name.endsWith(`.${base}`)) {
        score = base.length;
      }
    } else if (pattern.startsWith('*.')) {
      const base: string = pattern.substring(2);
      const prefix: string = name.endsWith(`.${base}`) ? name.substring(0, name.length - base.length - 1) : '';
      if (prefix.length > 0 && prefix.indexOf('.') < 0) {
        score = base.length;
      }
    } else if (name === pattern) {
      score = 1000000 + pattern.length;
    }
    if (score > bestScore) {
      bestScore = score;
      best = rules[i];
    }
  }
  return best;
}

/** 构造 A 记录查询报文（RFC 1035，RD 置位，ID 为 0 以便 DoH 缓存）；标签不合法时返回空数组。 */
export function buildDnsQueryMessage(name: string): Uint8Array {
  const labels: string[] = name.trim().toLowerCase().replace(/\.$/, '').split('.');
  let size = DNS_HEADER_LENGTH + 1 + 4;
  for (let i = 0; i < labels.length; i++) {
    if (labels[i].length === 0 || labels[i].length > 63) {
      return new Uint8Array(0);
    }
    size += labels[i].length + 1;
  }
  if (size > 512) {
    return new Uint8Array(0);
  }
  const bytes = new Uint8Array(size);
  bytes[2] = DNS_FLAG_RECURSION_DESIRED_HIGH_BYTE;
  bytes[5] = 1;
  let offset = DNS_HEADER_LENGTH;
  for (let i = 0; i < labels.length; i++) {
    const label: string = labels[i];
    bytes[offset] = label.length;
    offset++;
    for (let c = 0; c < label.length; c++) {
      bytes[offset + c] = label.charCodeAt(c) & 0x7f;
    }
    offset += label.length;
  }
  bytes[offset] = 0;
  bytes[offset + 1] = 0;
  bytes[offset + 2] = DNS_TYPE_A;
  bytes[offset + 3] = 0;
  bytes[offset + 4] = DNS_CLASS_IN;
  return bytes;
}

/** RFC 4648 base64url（无填充），DoH GET 的 dns 参数使用这种编码。 */
export function base64UrlEncode(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0: number = bytes[i];
    const b1: number = i + 1 < bytes.length ? bytes[i + 1] : 0;
    const b2: number = i + 2 < bytes.length ? bytes[i + 2] : 0;
    out += BASE64URL_ALPHABET.charAt(b0 >> 2);
    out += BASE64URL_ALPHABET.charAt(((b0 & 3) << 4) | (b1 >> 4));
    if (i + 1 < bytes.length) {
      out += BASE64URL_ALPHABET.charAt(((b1 & 15) << 2) | (b2 >> 6));
    }
    if (i + 2 < bytes.length) {
      out += BASE64URL_ALPHABET.charAt(b2 & 63);
    }
  }
  return out;
}

/** 解析 DNS 应答中的 A 记录（忽略 CNAME 与 fake-ip 结果）；报文不完整时返回已解析的部分。 */
export function parseDnsAnswerAddresses(message: Uint8Array): ProxyDnsWireAnswer {
  const result: ProxyDnsWireAnswer = { rcode: -1, addresses: [] };
  if (message.length < DNS_HEADER_LENGTH) {
    return result;
  }
  result.rcode = message[3] & 0x0f;
  const questionCount: number = (message[4] << 8) | message[5];
  const answerCount: number = (message[6] << 8) | message[7];
  let offset = DNS_HEADER_LENGTH;
  for (let i = 0; i < questionCount; i++) {
    offset = skipDnsName(message, offset) + 4;
    if (offset > message.length) {
      return result;
    }
  }
  for (let i = 0; i < answerCount; i++) {
    offset = skipDnsName(message, offset);
    if (offset + 10 > message.length) {
      break;
    }
    const type: number = (message[offset] << 8) | message[offset + 1];
    const rdLength: number = (message[offset + 8] << 8) | message[offset + 9];
    offset += 10;
    if (offset + rdLength > message.length) {
      break;
    }
    if (type === DNS_TYPE_A && rdLength === 4) {
      const address = `${message[offset]}.${message[offset + 1]}.${message[offset + 2]}.${message[offset + 3]}`;
      if (!isFakeIpAddress(address)) {
        result.addresses.push(address);
      }
    }
    offset += rdLength;
  }
  return result;
}

function skipDnsName(message: Uint8Array, start: number): number {
  let offset = start;
  while (offset < message.length) {
    const length: number = message[offset];
    if (length === 0) {
      return offset + 1;
    }
    if ((length & 0xc0) === 0xc0) {
      return offset + 2;
    }
    offset += length + 1;
  }
  return message.length;
}

function parseFlowPolicy(text: string): ProxyNameserverRule[] {
  const rules: ProxyNameserverRule[] = [];
  // 同时兼容数组写法（pattern: ['https://...']）与单标量写法（pattern: 'https://...'）。
  const entry = /("[^"]*"|'[^']*'|[^\s:,{}\[\]'"]+)\s*:\s*(?:\[([^\]]*)\]|("[^"]*"|'[^']*'|[^,{}\]\s]+))/g;
  let match: RegExpExecArray | null = entry.exec(text);
  while (match !== null) {
    const servers: string[] = match[2] !== undefined
      ? parseInlineList(match[2])
      : [unquoteScalar(match[3] ?? '')];
    const rule: ProxyNameserverRule | null = makeRule(unquoteScalar(match[1]), servers);
    if (rule !== null) {
      rules.push(rule);
    }
    match = entry.exec(text);
  }
  return rules;
}

function parseBlockPolicy(lines: string[], index: number): ProxyNameserverRule[] {
  const rules: ProxyNameserverRule[] = [];
  const baseIndent: number = indentOf(lines[index]);
  let current: ProxyNameserverRule | null = null;
  for (let j = index + 1; j < lines.length; j++) {
    const raw: string = lines[j].replace(/\r$/, '');
    const trimmed: string = raw.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    if (indentOf(raw) <= baseIndent) {
      break;
    }
    if (trimmed.startsWith('- ')) {
      if (current !== null) {
        current.servers.push(unquoteScalar(stripTrailingComment(trimmed.substring(2).trim())));
      }
      continue;
    }
    const colon: number = findKeySeparator(trimmed);
    if (colon <= 0) {
      continue;
    }
    const key: string = unquoteScalar(trimmed.substring(0, colon).trim());
    const value: string = trimmed.substring(colon + 1).trim();
    if (value.startsWith('[')) {
      const rule: ProxyNameserverRule | null = makeRule(key, parseInlineList(value));
      if (rule !== null) {
        rules.push(rule);
      }
      current = null;
    } else if (value.length > 0 && !value.startsWith('#')) {
      // 支持单标量规则：'+.example.com': 'https://...'
      const rule: ProxyNameserverRule | null = makeRule(key, [unquoteScalar(stripTrailingComment(value))]);
      if (rule !== null) {
        rules.push(rule);
      }
      current = null;
    } else {
      current = { pattern: key, servers: [] };
      rules.push(current);
    }
  }
  const usable: ProxyNameserverRule[] = [];
  for (let i = 0; i < rules.length; i++) {
    const rule: ProxyNameserverRule | null = makeRule(rules[i].pattern, rules[i].servers);
    if (rule !== null) {
      usable.push(rule);
    }
  }
  return usable;
}

function makeRule(pattern: string, servers: string[]): ProxyNameserverRule | null {
  const name: string = pattern.trim().toLowerCase();
  const usable: string[] = [];
  for (let i = 0; i < servers.length; i++) {
    const rawServer: string = servers[i].trim();
    // 去掉 Clash/mihomo DoH 扩展参数片段（如 #h3=true），避免拼入请求 URL 破坏查询。
    const hashIdx: number = rawServer.indexOf('#');
    const server: string = (hashIdx >= 0 ? rawServer.substring(0, hashIdx) : rawServer).trim();
    if (server.startsWith('https://') && usable.indexOf(server) < 0) {
      usable.push(server);
    }
  }
  if (name.length === 0 || usable.length === 0) {
    return null;
  }
  return { pattern: name, servers: usable };
}

function findKeySeparator(text: string): number {
  let quote: string = '';
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (quote.length > 0) {
      if (ch === quote) {
        if (quote === "'" && i + 1 < text.length && text.charAt(i + 1) === "'") {
          i++;
          continue;
        }
        if (quote === '"' && i > 0 && text.charAt(i - 1) === '\\') {
          continue;
        }
        quote = '';
      }
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
    } else if (ch === ':') {
      return i;
    }
  }
  return -1;
}

function stripTrailingComment(value: string): string {
  const trimmed: string = value.trim();
  if (trimmed.length === 0) {
    return '';
  }
  const first: string = trimmed.charAt(0);
  if (first === "'" || first === '"') {
    for (let i: number = 1; i < trimmed.length; i++) {
      const ch: string = trimmed.charAt(i);
      if (ch === first) {
        if (first === "'" && i + 1 < trimmed.length && trimmed.charAt(i + 1) === "'") {
          i++;
          continue;
        }
        if (first === '"' && trimmed.charAt(i - 1) === '\\') {
          continue;
        }
        return trimmed.substring(0, i + 1);
      }
    }
    return trimmed;
  }
  const commentAt: number = trimmed.search(/\s+#/);
  return commentAt >= 0 ? trimmed.substring(0, commentAt).trim() : trimmed;
}

function parseInlineList(text: string): string[] {
  const inner: string = text.trim().replace(/^\[/, '').replace(/\]$/, '');
  const items: string[] = [];
  const parts: string[] = inner.split(',');
  for (let i = 0; i < parts.length; i++) {
    const item: string = unquoteScalar(parts[i]);
    if (item.length > 0) {
      items.push(item);
    }
  }
  return items;
}

function unquoteScalar(text: string): string {
  const value: string = text.trim();
  if (value.length >= 2 && ((value.startsWith("'") && value.endsWith("'")) || (value.startsWith('"') && value.endsWith('"')))) {
    return value.substring(1, value.length - 1);
  }
  return value;
}

function quoteScalar(value: string): string {
  const safe: string = value.replace(/[\r\n\u0000]+/g, '');
  return `'${safe.replace(/'/g, "''")}'`;
}

function indentOf(line: string): number {
  const match = /^\s*/.exec(line);
  return match === null ? 0 : match[0].length;
}
