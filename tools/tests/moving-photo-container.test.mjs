import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { buildGoogleMotionPhoto, buildOpenHarmonyMotionPhoto, CONTAINER_LIMITS,
  inspectJpeg, inspectMp4, main } from '../moving-photo-container.mjs';

const segment = (marker, body) => {
  const header = Buffer.alloc(4); header.writeUInt16BE(0xff00 | marker); header.writeUInt16BE(body.length + 2, 2);
  return Buffer.concat([header, body]);
};
// Structural fixtures are deliberately tiny; separate real-media validation uses Pillow/ffprobe.
function jpeg(extra = []) {
  return Buffer.concat([Buffer.from([0xff, 0xd8]), ...extra,
    segment(0xc0, Buffer.from([8, 0, 16, 0, 32, 1, 1, 0x11, 0])),
    segment(0xda, Buffer.from([1, 1, 0, 0, 63, 0])),
    Buffer.from([1, 2, 0xff, 0, 0xd9, 3, 0xff, 0xd0, 4, 0xff, 0xd9])]);
}
function box(type, body) {
  const head = Buffer.alloc(8); head.writeUInt32BE(body.length + 8); head.write(type, 4);
  return Buffer.concat([head, body]);
}
const video = () => Buffer.concat([box('ftyp', Buffer.from('isom\0\0\0\0isom')), box('moov', Buffer.from([0])), box('mdat', Buffer.from([7, 8, 9]))]);

test('JPEG boundaries ignore EOI-looking bytes in metadata and escaped/restart scan data', () => {
  const image = jpeg([segment(0xe2, Buffer.from([1, 0xff, 0xd9, 2]))]);
  const parsed = inspectJpeg(Buffer.concat([image, video()]));
  assert.equal(parsed.imageBytes, image.length);
  assert.deepEqual([parsed.width, parsed.height], [32, 16]);
  assert.equal(parsed.hasXmp, false);
});

test('Google container preserves JPEG scan and exact appended video with correctly sized XMP directory', () => {
  const image = jpeg(); const clip = video();
  const { bytes, report } = buildGoogleMotionPhoto(image, clip, 12345);
  const parsed = inspectJpeg(bytes);
  assert.equal(parsed.imageBytes, report.videoOffset);
  assert.equal(parsed.hasXmp, true);
  assert.deepEqual(bytes.subarray(report.videoOffset), clip);
  assert.equal(bytes.length, parsed.imageBytes + clip.length, 'Google output ends with MP4 and has no OpenHarmony trailer');
  const app1Size = bytes.readUInt16BE(4);
  assert.deepEqual(Buffer.concat([bytes.subarray(0, 2), bytes.subarray(4 + app1Size, report.videoOffset)]), image);
  const xml = bytes.toString('utf8', 6, 4 + app1Size);
  assert.match(xml, /MotionPhotoPresentationTimestampUs="12345"/);
  assert.match(xml, new RegExp(`Item:Semantic="MotionPhoto" Item:Length="${clip.length}"`));
  assert.equal(report.harmonyGalleryAccepted, false);
  assert.equal(report.systemWallpaperPlaybackVerified, false);
});

test('OpenHarmony fields and independently derived EOF boundaries preserve both original resources', () => {
  const image = jpeg(); const clip = video();
  const { bytes, report } = buildOpenHarmonyMotionPhoto(image, clip);
  assert.equal(bytes.subarray(-60, -40).toString('ascii'), 'v3_f0'.padEnd(20));
  assert.equal(bytes.subarray(-40, -20).toString('ascii'), '0:0'.padEnd(20));
  assert.equal(bytes.subarray(-60).includes(0), false, 'fixed fields contain ASCII spaces, not NUL padding');
  const live = /^LIVE_(\d+) +$/.exec(bytes.subarray(-20).toString('ascii'));
  assert.ok(live);
  const liveSize = Number(live[1]);
  assert.equal(liveSize, clip.length + 20, 'LIVE includes version, excludes playback and LIVE fields');
  assert.notEqual(liveSize, clip.length);
  assert.notEqual(liveSize, clip.length + 60);
  // Independent decoder follows the official EOF rule, without consulting the builder's report.
  const imageSize = bytes.length - liveSize - 40;
  const videoSize = bytes.length - imageSize - 60;
  assert.equal(inspectJpeg(bytes).imageBytes, imageSize);
  assert.deepEqual(bytes.subarray(0, imageSize), image);
  assert.deepEqual(bytes.subarray(imageSize, imageSize + videoSize), clip);
  assert.deepEqual(inspectMp4(bytes.subarray(imageSize, imageSize + videoSize)).boxes, ['ftyp', 'moov', 'mdat']);
  assert.equal(report.extraDataBytes, 60);
  assert.equal(report.coverFrameIndex, 0);
  assert.equal(report.harmonyGalleryAccepted, false);
  assert.equal(report.systemWallpaperPlaybackVerified, false);
});

test('OpenHarmony retains JPEG metadata but rejects existing appended data, non-JPEG and unsupported cover times', () => {
  const image = jpeg([segment(0xe1, Buffer.from('http://ns.adobe.com/xap/1.0/\0<x/>'))]);
  const { bytes } = buildOpenHarmonyMotionPhoto(image, video());
  assert.deepEqual(bytes.subarray(0, image.length), image, 'OpenHarmony does not rewrite existing JPEG markers');
  for (const input of [Buffer.from('unknown'), Buffer.from([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]),
    Buffer.concat([jpeg(), Buffer.from([0])]), Buffer.concat([jpeg(), video()]), bytes,
  ]) assert.throws(() => buildOpenHarmonyMotionPhoto(input, video()));
  for (const value of [-1, 1, 0.5, NaN, Infinity, '0']) {
    assert.throws(() => buildOpenHarmonyMotionPhoto(jpeg(), video(), value), /only timestamp 0/);
  }
});

test('OpenHarmony CLI accepts ordinary jpg names, keeps Google default and never overwrites inputs or outputs', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-live-container-'));
  try {
    const image = path.join(dir, 'cover.jpg'); const clip = path.join(dir, 'clip.mp4');
    const output = path.join(dir, 'single.jpg');
    fs.writeFileSync(image, jpeg()); fs.writeFileSync(clip, video());
    const args = ['--image', image, '--video', clip, '--output', output, '--profile', 'openharmony'];
    const report = main(args);
    assert.equal(report.profile, 'openharmony-live-photo-v3');
    assert.equal(fs.statSync(output).size, jpeg().length + video().length + 60);
    const original = fs.readFileSync(output);
    assert.throws(() => main(args), /EEXIST/);
    assert.deepEqual(fs.readFileSync(output), original);
    assert.throws(() => main(['--image', image, '--video', clip, '--output', image, '--profile', 'openharmony']), /EEXIST/);
    assert.deepEqual(fs.readFileSync(image), jpeg());
    assert.throws(() => main([...args.slice(0, 5), path.join(dir, 'invalid.png'), ...args.slice(6)]), /must end/);
    assert.throws(() => main([...args.slice(0, -1), 'huawei']), /Profile must/);
    assert.throws(() => main([...args.slice(0, -2)]), /Google profile/, 'omitting profile preserves Google naming rules');
    assert.throws(() => main([...args, '--timestamp-us', '1']), /only timestamp 0/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('CLI enforces both input size bounds before creating any output', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-live-size-'));
  try {
    const image = path.join(dir, 'cover.jpg'); const clip = path.join(dir, 'clip.mp4'); const output = path.join(dir, 'single.jpg');
    const args = ['--image', image, '--video', clip, '--output', output, '--profile', 'openharmony'];
    fs.writeFileSync(image, jpeg()); fs.writeFileSync(clip, video());
    fs.truncateSync(image, CONTAINER_LIMITS.imageBytes + 1);
    assert.throws(() => main(args), /size bounds/);
    assert.equal(fs.existsSync(output), false);
    fs.writeFileSync(image, jpeg());
    fs.truncateSync(clip, CONTAINER_LIMITS.videoBytes + 1);
    assert.throws(() => main(args), /size bounds/);
    assert.equal(fs.existsSync(output), false);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('truncated, non-JPEG, conflicting XMP and existing composite sources fail before output', () => {
  for (const image of [Buffer.from('not-jpeg'), jpeg().subarray(0, -1), Buffer.concat([jpeg(), video()]),
    jpeg([segment(0xe1, Buffer.from('http://ns.adobe.com/xap/1.0/\0<x/>'))]),
    jpeg([segment(0xe1, Buffer.from('http://ns.adobe.com/xmp/extension/\0x'))]),
  ]) assert.throws(() => buildGoogleMotionPhoto(image, video()));
  for (const value of [NaN, Infinity, 0.5, -2, 3000001]) assert.throws(() => buildGoogleMotionPhoto(jpeg(), video(), value));
});

test('MP4 walk rejects missing boxes, out-of-bounds boxes, giant extended sizes and empty payload', () => {
  assert.deepEqual(inspectMp4(video()).boxes, ['ftyp', 'moov', 'mdat']);
  const giant = Buffer.alloc(16); giant.writeUInt32BE(1); giant.write('mdat', 4); giant.writeBigUInt64BE(2n ** 63n, 8);
  for (const clip of [video().subarray(0, -1), Buffer.from('x'.repeat(32)),
    Buffer.concat([box('ftyp', Buffer.alloc(8)), box('mdat', Buffer.alloc(0))]),
    Buffer.concat([box('ftyp', Buffer.alloc(8)), giant]),
  ]) assert.throws(() => inspectMp4(clip));
});

test('CLI writes a single MP.jpg without overwriting existing data or accepting invalid output names', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-motion-container-'));
  try {
    const image = path.join(dir, 'cover.jpg'); const clip = path.join(dir, 'clip.mp4'); const output = path.join(dir, 'sampleMP.jpg');
    fs.writeFileSync(image, jpeg()); fs.writeFileSync(clip, video());
    const args = ['--image', image, '--video', clip, '--output', output];
    const report = main(args);
    assert.equal(fs.statSync(output).size, report.totalBytes);
    const original = fs.readFileSync(output);
    assert.throws(() => main(args), /EEXIST/);
    assert.deepEqual(fs.readFileSync(output), original);
    assert.throws(() => main([...args.slice(0, -1), path.join(dir, 'sample.jpg')]), /must end/);
    assert.throws(() => main([...args, '--output', output]), /duplicate/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
