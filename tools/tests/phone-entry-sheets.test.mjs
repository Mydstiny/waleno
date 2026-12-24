import assert from 'node:assert/strict';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';

const page = readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets', import.meta.url));
const preview = readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets', import.meta.url));
const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url));
const segmented = readEtsSource(new URL('../../entry/src/main/ets/components/WpSegmented.ets', import.meta.url));

test('phone conversion merges overlapping controls into entries and keeps Pad sections', () => {
  const controls = methodBody(page, 'private controls() {');
  assert.match(controls, /if \(this\.pageLandscape\) \{[\s\S]*this\.frameSection\(\)[\s\S]*\} else \{[\s\S]*this\.phoneEntries\(\)/);
  const kinds = methodBody(page, 'private entryKinds(): string[] {');
  assert.match(kinds, /\['source', 'frame', 'timing', 'rate'\]/);
  for (const body of ['this.sourceBody()', 'this.frameBody()', 'this.timingBody()', 'this.qualityControls()']) {
    assert.ok(methodBody(page, 'private entrySheetContent() {').includes(body), body);
  }
});

test('entry sheets fit their content, close when generating and never crash the numeric transition', () => {
  assert.match(page, /bindSheet\(\$\$this\.entrySheetShown, this\.entrySheetContent\(\), \{\s*height: SheetSize\.FIT_CONTENT/);
  assert.match(methodBody(page, 'private async generate(): Promise<void> {'), /this\.entrySheetShown = false;/);
  assert.doesNotMatch(page, /new NumericTextTransition\(\)/);
  assert.match(page, /new NumericTextTransition\(\{ flipDirection: FlipDirection\.DOWN/);
});

test('segmented choices slide with a spring and conversion, length, canvas orientation and output quality use it', () => {
  assert.match(segmented, /animateTo\(LiquidMotion\.spring\([\s\S]*?this\.shown = index;/);
  assert.match(segmented, /\.translate\(\{ x: this\.pillX\(\) \}\)/);
  assert.equal((page.match(/WpSegmented\(\{/g) ?? []).length, 5);
});

test('preview folds image exports into one capsule and settings collapses capability on phones', () => {
  assert.doesNotMatch(preview, /label: '导出为图片、GIF 或 WebP'/);
  assert.match(preview, /Text\('更多导出'\)/);
  assert.match(preview, /\.layoutWeight\(1\.3\)/);
  const capability = methodBody(index, '@Builder private motionCapabilitySettingsContent(): void {');
  assert.match(capability, /if \(this\.bp\(\) === 'sm'\) \{/);
  assert.match(capability, /openSettingsSheet\(SETTINGS_SHEET_MOTION_CAPABILITY\)/);
  assert.match(capability, /this\.motionCapabilityDetail\(\)/);
});
