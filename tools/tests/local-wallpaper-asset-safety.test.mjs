import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import vm from 'node:vm';
import { loadEtsModule } from './ets-module.mjs';
import { readEtsSource } from './ets-source.mjs';

const base = new URL('../../entry/src/main/ets/', import.meta.url);
const read = relative => readEtsSource(new URL(relative, base));
const local = read('services/LocalWallpaperStore.ets');
const packageService = read('services/WorkshopDownloadService.ets');
const ledger = await loadEtsModule(new URL('model/DeviceSpaceLedger.ets', base).pathname);
const { inspectMediaKind } = await loadEtsModule(new URL('services/WallpaperProjectResolver.ets', base).pathname);
const MiB = 1024 ** 2;
const hash = filename => createHash('sha256').update(fs.readFileSync(filename)).digest('hex');
const between = (text, start, end) => {
  const from = text.indexOf(start);
  const until = text.indexOf(end, from);
  assert(from >= 0 && until > from, start);
  return text.slice(from, until);
};
const executable = (text, result) => stripTypeScriptTypes(text
  .replace(/^import[\s\S]*?from '[^']+';\s*/gm, '').replace(/^export /gm, '') + '\n' + result);

const { CREATE_TABLE_SQL, TABLE_NAME } = vm.runInNewContext(
  executable(read('model/LocalWallpaper.ets'), '({ CREATE_TABLE_SQL, TABLE_NAME });'));
function modelEnum(name) {
  const model = read('model/WallpaperItem.ets');
  const contents = between(model, 'export enum ' + name + ' {', '\n}');
  return Object.fromEntries([...contents.matchAll(/^\s+(\w+) = '([^']+)'/gm)].map(match => [match[1], match[2]]));
}
const source = modelEnum('WallpaperResourceSource');
const type = modelEnum('WallpaperType');

const localScript = new vm.Script(executable(local, `
  rdbStore = adaptedStore;
  ({ ensureLocalWallpaperCapacity, insertWallpaper, importPickedWallpaper, queryAllWallpapers, existsByPath,
    getDeviceFreeBytes, getLocalWallpaperLimitBytes, classifyLocalWallpaperFile, isMpkgFileName,
    requireLocalWallpaperDiskSpace, claimLocalWallpaperDiskSpace, writtenTreeBytes, upsertPackageEntryRecord, ensureSchema, toggleWallpaperCollection, enableMediaRecovery, restoreMissingMedia, adaptedStore });
`));
const archiveScript = new vm.Script(executable(
  between(packageService, 'export async function importPickedWorkshopPackage(', 'interface ExtractedMainFile') +
  between(packageService, 'async function ensureLocalExtractedMainIndex(', '/** 删除一个已缓存的原始包'),
'importPickedWorkshopPackage;'));

class Predicates {
  constructor() { this.filters = []; this.parameters = []; this.order = []; }
  equalTo(column, value) { this.filters.push(`${column} = ?`); this.parameters.push(value); return this; }
  orderByAsc(column) { this.order.push(column); }
  orderByDesc(column) { this.order.push(`${column} DESC`); }
  where() { return this.filters.length > 0 ? ' WHERE ' + this.filters.join(' AND ') : ''; }
}

function fixture(t, separateAbilityDirectory = false) {
  const root = fs.mkdtempSync(path.join(tmpdir(), 'waleno-asset-safety-'));
  const wallpapers = path.join(root, 'wallpapers');
  fs.mkdirSync(wallpapers);
  const db = new DatabaseSync(':memory:');
  t.after(() => { db.close(); fs.rmSync(root, { recursive: true, force: true }); });
  db.exec(CREATE_TABLE_SQL);
  const state = { fail: '', copyCount: 0, free: 1024 * MiB, onInsert: null, archiveFailure: false, incomingArchive: '', expandedBytes: 4 * MiB };
  const dbInsert = values => {
    if (state.fail === 'insert') throw new Error('injected insert');
    const columns = Object.keys(values);
    const inserted = db.prepare(`INSERT INTO ${TABLE_NAME} (${columns.join(',')}) VALUES (${columns.map(() => '?')})`)
      .run(...Object.values(values));
    return Number(inserted.lastInsertRowid);
  };
  const writes = {
    async insert(_table, values) { if (state.onInsert) await state.onInsert(); return dbInsert(values); },
    async update(values, predicates) {
      const columns = Object.keys(values);
      return Number(db.prepare(`UPDATE ${TABLE_NAME} SET ${columns.map(column => `${column} = ?`).join(',')}${predicates.where()}`)
        .run(...Object.values(values), ...predicates.parameters).changes);
    },
    async delete(predicates) {
      if (state.fail === 'delete') throw new Error('injected delete');
      return Number(db.prepare(`DELETE FROM ${TABLE_NAME}${predicates.where()}`).run(...predicates.parameters).changes);
    },
  };
  const adaptedStore = {
    ...writes,
    async executeSql(sql) {
      db.exec(sql);
    },
    async query(predicates, columns = ['*']) {
      const statement = db.prepare(`SELECT ${columns.join(',')} FROM ${TABLE_NAME}${predicates.where()}` +
        (predicates.order.length > 0 ? ` ORDER BY ${predicates.order.join(',')}` : ''));
      const rows = statement.all(...predicates.parameters);
      const keys = statement.columns().map(column => column.name);
      let index = -1;
      return { rowCount: rows.length, goToNextRow: () => ++index < rows.length, getColumnIndex: key => keys.indexOf(key),
        getLong: column => rows[index][keys[column]], getString: column => rows[index][keys[column]], close() {} };
    },
    async createTransaction() {
      db.exec('BEGIN IMMEDIATE');
      return { ...writes, async commit() { if (state.fail === 'commit') throw new Error('injected commit'); db.exec('COMMIT'); },
        async rollback() { db.exec('ROLLBACK'); } };
    },
  };

  const appContext = { filesDir: root };
  const context = separateAbilityDirectory ? { filesDir: path.join(root, 'ability-files') } : appContext;
  fs.mkdirSync(context.filesDir, { recursive: true });
  const platformStat = stat => ({ size: stat.size, mtime: stat.mtimeMs / 1000,
    isDirectory: () => stat.isDirectory(), isFile: () => stat.isFile() });
  const fileIo = {
    OpenMode: { READ_ONLY: fs.constants.O_RDONLY, WRITE_ONLY: fs.constants.O_WRONLY, CREATE: fs.constants.O_CREAT,
      TRUNC: fs.constants.O_TRUNC, NOFOLLOW: fs.constants.O_NOFOLLOW },
    lstatSync: filename => platformStat(fs.lstatSync(filename)),
    statSync: filename => platformStat(typeof filename === 'number' ? fs.fstatSync(filename) : fs.statSync(filename)),
    renameSync: fs.renameSync, listFileSync: fs.readdirSync, accessSync: fs.existsSync, mkdirSync: fs.mkdirSync,
    openSync: (filename, flags) => ({ fd: fs.openSync(filename, flags) }), closeSync: file => fs.closeSync(file.fd),
    fsyncSync: fs.fsyncSync, unlinkSync: fs.unlinkSync,
    writeSync: (fd, bytes, opts) => fs.writeSync(fd, new Uint8Array(bytes), 0, opts.length, opts.offset),
    unlink: async filename => fs.unlinkSync(filename),
    rmdirSync: filename => fs.rmSync(filename, { recursive: true }),
    rmdir: async filename => fs.rmSync(filename, { recursive: true }),
    copyFile: async (from, to) => { state.copyCount++;
      const buf = Buffer.alloc(MiB);let n;
      while ((n = fs.readSync(from, buf)) > 0) { assert.equal(fs.writeSync(to, buf, 0, n), n); } },
  };
  const sandbox = {
    ...ledger, inspectMediaKind, hash:{hash:async filename=>hash(filename)}, fileIo, context, getAppContext: () => appContext, adaptedStore, TABLE_NAME,
    relationalStore: { SecurityLevel: { S1: 1 }, RdbPredicates: Predicates, TransactionType: { IMMEDIATE: 1 } },
    AppStorage: { get: () => undefined, setOrCreate() {} }, statfs: { getFreeSizeSync: () => state.free },
    hilog: { info() {}, warn() {} }, WallpaperResourceSource: source, WallpaperType: type,
    ensureDirectory: directory => fs.mkdirSync(directory, { recursive: true }),
    extractImportedSingleFileVideo: async () => null, generateVideoPoster: async () => false,
    SingleFileMovingPhotoError: class extends Error {}, FramingError: class extends Error { constructor(code) { super(code); this.code = code; } },
  };
  const store = localScript.runInNewContext(sandbox);
  const importPickedWorkshopPackage = archiveScript.runInNewContext({
    ...sandbox, ...store, DOMAIN: 1, TAG: 'testing', PACKAGE_CACHE_LIMIT_BYTES: 1024 * MiB, localPackageImportSequence: 0,
    cleanupLocalPackageTemps: async () => {}, isValidWorkshopPackage: async () => true,
    zlib: {
      getOriginalSize: async () => state.expandedBytes,
      PathSeparatorStrategy: { PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH: 0 },
      async decompressFile(filename, directory) {
        state.incomingArchive = filename;
        fs.writeFileSync(path.join(directory, 'original.mp4'), 'package media');
        if (state.archiveFailure) throw new Error('injected unpack failure');
      },
    },
    resolveExtractedMainFile: directory => ({ file: { previewPath: '', fileName: 'original.mp4', filePath: path.join(directory, 'original.mp4'),
      wallpaperType: type.VIDEO, bytes: 13, storageBytes: 13, typeSource: 'declared', compatStatus: 'ready',
      packageDirectory: directory } }),
  });
  const input = (name, size, origin, data = name) => {
    const filePath = path.join(wallpapers, name);
    fs.writeFileSync(filePath, data);
    return { fileName: name, filePath, fileSizeBytes: size * MiB, resourceSource: origin, wallpaperType: type.IMAGE, tags: '' };
  };
  const seed = item => dbInsert({
    file_name: item.fileName, file_path: item.filePath, file_size_bytes: item.fileSizeBytes,
    imported_at: item.lastAccessedAt || 1, last_accessed_at: item.lastAccessedAt || 1,
    resource_source: item.resourceSource, source_package_path: item.sourcePackagePath || '',
    wallpaper_type: item.wallpaperType,
  });
  const rows = () => db.prepare(`SELECT * FROM ${TABLE_NAME} ORDER BY id`).all();
  return { root, wallpapers, context, db, state, input, seed, rows, store, importPickedWorkshopPackage };
}

test('admission rejects a quota shortfall without reclaiming any files or indices', async t => {
  const f = fixture(t);
  const originals = [
    f.input('imported.mp4', 900, source.LOCAL_IMPORT), f.input('user.jpg', 470, source.EXTRACTED_PACKAGE),
    f.input('steam_123.jpg', 30, source.PUBLIC_PREVIEW), f.input('steam_456.jpg', 1, source.EXTRACTED_PACKAGE),
  ];
  originals.forEach(f.seed);
  const hashes = originals.map(item => hash(item.filePath));
  await assert.rejects(f.store.ensureLocalWallpaperCapacity(50 * MiB), /本地库空间不足/);
  assert.deepEqual(originals.map(item => hash(item.filePath)), hashes);
  assert.equal(f.rows().length, 4);
});

for (const failure of ['insert', 'delete', 'commit']) {
  test(`quota transaction rolls back earlier rows and keeps files if ${failure} fails`, async t => {
    const f = fixture(t);
    const own = f.input('user.jpg', 430, source.EXTRACTED_PACKAGE);
    const preview = f.input('steam_1.jpg', 50, source.PUBLIC_PREVIEW);
    f.seed(own); f.seed(preview);
    const digests = [hash(own.filePath), hash(preview.filePath)];
    await f.store.ensureLocalWallpaperCapacity(60 * MiB);
    f.state.fail = failure;
    await assert.rejects(f.store.insertWallpaper(f.input('local.mp4', 60, source.EXTRACTED_PACKAGE)), /injected/);
    assert.deepEqual(f.rows().map(row => row.file_name), ['user.jpg', 'steam_1.jpg']);
    assert.deepEqual([hash(own.filePath), hash(preview.filePath)], digests);
  });
}

test('successful admission evicts only the needed oldest public preview; concurrent protected writes obey the quota', async t => {
  const f = fixture(t);
  const originals = [f.input('user.jpg', 437, source.EXTRACTED_PACKAGE), f.input('linked.jpg', 900, source.LOCAL_IMPORT)];
  originals.forEach(f.seed);
  const older = f.input('steam_7.jpg', 25, source.PUBLIC_PREVIEW);
  const newer = f.input('steam_8.jpg', 25, source.PUBLIC_PREVIEW);
  f.seed({ ...older, lastAccessedAt: 1 });
  f.seed({ ...newer, lastAccessedAt: 2 });
  const result = await Promise.allSettled([
    f.store.insertWallpaper(f.input('new1.jpg', 42, source.EXTRACTED_PACKAGE)),
    f.store.insertWallpaper(f.input('new2.jpg', 42, source.EXTRACTED_PACKAGE)),
  ]);
  assert.deepEqual(result.map(entry => entry.status), ['fulfilled', 'rejected']);
  assert.equal(fs.existsSync(older.filePath), false);
  assert.equal(fs.existsSync(newer.filePath), true);
  assert.deepEqual(originals.map(item => fs.readFileSync(item.filePath, 'utf8')), ['user.jpg', 'linked.jpg']);
  assert.deepEqual(f.rows().map(row => row.file_name), ['user.jpg', 'linked.jpg', 'steam_8.jpg', 'new1.jpg']);
});

test('a missing primary media file retains its protected record and source package', async t => {
  const f = fixture(t);
  const sourcePackage = f.input('original.mpkg', 10, source.LOCAL_IMPORT);
  const item = f.input('derived.mp4', 12, source.LOCAL_IMPORT);
  const id = f.seed({ ...item, sourcePackagePath: sourcePackage.filePath });
  const digest = hash(sourcePackage.filePath);
  fs.unlinkSync(item.filePath);
  const listed = await f.store.queryAllWallpapers();
  assert.equal(listed[0].id, id);
  assert.equal(listed[0].compatStatus, 'missingLocalFile');
  assert.equal(await f.store.existsByPath(item.filePath), false);
  assert.equal(f.rows().length, 1);
  assert.equal(hash(sourcePackage.filePath), digest);
});

test('local import accepts multi-GB wallpapers without cache quota refusal or blocking later local imports', async t => {
  const f = fixture(t);
  f.state.free = 30 * 1024 * MiB;
  const big = f.input('steam_4k.mp4', 6 * 1024, source.LOCAL_IMPORT, 'big video');
  const bigId = await f.store.insertWallpaper(big);
  assert.ok(bigId > 0);
  // Bounded local imports still see the full 512 MiB cache budget untouched by the large file.
  await f.store.ensureLocalWallpaperCapacity(400 * MiB);
  const localId = await f.store.insertWallpaper(f.input('local.jpg', 400, source.LOCAL_IMPORT));
  assert.ok(localId > 0);
  assert.equal(f.rows().length, 2);
});

test('manual items and local ZIP expansion bypass preview quota but still require real disk headroom', async t => {
  const f = fixture(t, true);
  const local = f.input('owned.mp4', 3072, source.LOCAL_IMPORT);
  await f.store.insertWallpaper(local);
  await f.store.ensureLocalWallpaperCapacity(512 * MiB);
  f.state.expandedBytes = 1200 * MiB;
  const zip = path.join(f.root, 'large.zip');
  fs.writeFileSync(zip, 'archive');
  const denied = await f.importPickedWorkshopPackage(zip, 'large.zip');
  assert.equal(denied.ok, false);
  assert.match(denied.errorMessage, /设备剩余空间不足/);
  f.state.free = 4096 * MiB;
  const accepted = await f.importPickedWorkshopPackage(zip, 'large.zip');
  assert.equal(accepted.ok, true, accepted.errorMessage);
  assert.equal(f.rows().length, 2);
});

test('manual picker copies 512 MiB plus one byte with the default cache policy', {skip: !process.env.WPE_LARGE_TRANSFER}, async t => {
  const f = fixture(t, true), file = path.join(f.root, 'picked.mp4');
  fs.writeFileSync(file, 'head');fs.truncateSync(file, 512 * MiB);fs.appendFileSync(file, 'x');
  f.state.free = 512 * MiB;
  await assert.rejects(f.store.importPickedWallpaper(file, 'picked.mp4', type.VIDEO), /设备剩余空间不足/);
  assert.equal(f.state.copyCount, 0);
  f.state.free = 1024 * MiB;
  await f.store.importPickedWallpaper(file, 'picked.mp4', type.VIDEO);
  const row = f.rows()[0];
  assert.equal(row.file_size_bytes, 512 * MiB + 1);
  assert.equal(fs.statSync(row.file_path).size, row.file_size_bytes);
  assert.equal(row.resource_source, source.LOCAL_IMPORT);
});

test('two independent collections migrate idempotently and reject stale writes without changing originals', async t=>{
  const f=fixture(t);
  const item=f.input('kept.jpg',1,source.LOCAL_IMPORT);
  f.seed(item);
  const digest=hash(item.filePath);
  const read=async()=>(await f.store.queryAllWallpapers())[0];
  await f.store.ensureSchema(f.store.adaptedStore);
  const original=await read();
  assert.equal(original.collectionMask,0);
  await f.store.toggleWallpaperCollection(original,1);
  await assert.rejects(f.store.toggleWallpaperCollection(original,2));
  await f.store.toggleWallpaperCollection(await read(),2);
  await f.store.ensureSchema(f.store.adaptedStore);
  assert.equal((await read()).collectionMask,3);
  await f.store.toggleWallpaperCollection(await read(),1);
  assert.equal((await read()).collectionMask,2);
  assert.equal(hash(item.filePath),digest);
  assert.equal(f.rows().length,1);
});

test('recover a protected original only after verifying the complete selected copy',async t=>{
 const f=fixture(t);
 await f.store.ensureSchema(f.store.adaptedStore);
 const item=f.input('recover.jpg',1,source.LOCAL_IMPORT,'original');
 const id=f.seed(item);
 const read=async()=>(await f.store.queryAllWallpapers())[0];
 assert.equal(await f.store.enableMediaRecovery(await read()),true);
 const copy=path.join(f.root,'copy.jpg');
 fs.unlinkSync(item.filePath);
 const row=await read();
 assert.equal(row.compatStatus,'missingLocalFile');
 fs.writeFileSync(copy,'different');
 assert.equal(await f.store.restoreMissingMedia(row,copy,()=>true),false);
 assert.equal((await read()).filePath,item.filePath);
 assert.deepEqual(fs.readdirSync(f.wallpapers),[]);
 fs.writeFileSync(copy,'original');
 let checks=0;
 assert.equal(await f.store.restoreMissingMedia(row,copy,()=>++checks<3),false);
 assert.deepEqual(fs.readdirSync(f.wallpapers),[]);
 assert.equal(await f.store.restoreMissingMedia(row,copy,()=>true),true);
 assert.equal((await read()).id,id);
 assert.equal(hash((await read()).filePath),hash(copy));
 assert.equal(await f.store.restoreMissingMedia(row,copy,()=>true),false);
});

test('U13-3 a failed unpack releases its reservation',async t=>{
  const f=fixture(t);
  const zip=path.join(f.root,'owned.zip');
  fs.writeFileSync(zip,'zip');
  f.state.archiveFailure=true;
  assert.equal((await f.importPickedWorkshopPackage(zip,'owned.zip')).ok,false);
  assert.equal(ledger.pendingDeviceBytes(),0);
  assert.equal(fs.readFileSync(zip,'utf8'),'zip');
});
