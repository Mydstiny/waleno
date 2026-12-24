import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/services/SteamAuthService.ets', import.meta.url),
  'utf8',
);
const parserStart = source.indexOf('export function parseSteamPublicProfileHtml');
const parserEnd = source.indexOf('function isSteamReturnUrl', parserStart);
assert.ok(parserStart >= 0 && parserEnd > parserStart);
// 解析器依赖文件前部定义的 emptySteamProfileExtras，一并放入沙箱。
const extrasStart = source.indexOf('export function emptySteamProfileExtras');
const extrasEnd = source.indexOf('/** 用户信息 */', extrasStart);
assert.ok(extrasStart >= 0 && extrasEnd > extrasStart);
const { parseSteamPublicProfileHtml } = runInNewContext(
  stripTypeScriptTypes(
    (source.slice(extrasStart, extrasEnd) + source.slice(parserStart, parserEnd)).replace(/\bexport\s+/g, '')
      + '\n({ parseSteamPublicProfileHtml });',
  ),
  {
    STEAM_ASSET_URL_PATTERN: /^https:\/\/(?:avatars(?:\.[a-z0-9-]+)*\.steamstatic\.com|community\.akamai\.steamstatic\.com|steamstatic\.com|(?:images\.)?steamusercontent\.com|steamuserimages-a\.akamaihd\.net|steamcdn-a\.akamaihd\.net)(?:\/|$)/i,
  },
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/services/SteamAuthService.ets', import.meta.url)) },
);

test('Steam profile fallback does not fabricate a display name', () => {
  assert.match(source, /const fallback: SteamPublicProfileInfo = \{[\s\S]*displayName: ''/);
  assert.doesNotMatch(source, /displayName:\s*`Steam用户_\$\{/);
  assert.match(source, /displayName: resolvedName\.length > 0 \? resolvedName : fallback\.displayName/);
  assert.match(source, /authoritative\?: boolean/);
  assert.match(source, /const authoritative: boolean = profile\.authoritative === true/);
});

test('Steam profile assets are restricted to official CDN hosts', () => {
  assert.match(source, /const STEAM_ASSET_URL_PATTERN: RegExp/);
  assert.match(source, /\(\?:\[a-z0-9-\]\+\\\.\)\*steamstatic/);
  assert.match(source, /steamuserimages-a.*akamaihd/);
  assert.match(source, /return STEAM_ASSET_URL_PATTERN\.test\(normalized\) \? normalized : ''/);
});

test('Steam public profile refresh follows the configured Workshop access source', () => {
  assert.match(source, /DEFAULT_STEAM_COMMUNITY_BASE_URL: string = 'https:\/\/steamcommunity\.com'/);
  assert.match(source, /AppStorage\.get<string>\('steamCommunityBaseUrl'\)/);
  assert.match(source, /configuredSteamProfileUrl\(steamId\)/);
  assert.match(source, /configuredSteamProfileUrl\(steamId, true\)/);
  assert.match(source, /ProxyHttpPolicy\.proxyForUrl\(profileUrl\)/);
  assert.match(source, /OpenID 验签仍固定使用官方端点/);
});

test('Steam profile HTML parser returns display data, badges and avatar frame safely', () => {
  const html = '<span class="actual_persona_name">测试 &amp; 用户</span>'
    + '<div class="playerAvatar"><img srcset="https://avatars.steamstatic.com/a_medium.jpg 1x, '
    + 'https://avatars.steamstatic.com/a_full.jpg 2x" /></div>'
    + '<div class="friendPlayerLevelNum">42</div>'
    + '<div class="profile_badges_badge"><img src="https://steamcdn-a.akamaihd.net/badge.png" />'
    + '<div class="profile_badges_badge_title">收藏家</div></div>'
    + '<div class="profile_avatar_frame"><img data-src="https://steamstatic.com/frame.png" /></div>';
  const parsed = parseSteamPublicProfileHtml(html);
  assert.equal(parsed.displayName, '测试 & 用户');
  assert.equal(parsed.avatarUrl, 'https://avatars.steamstatic.com/a_full.jpg');
  assert.equal(parsed.profileLevel, 42);
  assert.equal(parsed.badgeCount, 1);
  assert.deepEqual(JSON.parse(JSON.stringify(parsed.badges)), [
    { imageUrl: 'https://steamcdn-a.akamaihd.net/badge.png', title: '收藏家' },
  ]);
  assert.equal(parsed.avatarFrameUrl, 'https://steamstatic.com/frame.png');
});

test('Steam profile HTML parser rejects untrusted avatar hosts and empty identity', () => {
  const parsed = parseSteamPublicProfileHtml(
    '<div class="playerAvatar"><img src="https://evil.example/avatar_full.jpg" /></div>',
  );
  assert.equal(parsed.displayName, '');
  assert.equal(parsed.avatarUrl, '');
  assert.equal(parsed.badgeCount, 0);
});

test('Steam profile parser keeps responsive badge and avatar-frame assets', () => {
  const html = '<span class="actual_persona_name">Responsive User</span>'
    + '<div class="profile_badges_badge"><img srcset="//steamcdn-a.akamaihd.net/badge-small.png 1x, '
    + 'https://steamcdn-a.akamaihd.net/badge-large.png 2x" />'
    + '<div class="profile_badges_badge_title">创作者</div></div>'
    + '<div class="profile_avatar_frame"><img data-original="//steamstatic.com/frame-responsive.png" /></div>';
  const parsed = parseSteamPublicProfileHtml(html);
  assert.equal(parsed.badgeCount, 1);
  assert.deepEqual(JSON.parse(JSON.stringify(parsed.badges)), [
    { imageUrl: 'https://steamcdn-a.akamaihd.net/badge-small.png', title: '创作者' },
  ]);
  assert.equal(parsed.avatarFrameUrl, 'https://steamstatic.com/frame-responsive.png');
});

test('Steam profile parser keeps CSS background avatar-frame assets', () => {
  const html = '<span class="actual_persona_name">CSS Frame User</span>'
    + '<div class="profile_avatar_frame" style="background-image: url(\'https://steamstatic.com/frame-css.png\')"></div>';
  const parsed = parseSteamPublicProfileHtml(html);
  assert.equal(parsed.displayName, 'CSS Frame User');
  assert.equal(parsed.avatarFrameUrl, 'https://steamstatic.com/frame-css.png');
});

test('Steam profile refresh clears stale empty badge and frame data only after an authoritative read', () => {
  assert.match(source, /badgeCount: authoritative \? profile\.badgeCount : latest\.badgeCount/);
  assert.match(source, /badges: authoritative \? profile\.badges : latest\.badges/);
  assert.match(source, /avatarFrameUrl: authoritative \? profile\.avatarFrameUrl : latest\.avatarFrameUrl/);
  assert.match(source, /authoritative: authoritative/);
});
