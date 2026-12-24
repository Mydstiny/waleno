import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const m = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/services/MovingPhotoLayout.ets', import.meta.url)));

test('fill crops a 4K landscape video to the lock screen aspect and honours zoom and focus', () => {
  const l = m.computeClipLayout(m.MODE_FILL, 3840, 2160, 1320, 2848, 1, 0.5, 0.5);
  assert.equal(l.outW % 2, 0);
  assert.equal(l.outH % 2, 0);
  assert.ok(Math.abs(l.srcW / l.srcH - l.outW / l.outH) < 0.01, 'source crop has canvas aspect');
  assert.equal(l.srcH, 2160);
  assert.ok(Math.abs(l.srcX - (3840 - l.srcW) / 2) < 1e-6);
  assert.deepEqual([l.dstX, l.dstY, l.dstW, l.dstH], [0, 0, l.outW, l.outH]);
  const z = m.computeClipLayout(m.MODE_FILL, 3840, 2160, 1320, 2848, 2, 1, 0);
  assert.ok(Math.abs(z.srcH - 1080) < 1e-6, 'zoom 2 halves the crop');
  assert.ok(Math.abs(z.srcX + z.srcW - 3840) < 1e-6, 'focus 1 touches the right edge');
  assert.equal(z.srcY, 0);
});

test('fit letterboxes the whole frame and original keeps the source aspect within 1920', () => {
  const f = m.computeClipLayout(m.MODE_FIT, 3840, 2160, 1080, 2400, 1, 0.5, 0.5);
  assert.equal(f.dstW, f.outW);
  assert.ok(f.dstH < f.outH);
  assert.ok(f.dstY > 0 && f.dstY % 2 === 0);
  assert.ok(f.dstY + f.dstH <= f.outH);
  const o = m.computeClipLayout(m.MODE_ORIGINAL, 3840, 2160, 1080, 2400, 3, 0, 0);
  assert.deepEqual([o.outW, o.outH, o.srcW, o.srcH], [1920, 1080, 3840, 2160]);
});

test('clip range never exceeds 2.9 s internally, stays ordered and inside the source', () => {
  let r = m.clampRange(0, 30000, 23000);
  assert.deepEqual([r.startMs, r.endMs], [0, 2900]);
  r = m.clampRange(5000, 3000, 23000);
  assert.ok(r.endMs > r.startMs && r.endMs - r.startMs >= 500);
  r = m.clampRange(0, 8000, 2200);
  assert.deepEqual([r.startMs, r.endMs], [0, 2200], 'short sources cap at their own length');
  r = m.moveStart({ startMs: 0, endMs: 2900 }, 12000, 23000);
  assert.ok(r.startMs === 12000 && r.endMs <= 14900 && r.endMs > 12000);
  r = m.moveEnd({ startMs: 1000, endMs: 2000 }, 20000, 23000);
  assert.deepEqual([r.startMs, r.endMs], [17100, 20000], 'dragging the end pulls the start');
  assert.equal(m.selectionLabel({ startMs: 1000, endMs: 3400 }), '已选择 2.4 秒 / 最长 3 秒');
});

test('continuous framing spans fit, fill and zoom with the same canvas', () => {
  const fit = m.computeFramingLayout(3840, 2160, 1080, 2340, 0, 0.5, 0.5);
  assert.equal(fit.outW, 1080);
  assert.equal(fit.dstW, 1080);
  assert.ok(fit.dstH < fit.outH, 'fit letterboxes vertically');
  assert.equal(fit.srcW, 3840);
  const fill = m.computeFramingLayout(3840, 2160, 1080, 2340, 1, 0.5, 0.5);
  assert.equal(fill.dstW, fill.outW);
  assert.equal(fill.dstH, fill.outH);
  assert.ok(Math.abs(fill.srcH - 2160) < 1);
  assert.ok(Math.abs(fill.srcX - (3840 - fill.srcW) / 2) < 1e-6);
  const mid = m.computeFramingLayout(3840, 2160, 1080, 2340, 0.5, 0.5, 0.5);
  assert.ok(mid.dstH > fit.dstH && mid.dstH <= mid.outH && mid.srcW < 3840);
  const zoom = m.computeFramingLayout(3840, 2160, 1080, 2340, 3, 0, 1);
  assert.ok(Math.abs(zoom.srcW - fill.srcW / 3) < 1);
  assert.equal(zoom.srcX, 0);
  assert.ok(Math.abs(zoom.srcY + zoom.srcH - 2160) < 1e-6);
  for (const l of [fit, fill, mid, zoom]) {
    assert.ok(l.srcX >= 0 && l.srcY >= 0 && l.srcX + l.srcW <= 3840 + 1e-6 && l.srcY + l.srcH <= 2160 + 1e-6);
    assert.equal(l.dstW % 2, 0);
    assert.equal(l.dstH % 2, 0);
  }
});

test('range helpers accept a longer cap for the single-file route', () => {
  const r = m.clampRange(1000, 40000, 22500, 30000);
  assert.deepEqual([r.startMs, r.endMs], [1000, 22500]);
  const s = m.moveEnd(r, 22500, 22500, 30000);
  assert.equal(s.endMs - s.startMs, 21500);
  const capped = m.moveStart(m.clampRange(0, 30000, 60000, 30000), 0, 60000, 30000);
  assert.equal(capped.endMs - capped.startMs, 30000);
  const legacy = m.clampRange(0, 10000, 22500);
  assert.equal(legacy.endMs - legacy.startMs, m.MAX_CLIP_MS);
});
