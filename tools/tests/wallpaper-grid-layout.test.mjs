import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource, methodBody } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const grid = readEtsSource(new URL('../../entry/src/main/ets/components/WallpaperGrid.ets', import.meta.url),
  'utf8',
);
const card = readEtsSource(new URL('../../entry/src/main/ets/components/WallpaperCard.ets', import.meta.url),
  'utf8',
);

test('workshop grid tracks and spacer span agree across runtime breakpoint changes', () => {
  const methods = ['  private gridLastColumnIndex(): number {', '  private gridColumns(): string {']
    .map((signature) => methodBody(grid, signature)).join('\n');
  const geometry = runInNewContext(stripTypeScriptTypes(
    `class GridGeometry { currentBreakpoint: string = 'sm';\n${methods}\n}\nnew GridGeometry();`,
  ));
  for (const [breakpoint, expected] of [['sm', 2], ['md', 3], ['lg', 4], ['xl', 5], ['sm', 2]]) {
    geometry.currentBreakpoint = breakpoint;
    assert.equal(geometry.gridColumns().split(' ').length, expected);
    assert.equal(geometry.gridLastColumnIndex(), expected - 1);
  }
});

test('shared workshop cards expose bounded press feedback and clear it on exit', () => {
  assert.match(card, /@State cardPressed: boolean = false;/);
  assert.match(card, /aboutToDisappear\(\): void \{[\s\S]*this\.cardPressed = false;/);
  assert.match(card, /\.scale\(\{[\s\S]*this\.cardPressed \? 0\.985 : 1/);
  assert.match(card, /AppMotion\.press/);
  assert.match(card, /\.onTouch\(\(event: TouchEvent\): void => \{[\s\S]*TouchType\.Down[\s\S]*this\.cardPressed = true[\s\S]*TouchType\.Up \|\| event\.type === TouchType\.Cancel[\s\S]*this\.cardPressed = false/);
});

test('workshop grid and skeleton loading use shared motion tokens', () => {
  assert.match(grid, /import \{ AppMotion \} from '\.\.\/common\/Theme';/);
  assert.match(grid, /duration: LiquidMotion\.duration\(AppMotion\.gridEnter\)/);
  const skeleton = readEtsSource(new URL('../../entry/src/main/ets/components/SkeletonLoader.ets', import.meta.url),
    'utf8',
  );
  assert.match(skeleton, /duration: AppMotion\.skeleton/);
});
