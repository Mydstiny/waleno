/**
 * WebWallpaperRuntime.ets — 注入网页壁纸的运行时脚本（纯文本，不依赖页面）。
 *
 * 1. 提供 Wallpaper Engine 网页接口：作者属性默认值、音频监听（没有声音输入，按模拟节奏回调）。
 * 2. 提供可控时钟：转换时 requestAnimationFrame、定时器、Date、performance、CSS 动画与视频都由
 *    __walenoClock.step(毫秒) 推进，因此导出的每一帧都落在准确的时间点上。
 */
export const WEB_PROPERTIES_MAX_BYTES: number = 256 * 1024;

/** 从 project.json 取作者属性，只保留网页接口会用到的字段；没有或无效时为 {}。 */
export function webWallpaperProperties(manifestText: string): string {
  try {
    const root: Record<string, Object> = JSON.parse(manifestText) as Record<string, Object>;
    const general: Record<string, Object> | undefined = root['general'] as Record<string, Object> | undefined;
    const source: Record<string, Object> | undefined = general?.['properties'] as Record<string, Object> | undefined;
    if (source === undefined || source === null || typeof source !== 'object' || Array.isArray(source)) { return '{}'; }
    const text: string = JSON.stringify(source);
    return text.length <= WEB_PROPERTIES_MAX_BYTES ? text : '{}';
  } catch (_error) {
    return '{}';
  }
}

const RUNTIME: string = `(function (properties) {
  'use strict';
  if (window.__walenoClock) { return; }
  var realNow = performance.now.bind(performance), RealDate = Date, dateNow = Date.now.bind(Date);
  var raf = window.requestAnimationFrame.bind(window), cancelRaf = window.cancelAnimationFrame.bind(window);
  var set = window.setTimeout.bind(window), clear = window.clearTimeout.bind(window);
  var every = window.setInterval.bind(window), clearEvery = window.clearInterval.bind(window);
  var held = false, clock = 0, epoch = 0, lag = 0, next = 1, frames = new Map(), timers = new Map();
  function now() { return held ? clock : realNow() - lag; }
  function call(fn, args) { try { fn.apply(window, args); } catch (e) { set(function () { throw e; }, 0); } }
  performance.now = now;
  function WalenoDate() {
    if (!(this instanceof WalenoDate)) { return new RealDate(WalenoDate.now()).toString(); }
    var args = Array.prototype.slice.call(arguments);
    var value = args.length === 0 ? new RealDate(WalenoDate.now()) : new (Function.prototype.bind.apply(RealDate, [null].concat(args)))();
    Object.setPrototypeOf(value, WalenoDate.prototype);
    return value;
  }
  WalenoDate.prototype = Object.create(RealDate.prototype);
  WalenoDate.prototype.constructor = WalenoDate;
  WalenoDate.now = function () { return Math.floor(held ? epoch + clock : dateNow() - lag); };
  WalenoDate.parse = RealDate.parse;
  WalenoDate.UTC = RealDate.UTC;
  window.Date = WalenoDate;
  window.requestAnimationFrame = function (fn) {
    var id = next++;
    var entry = { fn: fn, real: 0 };
    frames.set(id, entry);
    if (!held) { arm(id, entry); }
    return id;
  };
  function arm(id, entry) {
    entry.real = raf(function () { if (!held && frames.delete(id)) { call(entry.fn, [now()]); } });
  }
  window.cancelAnimationFrame = function (id) {
    var entry = frames.get(id);
    if (entry) { cancelRaf(entry.real); frames.delete(id); }
  };
  function schedule(fn, delay, args, repeat) {
    var wait = Math.max(repeat ? 4 : 0, Number(delay) || 0);
    var id = next++;
    var entry = { fn: typeof fn === 'function' ? fn : function () { (0, eval)(String(fn)); }, args: args, wait: wait, due: now() + wait, repeat: repeat, real: 0 };
    timers.set(id, entry);
    if (!held) { start(id, entry); }
    return id;
  }
  function start(id, entry) {
    entry.real = set(function () {
      if (held || !timers.has(id)) { return; }
      if (entry.repeat) { entry.due = now() + entry.wait; start(id, entry); } else { timers.delete(id); }
      call(entry.fn, entry.args);
    }, Math.max(0, entry.due - now()));
  }
  window.setTimeout = function (fn, delay) { return schedule(fn, delay, Array.prototype.slice.call(arguments, 2), false); };
  window.setInterval = function (fn, delay) { return schedule(fn, delay, Array.prototype.slice.call(arguments, 2), true); };
  window.clearTimeout = window.clearInterval = function (id) {
    var entry = timers.get(id);
    if (entry) { clear(entry.real); timers.delete(id); }
  };
  function animations() { try { return document.getAnimations ? document.getAnimations() : []; } catch (e) { return []; } }
  function media() { return Array.prototype.slice.call(document.querySelectorAll('video')); }
  var moving = new Map();
  function follow() {
    animations().forEach(function (a) {
      if (!moving.has(a) && a.playState === 'running') { moving.set(a, { from: Number(a.currentTime) || 0, at: clock }); try { a.pause(); } catch (e) {} }
    });
    moving.forEach(function (m, a) { try { a.currentTime = m.from + (clock - m.at) * (a.playbackRate || 1); } catch (e) {} });
  }
  var films = new Map();
  window.__walenoClock = {
    hold: function () {
      if (held) { return; }
      clock = realNow() - lag;
      epoch = dateNow() - lag - clock;
      held = true;
      frames.forEach(function (f) { cancelRaf(f.real); });
      timers.forEach(function (t) { clear(t.real); });
      follow();
      media().forEach(function (v) { if (!v.paused) { films.set(v, { from: v.currentTime, at: clock }); v.pause(); } });
    },
    /** 推进 ms 毫秒：到期的定时器按时间顺序执行，再执行一轮动画帧；视频定位完成后 resolve。 */
    step: function (ms) {
      var target = clock + ms, guard = 0;
      while (guard++ < 2000) {
        var id = 0, due = null;
        timers.forEach(function (t, key) { if (t.due <= target + 1e-6 && (due === null || t.due < due.due)) { id = key; due = t; } });
        if (due === null) { break; }
        clock = Math.max(clock, due.due);
        if (due.repeat) { due.due += due.wait; } else { timers.delete(id); }
        call(due.fn, due.args);
      }
      clock = target;
      var ready = Array.from(frames.values());
      frames.clear();
      ready.forEach(function (f) { call(f.fn, [clock]); });
      follow();
      var seeks = [];
      films.forEach(function (f, v) {
        var t = f.from + (clock - f.at) / 1000 * (v.playbackRate || 1);
        if (v.duration > 0) { t = v.loop ? t % v.duration : Math.min(t, v.duration); }
        seeks.push(new Promise(function (done) {
          var end = set(done, 400);
          v.addEventListener('seeked', function () { clear(end); done(); }, { once: true });
          v.currentTime = t;
        }));
      });
      return Promise.all(seeks);
    },
    /** 推进并等浏览器把这一帧画上屏幕，再把序号写到 painted。 */
    advance: function (ms, index) {
      this.step(ms).then(function () { raf(function () { raf(function () { raf(function () { raf(function () { window.__walenoClock.painted = index; }); }); }); }); });
    },
    painted: -1,
    release: function () {
      if (!held) { return; }
      lag = realNow() - clock;
      held = false;
      window.__walenoClock.painted = -1;
      moving.forEach(function (m, a) { try { a.play(); } catch (e) {} });
      moving.clear();
      films.forEach(function (f, v) { var p = v.play(); if (p && p.catch) { p.catch(function () {}); } });
      films.clear();
      frames.forEach(function (f, id) { arm(id, f); });
      timers.forEach(function (t, id) { start(id, t); });
    }
  };
  /** 应用拿不到其他应用的声音，用一段随时间变化的模拟节奏代替，否则音频类作品只有静止或全黑画面。同一时刻结果固定，转换可重复。 */
  function beat(t) {
    var out = new Array(128), bar = t % 2, kick = Math.exp(-7 * (t % 0.5)), snare = Math.exp(-9 * ((t + 0.5) % 1)), swell = 0.55 + 0.45 * Math.sin(t * 0.7);
    for (var i = 0; i < 64; i++) {
      var f = i / 63, ripple = 0.5 + 0.5 * Math.sin(i * 0.9 + t * (3 + f * 5)) * Math.sin(i * 0.37 - t * 2.1);
      var level = kick * Math.exp(-f * 9) * 0.8 + snare * Math.exp(-Math.pow((f - 0.35) * 5, 2)) * 0.35 + ripple * swell * (1 - f) * 0.28 + (bar > 1.5 ? 0.06 * (1 - f) : 0);
      out[i] = Math.min(1, level);
      out[64 + i] = Math.min(1, level * (0.88 + 0.12 * Math.sin(i + t * 4)));
    }
    return out;
  }
  window.wallpaperRegisterAudioListener = function (fn) {
    if (typeof fn !== 'function') { return; }
    window.setInterval(function () { call(fn, [beat(now() / 1000)]); }, 33);
  };
  window.wallpaperRequestRandomFileForProperty = function () {};
  ['MediaStatus', 'MediaProperties', 'MediaThumbnail', 'MediaPlayback', 'MediaTimeline'].forEach(function (name) {
    window['wallpaperRegister' + name + 'Listener'] = function () {};
  });
  window.addEventListener('load', function () {
    var listener = window.wallpaperPropertyListener;
    if (!listener) { return; }
    if (typeof listener.applyGeneralProperties === 'function') { call(function () { listener.applyGeneralProperties({ fps: 60 }); }, []); }
    if (typeof listener.applyUserProperties === 'function') { call(function () { listener.applyUserProperties(properties); }, []); }
  });
})`;

/** 完整的文档起始脚本。属性文本已是合法 JSON，这里只处理行分隔符，保证能作为脚本字面量。 */
export function webRuntimeScript(propertiesJson: string): string {
  const literal: string = propertiesJson.replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029').replace(/</g, '\\u003c');
  return `${RUNTIME}(${literal});`;
}

/** 网页壁纸可以正常联网，但不能碰本机服务和局域网设备。 */
export function isOpenWebUrl(url: string): boolean {
  const host: string | undefined = /^(?:https?|wss?):\/\/(?:[^\/?#@]*@)?(\[[^\]]*\]|[^\/?#:]+)/i.exec(url.trim())?.[1]?.toLowerCase();
  if (host === undefined || host.startsWith('[') || host === 'localhost' || /\.(?:localhost|local|lan|internal)$/.test(host) || host.indexOf('.') < 0) {
    return false;
  }
  // 纯数字地址只放行公网 IPv4 的标准写法，避免用十进制或十六进制绕过。
  if (!/^[0-9.]+$/.test(host)) { return !/^0x/i.test(host); }
  const part: number[] = host.split('.').map((one: string): number => Number(one));
  if (part.length !== 4 || part.some((one: number): boolean => !Number.isInteger(one) || one > 255)) { return false; }
  return !(part[0] === 0 || part[0] === 10 || part[0] === 127 || part[0] >= 224 || (part[0] === 169 && part[1] === 254) ||
    (part[0] === 172 && part[1] >= 16 && part[1] <= 31) || (part[0] === 192 && part[1] === 168) || (part[0] === 100 && part[1] >= 64 && part[1] <= 127));
}
