import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const policySource = readEtsSource(new URL('../../entry/src/main/ets/services/FeedbackCommunityPolicy.ets', import.meta.url),
  'utf8',
);
const policy = runInNewContext(
  stripTypeScriptTypes(policySource.replace(/\bexport\s+/g, '') +
    '\n({ validateFeedbackCommunityManifest, feedbackCommunityImageUrl, isFeedbackCommunityManifestUrl, isFeedbackCommunityQrImageUrl });'),
  { Date, Math, Number, String, Object, encodeURIComponent },
  { filename: 'FeedbackCommunityPolicy.ets' },
);

const now = Date.UTC(2026, 9, 10);
const valid = {
  version: '20261009-01',
  issuedAt: now - 24 * 60 * 60 * 1000,
  expiresAt: now + 6 * 24 * 60 * 60 * 1000,
  qrImageUrl: 'https://lijiong.online/feedback/chanlian-20261009-01.jpg',
  joinUrl: '',
  title: '加入 QQ 反馈群',
  notice: '请使用 QQ 扫描。',
};

test('accepts the server manifest and appends its version to the image URL', () => {
  const result = policy.validateFeedbackCommunityManifest(valid, now);
  assert.equal(result.ok, true);
  assert.equal(result.manifest.groupNumber, '1080915572');
  assert.equal(
    policy.feedbackCommunityImageUrl(result.manifest),
    `${valid.qrImageUrl}?v=${valid.version}`,
  );
});

test('rejects expired, overlong, and untrusted QR resources', () => {
  assert.equal(policy.validateFeedbackCommunityManifest({ ...valid, expiresAt: now - 1 }, now).ok, false);
  assert.equal(policy.validateFeedbackCommunityManifest({ ...valid, expiresAt: valid.issuedAt + 8 * 24 * 60 * 60 * 1000 }, now).ok, false);
  assert.equal(policy.validateFeedbackCommunityManifest({ ...valid, qrImageUrl: 'https://example.com/qr.jpg' }, now).ok, false);
  assert.equal(policy.isFeedbackCommunityManifestUrl('https://lijiong.online/feedback/chanlian.json'), true);
  assert.equal(policy.isFeedbackCommunityQrImageUrl('https://lijiong.online/feedback/qr.jpg'), true);
  assert.equal(policy.isFeedbackCommunityQrImageUrl('https://example.com/qr.jpg'), false);
});

test('settings page exposes a feedback action and bundled Wallpaper Engine QR', () => {
  const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  const sheet = readEtsSource(new URL('../../entry/src/main/ets/components/FeedbackSettingsSheet.ets', import.meta.url), 'utf8');
  assert.match(index, /SETTINGS_SECTION_FEEDBACK/);
  assert.match(index, /FeedbackSettingsSheet\(/);
  assert.match(index, /lijiong1219@petalmail\.com/);
  assert.match(sheet, /app\.media\.wallpaper_feedback_qq/);
  assert.match(sheet, /1080915572/);
  assert.doesNotMatch(sheet, /刷新二维码|有效期|服务器维护|RemoteDesktop/);
});
