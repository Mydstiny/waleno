import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody } from './ets-source.mjs';

const source = readFileSync(new URL('../../entry/src/main/ets/utils/BreakpointUtil.ets', import.meta.url), 'utf8');
const executable = stripTypeScriptTypes(source.replace(/^import .*;\n/gm, '').replace('export class ', 'class '))
  + '\nBreakpointUtil;';

function layoutRuntime(deviceType = 'tablet') {
  const values = new Map();
  const displays = new Map([[0, { densityPixels: 3 }], [1, { densityPixels: 1.5 }]]);
  const layout = runInNewContext(executable, {
    deviceInfo: { deviceType },
    display: { getDisplayByIdSync: (id) => displays.get(id) },
    hilog: { info() {}, error() {} },
    AppStorage: { setOrCreate: (key, value) => values.set(key, value) },
  });
  return { layout, values, displays };
}

function fakeWindow({ width = 1320, density = 3, displayId = 0 } = {}) {
  const state = { width, density, displayId, contextAvailable: true };
  const listeners = new Map();
  return {
    state,
    listeners,
    getWindowProperties: () => ({ windowRect: { width: state.width }, displayId: state.displayId }),
    getUIContext: () => {
      if (!state.contextAvailable) throw new Error('content not ready');
      return { px2vp: (value) => value / state.density };
    },
    on: (event, callback) => {
      const callbacks = listeners.get(event) ?? new Set();
      callbacks.add(callback);
      listeners.set(event, callbacks);
    },
    off: (event, callback) => listeners.get(event)?.delete(callback),
    emit: (event, value) => {
      for (const callback of listeners.get(event) ?? []) callback(value);
    },
  };
}

test('phone layout stays isolated at normal, oversized and rotated window widths', () => {
  const { layout, values } = layoutRuntime('phone');
  const win = fakeWindow();
  layout.init(win);
  assert.equal(layout.getWidth(), 440);
  assert.equal(values.get('currentBreakpoint'), 'sm');
  win.state.density = 1.5;
  layout.refresh(win);
  assert.equal(layout.getWidth(), 880);
  assert.equal(values.get('currentBreakpoint'), 'sm');
  win.state.width = 2232;
  win.emit('windowSizeChange', { width: 2232 });
  assert.equal(layout.getWidth(), 1488);
  assert.equal(values.get('currentBreakpoint'), 'sm');
  assert.equal(values.get('isDesktopDevice'), false);
});

test('tablet density changes recalculate breakpoints without a pixel-size event', () => {
  const { layout, values } = layoutRuntime();
  const win = fakeWindow();
  layout.init(win);
  assert.equal(values.get('currentBreakpoint'), 'sm');
  win.state.density = 1.5;
  layout.refresh(win);
  assert.equal(values.get('currentBreakpoint'), 'lg');
  assert.equal(layout.pxToVp(win, 72), 48);
  win.state.density = 2;
  layout.refresh(win);
  assert.equal(values.get('currentBreakpoint'), 'md');
  assert.equal(layout.pxToVp(win, 72), 36);
});

test('fallback conversion follows the window display instead of the default display', () => {
  const { layout, values } = layoutRuntime('2in1');
  const win = fakeWindow();
  win.state.contextAvailable = false;
  layout.init(win);
  assert.equal(layout.getWidth(), 440);
  win.state.displayId = 1;
  win.emit('displayIdChange', 1);
  assert.equal(layout.getWidth(), 880);
  assert.equal(values.get('currentBreakpoint'), 'lg');
  assert.equal(values.get('isDesktopDevice'), true);
});

test('unknown or invalid density does not replace the last valid layout with guessed dimensions', () => {
  const { layout, values, displays } = layoutRuntime();
  const win = fakeWindow();
  layout.init(win);
  win.state.density = 0;
  displays.get(0).densityPixels = Number.NaN;
  layout.refresh(win);
  assert.equal(layout.getWidth(), 440);
  assert.equal(values.get('currentBreakpoint'), 'sm');
  assert.equal(layout.pxToVp(win, 0), 0);
  assert.equal(layout.pxToVp(win, Number.NaN), 0);
});

test('reinitialization and teardown release only owned window listeners', () => {
  const { layout } = layoutRuntime();
  const first = fakeWindow();
  const second = fakeWindow({ width: 2400, density: 2 });
  const unrelated = () => {};
  first.on('windowSizeChange', unrelated);
  layout.init(first);
  layout.init(second);
  assert.equal(first.listeners.get('windowSizeChange').size, 1);
  assert.ok(first.listeners.get('windowSizeChange').has(unrelated));
  assert.equal(first.listeners.get('displayIdChange').size, 0);
  assert.equal(layout.getWidth(), 1200);
  first.emit('windowSizeChange', { width: 600 });
  assert.equal(layout.getWidth(), 1200);
  layout.dispose();
  assert.equal(second.listeners.get('windowSizeChange').size, 0);
  assert.equal(second.listeners.get('displayIdChange').size, 0);
});

test('tablet breakpoint thresholds are evaluated in vp', () => {
  const { layout } = layoutRuntime();
  for (const [width, expected] of [[599, 'sm'], [600, 'md'], [839, 'md'], [840, 'lg'], [1439, 'lg'], [1440, 'xl']]) {
    assert.equal(layout.calcDeviceBreakpoint(width, 'tablet'), expected);
    assert.equal(layout.calcDeviceBreakpoint(width, ' PHONE '), 'sm');
  }
});

test('layout consumers refresh on cross-display and size events even when the breakpoint is unchanged', () => {
  const { layout } = layoutRuntime('phone');
  const win = fakeWindow();
  const insets = [];
  layout.init(win, () => insets.push(layout.pxToVp(win, 72)));
  win.state.density = 1.5;
  win.state.displayId = 1;
  win.emit('displayIdChange', 1);
  win.state.density = 2;
  win.emit('windowSizeChange', { width: 1320 });
  assert.deepEqual(insets, [24, 48, 36]);
  assert.equal(layout.getBreakpoint(), 'sm');
  layout.dispose();
  win.emit('displayIdChange', 0);
  assert.equal(insets.length, 3);
});

test('safe areas retain valid insets while density is unavailable and accept a real zero', () => {
  const abilitySource = readFileSync(new URL('../../entry/src/main/ets/entryability/EntryAbility.ets', import.meta.url), 'utf8');
  const method = methodBody(abilitySource, '  private storeSafeAreaHeight(');
  assert.ok(method.length > 0);
  let density = 3;
  const values = new Map();
  const SafeAreaWriter = runInNewContext(stripTypeScriptTypes(`class SafeAreaWriter {\n${method}\n}\nSafeAreaWriter;`), {
    BreakpointUtil: { pxToVp: (_win, pixels) => density > 0 ? pixels / density : 0 },
    AppStorage: { setOrCreate: (key, value) => values.set(key, value) },
  });
  const writer = new SafeAreaWriter();
  writer.storeSafeAreaHeight({}, 'topRectHeight', 72);
  assert.equal(values.get('topRectHeight'), 24);
  density = 0;
  writer.storeSafeAreaHeight({}, 'topRectHeight', 72);
  writer.storeSafeAreaHeight({}, 'topRectHeight', Number.NaN);
  assert.equal(values.get('topRectHeight'), 24);
  writer.storeSafeAreaHeight({}, 'topRectHeight', 0);
  assert.equal(values.get('topRectHeight'), 0);
});
