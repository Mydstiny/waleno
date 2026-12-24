import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { globSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const sourceRoot = new URL('../../entry/src/main/ets/', import.meta.url);
const sourceRootPath = fileURLToPath(sourceRoot);
const manifest = readEtsSource(
  new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url),
  'utf8',
);

test('all mobile ArkTS page references are registered in main_pages.json', () => {
  const routes = new Set();
  for (const filePath of globSync(`${sourceRootPath}/**/*.ets`)) {
    const source = readEtsSource(filePath, 'utf8');
    for (const match of source.matchAll(/pages\/[A-Za-z0-9_]+/g)) {
      routes.add(match[0]);
    }
  }
  const missing = [...routes].filter((route) => !manifest.includes(`"${route}"`));
  assert.deepEqual(missing, []);
  assert.ok(manifest.includes('"pages/Index"'));
  assert.ok(manifest.includes('"pages/LocalWallpaperPreviewPage"'));
  assert.ok(manifest.includes('"pages/SandboxWebPage"'));
  assert.ok(manifest.includes('"pages/SceneRendererPage"'));
});
