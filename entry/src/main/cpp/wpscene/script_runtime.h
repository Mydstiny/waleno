// 场景脚本的运行时，按公开的 SceneScript 文档自行实现。宿主只交换 JSON：装载时给出图层状态，每帧取回改动。
#pragma once

namespace wps {
constexpr const char* kScriptRuntimeA = R"JS(
(function () {
'use strict';
var G = globalThis, RealDate = Date, state = null, now = 0, step = 0, epoch = 0, changes = [], failed = 0, reasons = [], scripts = [], byName = {}, byId = {};
var timers = [], timerId = 1, pointer = { x: 0, y: 0, sx: 0.5, sy: 0.5, down: false };
var seed = 20240607;
Math.random = function () { seed = (seed + 0x6D2B79F5) | 0; var t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
function stamp() { return Math.floor(epoch + now * 1000); }
function SceneDate() {
  var a = arguments;
  if (!(this instanceof SceneDate)) { return new RealDate(stamp()).toString(); }
  var d = a.length === 0 ? new RealDate(stamp()) : new (Function.prototype.bind.apply(RealDate, [null].concat(Array.prototype.slice.call(a))))();
  Object.setPrototypeOf(d, SceneDate.prototype);
  return d;
}
SceneDate.prototype = Object.create(RealDate.prototype);
SceneDate.prototype.constructor = SceneDate;
SceneDate.now = stamp; SceneDate.parse = RealDate.parse; SceneDate.UTC = RealDate.UTC;
G.Date = SceneDate;

function part(v, k, i) { return typeof v === 'number' ? v : v == null ? 0 : v[k] !== undefined ? Number(v[k]) : Array.isArray(v) ? Number(v[i]) || 0 : 0; }
function vector(keys, alias) {
  function V() {
    if (!(this instanceof V)) { return new (Function.prototype.bind.apply(V, [null].concat(Array.prototype.slice.call(arguments))))(); }
    var a = arguments, first = a[0], self = this;
    if (typeof first === 'string') { first = first.trim().split(/\s+/).map(Number); }
    keys.forEach(function (k, i) {
      if (first !== null && typeof first === 'object') { self[k] = i < 2 || first[k] !== undefined || Array.isArray(first) ? part(first, k, i) : Number(a[i - 1]) || 0; }
      else { self[k] = a.length === 1 ? Number(first) || 0 : Number(a[i]) || 0; }
    });
  }
  var P = V.prototype;
  function make(f) { var r = new V(); keys.forEach(function (k, i) { r[k] = f(k, i); }); return r; }
  function each(name, f) { P[name] = function (o) { var s = this; return make(function (k, i) { return f(s[k], part(o, k, i)); }); }; }
  each('add', function (a, b) { return a + b; });
  each('subtract', function (a, b) { return a - b; });
  each('multiply', function (a, b) { return a * b; });
  each('divide', function (a, b) { return a / b; });
  each('min', Math.min); each('max', Math.max);
  P.dot = function (o) { var s = this; return keys.reduce(function (t, k, i) { return t + s[k] * part(o, k, i); }, 0); };
  P.lengthSqr = function () { return this.dot(this); };
  P.length = function () { return Math.sqrt(this.dot(this)); };
  P.distance = function (o) { return this.subtract(o).length(); };
  P.normalize = function () { var n = this.length(); return n > 0 ? this.divide(n) : this.copy(); };
  P.copy = function () { var s = this; return make(function (k) { return s[k]; }); };
  P.negate = function () { return this.multiply(-1); };
  ['abs', 'floor', 'ceil', 'round', 'sign'].forEach(function (n) { P[n] = function () { var s = this; return make(function (k) { return Math[n](s[k]); }); }; });
  P.fract = function () { var s = this; return make(function (k) { return s[k] - Math.floor(s[k]); }); };
  P.mix = function (o, t) { var s = this; return make(function (k, i) { return s[k] + (part(o, k, i) - s[k]) * part(t, k, i); }); };
  P.equals = function (o) { var s = this; return keys.every(function (k, i) { return s[k] === part(o, k, i); }); };
  P.isFinite = function () { var s = this; return keys.every(function (k) { return Number.isFinite(s[k]); }); };
  P.toString = function () { var s = this; return keys.map(function (k) { return s[k]; }).join(' '); };
  P.toJSONString = P.toString;
  alias.forEach(function (n, i) { if (i < keys.length) { Object.defineProperty(P, n, { get: function () { return this[keys[i]]; }, set: function (v) { this[keys[i]] = v; } }); } });
  V.fromString = function (s) { return new V(String(s)); };
  return V;
}
var Vec2 = vector(['x', 'y'], ['r', 'g']), Vec3 = vector(['x', 'y', 'z'], ['r', 'g', 'b']), Vec4 = vector(['x', 'y', 'z', 'w'], ['r', 'g', 'b', 'a']);
Vec2.prototype.perpendicular = function () { return new Vec2(-this.y, this.x); };
Vec2.prototype.reflect = Vec3.prototype.reflect = function (n) { return this.subtract(n.multiply(2 * this.dot(n))); };
Vec3.prototype.cross = function (o) { return new Vec3(this.y * o.z - this.z * o.y, this.z * o.x - this.x * o.z, this.x * o.y - this.y * o.x); };
G.Vec2 = Vec2; G.Vec3 = Vec3; G.Vec4 = Vec4;
function clamp(v, a, b) { return Math.min(b, Math.max(a, v)); }
var modules = {
  WEMath: { deg2rad: Math.PI / 180, rad2deg: 180 / Math.PI,
    smoothStep: function (a, b, v) { var t = clamp((v - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); },
    mix: function (a, b, t) { return a + (b - a) * t; } },
  WEColor: {
    hsv2rgb: function (c) {
      var h = part(c, 'x', 0) * 6, s = part(c, 'y', 1), v = part(c, 'z', 2);
      function f(n) { var k = (((n + h) % 6) + 6) % 6; return v - v * s * Math.max(0, Math.min(k, 4 - k, 1)); }
      return new Vec3(f(5), f(3), f(1));
    },
    rgb2hsv: function (c) {
      var r = part(c, 'x', 0), g = part(c, 'y', 1), b = part(c, 'z', 2), m = Math.max(r, g, b), d = m - Math.min(r, g, b), h = 0;
      if (d > 0) { h = m === r ? ((g - b) / d) % 6 : m === g ? (b - r) / d + 2 : (r - g) / d + 4; }
      return new Vec3(((h / 6) % 1 + 1) % 1, m > 0 ? d / m : 0, m);
    },
    normalizeColor: function (c) { return new Vec3(c).divide(255); }, expandColor: function (c) { return new Vec3(c).multiply(255); } },
  WEVector: { angleVector2: function (a) { a *= Math.PI / 180; return new Vec2(Math.cos(a), Math.sin(a)); },
    vectorAngle2: function (v) { return Math.atan2(v.y, v.x) * 180 / Math.PI; } }
};
Object.keys(modules).forEach(function (k) { G[k] = modules[k]; });
)JS";

constexpr const char* kScriptRuntimeB = R"JS(
function list(v) { return typeof v === 'number' ? [v] : typeof v === 'boolean' ? [v ? 1 : 0] : v instanceof Vec4 ? [v.x, v.y, v.z, v.w] : v instanceof Vec2 ? [v.x, v.y] : v && typeof v === 'object' ? (v.z === undefined ? [part(v, 'x', 0), part(v, 'y', 1)] : [v.x, v.y, v.z]) : typeof v === 'string' ? v.trim().split(/\s+/).map(Number) : [0]; }
function lift(a) { return a.length === 1 ? a[0] : a.length === 2 ? new Vec2(a[0], a[1]) : a.length === 3 ? new Vec3(a[0], a[1], a[2]) : new Vec4(a[0], a[1], a[2], a[3]); }
function finite(a) { return a.every(Number.isFinite); }
function emit(kind) { if (changes.length < 20000) { changes.push(Array.prototype.slice.call(arguments)); } }

/** 特效一遍绘制的材质参数；名称不分大小写。 */
function material(layer, effect, pass, data) {
  return new Proxy({}, {
    get: function (_t, k) { if (typeof k !== 'string') { return undefined; } var v = data[k.toLowerCase()]; return v === undefined ? undefined : lift(v); },
    has: function (_t, k) { return typeof k === 'string' && data[k.toLowerCase()] !== undefined; },
    set: function (_t, k, v) {
      var key = String(k).toLowerCase(), a = list(v);
      if (finite(a) && (data[key] === undefined || data[key].join() !== a.join())) { data[key] = a; emit('m', layer, effect, pass, key, a); }
      return true;
    }
  });
}
function idle() { var on = true; return { rate: 1, play: function () { on = true; }, pause: function () { on = false; }, stop: function () { on = false; }, isPlaying: function () { return on; } }; }
function Layer(d) {
  var self = this;
  this._ = d;
  this._effects = (d.effects || []).map(function (e) {
    var mats = e.mats.map(function (m, p) { return material(d.i, e.i, p, m); });
    var o = { name: e.name, getMaterial: function (n) { return mats[n]; }, getMaterialCount: function () { return mats.length; }, getAnimation: idle, setMaterialProperty: function (k, v) { mats.forEach(function (m) { if (k in m) { m[k] = v; } }); } };
    Object.defineProperty(o, 'visible', { get: function () { return e.visible; }, set: function (v) { v = !!v; if (v !== e.visible) { e.visible = v; emit('e', d.i, e.i, v); } } });
    return o;
  });
  var fixed = -1, running = true;
  this._texture = { rate: 1, frameCount: d.frames || 1, getFrame: function () { return fixed < 0 ? 0 : fixed; },
    setFrame: function (n) { fixed = clamp(Math.floor(n), 0, Math.max(0, (d.frames || 1) - 1)); emit('f', d.i, fixed); },
    play: function () { running = true; fixed = -1; emit('f', d.i, -1); }, pause: function () { running = false; emit('f', d.i, Math.max(0, fixed)); }, stop: function () { running = false; emit('f', d.i, 0); }, isPlaying: function () { return running; }, join: function () {} };
  this._sound = d.sound ? !d.silent : false;
  void self;
}
['origin', 'scale', 'color', 'angles', 'size'].forEach(function (k) {
  Object.defineProperty(Layer.prototype, k, {
    get: function () { var v = this._[k], f = k === 'angles' ? 180 / Math.PI : 1; return k === 'size' ? new Vec2(v[0], v[1]) : new Vec3(v[0] * f, v[1] * f, v[2] * f); },
    set: function (v) {
      var a = typeof v === 'number' ? [v, v, v] : list(v), f = k === 'angles' ? Math.PI / 180 : 1;
      if (k === 'size') { return; }
      while (a.length < 3) { a.push(k === 'scale' ? 1 : 0); }
      a = a.slice(0, 3).map(function (x) { return x * f; });
      if (finite(a) && a.join() !== this._[k].join()) { this._[k] = a; emit('l', this._.i, k, a); }
    }
  });
});
['alpha', 'brightness', 'volume', 'pointsize'].forEach(function (k) {
  Object.defineProperty(Layer.prototype, k, { get: function () { return this._[k]; }, set: function (v) { v = Number(v); if (Number.isFinite(v) && v !== this._[k]) { this._[k] = v; emit('l', this._.i, k, [v]); } } });
});
Object.defineProperty(Layer.prototype, 'visible', { get: function () { return this._.visible; }, set: function (v) { v = !!v; if (v !== this._.visible) { this._.visible = v; emit('v', this._.i, v); } } });
Object.defineProperty(Layer.prototype, 'text', { get: function () { return this._.text; }, set: function (v) { v = String(v).slice(0, 4000); if (v !== this._.text) { this._.text = v; emit('t', this._.i, v); } } });
Object.defineProperty(Layer.prototype, 'name', { get: function () { return this._.name; }, set: function (v) { this._.name = String(v); } });
Object.defineProperty(Layer.prototype, 'parallaxDepth', { get: function () { return new Vec2(this._.depth[0], this._.depth[1]); }, set: function (v) { var a = list(v); if (finite(a)) { this._.depth = [a[0], a.length > 1 ? a[1] : a[0]]; emit('l', this._.i, 'parallaxDepth', this._.depth); } } });
Object.assign(Layer.prototype, {
  getEffect: function (n) { return typeof n === 'number' ? this._effects[n] : this._effects.find(function (e) { return e.name === n; }); },
  getEffectCount: function () { return this._effects.length; },
  getTextureAnimation: function () { return this._texture; }, getVideoTexture: function () { var v = idle(); v.setCurrentTime = function () {}; v.getCurrentTime = function () { return now; }; v.duration = 0; return v; },
  getAnimation: idle, getAnimationLayer: idle, getAnimationLayerCount: function () { return 0; },
  getParent: function () { return this._.parent >= 0 ? state.layers[this._.parent] : undefined; },
  setParent: function (p) { var n = p instanceof Layer ? p : find(p), i = n ? n._.i : -1, q = n; while (q) { if (q === this) { return; } q = q.getParent(); } this._.parent = i; emit('p', this._.i, i); },
  getChildren: function () { var i = this._.i; return state.layers.filter(function (l) { return l && l._.parent === i; }); },
  play: function () { this._sound = true; emit('s', this._.i, 'play'); }, stop: function () { this._sound = false; emit('s', this._.i, 'stop'); }, pause: function () { this._sound = false; emit('s', this._.i, 'pause'); }, isPlaying: function () { return this._sound; },
  emitParticles: function () {}, rotateObjectSpace: function (a) { this.angles = this.angles.add(a); },
  getTransformMatrix: function () { var o = this.origin; return { translation: function () { return o; }, right: function () { return new Vec3(1, 0, 0); }, up: function () { return new Vec3(0, 1, 0); }, forward: function () { return new Vec3(0, 0, 1); } }; }
});
function find(n) { return typeof n === 'number' ? state.layers.find(function (l) { return l && l._.id === n; }) || state.layers[n] : byName[n]; }
var scene = {
  getLayer: find, getLayerByID: function (n) { return byId[n]; }, getLayerCount: function () { return this.enumerateLayers().length; },
  enumerateLayers: function () { return state.layers.filter(Boolean); }, getLayerIndex: function (l) { l = l instanceof Layer ? l : find(l); return l ? this.enumerateLayers().indexOf(l) : -1; },
  createLayer: function (config) {
    var path = typeof config === 'string' ? config : config && (config.asset || config.image || config.particle || config.model);
    if (config && config.path) { path = config.path; }
    if (path && path.path) { path = path.path; }
    if (state.layers.length >= state.limit) { return undefined; }
    var i = state.layers.length, l = new Layer({ i: i, id: -1 - i, name: '', parent: -1, origin: [0, 0, 0], scale: [1, 1, 1], angles: [0, 0, 0], color: [1, 1, 1], size: [0, 0], depth: [1, 1], alpha: 1, brightness: 1, volume: 1, pointsize: 32, visible: true, text: '', effects: [] });
    state.layers.push(l);
    emit('c', i, typeof path === 'string' ? path : '', config && typeof config === 'object' && !config.path ? JSON.stringify(config) : '');
    if (config && typeof config === 'object') { ['origin', 'scale', 'angles', 'alpha', 'color', 'visible', 'name'].forEach(function (k) { if (config[k] !== undefined) { l[k] = config[k]; } }); }
    return l;
  },
  destroyLayer: function (l) { l = l instanceof Layer ? l : find(l); if (!l) { return false; } state.layers[l._.i] = null; emit('v', l._.i, false); return true; },
  sortLayer: function (l, to) { l = l instanceof Layer ? l : find(l); if (l) { emit('o', l._.i, Math.floor(to)); } },
  getInitialLayerConfig: function (l) { l = l instanceof Layer ? l : find(l); return l ? { origin: l.origin, scale: l.scale, angles: l.angles, alpha: l.alpha } : undefined; }
};
var sceneValues = {};
var thisScene = new Proxy(scene, {
  get: function (t, k) { return k in t ? t[k] : sceneValues[k]; },
  set: function (_t, k, v) { var a = list(v); sceneValues[k] = v; if (finite(a)) { emit('g', String(k), a); } return true; }
});
)JS";

constexpr const char* kScriptRuntimeC = R"JS(
var engine = {
  AUDIO_RESOLUTION_16: 16, AUDIO_RESOLUTION_32: 32, AUDIO_RESOLUTION_64: 64, userProperties: {},
  registerAudioBuffers: function (n) {
    n = n === 16 || n === 32 ? n : 64;
    var z = function () { return new Array(n).fill(0); }, b = { left: z(), right: z(), average: z() };
    G.__audio.push(b);
    return b;
  },
  registerAsset: function (p) { return { path: String(p) }; },
  isDesktopDevice: function () { return false; }, isMobileDevice: function () { return true; }, isWallpaper: function () { return true; }, isScreensaver: function () { return false; }, isRunningInEditor: function () { return false; },
  isPortrait: function () { return engine.screenResolution.y > engine.screenResolution.x; }, isLandscape: function () { return !engine.isPortrait(); },
  setTimeout: function (f, ms) { return timer(f, ms, false); }, setInterval: function (f, ms) { return timer(f, ms, true); }, openUserShortcut: function () { return false; }
};
Object.defineProperties(engine, {
  frametime: { get: function () { return step; } }, runtime: { get: function () { return now; } },
  timeOfDay: { get: function () { var d = new SceneDate(); return (d.getHours() * 3600 + d.getMinutes() * 60 + d.getSeconds()) / 86400; } }
});
function timer(f, ms, repeat) {
  var t = { id: timerId++, f: f, wait: Math.max(0.001, (Number(ms) || 0) / 1000), repeat: repeat };
  t.due = now + t.wait;
  if (timers.length < 1000) { timers.push(t); }
  return function () { timers = timers.filter(function (x) { return x !== t; }); };
}
var input = {};
Object.defineProperties(input, {
  cursorWorldPosition: { get: function () { return new Vec3(pointer.x, pointer.y, 0); } }, cursorScreenPosition: { get: function () { return new Vec2(pointer.sx * engine.screenResolution.x, pointer.sy * engine.screenResolution.y); } },
  cursorLeftDown: { get: function () { return pointer.down; } }
});
var store = {};
G.engine = engine; G.input = input; G.shared = {}; G.thisScene = thisScene;
G.console = { log: function () {}, error: function () {}, warn: function () {}, info: function () {} };
G.localStorage = { LOCATION_GLOBAL: 'global', LOCATION_SCREEN: 'screen', get: function (k) { return store[k]; }, set: function (k, v) { store[k] = v; }, delete: function (k) { return delete store[k]; }, clear: function () { store = {}; } };
G.MediaPlaybackEvent = { PLAYBACK_STOPPED: 0, PLAYBACK_PLAYING: 1, PLAYBACK_PAUSED: 2 };
G.setTimeout = engine.setTimeout; G.setInterval = engine.setInterval;

function user(v, type) { return type === 'color' && typeof v === 'string' ? new Vec3(v) : v; }
function builder(saved) {
  var values = {}, b = { finish: function () { return values; } };
  ['addSlider', 'addCheckbox', 'addText', 'addCombo', 'addColor', 'addFile', 'addDirectory', 'addTextInput', 'addUserShortcut'].forEach(function (n) {
    b[n] = function (o) {
      var v = o.value !== undefined ? o.value : n === 'addCombo' && o.options && o.options[0] ? o.options[0].value : undefined, s = saved ? saved[o.name] : undefined;
      if (s !== undefined && s !== null) { v = s.user !== undefined && engine.userProperties[typeof s.user === 'string' ? s.user : s.user.name] !== undefined ? engine.userProperties[typeof s.user === 'string' ? s.user : s.user.name] : typeof s === 'object' && 'value' in s ? s.value : s; }
      values[o.name] = n === 'addColor' ? new Vec3(v) : v;
      return b;
    };
  });
  return b;
}
var hooks = ['init', 'update', 'applyUserProperties', 'applyGeneralProperties', 'cursorDown', 'cursorUp', 'cursorClick', 'cursorMove', 'cursorEnter', 'cursorLeave', 'resizeScreen', 'destroy'];
function compile(source) {
  // 压缩过的脚本会把导入导出和其他语句写在同一行；行注释里的不处理。
  var lead = '(^[ \\t]*|[;}][ \\t]*)';
  var body = String(source)
    .replace(new RegExp(lead + 'import\\s*\\*\\s*as\\s+([\\w$]+)\\s*from\\s*[\'"]([\\w$]+)[\'"]\\s*;?', 'gm'), '$1const $2 = __modules["$3"];')
    .replace(new RegExp(lead + 'import\\s*\\{([^}]*)\\}\\s*from\\s*[\'"]([\\w$]+)[\'"]\\s*;?', 'gm'), function (_m, p, names, from) { return p + 'const {' + names.replace(/\bas\b/g, ':') + '} = __modules["' + from + '"];'; })
    .replace(new RegExp(lead + 'export\\s+default\\s+', 'gm'), '$1').replace(new RegExp(lead + 'export\\s+(?=(?:async\\s+)?(?:function|var|let|const|class)\\b)', 'gm'), '$1').replace(new RegExp(lead + 'export\\s*\\{[^}]*\\}\\s*;?', 'gm'), '$1');
  return (0, eval)('(function (thisLayer, thisObject, createScriptProperties, __modules) {' + body + '\n;return {' + hooks.map(function (h) { return h + ': typeof ' + h + " === 'function' ? " + h + ' : null'; }).join(',') + '}; })');
}
function call(s, name, args) {
  if (s.dead || !s.api[name]) { return undefined; }
  try { return s.api[name].apply(undefined, args); } catch (e) { s.dead = true; fail(e, name, s); return undefined; }
}
function assign(s, v) {
  if (v === undefined || v === null || s.dead) { return; }
  try { s.write(v); } catch (e) { s.dead = true; fail(e, 'write', s); }
}
function fail(e, where, s) { failed++; if (reasons.length < 20) { reasons.push(where + ' [' + (s ? s.label : '') + '] ' + e); } }
G.__audio = [];
G.__wps = {
  start: function (data) {
    state = data; epoch = data.epoch;
    engine.canvasSize = new Vec2(data.width, data.height); engine.screenResolution = new Vec2(data.width, data.height);
    data.user.forEach(function (p) { engine.userProperties[p[0]] = user(p[1], p[2]); });
    data.general.forEach(function (g) { sceneValues[g[0]] = lift(g[1]); });
    state.layers = data.layers.map(function (d) { var l = new Layer(d); if (d.name && !byName[d.name]) { byName[d.name] = l; } byId[d.id] = l; return l; });
    data.scripts.forEach(function (d) {
      var s = { dead: false, api: {} }, layer = d.layer >= 0 ? state.layers[d.layer] : undefined, target = layer || thisScene, key = d.key;
      if (d.effect >= 0) { var e = layer && layer._effects.find(function (_x, n) { return layer._.effects[n].i === d.effect; }); target = e && d.pass >= 0 ? e.getMaterial(d.pass) : e; }
      if (!target) { fail('no target', 'bind', { label: (layer ? layer.name : 'scene') + '.' + d.effect + '.' + d.pass + '.' + key }); return; }
      s.layer = layer; s.label = (d.name || (layer && layer.name)) + '.' + key; s.read = function () { return target[key]; }; s.write = function (v) { target[key] = v; };
      try { s.api = compile(d.source)(layer, target, function () { return builder(d.properties); }, modules); } catch (e) { fail(e, 'compile', s); return; }
      scripts.push(s);
    });
    scripts.forEach(function (s) { assign(s, call(s, 'init', [s.read()])); });
    scripts.forEach(function (s) { call(s, 'applyUserProperties', [engine.userProperties]); });
    return this.take();
  },
  take: function () { var out = JSON.stringify({ d: changes, failed: failed, reasons: reasons }); changes = []; reasons = []; return out; },
  hit: function (l) {
    if (!l) { return true; }
    if (!l.visible) { return false; }
    var o = l.origin, k = l.scale, z = l._.size;
    return z[0] <= 0 || (Math.abs(pointer.x - o.x) <= z[0] * Math.abs(k.x) / 2 && Math.abs(pointer.y - o.y) <= z[1] * Math.abs(k.y) / 2);
  },
  /** 与 scene.cpp 的 Beat 相同的模拟节奏。 */
  beat: function (t) {
    var kick = Math.exp(-7 * (t % 0.5)), snare = Math.exp(-9 * ((t + 0.5) % 1)), swell = 0.55 + 0.45 * Math.sin(t * 0.7);
    G.__audio.forEach(function (a) {
      var n = a.left.length;
      for (var b = 0; b < n; b++) {
        var i = b * 63 / (n - 1), f = i / 63, ripple = 0.5 + 0.5 * Math.sin(i * 0.9 + t * (3 + f * 5)) * Math.sin(i * 0.37 - t * 2.1);
        var v = kick * Math.exp(-f * 9) * 0.8 + snare * Math.exp(-Math.pow((f - 0.35) * 5, 2)) * 0.35 + ripple * swell * (1 - f) * 0.28 + (t % 2 > 1.5 ? 0.06 * (1 - f) : 0);
        a.left[b] = Math.min(1, v); a.right[b] = Math.min(1, v * (0.88 + 0.12 * Math.sin(i + t * 4))); a.average[b] = (a.left[b] + a.right[b]) / 2;
      }
    });
  },
  frame: function (t, x, y, sx, sy, down) {
    G.__wps.beat(t);
    step = Math.min(0.1, Math.max(0, t - now)); now = t;
    var was = pointer.down, moved = pointer.x !== x || pointer.y !== y, self = this;
    pointer = { x: x, y: y, sx: sx, sy: sy, down: down };
    var event = { worldPosition: input.cursorWorldPosition, screenPosition: input.cursorScreenPosition, button: 0 };
    if (down !== was || moved) {
      scripts.forEach(function (s) {
        var on = self.hit(s.layer);
        if (on !== !!s.over) { s.over = on; if (down || was) { call(s, on ? 'cursorEnter' : 'cursorLeave', [event]); } }
        if (moved && on) { call(s, 'cursorMove', [event]); }
        if (down && !was && on) { s.pressed = true; call(s, 'cursorDown', [event]); }
        if (!down && was) { if (on || s.pressed) { call(s, 'cursorUp', [event]); } if (on && s.pressed) { call(s, 'cursorClick', [event]); } s.pressed = false; }
      });
    }
    timers.slice().forEach(function (q) {
      if (q.due > now || timers.indexOf(q) < 0) { return; }
      if (q.repeat) { q.due = Math.max(now, q.due + q.wait); } else { timers = timers.filter(function (z) { return z !== q; }); }
      try { q.f(); } catch (_e) { failed++; timers = timers.filter(function (z) { return z !== q; }); }
    });
    scripts.forEach(function (s) { if (s.api.update) { assign(s, call(s, 'update', [s.read()])); } });
    return this.take();
  }
};
})();
)JS";
}  // namespace wps
