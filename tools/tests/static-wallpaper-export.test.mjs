import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

function code(path) {
  return readFileSync(new URL(path, import.meta.url), 'utf8')
    .replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport\s+/g, '');
}
const geometry = runInNewContext(stripTypeScriptTypes(
  code('../../entry/src/main/ets/services/WallpaperCropService.ets') +
  code('../../entry/src/main/ets/services/WallpaperExifService.ets') +
  ';({calculateWallpaperCrop,mapOrientedRectToSource,normalizeExifOrientation,orientedImageSize,sourceDecodeSize});'), {});
const service = stripTypeScriptTypes(code('../../entry/src/main/ets/services/FileDirectory.ets') +
  code('../../entry/src/main/ets/services/StaticWallpaperExportService.ets') +
  ';({prepareStaticWallpaper,removePreparedWallpaper});');
const context = { filesDir: '/app/files', cacheDir: '/app/cache' };
const original = '/app/files/wallpapers/owned.jpg';
const options = { viewportWidth: 900, viewportHeight: 1600, focusX: 1, focusY: 0, zoom: 2 };

// ImageKit/文件系统以窄接口替身运行真实服务与几何模块；不冒充真机编解码或图库验收。
function setup({ orientation = '1', width = 6000, height = 4000, packFailure = false, invalidReadback = false, afterPack = () => {} } = {}) {
  const events = [], decoded = [], packed = [], removed = [], directories = new Set();
  const api = runInNewContext(service, {
    ...geometry,
    hilog: { warn() {} },
    image: {
      PropertyKey: { ORIENTATION: 'Orientation' }, CropAndScaleStrategy: { CROP_FIRST: 1 },
      createImageSource(path) {
        if (path !== original) {
          assert.ok(path.startsWith('/app/cache/static-wallpaper/'));
          const { width: decW, height: decH } = decoded.at(-1).desiredSize;
          const turned = events.includes('rotate:90') || events.includes('rotate:270');
          return {
            async getImageInfo() {
              return { size: { width: (turned ? decH : decW) + (invalidReadback ? 1 : 0), height: turned ? decW : decH } };
            },
            async release() { events.push('release-readback'); },
          };
        }
        return {
          async getImageInfo() { return { size: { width, height } }; },
          async getImageProperty() { return orientation; },
          async createPixelMap(config) {
            decoded.push(structuredClone(config));
            return { async rotate(degrees) { events.push(`rotate:${degrees}`); },
              async flip(x, y) { events.push(`flip:${x}:${y}`); },
              async release() { events.push('release-pixels'); } };
          },
          async release() { events.push('release-source'); },
        };
      },
      createImagePacker() {
        return { async packToFile(_pixels, fd, config) {
          packed.push({ fd, config: structuredClone(config) });
          if (packFailure) throw new Error('encoder failed');
          afterPack();
        }, async release() { events.push('release-packer'); } };
      },
    },
    fileIo: {
      OpenMode: { CREATE: 1, TRUNC: 2, WRITE_ONLY: 4 },
      // 与真机一致：递归创建已存在的目录同样抛 13900015。
      mkdirSync(path) {
        if (directories.has(path)) throw Object.assign(new Error('File exists'), { code: 13900015 });
        directories.add(path);
      },
      listFileSync() { return []; },
      statSync(path) { return { size: 128, isDirectory: () => directories.has(path) }; },
      openSync(path) { assert.notEqual(path, original); events.push(`open:${path}`); return { fd: 7 }; },
      fsyncSync() { events.push('fsync'); },
      closeSync() { events.push('close'); }, unlinkSync(path) { removed.push(path); },
    },
  });
  return { ...api, events, decoded, packed, removed };
}

test('crop uses preview aspect, selected focus and zoom without querying wallpaper APIs', async () => {
  const h = setup();
  const result = await h.prepareStaticWallpaper(context, original, options, () => false);
  assert.equal(result.ok, true);
  assert.equal(result.width, 1125); assert.equal(result.height, 2000);
  assert.deepEqual(h.decoded[0].desiredRegion, { x: 4875, y: 0, size: { width: 1125, height: 2000 } });
  assert.equal(h.decoded[0].index, 0, 'animated sources export the first frame only');
  assert.equal(h.packed[0].config.format, 'image/png');
  assert.equal(h.removed.length, 0, 'ready cache survives until the authorized Gallery save');
  assert.deepEqual(h.events.slice(-6), ['fsync', 'close', 'release-packer', 'release-pixels', 'release-readback', 'release-source']);
});

test('a packed PNG with the wrong dimensions is removed before reaching the Gallery flow', async () => {
  const h = setup({ invalidReadback: true });
  const result = await h.prepareStaticWallpaper(context, original, options, () => false);
  assert.equal(result.ok, false);
  assert.equal(h.removed.length, 1);
  assert.notEqual(h.removed[0], original);
  assert.ok(h.events.includes('release-readback'));
});

test('EXIF quarter-turn restores upright pixels after a bounded source-coordinate decode', async () => {
  const h = setup({ orientation: 'Right-top' });
  const result = await h.prepareStaticWallpaper(context, original,
    { ...options, viewportWidth: 2, viewportHeight: 3, zoom: 1 }, () => false);
  assert.equal(result.ok, true); assert.equal(result.height, 4096); assert.equal(result.width, 2731);
  assert.deepEqual(h.decoded[0].desiredSize, { width: 4096, height: 2731 });
  assert.deepEqual(h.decoded[0].desiredRegion, { x: 0, y: 0, size: { width: 6000, height: 4000 } });
  assert.ok(h.events.includes('rotate:90'));
});

test('pack failure cleans partial output and all handles without falling back to the original', async () => {
  const h = setup({ packFailure: true });
  const result = await h.prepareStaticWallpaper(context, original, options, () => false);
  assert.equal(result.ok, false); assert.equal(result.path, ''); assert.equal(h.removed.length, 1);
  assert.ok(h.removed[0].startsWith('/app/cache/static-wallpaper/'));
  assert.deepEqual(h.events.slice(-4), ['close', 'release-packer', 'release-pixels', 'release-source']);
});

test('cancellation after decode releases pixels and never starts encoding', async () => {
  const h = setup();
  const result = await h.prepareStaticWallpaper(context, original, options, () => h.decoded.length > 0);
  assert.equal(result.ok, false); assert.equal(h.packed.length, 0);
  assert.ok(h.events.includes('release-pixels')); assert.ok(h.events.includes('release-source'));
});

test('invalid paths and missing viewport fail before decoding; cleanup rejects user and foreign files', async () => {
  const h = setup();
  for (const path of ['/other/owned.jpg', '/app/files/wallpapers/../owned.jpg', 'file://media/Photo/42/a.jpg']) {
    assert.equal((await h.prepareStaticWallpaper(context, path, options, () => false)).ok, false);
    h.removePreparedWallpaper(context, path);
  }
  assert.equal((await h.prepareStaticWallpaper(context, original, { ...options, viewportWidth: 0 }, () => false)).ok, false);
  h.removePreparedWallpaper(context, '/app/cache/static-wallpaper/../../source.png');
  assert.equal(h.decoded.length, 0); assert.equal(h.removed.length, 0);
});

test('one pending prepared image bounds cross-page work until save or discard releases it', async () => {
  const h=setup();const first=await h.prepareStaticWallpaper(context,original,options,()=>false);
  assert.equal(first.ok,true);
  assert.equal((await h.prepareStaticWallpaper(context,original,options,()=>false)).ok,false);
  assert.equal(h.decoded.length,1);
  h.removePreparedWallpaper(context,first.path);
  assert.equal((await h.prepareStaticWallpaper(context,original,options,()=>false)).ok,true);
  assert.equal(h.decoded.length,2);
});

test('preparing again succeeds after the cache directory already exists', async () => {
  const h=setup();
  for (let run=0;run<3;run++) {
    const result=await h.prepareStaticWallpaper(context,original,options,()=>false);
    assert.equal(result.ok,true,`run ${run + 1} must not treat the existing directory as a failure`);
    h.removePreparedWallpaper(context,result.path);
  }
  assert.equal(h.decoded.length,3);
});

test('cancellation during encoding removes output and releases the preparation channel',async()=>{
  let cancelled=false;const h=setup({afterPack:()=>{cancelled=true;}});
  const result=await h.prepareStaticWallpaper(context,original,options,()=>cancelled);
  assert.equal(result.ok,false);assert.equal(result.path,'');assert.equal(h.removed.length,1);
  cancelled=false;
  const next=await h.prepareStaticWallpaper(context,original,options,()=>cancelled);
  assert.equal(h.decoded.length,2,'the previous cancellation released the channel');assert.equal(next.ok,false);
});
