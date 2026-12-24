import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperExifService.ets', import.meta.url),
  'utf8',
);
const functions = runInNewContext(
  stripTypeScriptTypes(
    source.replace(/^import[^\n]*;\r?\n/gm, '').replace(/\bexport\s+/g, '') +
      '\n({normalizeExifOrientation, exifSwapsAxes, orientedImageSize, sourceDecodeSize, mapOrientedRectToSource});',
  ),
  {},
);

test('ImageKit EXIF labels and numeric values normalize to the supported 1..8 range', () => {
  const labels = ['Top-left', 'Top-right', 'Bottom-right', 'Bottom-left',
    'Left-top', 'Right-top', 'Right-bottom', 'Left-bottom'];
  for (const [index, label] of labels.entries()) {
    assert.equal(functions.normalizeExifOrientation(label), index + 1, label);
  }
  assert.equal(functions.normalizeExifOrientation(' Right-top '), 6);
  assert.equal(functions.normalizeExifOrientation('6'), 6);
  assert.equal(functions.normalizeExifOrientation('Unknown Value 8'), 8);
  assert.equal(functions.normalizeExifOrientation(''), 1);
  assert.equal(functions.normalizeExifOrientation('Unknown Value 12'), 1);
});

test('EXIF quarter-turn orientations swap the visible axes', () => {
  assert.equal(functions.exifSwapsAxes(1), false);
  assert.equal(functions.exifSwapsAxes(6), true);
  assert.equal(JSON.stringify(functions.orientedImageSize(4000, 2000, 6)), JSON.stringify({ width: 2000, height: 4000 }));
  assert.equal(JSON.stringify(functions.sourceDecodeSize(1080, 1920, 6)), JSON.stringify({ width: 1920, height: 1080 }));
});

test('EXIF orientation maps a visible crop back into source pixels', () => {
  const mapped = functions.mapOrientedRectToSource(
    { x: 100, y: 200, width: 800, height: 1200 },
    4000,
    2000,
    6,
  );
  assert.equal(JSON.stringify(mapped), JSON.stringify({ x: 200, y: 1100, width: 1200, height: 800 }));
});

test('EXIF mapping clamps a malformed crop to the source bounds', () => {
  const mapped = functions.mapOrientedRectToSource(
    { x: -100, y: -100, width: 99999, height: 99999 },
    4000,
    2000,
    1,
  );
  assert.equal(JSON.stringify(mapped), JSON.stringify({ x: 0, y: 0, width: 4000, height: 2000 }));
});
