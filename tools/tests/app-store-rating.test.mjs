import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { readEtsSource } from './ets-source.mjs';

const source = readFileSync(new URL('../../entry/src/main/ets/services/AppStoreRatingService.ets', import.meta.url), 'utf8');
const pure = source.slice(source.indexOf('export function ratingOutcomeForCode'), source.indexOf('function errorCode'));
const api = runInNewContext(stripTypeScriptTypes(pure.replace(/^export /gm, '')) +
  '\n({ ratingOutcomeForCode, ratingOutcomeMessage });', {});

test('rating dialog errors map to friendly outcomes; only unknown failures fall back to the store page', () => {
  assert.equal(api.ratingOutcomeForCode(1021500007), 'already-rated');
  assert.equal(api.ratingOutcomeForCode(1021500009), 'already-rated');
  assert.equal(api.ratingOutcomeForCode(1021500008), 'already-rated');
  assert.equal(api.ratingOutcomeForCode(1021500006), 'sign-in');
  assert.equal(api.ratingOutcomeForCode(1021500003), 'failed');
  assert.equal(api.ratingOutcomeForCode(-1), 'failed');
  assert.equal(api.ratingOutcomeMessage('dialog'), '');
  assert.equal(api.ratingOutcomeMessage('details'), '');
  for (const outcome of ['already-rated', 'sign-in', 'failed']) { assert.ok(api.ratingOutcomeMessage(outcome).length > 6); }
});

test('settings About offers the rating row and the service tries the in-app dialog before the store page', () => {
  assert.match(source, /commentManager\.showCommentDialog\(context\)/);
  assert.match(source, /productViewManager\.loadProduct\(context, \{ parameters: \{ bundleName: APP_BUNDLE_NAME \} \}/);
  const app = readFileSync(new URL('../../AppScope/app.json5', import.meta.url), 'utf8');
  assert.match(app, /"bundleName": "com\.wallpaperengine\.probe"/);
  assert.match(source, /APP_BUNDLE_NAME: string = 'com\.wallpaperengine\.probe'/);
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url));
  assert.match(index, /Text\('去应用市场评分'\)/);
  assert.match(index, /\.onClick\(\(\) => \{ this\.openAppRating\(\); \}\)/);
  assert.match(index, /评分 应用市场 好评/);
  assert.match(index, /Text\(APP_RELEASE_VERSION\)\.fontSize\(12\)/);
});
