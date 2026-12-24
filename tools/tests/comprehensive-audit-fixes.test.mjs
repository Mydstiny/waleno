import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import { pngChunk, signature } from './apng-fixtures.mjs';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const etsRoot = fileURLToPath(new URL('../../entry/src/main/ets/', import.meta.url));

function runStripped(source, footer, globals = {}) {
  const code = source
    .replace(/^import\s+[\s\S]*?;\s*$/gm, '')
    .replace(/\bexport\s+/g, '');
  return runInNewContext(stripTypeScriptTypes(`${code}\n${footer}`), globals);
}

test('Theme paletteFor caches palettes, guards bad hex, and keeps light text2 darker than text3', () => {
  const themeSrc = readEtsSource(new URL('../../entry/src/main/ets/common/Theme.ets', import.meta.url));
  const theme = runStripped(
    themeSrc,
    '({ hexToRgba, colorLuminance, paletteFor, buildLight, buildDark });',
    {
      AppStorage: { get: () => undefined, setOrCreate: () => {} },
      ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1, COLOR_MODE_NOT_SET: -1 } },
      preferences: {},
      getContext: () => ({}),
    },
  );
  assert.equal(theme.hexToRgba('not-a-hex', 0.5), 'rgba(0,125,255,0.5)');
  assert.ok(Number.isFinite(theme.colorLuminance('bad')));
  const p1 = theme.paletteFor('light', '#007DFF', '#FFFFFF');
  const p2 = theme.paletteFor('light', '#007dff', '#FFFFFF');
  assert.equal(p1, p2);
  const dark = theme.paletteFor('dark', '#007DFF', '#1A1A2E');
  assert.notEqual(p1, dark);
  assert.equal(p1.text2, 'rgba(0,0,0,0.68)');
  assert.equal(p1.text3, 'rgba(0,0,0,0.56)');
});

test('AppI18n has zero duplicate keys, reaches comma rules, and avoids placeholder collision', async () => {
  const { EN_ENTRIES } = await loadEtsModule(`${etsRoot}common/AppI18nEntries.ets`);
  const { EN_PATTERNS } = await loadEtsModule(`${etsRoot}common/AppI18nPatterns.ets`);
  const i18nSrc = readEtsSource(new URL('../../entry/src/main/ets/common/AppI18n.ets', import.meta.url));
  const i18n = runStripped(i18nSrc, '({ translateAppText });', {
    EN_ENTRIES,
    EN_PATTERNS,
    hilog: { error: () => {} },
  });

  // 词条不能有重复键，避免已开启/已关闭等大小写被后项覆盖。
  const seen = new Set();
  for (const [k] of EN_ENTRIES) {
    assert.equal(seen.has(k), false, `Duplicate EN_ENTRIES key: ${k}`);
    seen.add(k);
  }
  assert.equal(i18n.translateAppText('已开启', 'en'), 'On');
  assert.equal(i18n.translateAppText('已关闭', 'en'), 'Off');

  // 所有模板正则必须可编译且不含真实换行，通用全角逗号兜底须排在末尾。
  for (const [pat] of EN_PATTERNS) {
    assert.equal(pat.includes('\n'), false, `Raw newline in pattern: ${pat}`);
    assert.doesNotThrow(() => new RegExp(pat));
  }
  assert.equal(EN_PATTERNS[EN_PATTERNS.length - 1][0], '^(.*?)，(.*?)$');

  // 原先被第 0 条全角逗号规则吞掉的具体模板现在都能命中。
  assert.equal(
    i18n.translateAppText('测速完成：正常 10，异常 2', 'en'),
    'Test complete: 10 normal, 2 abnormal',
  );
  assert.equal(
    i18n.translateAppText('已解析 12 个节点，订阅链接已安全保存', 'en'),
    'Parsed 12 node(s). The subscription link was saved securely.',
  );
  assert.equal(
    i18n.translateAppText('色相 120 度，滑动调整', 'en'),
    'Hue 120°. Drag to adjust.',
  );
  assert.equal(
    i18n.translateAppText('10 个节点 · 已测 8 · 异常 2 · 最佳 45ms · 平均 90ms', 'en'),
    '10 nodes · 8 measured · 2 abnormal · best 45 ms · average 90 ms',
  );
  assert.equal(
    i18n.translateAppText('订阅源：sub.example.com***abcd', 'en'),
    'Source: sub.example.com***abcd',
  );
  assert.equal(
    i18n.translateAppText('Workshop 壁纸 12345 · 预览', 'en'),
    'Workshop wallpaper 12345 · Preview',
  );
  // 变量内包含 {1} 时不得在后续占位符替换中被二次篡改。
  assert.equal(
    i18n.translateAppText('来源：test {1} · 本地', 'en'),
    'Source: test {1} · Local',
  );
});

test('Proxy DNS policy handles scalar values and fragments; subscription service preserves nested YAML lists and cleans resolved config', () => {
  const policySrc = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxyDnsPolicy.ets', import.meta.url));
  const dns = runStripped(policySrc, '({ parseNameserverPolicy });');
  const yaml = [
    '\uFEFFdns:',
    '  nameserver-policy:',
    "    '+.example.com': 'https://doh.example.com/dns-query#DIRECT'",
    "    '*.test.org': ['https://dns.test.org/dns-query?ct=1#h3=true']",
  ].join('\n');
  const rules = dns.parseNameserverPolicy(yaml);
  assert.equal(rules.length, 2);
  assert.equal(rules[0].servers[0], 'https://doh.example.com/dns-query');
  assert.equal(rules[1].servers[0], 'https://dns.test.org/dns-query?ct=1');

  const subSrc = readEtsSource(new URL('../../entry/src/main/ets/services/proxy/ProxySubscriptionService.ets', import.meta.url));
  assert.match(subSrc, /entryIndent/);
  assert.match(subSrc, /RESOLVED_CONFIG_FILE_NAME = 'config\.resolved\.yaml'/);
  assert.match(subSrc, /deleteRuntimeConfig[\s\S]*RESOLVED_CONFIG_FILE_NAME/);
  assert.match(subSrc, /hysteria2:\/\//);
  assert.match(subSrc, /anytls:\/\//);
});

test('SceneParser handles null/malformed fields and enforces recursion depth cap', () => {
  const parserSrc = readFileSync(new URL('../../entry/src/main/ets/scene/SceneParser.ets', import.meta.url), 'utf8');
  const parser = runStripped(parserSrc, '({ parseScene });', {
    CoordinateSpace: { SCENE: 'scene', COPY: 'copy', PASS: 'pass' },
    BlendMode: { NORMAL: 'normal', ADDITIVE: 'additive', MULTIPLY: 'multiply', SCREEN: 'screen', OVERLAY: 'overlay' },
    hilog: { info: () => {}, warn: () => {}, error: () => {} },
  });
  const malformed = JSON.stringify({
    width: 'bad',
    height: null,
    objects: [
      null,
      'not-an-object',
      {
        id: 1,
        name: 'broken',
        type: 'image',
        transform: null,
        color: null,
        scale: 'NaN',
        alpha: null,
      },
    ],
  });
  const parsed = parser.parseScene(malformed);
  assert.ok(parsed !== null);
  assert.equal(parsed.objects.length, 1);
  assert.equal(parsed.objects[0].transform.alpha, 1);

  // 构造深层嵌套 children（深度 60），应受最大深度保护而不栈溢出。
  let node = { id: 60, name: 'leaf', type: 'image', children: [] };
  for (let i = 59; i >= 1; i--) {
    node = { id: i, name: `n${i}`, type: 'image', children: [node] };
  }
  const deepParsed = parser.parseScene(JSON.stringify({ objects: [node] }));
  assert.ok(deepParsed !== null);
  let depth = 0;
  let cur = deepParsed.objects[0];
  while (cur && cur.children && cur.children.length > 0) {
    depth++;
    cur = cur.children[0];
  }
  assert.ok(depth <= 33);
});

test('ApngDecoder exits early on static PNGs with trailing bytes; AnimatedWebp sets VP8X alpha and ANMF flags', async () => {
  const apng = await loadEtsModule(`${etsRoot}model/ApngDecoder.ets`);
  const pngEnc = await loadEtsModule(`${etsRoot}model/AnimatedPng.ets`);
  const webp = await loadEtsModule(`${etsRoot}model/AnimatedWebp.ets`);

  // 标准静态 PNG 在 IEND 后带尾部字节时，parseApng 遇到无 acTL 的 IDAT 应立即返回 null。
  const ihdrData = Buffer.alloc(13);
  ihdrData.writeUInt32BE(1, 0);
  ihdrData.writeUInt32BE(1, 4);
  ihdrData[8] = 8;
  ihdrData[9] = 6;
  const staticPng = Buffer.concat([
    signature,
    pngChunk('IHDR', ihdrData),
    pngChunk('IDAT', Buffer.from([0x78, 0x9c, 0x63, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01])),
    pngChunk('IEND', Buffer.alloc(0)),
    Buffer.alloc(12, 0x55),
  ]);
  assert.equal(apng.parseApng(new Uint8Array(staticPng)), null);

  // AnimatedWebp: 带 ALPH 块时 VP8X 应包含 alpha 标志 (0x12) 且 ANMF flags 为 0x02。
  const makeWebpWithAlph = () => {
    const alphPayload = new Uint8Array([0, 1, 2, 3]);
    const vp8Payload = new Uint8Array([0x30, 0x01, 0x00, 0x9d, 0x01, 0x2a, 0x02, 0x00, 0x02, 0x00]);
    const bodyLen = 4 + (8 + alphPayload.length) + (8 + vp8Payload.length);
    const out = new Uint8Array(8 + bodyLen);
    const dv = new DataView(out.buffer);
    out.set([0x52, 0x49, 0x46, 0x46], 0); // RIFF
    dv.setUint32(4, bodyLen, true);
    out.set([0x57, 0x45, 0x42, 0x50], 8); // WEBP
    out.set([0x41, 0x4C, 0x50, 0x48], 12); // ALPH
    dv.setUint32(16, alphPayload.length, true);
    out.set(alphPayload, 20);
    const vp8Off = 20 + alphPayload.length;
    out.set([0x56, 0x50, 0x38, 0x20], vp8Off); // 'VP8 '
    dv.setUint32(vp8Off + 4, vp8Payload.length, true);
    out.set(vp8Payload, vp8Off + 8);
    return out;
  };
  const frameChunk = webp.extractWebpImageChunks(makeWebpWithAlph().buffer);
  assert.ok(frameChunk !== null);
  const animatedBuf = webp.animatedWebpBytes([frameChunk, frameChunk], 2, 2, 10, 0);
  assert.ok(animatedBuf !== null);
  const animated = new Uint8Array(animatedBuf);
  assert.equal(animated[20] & 0x12, 0x12);
  const anmfIndex = animated.findIndex((_, i) =>
    animated[i] === 0x41 && animated[i + 1] === 0x4E && animated[i + 2] === 0x4D && animated[i + 3] === 0x46);
  assert.ok(anmfIndex > 20);
  assert.equal(animated[anmfIndex + 8 + 15], 0x02);
  assert.ok(typeof pngEnc.buildAnimatedPng === 'function');
});

test('Critical architectural invariants stay intact across Index, Web/Scene sandbox, and Motion pages', () => {
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url));
  assert.match(index, /steamLogoutConfirmOverlay\(\): void \{\s*Stack\(\)/);
  assert.match(index, /steamAvatarFrameAnimated[\s\S]*?\.javaScriptAccess\(false\)/);

  const webPage = readEtsSource(new URL('../../entry/src/main/ets/pages/SandboxWebPage.ets', import.meta.url));
  assert.match(webPage, /getAppContext\(\)\.filesDir/);

  const scenePage = readEtsSource(new URL('../../entry/src/main/ets/pages/SceneRendererPage.ets', import.meta.url));
  assert.match(scenePage, /getAppContext\(\)\.filesDir/);
  assert.match(scenePage, /local_package_/);

  const editorPage = readEtsSource(new URL('../../entry/src/main/ets/pages/MovingPhotoEditorPage.ets', import.meta.url));
  const saveSingleGallery = methodBody(editorPage, 'private async saveSingleFileToGallery(): Promise<void> {');
  assert.match(saveSingleGallery, /finally\s*\{[\s\S]*this\.singleFileSaving = false/);
});
