import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const policySource = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyDnsPolicy.ets', import.meta.url),
  'utf8',
);
const builderSource = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeConfigBuilder.ets', import.meta.url),
  'utf8',
);
const dnsCacheSource = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyDnsCache.ets', import.meta.url),
  'utf8',
);
const runtimeSource = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyRuntimeService.ets', import.meta.url),
  'utf8',
);
const subscriptionSource = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url),
  'utf8',
);

/** 纯函数模块没有 import：去掉 export 后直接在新上下文里执行，和 proxy-scope 测试的做法一致。 */
function loadPolicy() {
  const code = policySource.replace(/\bexport\s+/g, '')
    + '\n({ isFakeIpAddress, parseNameserverPolicy, nameserverPolicyLine, mergeNameserverRules, matchNameserverRule, buildDnsQueryMessage, base64UrlEncode, parseDnsAnswerAddresses });';
  return runInNewContext(stripTypeScriptTypes(code), {});
}

/** 运行配置构建器依赖 ProxyDnsPolicy：去掉它的 import，把两个模块拼在一起执行。 */
function loadBuilder() {
  const builderBody = builderSource
    .replace(/^import .*ProxyDnsPolicy';\n/m, '')
    .replace(/\bexport\s+/g, '');
  const policyBody = policySource.replace(/\bexport\s+/g, '');
  const code = `${policyBody}\n${builderBody}\n({ buildRuntimeConfig });`;
  return runInNewContext(stripTypeScriptTypes(code), {});
}

/** 沙箱上下文里创建的数组与对象原型不同，比较前转换成本地普通值。 */
function plain(value) {
  return JSON.parse(JSON.stringify(value));
}

const RAW_FLOW_POLICY = [
  'dns:',
  '  enable: true',
  "  nameserver-policy: { +.ctcxianyu.com: ['https://38.76.213.238:8080/dns-query', 'https://149.104.6.147:8080/dns-query'], +.example.org: ['https://dns.example.net/dns-query', 'tls://223.5.5.5'] }",
  '  fallback: []',
].join('\n');

const RAW_BLOCK_POLICY = [
  'dns:',
  '  nameserver-policy:',
  '    +.ctcxianyu.com:',
  "      - 'https://38.76.213.238:8080/dns-query'",
  '      - https://149.104.6.147:8080/dns-query',
  '    +.example.org: [https://dns.example.net/dns-query]',
  '  fallback: []',
].join('\n');

test('nameserver-policy 的 flow 与 block 两种写法都能解析，并丢弃非 https 地址', () => {
  const { parseNameserverPolicy } = loadPolicy();
  const flow = parseNameserverPolicy(RAW_FLOW_POLICY);
  assert.deepEqual(plain(flow), [
    {
      pattern: '+.ctcxianyu.com',
      servers: ['https://38.76.213.238:8080/dns-query', 'https://149.104.6.147:8080/dns-query'],
    },
    { pattern: '+.example.org', servers: ['https://dns.example.net/dns-query'] },
  ]);
  const block = parseNameserverPolicy(RAW_BLOCK_POLICY);
  assert.deepEqual(plain(block), [
    {
      pattern: '+.ctcxianyu.com',
      servers: ['https://38.76.213.238:8080/dns-query', 'https://149.104.6.147:8080/dns-query'],
    },
    { pattern: '+.example.org', servers: ['https://dns.example.net/dns-query'] },
  ]);
});

test('没有 nameserver-policy 的订阅解析为空，生成行也为空串', () => {
  const { parseNameserverPolicy, nameserverPolicyLine } = loadPolicy();
  const rules = parseNameserverPolicy('proxies:\n  - { name: a, type: vless, server: a.example.com }\n');
  assert.deepEqual(plain(rules), []);
  assert.equal(nameserverPolicyLine(rules), '');
});

test('生成的 nameserver-policy 行可以被再次解析（往返一致）', () => {
  const { parseNameserverPolicy, nameserverPolicyLine } = loadPolicy();
  const rules = parseNameserverPolicy(RAW_FLOW_POLICY);
  const line = nameserverPolicyLine(rules);
  assert.match(line, /^ {2}nameserver-policy: \{ '\+\.ctcxianyu\.com': \[/);
  assert.deepEqual(plain(parseNameserverPolicy(line)), plain(rules));
});

test('多个订阅的策略按模式合并，服务器取并集', () => {
  const { mergeNameserverRules } = loadPolicy();
  const merged = mergeNameserverRules([
    [{ pattern: '+.a.test', servers: ['https://one.test/dns-query'] }],
    [
      { pattern: '+.a.test', servers: ['https://one.test/dns-query', 'https://two.test/dns-query'] },
      { pattern: '+.b.test', servers: ['https://three.test/dns-query'] },
    ],
  ]);
  assert.deepEqual(plain(merged), [
    { pattern: '+.a.test', servers: ['https://one.test/dns-query', 'https://two.test/dns-query'] },
    { pattern: '+.b.test', servers: ['https://three.test/dns-query'] },
  ]);
});

test('域名匹配：+. 覆盖自身与子域，*. 只匹配单层，精确域名优先', () => {
  const { matchNameserverRule } = loadPolicy();
  const rules = [
    { pattern: '+.ctcxianyu.com', servers: ['https://wild.test/dns-query'] },
    { pattern: '*.edge.ctcxianyu.com', servers: ['https://star.test/dns-query'] },
    { pattern: 'hk08.ctcxianyu.com', servers: ['https://exact.test/dns-query'] },
  ];
  assert.equal(matchNameserverRule('hk03.ctcxianyu.com', rules).pattern, '+.ctcxianyu.com');
  assert.equal(matchNameserverRule('ctcxianyu.com', rules).pattern, '+.ctcxianyu.com');
  assert.equal(matchNameserverRule('HK08.ctcxianyu.com.', rules).pattern, 'hk08.ctcxianyu.com');
  assert.equal(matchNameserverRule('a.edge.ctcxianyu.com', rules).pattern, '*.edge.ctcxianyu.com');
  assert.equal(matchNameserverRule('x.a.edge.ctcxianyu.com', rules).pattern, '+.ctcxianyu.com');
  assert.equal(matchNameserverRule('example.com', rules), null);
  assert.equal(matchNameserverRule('evilctcxianyu.com', rules), null);
});

test('198.18.0.0/15 假 IP 被识别，真实地址不被误判', () => {
  const { isFakeIpAddress } = loadPolicy();
  assert.equal(isFakeIpAddress('198.18.0.10'), true);
  assert.equal(isFakeIpAddress('198.19.200.1'), true);
  assert.equal(isFakeIpAddress('198.20.0.1'), false);
  assert.equal(isFakeIpAddress('198.17.255.1'), false);
  assert.equal(isFakeIpAddress('209.248.40.60'), false);
  assert.equal(isFakeIpAddress('not-an-ip'), false);
});

test('DNS 查询报文结构正确：RD 置位、单个问题、A/IN 类型', () => {
  const { buildDnsQueryMessage } = loadPolicy();
  const message = buildDnsQueryMessage('hk08.ctcxianyu.com');
  // 头部 12 字节 + 标签 (1+4)+(1+9)+(1+3) + 根 0 + 类型/类 4 字节
  assert.equal(message.length, 12 + 5 + 10 + 4 + 1 + 4);
  assert.equal(message[2], 0x01);
  assert.equal(message[3], 0x00);
  assert.equal(message[4] << 8 | message[5], 1);
  assert.equal(message[12], 4);
  assert.equal(String.fromCharCode(...message.slice(13, 17)), 'hk08');
  const tail = message.length - 4;
  assert.equal(message[tail + 1], 1);
  assert.equal(message[tail + 3], 1);
  assert.equal(buildDnsQueryMessage('bad..name').length, 0);
});

test('base64url 编码无填充且使用 URL 安全字符', () => {
  const { base64UrlEncode } = loadPolicy();
  assert.equal(base64UrlEncode(new Uint8Array([0xfb, 0xff])), '-_8');
  assert.equal(base64UrlEncode(new Uint8Array([0x00])), 'AA');
  assert.equal(base64UrlEncode(new Uint8Array([0x00, 0x00, 0x00])), 'AAAA');
});

test('解析 DoH 应答：取出 A 记录，跳过假 IP，NXDOMAIN 返回空地址', () => {
  const { parseDnsAnswerAddresses, buildDnsQueryMessage } = loadPolicy();
  const question = buildDnsQueryMessage('hktest.ctcxianyu.com').slice(12);
  const answerRecord = (ip) => [
    0xc0, 0x0c, // 指向问题段名称的压缩指针
    0x00, 0x01, // A
    0x00, 0x01, // IN
    0x00, 0x00, 0x01, 0x2c, // TTL
    0x00, 0x04, // rdlength
    ...ip.split('.').map((part) => Number(part)),
  ];
  const header = (flags, answers) => [0x00, 0x00, flags >> 8, flags & 0xff, 0x00, 0x01, 0x00, answers, 0x00, 0x00, 0x00, 0x00];
  const ok = Uint8Array.from([
    ...header(0x8180, 2),
    ...question,
    ...answerRecord('152.175.8.43'),
    ...answerRecord('198.18.0.10'),
  ]);
  const okAnswer = parseDnsAnswerAddresses(ok);
  assert.equal(okAnswer.rcode, 0);
  assert.deepEqual(plain(okAnswer.addresses), ['152.175.8.43']);

  const nx = Uint8Array.from([...header(0x8183, 0), ...question]);
  const nxAnswer = parseDnsAnswerAddresses(nx);
  assert.equal(nxAnswer.rcode, 3);
  assert.deepEqual(plain(nxAnswer.addresses), []);

  assert.deepEqual(plain(parseDnsAnswerAddresses(new Uint8Array(4)).addresses), []);
});

test('运行配置不含 nameserver-policy：内核只接受单地址策略，列表写法会 INVALID_CONFIG', () => {
  const { buildRuntimeConfig } = loadBuilder();
  const raw = [
    'dns:',
    '  enable: true',
    "  nameserver-policy: { +.ctcxianyu.com: ['https://38.76.213.238:8080/dns-query'] }",
    'proxies:',
    "  - { name: 'wpe_a_0', type: vless, server: hk08.ctcxianyu.com, port: 10012, uuid: x, tls: true }",
  ].join('\n');
  const text = buildRuntimeConfig(raw, 'wpe_a_0', '127.0.0.1', 7897);
  assert.equal(text.includes('nameserver-policy'), false);
  assert.equal(text.split('\n').filter((line) => line === 'dns:').length, 1);
  assert.match(text, /^  - name: 'WallpaperEngineSelected'$/m);
  assert.match(text, /^  - MATCH,WallpaperEngineSelected$/m);
});

test('没有域名策略时运行配置不生成 nameserver-policy 行', () => {
  const { buildRuntimeConfig } = loadBuilder();
  const text = buildRuntimeConfig('proxies:\n  - { name: a, type: vless, server: a.example.com, port: 1 }\n', 'a', '127.0.0.1', 7897);
  assert.equal(text.includes('nameserver-policy'), false);
});

test('DNS 缓存使用新键、忽略并不写入假 IP', () => {
  assert.match(dnsCacheSource, /const KEY_ENTRIES = 'entries_v2';/);
  assert.match(dnsCacheSource, /import \{ isFakeIpAddress \} from '\.\/ProxyDnsPolicy';/);
  assert.match(dnsCacheSource, /if \(entry\.ip\.length > 0 && isFakeIpAddress\(entry\.ip\)\) \{/);
  assert.match(dnsCacheSource, /if \(ip\.length > 0 && isFakeIpAddress\(ip\)\) \{/);
});

test('域名解析优先走订阅策略，策略未命中才用系统 DNS，并拒绝假 IP', () => {
  const policyIndex = runtimeSource.indexOf('matchNameserverRule(host, this.nameserverRules)');
  const systemIndex = runtimeSource.indexOf('connection.getAddressesByName(host)', policyIndex);
  assert.ok(policyIndex > 0, '域名解析应先匹配订阅策略');
  assert.ok(systemIndex > policyIndex, '系统 DNS 必须排在策略解析之后');
  assert.match(runtimeSource, /stats\.policyResolved\+\+;/);
  assert.match(runtimeSource, /stats\.policyFailed\+\+;/);
  assert.match(runtimeSource, /if \(isFakeIpAddress\(address\)\) \{/);
  assert.match(runtimeSource, /this\.nameserverRules = this\.readDnsPolicyRules\(configPath\);/);
  assert.match(runtimeSource, /const DOH_TIMEOUT_MS = 2500;/);
});

test('域名策略从 dns-policy.yaml 读取，且只在应用预解析中使用，不进入内核配置', () => {
  assert.match(runtimeSource, /configPath\.replace\(\/config\\\.yaml\$\/, 'dns-policy\.yaml'\)/);
  const preStart = runtimeSource.indexOf('private async preResolveRuntimeServerDomains(');
  const preEnd = runtimeSource.indexOf('private readDnsPolicyRules(');
  assert.ok(preStart > 0 && preEnd > preStart, '预解析函数应存在');
  const preBody = runtimeSource.slice(preStart, preEnd);
  assert.match(preBody, /proxyDnsCache\.useScope\(nameserverPolicyLine\(this\.nameserverRules\)\);/);
  assert.match(preBody, /this\.writeRuntimeText\(resolvedPath, result\.text\);/);
  assert.equal(runtimeSource.includes('parseNameserverPolicy(runtimeText)'), false);
});

test('DoH 请求直连 IP 字面量、不经过本应用代理，并使用 dns-message 应答', () => {
  const start = runtimeSource.indexOf('private async requestDohAddress(');
  const end = runtimeSource.indexOf('private async resolveHostWithHttpDns(');
  assert.ok(start > 0 && end > start, 'DoH 请求函数应存在');
  const body = runtimeSource.slice(start, end);
  assert.match(body, /usingProxy: false/);
  assert.match(body, /expectDataType: http\.HttpDataType\.ARRAY_BUFFER/);
  assert.match(body, /'Accept': 'application\/dns-message'/);
  assert.match(body, /\?dns=\$\{base64UrlEncode\(query\)\}/);
});

test('订阅保存时附带域名策略；重建时合并各订阅策略写入 dns-policy.yaml，内核配置不含策略', () => {
  assert.match(subscriptionSource, /this\.withDnsPolicy\(runtimeYaml, content\)/);
  assert.match(subscriptionSource, /private withDnsPolicy\(runtimeYaml: string, rawContent: string\): string/);
  assert.match(subscriptionSource, /const DNS_POLICY_FILE_NAME = 'dns-policy\.yaml';/);
  assert.match(
    subscriptionSource,
    /this\.saveDnsPolicyFile\(mergeNameserverRules\(yamlParts\.map\(\(part: string\): ProxyNameserverRule\[\] => parseNameserverPolicy\(part\)\)\)\);/,
  );
  assert.match(subscriptionSource, /private saveDnsPolicyFile\(rules: ProxyNameserverRule\[\]\): void \{/);
  // 合并进 proxies 的文本不再携带 dns 段，避免策略重新进入 config.yaml。
  const combineStart = subscriptionSource.indexOf('private combineProxyYaml(');
  const combineEnd = subscriptionSource.indexOf('/**', combineStart);
  assert.ok(combineStart > 0 && combineEnd > combineStart, 'combineProxyYaml 应存在');
  assert.equal(subscriptionSource.slice(combineStart, combineEnd).includes("lines.push('dns:')"), false);
});

test('DNS 缓存按域名策略分区，策略变化后旧结果不复用', () => {
  assert.match(dnsCacheSource, /const KEY_SCOPE = 'scope';/);
  assert.match(dnsCacheSource, /useScope\(scope: string\): void \{/);
  assert.match(dnsCacheSource, /const storedScope: string = store\.getSync\(KEY_SCOPE, ''\) as string;/);
  assert.match(dnsCacheSource, /storedScope === this\.scope \? store\.getSync\(KEY_ENTRIES, ''\)/);
  assert.match(dnsCacheSource, /store\.putSync\(KEY_SCOPE, this\.scope\);/);
});
