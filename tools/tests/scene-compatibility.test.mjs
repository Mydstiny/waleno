import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { loadEtsModule } from './ets-module.mjs';

const mod = await loadEtsModule(fileURLToPath(new URL('../../entry/src/main/ets/scene/SceneCompatibility.ets', import.meta.url)));

function fact(kind, assetPath, assetResolved, passCount = 0, visible = true) {
  const f = new mod.SceneLayerFact();
  f.kind = kind;
  f.assetPath = assetPath;
  f.assetResolved = assetResolved;
  f.passCount = passCount;
  f.visible = visible;
  return f;
}

test('T36: basic preview with a real bitmap layer is readyWithLimitations, not UNSUPPORTED or full support', () => {
  const report = mod.buildSceneCompatibilityReport([
    fact('image', 'materials/bg.png', true, 2),
    fact('particle', '', false),
  ], 1);
  assert.equal(report.status, mod.SCENE_STATUS_READY_WITH_LIMITATIONS);
  assert.equal(report.renderableImages, 1);
  assert.equal(report.shaderLayers, 1);
  assert.equal(report.particles, 1);
  assert.equal(report.parallaxDeclared, true);
  assert.ok(report.limitations.some((t) => t.includes('shader')));
  assert.ok(report.limitations.some((t) => t.includes('粒子为简化近似')));
  assert.ok(report.limitations.some((t) => t.includes('视差未接入传感器')));
});

test('T07: real WE scene layers pointing at model/material json are not displayed and yield missingAssets', () => {
  const report = mod.buildSceneCompatibilityReport([
    fact('image', 'models/background.json', true),
    fact('image', 'models/glow.json', true),
  ], 0);
  assert.equal(report.status, mod.SCENE_STATUS_MISSING_ASSETS);
  assert.equal(report.materialImages, 2);
  assert.equal(report.renderableImages, 0);
  assert.ok(report.limitations[0].includes('材质/模型解析'));
});

test('missing raster assets, hidden layers and unknown objects are reported separately', () => {
  const report = mod.buildSceneCompatibilityReport([
    fact('image', 'a.png', false),
    fact('image', 'b.png', true, 0, false),
    fact('unknown', '', false),
    fact('sound', 's.mp3', true),
  ], 0);
  assert.equal(report.status, mod.SCENE_STATUS_MISSING_ASSETS);
  assert.equal(report.missingImages, 1);
  assert.equal(report.renderableImages, 0);
  assert.equal(report.unknownObjects, 1);
  assert.equal(report.sounds, 1);
  assert.ok(report.limitations.some((t) => t.includes('音频仅可播放')));
});

test('raster/material path helpers are case-insensitive and do not treat json as images', () => {
  assert.equal(mod.isRasterImagePath('X/Y.JPG'), true);
  assert.equal(mod.isRasterImagePath('scene.json'), false);
  assert.equal(mod.isMaterialDescriptorPath('models/a.JSON'), true);
  assert.equal(mod.isRenderableImageFact(fact('image', 'a.webp', true)), true);
  assert.equal(mod.isRenderableImageFact(fact('particle', 'a.webp', true)), false);
});
