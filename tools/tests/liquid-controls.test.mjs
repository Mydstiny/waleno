import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { join, relative } from 'node:path';
import { runInNewContext } from 'node:vm';
import test, { mock } from 'node:test';
import { methodBody } from './ets-source.mjs';

const main = fileURLToPath(new URL('../../entry/src/main/', import.meta.url));
const read = path => readFileSync(join(main, path), 'utf8');
const surface = read('ets/components/liquid/GlassSurface.ets');
const segmented = read('ets/components/WpSegmented.ets');
const native = read('cpp/glasscontrol/glass_control.cpp');

/** 去掉 ArkUI 组件，只在 Node 中执行 GlassSurface 的纯逻辑。 */
function loadSurface(motion = { reduced: () => false }, napi = { glassWarm() {} }) {
  // enum 不能只做类型擦除，换成等价对象。
  const source = surface.slice(surface.indexOf('/** 触控热区的最小边长'), surface.indexOf('/** 玻璃画布：只负责显示'))
    .replace(/export enum (\w+) \{([^}]*)\}/g, (_all, name, body) => `const ${name} = {${body.replace(/=/g, ':')}};`)
    .replace(/\bexport\s+/g, '');
  return runInNewContext(stripTypeScriptTypes(source) +
    '\n({ glassColor, glassLaid, glassContrast, GlassAsk, GlassTurn, LiquidSurface, liquidDark });',
  { LiquidMotion: motion, glassnapi: napi, setTimeout: (...a) => setTimeout(...a), clearTimeout: id => clearTimeout(id) });
}

/** 提取 WpSegmented 的方法体，用替身状态执行。 */
function segmentedMethods(names) {
  const bodies = names.map(name => {
    const body = methodBody(segmented, `  private ${name}(`);
    assert.ok(body, name);
    return body.replace('  private ', '  ');
  });
  return runInNewContext(stripTypeScriptTypes(`(class { ${bodies.join('\n')} })`), {
    LiquidMotion: { spring: () => ({}), springOf: () => ({}), reduced: () => true }, TRACK_PADDING: 3, OPTION_GAP: 2,
    REFUSED_MS: 360, Number, Math, setTimeout: (...a) => setTimeout(...a), clearTimeout: id => clearTimeout(id),
  });
}

function segment(overrides = {}) {
  const Methods = segmentedMethods(['choose', 'slideTo', 'dragTo', 'endDrag', 'nearestOption', 'isDisabled', 'itemWidth', 'optionStep']);
  const it = new Methods();
  Object.assign(it, { labels: ['a', 'b', 'c'], selected: 0, goal: 0, shown: 0, trackWidth: 310, dragX: -1, lensX: -1, pressIndex: -1,
    disabledIndex: -1, isEnabled: true, refusedTimer: -1, chosen: [], turn: { wake: () => false, letGo() {} },
    getUIContext: () => ({ animateTo: (_param, change) => change() }),
    slidePlain(index) { this.shown = index; }, onSelect(index) { this.chosen.push(index); } }, overrides);
  return it;
}

test('the ArkTS request has exactly the numbers the native renderer reads', () => {
  const header = read('cpp/glasscontrol/glass_control.h').replace(/\/\*[\s\S]*?\*\//g, '');
  const block = header.slice(header.indexOf('size_t {') + 8, header.indexOf('COUNT\n};'));
  const names = block.split(',').map(name => name.trim()).filter(Boolean);
  const { GlassAsk } = loadSurface({ reduced: () => true });
  const ask = new GlassAsk();
  Object.assign(ask, { value: 7, drag: 3, dark: true, extra: 5, options: 4, gap: 2 });
  const numbers = ask.numbers();
  assert.equal(numbers.length, names.length);
  for (const [name, want] of [['VALUE', 7], ['DRAG', 3], ['DARK', 1], ['REDUCED', 1], ['EXTRA', 5], ['OPTIONS', 4], ['GAP', 2]]) {
    assert.equal(numbers[names.indexOf(name)], want, name);
  }
  assert.ok(numbers.every(Number.isFinite));
});

test('every colour form used by the app is understood', () => {
  const { glassColor, glassLaid } = loadSurface();
  const plain = list => Array.from(list, value => +value.toFixed(2));
  assert.deepEqual(plain(glassColor('#FF0000')), [1, 0, 0, 1]);
  assert.deepEqual(plain(glassColor('#80FF0000')), [1, 0, 0, 0.5]);
  assert.deepEqual(plain(glassColor('rgba(255,255,255,0.16)')), [1, 1, 1, 0.16]);
  assert.deepEqual(plain(glassColor('#fff')), [1, 1, 1, 1]);
  assert.deepEqual(plain(glassColor('unknown')), [0.5, 0.5, 0.5, 1]);
  assert.deepEqual(plain(glassLaid([1, 1, 1, 0.5], [0, 0, 0, 1])), [0.5, 0.5, 0.5, 1]);
});

test('editing panels stay dark whatever the app theme is', () => {
  const { liquidDark, LiquidSurface } = loadSurface();
  assert.equal(liquidDark(LiquidSurface.PANEL, 'light'), true);
  assert.equal(liquidDark(LiquidSurface.APP, 'light'), false);
  assert.equal(liquidDark(LiquidSurface.APP, 'dark'), true);
});

test('glass falls back when it is late and gives up after repeated failures', t => {
  mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => mock.timers.reset());
  const { GlassTurn } = loadSurface();
  const seen = [];
  let late = 0;
  const turn = new GlassTurn((up, there) => seen.push([up, there]), () => { late++; });
  for (let i = 0; i < 6; i++) {
    assert.equal(turn.wake(), true);
    mock.timers.tick(320);
  }
  assert.equal(late, 6);
  assert.deepEqual(seen.at(-1), [false, false]);
  assert.equal(turn.wake(), false);
});

test('glass is unmounted only after the plain control is back', t => {
  mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => mock.timers.reset());
  const { GlassTurn } = loadSurface();
  const seen = [];
  const turn = new GlassTurn((up, there) => seen.push([up, there]), () => assert.fail('late'));
  turn.wake();
  turn.drawn(true);
  turn.letGo();
  mock.timers.tick(1100);
  mock.timers.tick(220);
  assert.deepEqual(seen, [[true, false], [true, true], [true, false], [false, false]]);
});

test('reduced motion never mounts the glass', () => {
  const { GlassTurn } = loadSurface({ reduced: () => true }, { glassWarm: () => assert.fail('warmed') });
  GlassTurn.warm();
  assert.equal(new GlassTurn(() => assert.fail('mounted'), () => {}).wake(), false);
});

test('a refused choice slides back, an accepted one stays', t => {
  mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => mock.timers.reset());
  const refused = segment();
  refused.slideTo(2);
  refused.choose(2);
  assert.equal(refused.shown, 2);
  mock.timers.tick(360);
  assert.equal(refused.shown, 0);
  const accepted = segment({ onSelect(index) { this.selected = index; } });
  accepted.slideTo(1);
  accepted.choose(1);
  mock.timers.tick(360);
  assert.equal(accepted.shown, 1);
});

test('dragging chooses on release only and skips disabled options', () => {
  const it = segment({ disabledIndex: 1 });
  it.dragTo(150);
  assert.notEqual(it.shown, 1);
  it.dragTo(290);
  assert.deepEqual(it.chosen, []);
  it.endDrag(true);
  assert.deepEqual(it.chosen, [2]);
  const cancelled = segment();
  cancelled.dragTo(290);
  cancelled.endDrag(false);
  assert.deepEqual(cancelled.chosen, []);
  assert.equal(cancelled.shown, 0);
  const locked = segment({ isEnabled: false });
  locked.dragTo(290);
  assert.equal(locked.dragX, -1);
  clearTimeout(it.refusedTimer);
});

test('every slider and switch in the app wears the shared look', () => {
  const bare = [];
  const walk = dir => readdirSync(dir, { withFileTypes: true }).forEach(entry => {
    const file = join(dir, entry.name);
    if (entry.isDirectory()) { walk(file); return; }
    if (!file.endsWith('.ets') || file.includes('/components/liquid/')) return;
    const text = readFileSync(file, 'utf8');
    for (const match of text.matchAll(/(?<![A-Za-z])(?:Slider\(\{|Toggle\(\{)/g)) {
      if (!text.slice(match.index, match.index + 500).includes('.contentModifier(liquid')) bare.push(relative(main, file));
    }
  });
  walk(join(main, 'ets'));
  assert.deepEqual(bare, []);
});

test('segments keep a 44vp touch area and speak their state', () => {
  assert.match(segmented, /private touchSlack\(\): number \{ return Math\.max\(0, \(LIQUID_TOUCH_TARGET - this\.itemHeight\) \/ 2\); \}/);
  assert.match(segmented, /height: this\.itemHeight \+ this\.touchSlack\(\) \* 2/);
  assert.match(segmented, /'已选中' : '点击选择'/);
  assert.match(segmented, /\.accessibilityRole\(AccessibilityRoleType\.RADIO\)/);
});

test('the renderer never terminates the shared display and keeps its licence', () => {
  assert.doesNotMatch(native.replace(/\/\/.*$/gm, ''), /eglTerminate/);
  assert.match(read('cpp/glasscontrol/glass_control_shaders.h'), /MIT License[\s\S]*Copyright \(c\) 2026 Bilal Abdullah Gürşen/);
});
