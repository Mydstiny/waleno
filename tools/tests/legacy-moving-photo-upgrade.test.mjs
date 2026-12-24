import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { stripTypeScriptTypes } from 'node:module';
import { loadEtsModule } from './ets-module.mjs';

const base = new URL('../../entry/src/main/ets/', import.meta.url);
const model = await loadEtsModule(new URL('model/SingleFileMovingPhotoModel.ets', base).pathname);
const ledger = await loadEtsModule(new URL('model/DeviceSpaceLedger.ets', base).pathname);
const legacy = await loadEtsModule(new URL('model/LegacyMovingPhotoUpgrade.ets', base).pathname);
const source = fs.readFileSync(new URL('services/LocalWallpaperStore.ets', base), 'utf8');
const importer = fs.readFileSync(new URL('services/SingleFileMovingPhotoImport.ets', base), 'utf8');
const code = s => stripTypeScriptTypes(s.replace(/^import[\s\S]*?from '[^']+';\s*/gm, '').replace(/\bexport\s+/g, ''));
const local = vm.runInNewContext(`${code(fs.readFileSync(new URL('model/LocalWallpaper.ets',base),'utf8'))}\n({CREATE_TABLE_SQL,TABLE_NAME})`);
const topFunction = signature => {
  const start = source.indexOf(signature), end = source.indexOf('\n}\n', start);
  assert(start >= 0 && end > start);return source.slice(start, end + 2);
};
const box = (type, data) => { const h = Buffer.alloc(8);h.writeUInt32BE(data.length + 8);h.write(type, 4);return Buffer.concat([h, data]); };
const jpeg = Buffer.from([255,216,255,192,0,11,8,0,16,0,32,1,1,17,0,255,218,0,8,1,1,0,0,63,0,17,255,217]);
const video = Buffer.concat([box('ftyp', Buffer.from('isom\0\0\0\0isom')),box('moov', Buffer.from([0])),box('mdat',Buffer.alloc(190001,37))]);
const compound = Buffer.concat([jpeg,video,model.openHarmonyMovingPhotoTrailer(video.length)]);

function fixture(t, content = compound) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wpe-legacy-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const context = { filesDir: path.join(dir, 'files') }, folder = `${context.filesDir}/wallpapers`;
  fs.mkdirSync(folder, { recursive: true });const original = `${folder}/owned.jpg`;fs.writeFileSync(original, content);
  const db = new DatabaseSync(':memory:');t.after(() => db.close());db.exec(local.CREATE_TABLE_SQL);
  db.prepare('INSERT INTO local_wallpapers (id,file_name,file_path,file_size_bytes,wallpaper_type,imported_at,last_accessed_at,tags,resource_source,compat_status,type_source,source_package_path,preview_path) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)')
    .run(1,'owned.jpg',original,content.length,'image',123,456,'owned-tag','local-import','ready','inspected','','none');
  const state = { limit:1024*1024, free:1024**3, updates:0, notices:0, beforeExecute:null, onWrite:null, failAfterCommit:false, failRead:false };
  const st = s => ({size:s.size,mtime:s.mtimeMs,isFile:()=>s.isFile(),isDirectory:()=>s.isDirectory(),isSymbolicLink:()=>s.isSymbolicLink()});
  const fileIo = {
    OpenMode:{READ_ONLY:fs.constants.O_RDONLY,WRITE_ONLY:fs.constants.O_WRONLY,CREATE:fs.constants.O_CREAT,NOFOLLOW:fs.constants.O_NOFOLLOW},
    lstatSync:p=>st(fs.lstatSync(p)),statSync:p=>st(typeof p==='number'?fs.fstatSync(p):fs.statSync(p)),
    openSync:(p,f)=>({fd:fs.openSync(p,f)}),closeSync:f=>fs.closeSync(f.fd),
    readSync:(fd,b,o)=>fs.readSync(fd,new Uint8Array(b),0,Math.min(o.length,5003),o.offset),
    write:async(fd,b,o)=>{if(state.onWrite){const f=state.onWrite;state.onWrite=null;f();}return fs.writeSync(fd,new Uint8Array(b),0,Math.min(o.length,7001),o.offset);},
    fsyncSync:fd=>fs.fsyncSync(fd),unlinkSync:p=>fs.unlinkSync(p),
  };
  const extracted = vm.runInNewContext(`${code(importer)}\n({extractImportedSingleFileVideo})`,{...model,fileIo});
  class ResultSet {
    constructor(rows){this.rows=rows;this.index=-1;this.columns=rows.length?Object.keys(rows[0]):[];}
    goToNextRow(){return ++this.index<this.rows.length;}
    getColumnIndex(name){return this.columns.indexOf(name);}
    getString(index){return this.rows[this.index][this.columns[index]];}
    getLong(index){return this.rows[this.index][this.columns[index]];}
    close(){}
  }
  class RdbPredicates {constructor(){this.id=0;}equalTo(name,value){assert.equal(name,'id');this.id=value;}}
  const store = {
    async query(p){if(state.failRead){state.failRead=false;throw new Error('read failure');}return new ResultSet(db.prepare('SELECT * FROM local_wallpapers WHERE id=?').all(p.id));},
    async querySql(sql){return new ResultSet(db.prepare(sql).all());},
    async execute(sql,args){if(state.beforeExecute)state.beforeExecute();const result=db.prepare(sql).run(...args);state.updates+=Number(result.changes);if(state.failAfterCommit)state.failRead=true;return Number(result.changes);},
  };
  const body = ['function localWallpaperRow(','async function localWallpaperById(','export async function prepareWallpaperForPreview(','function readOptionalString('].map(topFunction).join('\n');
  const api = vm.runInNewContext(`${code(body)}\n({prepareWallpaperForPreview})`,{
    ...legacy,...model,...ledger,DISK_HEADROOM_BYTES:8*1024*1024,...extracted,fileIo,WallpaperType:{WEB:'web'},relationalStore:{RdbPredicates},TABLE_NAME:local.TABLE_NAME,
    getStore:async()=>store,getAppContext:()=>context,wallpaperRoot:()=>folder+'/',
    normalizeOwnedWallpaperPath:p=>p.startsWith(folder+'/')?p:'',readablePreviewPath:p=>p==='none'?'':p,
    parseWallpaperResourceSource:p=>p,getDeviceFreeBytes:()=>state.free,getLocalWallpaperLimitBytes:()=>state.limit,
    fileSizeOrZero:p=>{try{return fs.statSync(p).size;}catch{return 0;}},
    notifyLocalWallpaperDataChanged:()=>state.notices++,removeOwnedFile:async p=>{if(fs.existsSync(p))fs.unlinkSync(p);},
  });
  const row = () => db.prepare('SELECT * FROM local_wallpapers WHERE id=1').get();
  const files = () => fs.readdirSync(folder);
  const fill = () => db.prepare('INSERT INTO local_wallpapers (id,file_name,file_path,file_size_bytes,imported_at,resource_source) VALUES (2,?,?,?,1,?)').run('other-owned.mp4',folder+'/other-owned.mp4',state.limit,'extracted-package');
  return {...api,original,folder,state,db,row,files,fill};
}

test('opening a legacy moving JPG keeps identity/metadata/original and charges the extracted video once',async t=>{
  const f=fixture(t),before=f.row(),out=await f.prepareWallpaperForPreview(1,()=>false);
  assert.equal(out.id,1);assert.equal(out.wallpaperType,'video');assert.equal(out.typeSource,'single-file-moving-photo');
  assert.equal(out.fileName,before.file_name);assert.equal(out.tags,before.tags);assert.equal(out.importedAt,123);assert.equal(out.lastAccessedAt,456);
  assert.equal(out.sourcePackagePath,f.original);assert.equal(out.previewPath,f.original);assert.equal(out.fileSizeBytes,compound.length+video.length);
  assert.deepEqual(fs.readFileSync(out.filePath),video);assert.deepEqual(fs.readFileSync(f.original),compound);
  const again=await f.prepareWallpaperForPreview(1,()=>false);assert.equal(again.filePath,out.filePath);assert.equal(f.files().length,2);assert.equal(f.state.updates,1);
});

test('ordinary static JPEG stays an image with no write or additional quota',async t=>{
  const f=fixture(t,jpeg),before=f.row(),out=await f.prepareWallpaperForPreview(1,()=>false);
  assert.equal(out.wallpaperType,'image');assert.deepEqual(f.row(),before);assert.deepEqual(f.files(),['owned.jpg']);assert.equal(f.state.updates,0);
});

test('quota refusal never evicts another row or modifies the original',async t=>{
  const f=fixture(t);f.db.exec("UPDATE local_wallpapers SET resource_source='extracted-package' WHERE id=1");f.fill();const before=f.row();
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/缓存空间不足/);
  assert.deepEqual(f.row(),before);assert.equal(f.db.prepare('SELECT count(*) AS n FROM local_wallpapers').get().n,2);
  assert.deepEqual(f.files(),['owned.jpg']);assert.deepEqual(fs.readFileSync(f.original),compound);
});

test('atomic quota guard rejects an import that fills the cache after the preliminary check',async t=>{
  const f=fixture(t);f.db.exec("UPDATE local_wallpapers SET resource_source='extracted-package' WHERE id=1");f.state.onWrite=f.fill;const before=f.row();
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/记录或缓存空间已变化/);
  assert.deepEqual(f.row(),before);assert.equal(f.state.updates,0);assert.deepEqual(f.files(),['owned.jpg']);
  assert.equal(f.db.prepare('SELECT count(*) AS n FROM local_wallpapers').get().n,2);
});

test('a concurrent delete cannot be resurrected by completing extraction',async t=>{
  const f=fixture(t);f.state.beforeExecute=()=>f.db.prepare('DELETE FROM local_wallpapers WHERE id=1').run();
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/记录或缓存空间已变化/);
  assert.equal(f.row(),undefined);assert.deepEqual(f.files(),['owned.jpg']);assert.deepEqual(fs.readFileSync(f.original),compound);
});

test('a changed record cannot have its newer media fields overwritten',async t=>{
  const f=fixture(t);f.state.beforeExecute=()=>f.db.prepare("UPDATE local_wallpapers SET file_path=?,wallpaper_type='video' WHERE id=1").run(f.folder+'/newer.mp4');
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/记录或缓存空间已变化/);
  assert.equal(f.row().file_path,f.folder+'/newer.mp4');assert.deepEqual(f.files(),['owned.jpg']);
});

test('leaving during copying cancels without changing the row or leaving derived bytes',async t=>{
  const f=fixture(t);let cancelled=false;f.state.onWrite=()=>{cancelled=true;};const before=f.row();
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>cancelled),{code:'cancelled'});
  assert.deepEqual(f.row(),before);assert.deepEqual(f.files(),['owned.jpg']);
});

test('post-commit read failure does not remove a video already referenced by the database',async t=>{
  const f=fixture(t);f.state.failAfterCommit=true;await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/read failure/);
  const row=f.row();assert.equal(row.wallpaper_type,'video');assert.deepEqual(fs.readFileSync(row.file_path),video);
  const out=await f.prepareWallpaperForPreview(1,()=>false);assert.equal(out.filePath,row.file_path);assert.equal(f.files().length,2);
});

test('source packages and files inside project trees are not reclassified by the standalone upgrader',async t=>{
  const f=fixture(t);f.db.prepare('UPDATE local_wallpapers SET source_package_path=? WHERE id=1').run(f.folder+'/project.mpkg');
  assert.equal((await f.prepareWallpaperForPreview(1,()=>false)).wallpaperType,'image');assert.equal(f.state.updates,0);
  f.db.prepare("UPDATE local_wallpapers SET source_package_path='',file_path=? WHERE id=1").run(f.folder+'/workshop_1/photo.jpg');
  assert.equal((await f.prepareWallpaperForPreview(1,()=>false)).wallpaperType,'image');assert.deepEqual(f.files(),['owned.jpg']);
});

test('a retained separate thumbnail remains referenced and is included in the new quota total',async t=>{
  const f=fixture(t),preview=f.folder+'/preview.jpg';fs.writeFileSync(preview,jpeg);
  f.db.prepare('UPDATE local_wallpapers SET preview_path=?,file_size_bytes=? WHERE id=1').run(preview,compound.length+jpeg.length);
  const out=await f.prepareWallpaperForPreview(1,()=>false);assert.equal(out.previewPath,preview);
  assert.equal(out.fileSizeBytes,compound.length+jpeg.length+video.length);assert.equal(f.files().length,3);
});

test('insufficient device space leaves the original image record unchanged',async t=>{
  const f=fixture(t),before=f.row();f.state.free=0;
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/设备剩余空间不足/);
  assert.deepEqual(f.row(),before);assert.deepEqual(f.files(),['owned.jpg']);
});

test('a corrupt claimed moving JPG is rejected clearly without changing its static record',async t=>{
  const bad=Buffer.from(compound);bad[jpeg.length+4]=120;const f=fixture(t,bad),before=f.row();
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/动态 JPG 结构不完整/);
  assert.deepEqual(f.row(),before);assert.deepEqual(f.files(),['owned.jpg']);assert.deepEqual(fs.readFileSync(f.original),bad);
});

test('an invalid external-path index cannot cause an old-row upgrade to read outside the library',async t=>{
  const f=fixture(t);f.db.prepare('UPDATE local_wallpapers SET file_path=? WHERE id=1').run('/outside/owned.jpg');
  await assert.rejects(f.prepareWallpaperForPreview(1,()=>false),/不在本地库/);
  assert.equal(f.state.updates,0);assert.deepEqual(f.files(),['owned.jpg']);
});

test('imported moving photos upgrade regardless of local cache limit and never consume cache quota',async t=>{
  const f=fixture(t);
  f.state.limit=1024;
  f.db.prepare("UPDATE local_wallpapers SET resource_source='local-import' WHERE id=1").run();
  const out=await f.prepareWallpaperForPreview(1,()=>false);
  assert.equal(out.wallpaperType,'video');
  assert.equal(out.fileSizeBytes,compound.length+video.length);
  assert.equal(f.state.updates,1);
});
