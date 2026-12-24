import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const sourceRoot = new URL('../../entry/src/main/ets/', import.meta.url);
const guardedFiles = [
  'entryability/EntryAbility.ets',
  'services/ApiClient.ets',
  'services/DiagnosticsService.ets',
  'services/LocalWallpaperStore.ets',
  'services/MediaSaveService.ets',
  'services/SteamAuthService.ets',
  'services/WallpaperApplyService.ets',
  'components/SteamLibraryBridge.ets',
  'components/SteamLoginSheet.ets',
  'scene/SceneParser.ets',
  'pages/DetailPage.ets',
  'pages/FavoritesPage.ets',
  'pages/Index.ets',
  'pages/MyWallpapersPage.ets',
  'pages/ProfilePage.ets',
  'pages/RecentWallpapersPage.ets',
  'pages/SceneRendererPage.ets',
  'pages/SearchPage.ets',
];

// 只检查实际入口使用的源码；pages 目录内的历史未跟踪服务副本不参与验收。
test('production logs omit titles, paths, URLs and raw errors', () => {
  let logCount = 0;
  for (const relativePath of guardedFiles) {
    const source = readEtsSource(new URL(relativePath, sourceRoot), 'utf8');
    const calls = source.matchAll(/hilog\.(?:debug|info|warn|error|fatal)\([\s\S]*?\);/g);
    for (const [call] of calls) {
      logCount++;
      assert.doesNotMatch(call, /JSON\.stringify\(/, relativePath);
      assert.doesNotMatch(call, /\.(?:message|title|fileName|filePath|routeUrl|previewUrl|steamId)\b/, relativePath);
      assert.doesNotMatch(call, /\$\{(?:this\.)?(?:url|uri|fileName|steamUrl|webUrl|pageUrl|errorMessage|workshopId|path)\}/, relativePath);
      assert.doesNotMatch(call, /\$\{(?:verificationError|refreshError)\./, relativePath);
    }
  }
  assert.ok(logCount > 50, 'guard must inspect actual logging calls');
});

// 执行与 HAP 编译共用的原始函数，只移除类型；不维护第二份过滤实现。
const apiSource = readEtsSource(new URL('services/ApiClient.ets', sourceRoot), 'utf8');
const functionStart = apiSource.indexOf('function safeLogPath(');
const functionEnd = apiSource.indexOf('/** 执行 HTTP DELETE 请求。 */', functionStart);
assert.ok(functionStart >= 0 && functionEnd > functionStart);
const safeLogPath = runInNewContext(
  stripTypeScriptTypes(apiSource.slice(functionStart, functionEnd)) + '\nsafeLogPath;',
  {},
  { filename: fileURLToPath(new URL('services/ApiClient.ets', sourceRoot)) },
);

test('API logs keep only endpoint categories', () => {
  assert.equal(safeLogPath('/api/v1/config'), '/api/v1/config');
  assert.equal(safeLogPath('/api/v1/workshop/search?q=private-search#private-fragment'), '/api/v1/workshop/search');
  assert.equal(safeLogPath('/api/v1/workshop/items/private-item'), '/api/v1/workshop/items/:id');
  assert.equal(safeLogPath('/api/v1/workshop/tasks/private-task?token=private-token'), '/api/v1/workshop/tasks/:id');
  assert.equal(safeLogPath('/api/v1/workshop/download#private-fragment'), '/api/v1/workshop/download');
  assert.equal(safeLogPath('/api/v1/unknown/private-input'), '[redacted endpoint]');
});

test('GET and POST both use the endpoint filter', () => {
  assert.match(apiSource, /const logPath: string = safeLogPath\(path\);/);
  assert.match(apiSource, /POST \$\{safeLogPath\(path\)\}/);
  assert.doesNotMatch(apiSource, /POST \$\{path\}/);
});

test('diagnostics keep only a fixed error category', () => {
  const diagnosticsSource = readEtsSource(new URL('services/DiagnosticsService.ets', sourceRoot), 'utf8');
  assert.match(diagnosticsSource, /const REDACTED_ERROR_LABEL: string = 'API request failed';/);
  assert.match(diagnosticsSource, /sanitizedLog\(_message: string\): void/);
  assert.match(diagnosticsSource, /trackApiError\(_message: string\): void/);
  assert.doesNotMatch(diagnosticsSource, /this\._lastError = message;/);
});

test('Steam identity persistence accepts only standard SteamID64 values', () => {
  const steamAuthSource = readEtsSource(new URL('services/SteamAuthService.ets', sourceRoot), 'utf8');
  const functionStart = steamAuthSource.indexOf('const STEAM_ID_PATTERN');
  const functionEnd = steamAuthSource.indexOf('/**\n * 生成 Steam OpenID 登录 URL。', functionStart);
  assert.ok(functionStart >= 0 && functionEnd > functionStart);
  const { isValidSteamId } = runInNewContext(
    stripTypeScriptTypes(
      steamAuthSource.slice(functionStart, functionEnd).replace(/\bexport\s+/g, '')
        + '\n({ isValidSteamId });',
    ),
    {},
    { filename: fileURLToPath(new URL('services/SteamAuthService.ets', sourceRoot)) },
  );
  assert.equal(isValidSteamId('76561197960265728'), true);
  assert.equal(isValidSteamId('1234567890123456'), false);
  assert.equal(isValidSteamId('7656119796026572x'), false);
  assert.equal(isValidSteamId(''), false);
});

test('Steam auth does not read Cookie text from the WebView jar', () => {
  const steamAuthSource = readEtsSource(new URL('services/SteamAuthService.ets', sourceRoot), 'utf8');
  assert.doesNotMatch(steamAuthSource, /fetchCookieSync/);
  assert.match(steamAuthSource, /clearAllCookiesSync/);
});
