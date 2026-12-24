import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { stripTypeScriptTypes } from 'node:module';
import { loadEtsModule } from './ets-module.mjs';

const root = new URL('../../entry/src/main/', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
const card = await loadEtsModule(new URL('ets/model/MotionCard.ets', root).pathname);

test('card frames stay within the image quota and never invent detail for short clips', () => {
  assert.ok(card.CARD_SHEETS <= 20);
  assert.deepEqual({ ...card.planMotionCard(1920, 1080, 22500) }, { frames: 64, loopMs: 4000, maxEdge: 854 });
  assert.equal(card.planMotionCard(1080, 1920, 1000).frames, 24);
  assert.equal(card.planMotionCard(500, 500, 250).frames, 6);
  for (const bad of [[0, 1, 1000], [1, NaN, 1000], [100, 100, 100], [100, 100, Infinity]]) { assert.equal(card.planMotionCard(...bad), null); }
});

test('every frame has its own cell', () => {
  const seen = new Set();
  for (let i = 0; i < card.CARD_FRAMES; i++) {
    const [sheet, column, row] = card.cardCell(i);
    assert.ok(sheet < card.CARD_SHEETS && column < card.CARD_COLUMNS && row < card.CARD_ROWS);
    seen.add(`${sheet}/${column}/${row}`);
  }
  assert.equal(seen.size, card.CARD_FRAMES);
});

test('the card page avoids what widgets forbid and the extension stays private', () => {
  const page = read('ets/widget/MotionCard.ets').replace(/\/\*[\s\S]*?\*\/|\/\/.*$/gm, '');
  assert.doesNotMatch(page, /setTimeout|setInterval|onAreaChange|Video\(|iterations/);
  const module = JSON.parse(read('module.json5'));
  const form = module.module.extensionAbilities.find((one) => one.type === 'form');
  assert.equal(form.exported, false);
  assert.equal(JSON.parse(read('resources/base/profile/form_config.json')).forms[0].src, './ets/widget/MotionCard.ets');
  // 新内容写完整后才替换旧内容。
  const service = read('ets/services/MotionCardService.ets');
  assert.ok(service.indexOf('fileIo.renameSync(draft') < service.indexOf('for (let i: number = 0; i < before.sheets'));
});

test('download progress never runs backwards between the server and this device', () => {
  const source = read('ets/services/WorkshopDownloadService.ets');
  const start = source.indexOf('export function overallDownloadProgress');
  const body = source.slice(start, source.indexOf('\n}\n', start) + 3).replace('export ', '');
  const overall = runInNewContext(stripTypeScriptTypes(`${body}; overallDownloadProgress`));
  const steps = [['queued', 0], ['downloading', 10], ['downloading', 64], ['packaging', 80], ['transferring', 0], ['transferring', 40], ['transferring', 100], ['saving', 100]];
  const values = steps.map(([phase, value]) => overall(phase, value));
  assert.deepEqual(values, [...values].sort((a, b) => a - b));
  assert.equal(values.at(-1), 100);
  assert.equal(overall('downloading', NaN), 0);
});
