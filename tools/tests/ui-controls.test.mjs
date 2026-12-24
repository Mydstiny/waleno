import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const button = readEtsSource(new URL('../../entry/src/main/ets/components/WpButton.ets', import.meta.url), 'utf8',
);
const iconButton = readEtsSource(new URL('../../entry/src/main/ets/components/WpIconButton.ets', import.meta.url), 'utf8',
);

test('shared buttons expose disabled state to ArkUI and accessibility focus', () => {
  assert.match(button, /\.enabled\(this\.isEnabled\)/);
  assert.match(button, /\.accessibilityText\(this\.accessibilityLabel\.length > 0/);
  assert.match(button, /if \(this\.isEnabled && this\.onPress\)/);
  assert.match(iconButton, /\.enabled\(this\.isEnabled\)/);
  assert.match(iconButton, /\.accessibilityText\(this\.accessibilityLabel\)/);
  assert.match(iconButton, /if \(this\.isEnabled && this\.onPress\)/);
});
