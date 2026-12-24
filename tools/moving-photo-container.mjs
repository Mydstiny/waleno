#!/usr/bin/env node
/** Single-file Motion Photo research fixtures; device recognition is a separate gate.
 * Google profile: https://developer.android.com/media/platform/motion-photo-format
 * OpenHarmony byte layout: MovingPhotoFileUtils::MergeFile / WriteExtraData / GetMovingPhotoDetailedSize,
 * multimedia_media_library commit ad09a5f888ed78c2c46f5c218fa144ef6774e8e9.
 */
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

export const CONTAINER_LIMITS = Object.freeze({ imageBytes: 16 * 1024 * 1024, videoBytes: 64 * 1024 * 1024 });
const XMP_ID = Buffer.from('http://ns.adobe.com/xap/1.0/\0', 'ascii');
const EXTENDED_XMP_ID = Buffer.from('http://ns.adobe.com/xmp/extension/\0', 'ascii');
const hash = (bytes) => crypto.createHash('sha256').update(bytes).digest('hex');
const fail = (message) => { throw new Error(message); };

/** Walk JPEG markers, including escaped entropy bytes and multiple scans.
 * A naive FF D9 search can stop inside EXIF/XMP or compressed data.
 */
export function inspectJpeg(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 4 || bytes.readUInt16BE(0) !== 0xffd8) fail('Expected JPEG SOI');
  let offset = 2;
  let inScan = false;
  let scans = 0;
  let width = 0;
  let height = 0;
  let hasXmp = false;
  while (offset < bytes.length) {
    if (inScan) {
      while (offset < bytes.length && bytes[offset] !== 0xff) offset++;
      if (offset >= bytes.length) fail('JPEG scan has no terminating marker');
    } else if (bytes[offset] !== 0xff) fail('Invalid JPEG marker boundary');
    while (offset < bytes.length && bytes[offset] === 0xff) offset++;
    if (offset >= bytes.length) fail('Truncated JPEG marker');
    const marker = bytes[offset++];
    if (inScan && (marker === 0 || (marker >= 0xd0 && marker <= 0xd7))) continue;
    inScan = false;
    if (marker === 0xd9) {
      if (scans === 0 || width === 0 || height === 0) fail('JPEG has no frame/scan');
      return { imageBytes: offset, width, height, hasXmp };
    }
    if (marker === 0 || marker === 0xd8 || (marker >= 0xd0 && marker <= 0xd7)) fail('Unexpected JPEG marker');
    if (marker === 1) continue;
    if (offset + 2 > bytes.length) fail('Truncated JPEG segment length');
    const length = bytes.readUInt16BE(offset);
    if (length < 2 || length > bytes.length - offset) fail('Truncated JPEG segment');
    const body = bytes.subarray(offset + 2, offset + length);
    if (marker === 0xe1 && (body.subarray(0, XMP_ID.length).equals(XMP_ID) ||
      body.subarray(0, EXTENDED_XMP_ID.length).equals(EXTENDED_XMP_ID))) hasXmp = true;
    if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) {
      if (body.length < 6) fail('Truncated JPEG frame header');
      height = body.readUInt16BE(1); width = body.readUInt16BE(3);
      if (width === 0 || height === 0 || width > 8192 || height > 8192) fail('JPEG dimensions exceed fixture bounds');
    }
    offset += length;
    if (marker === 0xda) { inScan = true; scans++; }
  }
  fail('JPEG has no EOI');
}

/** Container checks only. Use an independent decoder for codec/frame validation. */
export function inspectMp4(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 24) fail('MP4 is too short');
  let offset = 0;
  const boxes = [];
  while (offset < bytes.length) {
    if (bytes.length - offset < 8) fail('Truncated MP4 box');
    let size = bytes.readUInt32BE(offset);
    const type = bytes.toString('ascii', offset + 4, offset + 8);
    let header = 8;
    if (size === 1) {
      if (bytes.length - offset < 16) fail('Truncated extended MP4 box');
      const extended = bytes.readBigUInt64BE(offset + 8);
      if (extended > BigInt(Number.MAX_SAFE_INTEGER)) fail('MP4 box size is too large');
      size = Number(extended); header = 16;
    } else if (size === 0) size = bytes.length - offset;
    if (size < header || size > bytes.length - offset) fail('Invalid MP4 box size');
    if (type === 'mdat' && size === header) fail('Empty MP4 media data');
    boxes.push(type); offset += size;
  }
  if (boxes[0] !== 'ftyp' || !boxes.includes('moov') || !boxes.includes('mdat')) fail('MP4 requires ftyp, moov and mdat');
  return { boxes, videoBytes: bytes.length };
}

function validateInputs(image, video) {
  if (image.length > CONTAINER_LIMITS.imageBytes || video.length > CONTAINER_LIMITS.videoBytes) fail('Fixture exceeds size bounds');
  const jpeg = inspectJpeg(image);
  if (jpeg.imageBytes !== image.length) fail('Input JPEG already has trailing data');
  inspectMp4(video);
  return jpeg;
}

export function buildGoogleMotionPhoto(image, video, presentationTimestampUs = 0) {
  const jpeg = validateInputs(image, video);
  if (jpeg.hasXmp) fail('Input JPEG already contains XMP; use a clean generated cover');
  if (!Number.isSafeInteger(presentationTimestampUs) || presentationTimestampUs < -1 || presentationTimestampUs > 3000000) {
    fail('Presentation timestamp must be -1 or 0..3000000 microseconds');
  }
  const xml = `<x:xmpmeta xmlns:x="adobe:ns:meta/">` +
    `<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">` +
    `<rdf:Description rdf:about="" xmlns:Camera="http://ns.google.com/photos/1.0/camera/" ` +
    `xmlns:Container="http://ns.google.com/photos/1.0/container/" ` +
    `xmlns:Item="http://ns.google.com/photos/1.0/container/item/" ` +
    `Camera:MotionPhoto="1" Camera:MotionPhotoVersion="1" ` +
    `Camera:MotionPhotoPresentationTimestampUs="${presentationTimestampUs}">` +
    `<Container:Directory><rdf:Seq>` +
    `<rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" Item:Length="0"/></rdf:li>` +
    `<rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="${video.length}"/></rdf:li>` +
    `</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>`;
  const payload = Buffer.concat([XMP_ID, Buffer.from(xml, 'utf8')]);
  if (payload.length + 2 > 0xffff) fail('XMP exceeds JPEG APP1 size');
  const app1 = Buffer.alloc(4);
  app1.writeUInt16BE(0xffe1, 0); app1.writeUInt16BE(payload.length + 2, 2);
  const primary = Buffer.concat([image.subarray(0, 2), app1, payload, image.subarray(2)]);
  const bytes = Buffer.concat([primary, video]);
  return { bytes, report: {
    profile: 'google-motion-photo-1.0', imageBytes: primary.length, videoOffset: primary.length,
    videoBytes: video.length, totalBytes: bytes.length, width: jpeg.width, height: jpeg.height,
    presentationTimestampUs, imageInputSha256: hash(image), videoSha256: hash(video), sha256: hash(bytes),
    validation: 'container structure only; independent image/video decoding still required',
    harmonyGalleryAccepted: false, systemWallpaperPlaybackVerified: false,
  } };
}

/** OpenHarmony's ordinary v3 live-photo form. The final LIVE length excludes the
 * last two 20-byte fields; it includes the video and the preceding version field.
 * Cover zero uses the official v3_f0 / 0:0 tags. Nonzero cover-frame selection is
 * intentionally unsupported because frame index must follow actual video PTS.
 */
export function buildOpenHarmonyMotionPhoto(image, video, presentationTimestampUs = 0) {
  const jpeg = validateInputs(image, video);
  if (presentationTimestampUs !== 0) fail('OpenHarmony profile currently supports only timestamp 0');
  const field = (text) => Buffer.from(text.padEnd(20, ' '), 'ascii');
  const trailer = Buffer.concat([field('v3_f0'), field('0:0'), field(`LIVE_${video.length + 20}`)]);
  const bytes = Buffer.concat([image, video, trailer]);
  return { bytes, report: {
    profile: 'openharmony-live-photo-v3', imageBytes: image.length, videoOffset: image.length,
    videoBytes: video.length, extraDataBytes: trailer.length, totalBytes: bytes.length,
    width: jpeg.width, height: jpeg.height, presentationTimestampUs, coverFrameIndex: 0,
    playbackRangeMs: [0, 0], liveTagValue: video.length + 20,
    imageInputSha256: hash(image), videoSha256: hash(video), sha256: hash(bytes),
    layoutSource: 'https://github.com/openharmony/multimedia_media_library/blob/' +
      'ad09a5f888ed78c2c46f5c218fa144ef6774e8e9/' +
      'frameworks/innerkitsimpl/media_library_helper/src/moving_photo_file_utils.cpp',
    validation: 'source-derived container structure only; image/video decoding and device import are separate gates',
    harmonyGalleryAccepted: false, systemWallpaperPlaybackVerified: false,
  } };
}

function readBounded(file, limit) {
  const fd = fs.openSync(file, 'r');
  try {
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size < 1 || stat.size > limit) fail('Input must be a regular file within size bounds');
    const data = Buffer.alloc(stat.size);
    let offset = 0;
    while (offset < data.length) {
      const count = fs.readSync(fd, data, offset, data.length - offset, offset);
      if (count <= 0) fail('Input truncated while reading');
      offset += count;
    }
    if (fs.fstatSync(fd).size !== data.length) fail('Input changed size while reading');
    return data;
  } finally { fs.closeSync(fd); }
}

export function main(argv) {
  const options = {};
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i];
    if (!['--image', '--video', '--output', '--timestamp-us', '--profile'].includes(key) || !argv[i + 1] || options[key]) fail('Invalid or duplicate argument');
    options[key] = argv[i + 1];
  }
  if (!options['--image'] || !options['--video'] || !options['--output']) {
    fail('Usage: node tools/moving-photo-container.mjs --image cover.jpg --video clip.mp4 --output sampleMP.jpg [--profile google|openharmony] [--timestamp-us 0]');
  }
  const profile = options['--profile'] ?? 'google';
  if (profile !== 'google' && profile !== 'openharmony') fail('Profile must be google or openharmony');
  const output = path.resolve(options['--output']);
  if (profile === 'google' && !/^[^\s/\\][^/\\]*MP\.(?:JPG|jpg|JPEG|jpeg)$/.test(path.basename(output))) fail('Google profile output name must end in MP.jpg or MP.jpeg');
  if (profile === 'openharmony' && !/^[^\s/\\][^/\\]*\.(?:jpg|jpeg)$/i.test(path.basename(output))) fail('OpenHarmony profile output name must end in .jpg or .jpeg');
  const image = readBounded(options['--image'], CONTAINER_LIMITS.imageBytes);
  const video = readBounded(options['--video'], CONTAINER_LIMITS.videoBytes);
  const build = profile === 'google' ? buildGoogleMotionPhoto : buildOpenHarmonyMotionPhoto;
  const { bytes, report } = build(image, video, Number(options['--timestamp-us'] ?? 0));
  fs.writeFileSync(output, bytes, { flag: 'wx', mode: 0o600 });
  return { output, ...report };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { process.stdout.write(`${JSON.stringify(main(process.argv.slice(2)), null, 2)}\n`); }
  catch (error) { process.stderr.write(`${error.message}\n`); process.exitCode = 1; }
}
