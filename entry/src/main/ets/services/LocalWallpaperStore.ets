/**
 * LocalWallpaperStore.ets — 本地壁纸 RDB 存储服务
 *
 * 管理 local_wallpapers 表的 CRUD 操作。
 * 使用 @ohos.data.relationalStore (RDB)。
 *
 * ArkTS strict mode: 禁止 any
 */
import { preferences, relationalStore } from '@kit.ArkData';
import { claimDeviceSpace, DeviceSpaceClaim, DeviceSpaceSlot, hasDeviceSpace } from '../model/DeviceSpaceLedger';
import { fileIo, statfs, hash } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  LocalWallpaper,
  NewLocalWallpaper,
  TABLE_NAME,
  CREATE_TABLE_SQL,
} from '../model/LocalWallpaper';
import { WallpaperResourceSource, WallpaperType } from '../model/WallpaperItem';
import { getAppContext } from './AppContext';
import { ensureDirectory } from './FileDirectory';
import {
  PROJECT_MANIFEST_MAX_BYTES,
  LegacyRecordPlan,
  MpkgImportPlan,
  ProjectEntryInspector,
  ProjectEntryKind,
  ProjectEntryResolution,
  inspectMediaKind,
  isPlayableCompatStatus,
  normalizeProjectRelativePath,
  planLegacyRecordMigration,
  planMpkgImport,
  resolvePackageEntry,
} from './WallpaperProjectResolver';
import { ByteSource, ContainerError, VirtualFileRange } from './content/ContainerIo';
import { MpkgEntry, MpkgReader, decodeUtf8Strict } from './content/MpkgReader';
import { generateVideoPoster } from './VideoThumbnailService';
import { ImportedSingleFileVideo, extractImportedSingleFileVideo } from './SingleFileMovingPhotoImport';
import { SingleFileMovingPhotoError } from '../model/SingleFileMovingPhotoModel';
import {
  LEGACY_MOVING_PHOTO_UPGRADE_SQL,
  IMPORTED_MOVING_PHOTO_UPGRADE_SQL,
  LOCAL_WALLPAPER_USAGE_SQL,
  LegacyMovingPhotoRecord,
  legacyMovingPhotoCandidate,
} from '../model/LegacyMovingPhotoUpgrade';

const DOMAIN = 0x0005;
const TAG = 'LocalWallpaperStore';
const LOCAL_WALLPAPER_DIRECTORY = 'wallpapers';
const LOCAL_WALLPAPER_DATA_VERSION = 'localWallpaperDataVersion';

/** 本地库默认上限；用户可在下载页扩容，实际生效值见 getLocalWallpaperLimitBytes()。 */
export const LOCAL_WALLPAPER_CACHE_LIMIT_BYTES: number = 512 * 1024 * 1024;
/** 可选上限（MB），只允许这些档位，避免任意数值写入偏好。 */
export const LOCAL_WALLPAPER_LIMIT_OPTIONS_MB: number[] = [512, 1024, 2048, 4096, 8192];
export const LOCAL_WALLPAPER_LIMIT_KEY: string = 'localWallpaperLimitBytes';
const LOCAL_WALLPAPER_PREFS_NAME: string = 'WallpaperEnginePrefs';

export function isValidLocalWallpaperLimit(bytes: number): boolean {
  for (let i: number = 0; i < LOCAL_WALLPAPER_LIMIT_OPTIONS_MB.length; i++) {
    if (LOCAL_WALLPAPER_LIMIT_OPTIONS_MB[i] * 1024 * 1024 === bytes) {
      return true;
    }
  }
  return false;
}

/** 当前生效的本地库上限；未设置或非法值回到默认 512 MB。 */
export function getLocalWallpaperLimitBytes(): number {
  const stored: number | undefined = AppStorage.get<number>(LOCAL_WALLPAPER_LIMIT_KEY);
  return stored !== undefined && isValidLocalWallpaperLimit(stored) ? stored : LOCAL_WALLPAPER_CACHE_LIMIT_BYTES;
}

export function formatLocalWallpaperLimit(bytes: number): string {
  const mb: number = Math.round(bytes / (1024 * 1024));
  return mb >= 1024 ? `${mb / 1024} GB` : `${mb} MB`;
}

/** 启动时从偏好恢复用户选择的上限。 */
export function loadLocalWallpaperLimit(context: Context): void {
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: LOCAL_WALLPAPER_PREFS_NAME });
    const saved: number = prefs.getSync(LOCAL_WALLPAPER_LIMIT_KEY, LOCAL_WALLPAPER_CACHE_LIMIT_BYTES) as number;
    AppStorage.setOrCreate<number>(LOCAL_WALLPAPER_LIMIT_KEY,
      isValidLocalWallpaperLimit(saved) ? saved : LOCAL_WALLPAPER_CACHE_LIMIT_BYTES);
  } catch (_error) {
    AppStorage.setOrCreate<number>(LOCAL_WALLPAPER_LIMIT_KEY, LOCAL_WALLPAPER_CACHE_LIMIT_BYTES);
  }
}

/** 保存用户选择的上限；只接受预设档位。 */
export function saveLocalWallpaperLimit(context: Context, bytes: number): boolean {
  if (!isValidLocalWallpaperLimit(bytes)) {
    return false;
  }
  AppStorage.setOrCreate<number>(LOCAL_WALLPAPER_LIMIT_KEY, bytes);
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(context, { name: LOCAL_WALLPAPER_PREFS_NAME });
    prefs.putSync(LOCAL_WALLPAPER_LIMIT_KEY, bytes);
    prefs.flushSync();
  } catch (_error) {
    // 持久化失败时本次运行仍按新上限生效。
  }
  return true;
}

/** 应用沙箱所在分区的剩余空间；读取失败返回 -1。 */
export function getDeviceFreeBytes(context: Context): number {
  try {
    return statfs.getFreeSizeSync(context.filesDir);
  } catch (_error) {
    return -1;
  }
}

const DISK_HEADROOM_BYTES: number = 8 * 1024 * 1024;

/** 只检查、不登记：用于一次同步写完的小文件。余量会扣除其它任务尚未写完的部分。 */
export function requireLocalWallpaperDiskSpace(additionalBytes: number, context: Context = getAppContext()): void {
  if (!hasDeviceSpace(getDeviceFreeBytes(context), additionalBytes, DISK_HEADROOM_BYTES)) {
    throw new Error('设备剩余空间不足，请清理后重试');
  }
}

/** 为跨越异步的复制或解包登记空间，调用方必须在 finally 中 release。 */
export function claimLocalWallpaperDiskSpace(additionalBytes: number, written: () => number,
  context: Context = getAppContext()): DeviceSpaceClaim {
  const claim: DeviceSpaceClaim | null =
    claimDeviceSpace(getDeviceFreeBytes(context), additionalBytes, DISK_HEADROOM_BYTES, written);
  if (claim === null) { throw new Error('设备剩余空间不足，请清理后重试'); }
  return claim;
}

/** 目录中已经写出的字节，用作解包进度；条目过多时提前停止，未计入的部分仍按未写处理。 */
export function writtenTreeBytes(directory: string): number {
  let total: number = 0;
  let visited: number = 0;
  const pending: string[] = [directory];
  while (pending.length > 0 && visited < 4096) {
    const current: string = pending.pop() as string;
    const names: string[] = fileIo.listFileSync(current);
    for (let i: number = 0; i < names.length && visited < 4096; i++) {
      visited++;
      const path: string = `${current}/${names[i]}`;
      const stat: fileIo.Stat = fileIo.lstatSync(path);
      if (stat.isDirectory()) { pending.push(path); } else if (stat.isFile()) { total += stat.size; }
    }
  }
  return total;
}

interface FileIoError {
  code?: number;
  message?: string;
}

/** 数据库配置 */
const STORE_CONFIG: relationalStore.StoreConfig = {
  name: 'wallpaper_engine.db',
  securityLevel: relationalStore.SecurityLevel.S1,
};

/** 全局 store 实例（完成建表、增量列与旧记录迁移后才赋值）。 */
let rdbStore: relationalStore.RdbStore | null = null;
/** 正在初始化的 store；并发调用共享同一次初始化，避免在增量列补齐前就查询新列。 */
let rdbStorePromise: Promise<relationalStore.RdbStore> | null = null;
let importSequence: number = 0;
/** 配额淘汰与入库互斥链：串行化容量检查、淘汰和写入，防止并发导入竞态超额。 */
let quotaMutationChain: Promise<void> = Promise.resolve();

async function withQuotaMutex<T>(task: () => Promise<T>): Promise<T> {
  const previous: Promise<void> = quotaMutationChain;
  let release: () => void = (): void => {};
  quotaMutationChain = new Promise<void>((resolve: () => void): void => {
    release = resolve;
  });
  await previous;
  try {
    return await task();
  } finally {
    release();
  }
}

/** 分块复制大小：每块读完立即写出，内存占用固定，支持任意大小的 .mpkg 媒体流式提取。 */
const MPKG_COPY_CHUNK_BYTES: number = 1024 * 1024;
/** 包内预览图单文件上限（官方预览 gif 通常 1MB 左右）。 */
const MPKG_PREVIEW_MAX_BYTES: number = 24 * 1024 * 1024;
/** preview_path 的哨兵值：已尝试过但没有可用缩略图，避免每次启动重复解码。 */
const PREVIEW_NONE: string = 'none';

/** 是否为 Wallpaper Engine 移动端包（.mpkg）。 */
export function isMpkgFileName(fileName: string): boolean {
  return fileName.trim().toLowerCase().endsWith('.mpkg');
}

/**
 * 将单个文件名映射为本地壁纸类型，只用于“直接导入一个文件”的场景；未知扩展名必须拒绝导入。
 * project.json 是清单而不是 Scene，单独导入时返回 null，必须随完整包由 resolvePackageEntry 解析。
 * .mpkg 的真实类型要在导入时校验索引并读取包内 project.json 才能确定，这里只返回占位的 UNKNOWN，
 * 让现有调用方进入 importPickedWallpaper；导入时会按包内实际入口改写类型。
 */
export function classifyLocalWallpaperFile(fileName: string): WallpaperType | null {
  if (isMpkgFileName(fileName)) {
    return WallpaperType.UNKNOWN;
  }
  // 桌面版作品目录里的 scene.pkg，内容在导入时按文件头校验。
  if (fileName.trim().toLowerCase().endsWith('.pkg')) {
    return WallpaperType.SCENE;
  }
  const kind: ProjectEntryKind | null = inspectMediaKind(fileName);
  if (kind === null) {
    return null;
  }
  return projectKindToWallpaperType(kind);
}

/** 入口种类到本地库类型；不可用的种类统一为 unknown，UI 不展示误导性的类型角标。 */
export function projectKindToWallpaperType(kind: ProjectEntryKind): WallpaperType {
  if (kind === 'video') {
    return WallpaperType.VIDEO;
  }
  if (kind === 'web') {
    return WallpaperType.WEB;
  }
  if (kind === 'scene') {
    return WallpaperType.SCENE;
  }
  if (kind === 'image') {
    return WallpaperType.IMAGE;
  }
  return WallpaperType.UNKNOWN;
}

/** 读取项目清单原文；超过大小上限或读取失败时抛出，调用方据此标记为不可用。 */
export function readProjectManifestText(manifestPath: string): string {
  const stat: fileIo.Stat = fileIo.statSync(manifestPath);
  if (stat.size > PROJECT_MANIFEST_MAX_BYTES) {
    throw new Error('project.json 超过大小上限');
  }
  return fileIo.readTextSync(manifestPath, { encoding: 'utf-8' });
}

/** 包目录内的真实文件清单（相对路径）与总字节数。 */
export interface PackageFileListing {
  paths: string[];
  storageBytes: number;
}

/**
 * 列出包根目录下的全部普通文件。listFileSync 递归结果以 “/” 开头，这里统一去掉；
 * 规范化后不等于自身的路径（含 ..、反斜杠、NUL、空段、冒号）一律跳过，不参与入口判断。
 * 目录不可读时返回空清单。
 */
export function listPackageFiles(directory: string): PackageFileListing {
  const listing: PackageFileListing = { paths: [], storageBytes: 0 };
  let relativePaths: string[];
  try {
    relativePaths = fileIo.listFileSync(directory, { recursion: true });
  } catch (_error) {
    return listing;
  }
  for (let i: number = 0; i < relativePaths.length; i++) {
    let relativePath: string = relativePaths[i];
    while (relativePath.startsWith('/')) {
      relativePath = relativePath.substring(1);
    }
    if (relativePath.length === 0 || normalizeProjectRelativePath(relativePath) !== relativePath) {
      continue;
    }
    try {
      const stat: fileIo.Stat = fileIo.statSync(`${directory}/${relativePath}`);
      if (stat.isDirectory()) {
        continue;
      }
      listing.storageBytes += Math.max(0, stat.size);
      listing.paths.push(relativePath);
    } catch (_error) {
      // 并发清理或不可读文件不影响其它文件的解析。
    }
  }
  return listing;
}

/** 目录读取器：供解析器读取入口实际内容（场景结构、视频文件头），只接受规范化后的包内相对路径。 */
export function createDirectoryInspector(directory: string): ProjectEntryInspector {
  const inspector: ProjectEntryInspector = {
    readText: (relativePath: string, maxBytes: number): string => {
      if (normalizeProjectRelativePath(relativePath) !== relativePath) {
        throw new Error('invalid package path');
      }
      const fullPath: string = `${directory}/${relativePath}`;
      const stat: fileIo.Stat = fileIo.statSync(fullPath);
      if (stat.size > maxBytes) {
        throw new Error('file exceeds read limit');
      }
      return fileIo.readTextSync(fullPath, { encoding: 'utf-8' });
    },
    readHead: (relativePath: string, maxBytes: number): Uint8Array => {
      if (normalizeProjectRelativePath(relativePath) !== relativePath) {
        throw new Error('invalid package path');
      }
      const file: fileIo.File = fileIo.openSync(`${directory}/${relativePath}`, fileIo.OpenMode.READ_ONLY);
      try {
        const buffer: ArrayBuffer = new ArrayBuffer(maxBytes);
        const count: number = fileIo.readSync(file.fd, buffer, { offset: 0, length: maxBytes });
        return new Uint8Array(buffer, 0, Math.max(0, count));
      } finally {
        fileIo.closeSync(file);
      }
    },
  };
  return inspector;
}

/**
 * 获取或初始化 RDB Store。并发调用共享同一次初始化；初始化失败时清空，下次调用重新尝试。
 */
async function getStore(): Promise<relationalStore.RdbStore> {
  if (rdbStore !== null) {
    return rdbStore;
  }
  if (rdbStorePromise === null) {
    rdbStorePromise = openStore();
  }
  const pending: Promise<relationalStore.RdbStore> = rdbStorePromise;
  try {
    return await pending;
  } catch (error) {
    if (rdbStorePromise === pending) {
      rdbStorePromise = null;
    }
    throw error as Error;
  }
}

async function openStore(): Promise<relationalStore.RdbStore> {
  const context: Context = getAppContext();
  const store: relationalStore.RdbStore = await relationalStore.getRdbStore(context, STORE_CONFIG);
  await store.executeSql(CREATE_TABLE_SQL);
  await ensureSchema(store);
  try {
    await migrateLegacyProjectRecords(store);
  } catch (_error) {
    // 迁移失败不阻止应用使用；旧记录保持 uninspected，下次启动再尝试。
    hilog.warn(DOMAIN, TAG, 'legacy project re-identification skipped');
  }
  rdbStore = store;
  // 旧版导入的 .mpkg 记录补齐标题、缩略图与可播放入口；在后台进行，不阻塞首屏。
  refreshMpkgRecords(store).catch((): void => {
    hilog.warn(DOMAIN, TAG, 'mpkg record refresh skipped');
  });
  hilog.info(DOMAIN, TAG, 'RDB initialized');
  return store;
}

/** 增量补列；列已存在时 SQLite 报 duplicate column，忽略即可，其它失败由读取路径按缺列容错。 */
async function addColumnIfMissing(store: relationalStore.RdbStore, addColumnClause: string): Promise<void> {
  try {
    await store.executeSql(`ALTER TABLE ${TABLE_NAME} ${addColumnClause}`);
  } catch (_e) {
    // 列已经存在时 SQLite 会报错，忽略即可。
  }
}

/** 为已有安装补充访问时间、资源来源、兼容状态等列，升级失败时保持旧库可读。 */
async function ensureSchema(store: relationalStore.RdbStore): Promise<void> {
  await addColumnIfMissing(store, 'ADD COLUMN last_accessed_at INTEGER NOT NULL DEFAULT 0');
  await addColumnIfMissing(store, `ADD COLUMN resource_source TEXT DEFAULT 'local-import'`);
  try {
    await store.executeSql(
      `UPDATE ${TABLE_NAME} SET last_accessed_at = imported_at ` +
      `WHERE last_accessed_at = 0`
    );
  } catch (_e) {
    // 旧数据库损坏时由查询路径返回原始错误，不吞掉业务异常。
  }
  await addColumnIfMissing(store, `ADD COLUMN compat_status TEXT NOT NULL DEFAULT 'uninspected'`);
  await addColumnIfMissing(store, `ADD COLUMN type_source TEXT NOT NULL DEFAULT 'inspected'`);
  await addColumnIfMissing(store, "ADD COLUMN recovery_digest TEXT NOT NULL DEFAULT ''");
  await addColumnIfMissing(store, 'ADD COLUMN collection_mask INTEGER NOT NULL DEFAULT 0');
  // 由 .mpkg 提取出的媒体记录关联原包，删除/清理时一并处理（只删本 App 管理的路径）。
  await addColumnIfMissing(store, `ADD COLUMN source_package_path TEXT NOT NULL DEFAULT ''`);
  // 卡片缩略图（包内预览图或视频封面）。
  await addColumnIfMissing(store, `ADD COLUMN preview_path TEXT NOT NULL DEFAULT ''`);
}

interface LegacyRecordRow {
  id: number;
  filePath: string;
  fileName: string;
}

/**
 * 旧版本把 project.json 直接登记为 Scene。这里逐条处理 compat_status = 'uninspected' 的记录：
 * 受管包内的清单按包重新识别；孤立清单（单独导入的副本）标为 invalidManifest；其它记录按扩展名登记过，标为 ready。
 * 每条记录单独提交，单条失败保持 uninspected 下次重试；处理过的记录不再是 uninspected，因此重复启动幂等。
 * 迁移只更新路由字段，不删除任何文件，也不改 id/tags/resource_source/访问时间。
 */
async function migrateLegacyProjectRecords(store: relationalStore.RdbStore): Promise<void> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('compat_status', 'uninspected');
  const resultSet: relationalStore.ResultSet = await store.query(predicates, ['id', 'file_path', 'file_name']);
  const rows: LegacyRecordRow[] = [];
  try {
    while (resultSet.goToNextRow()) {
      rows.push({
        id: resultSet.getLong(resultSet.getColumnIndex('id')),
        filePath: resultSet.getString(resultSet.getColumnIndex('file_path')) ?? '',
        fileName: resultSet.getString(resultSet.getColumnIndex('file_name')) ?? '',
      });
    }
  } finally {
    resultSet.close();
  }
  const root: string = wallpaperRoot();
  let rerouted: number = 0;
  for (let i: number = 0; i < rows.length; i++) {
    const row: LegacyRecordRow = rows[i];
    try {
      const plan: LegacyRecordPlan = planLegacyRecordMigration(row.filePath, row.fileName, root);
      if (plan.action === 'ready') {
        await updateRecordColumns(store, row.id, { 'compat_status': 'ready' });
      } else if (plan.action === 'orphanManifest') {
        await updateRecordColumns(store, row.id, {
          'wallpaper_type': WallpaperType.UNKNOWN,
          'compat_status': 'invalidManifest',
          'type_source': 'unknown',
        });
        rerouted += 1;
      } else {
        await reidentifyProjectRecord(store, row.id, row.filePath, plan.projectRoot);
        rerouted += 1;
      }
    } catch (_error) {
      // 单条记录失败保持 uninspected，下次启动重试，不影响其它记录。
    }
  }
  if (rerouted > 0) {
    notifyLocalWallpaperDataChanged();
    hilog.info(DOMAIN, TAG, `重识别旧项目记录: ${rerouted} 条`);
  }
}

/** 按清单所在目录（受管包内）重新解析一条旧 project.json 记录。 */
async function reidentifyProjectRecord(
  store: relationalStore.RdbStore,
  id: number,
  manifestPath: string,
  projectRoot: string,
): Promise<void> {
  let resolution: ProjectEntryResolution;
  try {
    fileIo.statSync(manifestPath);
    const listing: PackageFileListing = listPackageFiles(projectRoot);
    resolution = resolvePackageEntry(listing.paths, (relativePath: string): string => {
      return readProjectManifestText(`${projectRoot}/${relativePath}`);
    }, createDirectoryInspector(projectRoot));
  } catch (_error) {
    resolution = {
      kind: 'unsupported',
      typeSource: 'unknown',
      status: 'missingAssets',
      entryPath: '',
      reason: '项目清单或包内文件已不存在',
    };
  }
  if (isPlayableCompatStatus(resolution.status) && resolution.entryPath.length > 0) {
    const entryPath: string = `${projectRoot}/${resolution.entryPath}`;
    const entryName: string = resolution.entryPath.substring(resolution.entryPath.lastIndexOf('/') + 1);
    const existingId: number = await findRecordIdByPath(store, entryPath);
    if (existingId >= 0 && existingId !== id) {
      // 同一作品已按新规则登记过入口：合并到那条记录，只删除本条索引，不删除共享的包文件，避免重复作品。
      await mergeDuplicateRecord(store, id, existingId);
      return;
    }
    await updateRecordColumns(store, id, {
      'file_path': entryPath,
      'file_name': entryName,
      'wallpaper_type': projectKindToWallpaperType(resolution.kind),
      'compat_status': resolution.status,
      'type_source': resolution.typeSource,
    });
    return;
  }
  // 不可用：保留原记录与路径，类型改为 unknown（不再把清单当 Scene 打开），写明兼容状态供诊断与重新准备。
  await updateRecordColumns(store, id, {
    'wallpaper_type': WallpaperType.UNKNOWN,
    'compat_status': resolution.status,
    'type_source': resolution.typeSource,
  });
}

async function updateRecordColumns(
  store: relationalStore.RdbStore,
  id: number,
  values: relationalStore.ValuesBucket,
): Promise<void> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('id', id);
  await store.update(values, predicates);
}

async function findRecordIdByPath(store: relationalStore.RdbStore, filePath: string): Promise<number> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('file_path', filePath);
  const resultSet: relationalStore.ResultSet = await store.query(predicates, ['id']);
  try {
    return resultSet.goToNextRow() ? resultSet.getLong(resultSet.getColumnIndex('id')) : -1;
  } finally {
    resultSet.close();
  }
}

/** 把重复的旧记录并入已存在的记录：保留较新的访问时间与非空标签，然后只删除旧记录索引。 */
async function mergeDuplicateRecord(store: relationalStore.RdbStore, legacyId: number, survivorId: number): Promise<void> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.in('id', [legacyId, survivorId]);
  const resultSet: relationalStore.ResultSet = await store.query(predicates, ['id', 'last_accessed_at', 'tags']);
  let legacyAccess: number = 0;
  let legacyTags: string = '';
  let survivorAccess: number = 0;
  let survivorTags: string = '';
  try {
    while (resultSet.goToNextRow()) {
      const rowId: number = resultSet.getLong(resultSet.getColumnIndex('id'));
      const access: number = resultSet.getLong(resultSet.getColumnIndex('last_accessed_at'));
      const tags: string = resultSet.getString(resultSet.getColumnIndex('tags')) ?? '';
      if (rowId === legacyId) {
        legacyAccess = access;
        legacyTags = tags;
      } else {
        survivorAccess = access;
        survivorTags = tags;
      }
    }
  } finally {
    resultSet.close();
  }
  await updateRecordColumns(store, survivorId, {
    'last_accessed_at': Math.max(legacyAccess, survivorAccess),
    'tags': survivorTags.length > 0 ? survivorTags : legacyTags,
  });
  const legacy: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  legacy.equalTo('id', legacyId);
  await store.delete(legacy);
}

/**
 * 登记一个包目录的入口：入口已登记则不动；同一包目录内若有不可用的旧记录（例如被迁移标为 unknown 的
 * project.json），就地更新它的路由而不是再插入一件重复作品（T10）；否则插入新记录。
 */
export async function upsertPackageEntryRecord(item: NewLocalWallpaper, packageDirectory: string): Promise<number> {
  const normalizedPath: string = normalizeOwnedWallpaperPath(item.filePath);
  if (normalizedPath.length === 0) {
    throw new Error('壁纸文件必须位于应用壁纸目录内');
  }
  return await withQuotaMutex<number>(async (): Promise<number> => {
    const store: relationalStore.RdbStore = await getStore();
    if (await existsByPath(normalizedPath)) {
      return await findRecordIdByPath(store, normalizedPath);
    }
    const prefix: string = `${packageDirectory.replace(/\/+$/, '')}/`;
    const resultSet: relationalStore.ResultSet = await store.query(
      new relationalStore.RdbPredicates(TABLE_NAME), ['id', 'file_path', 'compat_status']);
    let reusableId: number = -1;
    try {
      while (resultSet.goToNextRow()) {
        const path: string = resultSet.getString(resultSet.getColumnIndex('file_path')) ?? '';
        const status: string = readOptionalString(resultSet, 'compat_status', 'uninspected');
        if (path.startsWith(prefix) && !isPlayableCompatStatus(status)) {
          reusableId = resultSet.getLong(resultSet.getColumnIndex('id'));
          break;
        }
      }
    } finally {
      resultSet.close();
    }
    if (reusableId < 0) {
      return await insertWallpaperUnlocked(store, item);
    }
    const updateValues: relationalStore.ValuesBucket = {
      'file_path': normalizedPath,
      'file_name': item.fileName,
      'file_size_bytes': item.fileSizeBytes,
      'wallpaper_type': item.wallpaperType,
      'last_accessed_at': Date.now(),
      'compat_status': item.compatStatus ?? 'ready',
      'type_source': item.typeSource ?? 'inspected',
    };
    const sourcePackagePath: string = normalizeOwnedWallpaperPath(item.sourcePackagePath ?? '');
    updateValues['source_package_path'] = sourcePackagePath;
    if (item.previewPath !== undefined) {
      updateValues['preview_path'] = item.previewPath === PREVIEW_NONE
        ? PREVIEW_NONE
        : normalizeOwnedWallpaperPath(item.previewPath);
    }
    const rowId: number = reusableId;
    const update = new relationalStore.RdbPredicates(TABLE_NAME).equalTo('id', rowId);
    const applyUpdate = async (transaction: relationalStore.Transaction | null): Promise<number> => {
      const count: number = transaction === null ? await store.update(updateValues, update)
        : await transaction.update(updateValues, update);
      if (count !== 1) { throw new Error('本地壁纸索引已变化，请重试导入'); }
      return rowId;
    };
    if (item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT) {
      await applyUpdate(null);
    } else {
      await commitWallpaperWithQuota(store, item.fileSizeBytes, rowId, applyUpdate);
    }
    notifyLocalWallpaperDataChanged();
    hilog.info(DOMAIN, TAG, `更新包入口路由: id=${rowId}`);
    return rowId;
  });
}

/** 读取可能因增量迁移失败而缺失的列；缺列时返回默认值而不是让整次查询失败。 */
function readOptionalString(resultSet: relationalStore.ResultSet, column: string, fallback: string): string {
  const index: number = resultSet.getColumnIndex(column);
  if (index < 0) {
    return fallback;
  }
  try {
    return resultSet.getString(index) ?? fallback;
  } catch (_error) {
    return fallback;
  }
}

/** 文件描述符上的定位读取字节源；每次读取带明确 offset，不依赖共享游标。 */
class FdByteSource implements ByteSource {
  private readonly fd: number;
  private readonly size: number;

  constructor(fd: number, size: number) {
    this.fd = fd;
    this.size = size;
  }

  get length(): number {
    return this.size;
  }

  readAt(position: number, length: number): Uint8Array {
    if (!Number.isSafeInteger(position) || !Number.isSafeInteger(length) || position < 0 || length < 0 ||
      position + length > this.size) {
      throw new ContainerError('outOfBounds');
    }
    if (length === 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = new Uint8Array(length);
    let filled: number = 0;
    while (filled < length) {
      const want: number = length - filled;
      const buffer: ArrayBuffer = filled === 0 ? out.buffer as ArrayBuffer : new ArrayBuffer(want);
      const count: number = fileIo.readSync(this.fd, buffer, { offset: position + filled, length: want });
      if (count <= 0 || count > want) {
        throw new ContainerError('truncated');
      }
      if (filled > 0) {
        out.set(new Uint8Array(buffer, 0, count), filled);
      }
      filled += count;
    }
    return out;
  }
}

/** 把范围读者分块写到目标文件；写入字节数必须与条目大小一致，否则视为失败。 */
async function copyRangeToFile(range: VirtualFileRange, targetPath: string, expectedBytes: number): Promise<void> {
  const target: fileIo.File = fileIo.openSync(
    targetPath,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY,
  );
  let written: number = 0;
  try {
    while (range.remaining > 0) {
      const chunk: Uint8Array = range.read(MPKG_COPY_CHUNK_BYTES);
      if (chunk.length === 0) {
        break;
      }
      const buffer: ArrayBuffer = chunk.byteOffset === 0 && chunk.byteLength === chunk.buffer.byteLength
        ? chunk.buffer as ArrayBuffer
        : chunk.slice().buffer as ArrayBuffer;
      // offset 是文件写入位置；短写时从缓冲区剩余部分继续写，连续零字节写入视为失败。
      let chunkWritten: number = 0;
      while (chunkWritten < chunk.length) {
        const pending: ArrayBuffer = chunkWritten === 0 ? buffer : buffer.slice(chunkWritten, chunk.length);
        const count: number = await fileIo.write(target.fd, pending,
          { offset: written + chunkWritten, length: chunk.length - chunkWritten });
        if (count <= 0) {
          throw new Error('提取媒体时写入不完整');
        }
        chunkWritten += count;
      }
      written += chunkWritten;
    }
  } finally {
    fileIo.closeSync(target);
  }
  if (written !== expectedBytes) {
    throw new Error('提取媒体时长度与包内索引不一致');
  }
}

function mpkgErrorCode(error: Object): string {
  const containerError: ContainerError = error as ContainerError;
  return typeof containerError.code === 'string' ? containerError.code : 'invalid';
}

/** 打开 .mpkg 并按包内 project.json 规划入口；调用方负责关闭 file。 */
interface OpenedMpkg {
  reader: MpkgReader;
  plan: MpkgImportPlan;
}

function openMpkgPlan(file: fileIo.File, mpkgBytes: number): OpenedMpkg {
  let reader: MpkgReader;
  try {
    reader = new MpkgReader(new FdByteSource(file.fd, mpkgBytes));
  } catch (error) {
    throw new Error(`不是有效的 .mpkg 包（${mpkgErrorCode(error as Object)}）`);
  }
  const mpkg: MpkgReader = reader;
  const inspector: ProjectEntryInspector = {
    readText: (path: string, maxBytes: number): string => decodeUtf8Strict(mpkg.readEntry(path, maxBytes)),
    readHead: (path: string, maxBytes: number): Uint8Array => mpkg.openRange(path).readAt(0, maxBytes),
  };
  const names: string[] = mpkg.listEntries().map((entry: MpkgEntry): string => entry.name);
  return { reader: mpkg, plan: planMpkgImport(names, mpkg.index.profile, inspector) };
}

/** 本地库显示名：优先使用清单标题（去掉文件名中不安全的字符），没有标题时用原文件名。 */
export function displayNameFor(title: string, fallbackBase: string, extension: string): string {
  const clean: string = title.replace(/[\\/:*?"<>|\u0000-\u001f]/g, ' ').trim();
  const base: string = clean.length > 0 ? clean : (fallbackBase.length > 0 ? fallbackBase : 'mpkg');
  return `${base}${extension}`;
}

/** 把包内预览图提取到 targetBase + .preview<ext>；没有预览或失败返回空串。 */
async function extractMpkgPreview(mpkg: MpkgReader, previewEntry: string, targetBase: string): Promise<string> {
  if (previewEntry.length === 0) {
    return '';
  }
  const entry: MpkgEntry | null = mpkg.findEntry(previewEntry);
  if (entry === null || entry.dataSize <= 0 || entry.dataSize > MPKG_PREVIEW_MAX_BYTES) {
    return '';
  }
  const target: string = `${targetBase}.preview${getSafeExtension(entry.name)}`;
  try {
    await copyRangeToFile(mpkg.openRange(entry.name), target, entry.dataSize);
    return target;
  } catch (_error) {
    try {
      await fileIo.unlink(target);
    } catch (_cleanup) {
      // 没写出时无需清理。
    }
    return '';
  }
}

/** 视频没有包内预览图时生成封面 JPEG（best effort）。 */
async function posterForVideo(videoPath: string): Promise<string> {
  const target: string = `${videoPath}.poster.jpg`;
  return (await generateVideoPoster(videoPath, target)) ? target : '';
}

function fileSizeOrZero(path: string): number {
  if (path.length === 0) {
    return 0;
  }
  try {
    return fileIo.statSync(path).size;
  } catch (_error) {
    return 0;
  }
}

/** 按规划从包内提取入口媒体（已校验范围，分块写 .part 再改名）；返回媒体路径。 */
async function extractMpkgMedia(
  mpkg: MpkgReader,
  plan: MpkgImportPlan,
  extraReservedBytes: number = 0,
  peakExtraBytes: number = 0,
  resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT,
): Promise<string> {
  const entry: MpkgEntry | null = mpkg.findEntry(plan.entryPath);
  if (entry === null) {
    throw new Error('mpkg 内的入口条目不存在');
  }
  if (!Number.isSafeInteger(entry.dataSize) || entry.dataSize <= 0) {
    throw new Error('mpkg 内的媒体大小无效');
  }
  const extension: string = getSafeExtension(entry.name);
  if (classifyLocalWallpaperFile(`x${extension}`) !== projectKindToWallpaperType(plan.kind)) {
    throw new Error('mpkg 内的媒体扩展名与入口类型不一致');
  }
  if (resourceSource !== WallpaperResourceSource.LOCAL_IMPORT) {
    if (extraReservedBytes > 0) {
      // 需保留原 .mpkg 包时按“媒体 + 原包/预览”合计数一次校验并预留容量，避免淘汰旧项目后再超限失败。
      await ensureLocalWallpaperCapacity(entry.dataSize + extraReservedBytes);
    } else {
      await ensureLocalWallpaperCapacity(entry.dataSize);
    }
  }
  importSequence = (importSequence + 1) % 1000000;
  const target: string = `${wallpaperRoot()}${Date.now()}_${importSequence}_mpkg${extension}`;
  const partPath: string = `${target}.part`;
  const claim: DeviceSpaceClaim =
    claimLocalWallpaperDiskSpace(entry.dataSize + peakExtraBytes, (): number => fileSizeOrZero(partPath));
  try {
    await copyRangeToFile(mpkg.openRange(entry.name), partPath, entry.dataSize);
    await fileIo.rename(partPath, target);
  } catch (error) {
    try {
      await fileIo.unlink(partPath);
    } catch (_cleanupError) {
      // 临时文件可能尚未创建。
    }
    throw error as Error;
  } finally {
    claim.release();
  }
  return target;
}

/**
 * 导入已复制到 wallpapers 目录的 .mpkg：先校验索引，再读包内 project.json 按 type/file 判定入口。
 * - 视频/图片包：提取入口媒体与预览图，记录名用清单标题；纯媒体包提取后删除原包（不重复占用空间）。
 * - 官方“场景导出为视频”的包（type=scene 且 file 为视频）：提取视频直接播放，原包保留给将来的场景运行时。
 * - 场景/Web/无法识别：只登记原包（类型绝不标成 video/image），同样提取预览图作缩略图。
 * 索引校验失败时抛出，由调用方删除副本。提取失败只删除本次产生的文件，原包副本由调用方处理。
 */
async function importMpkgCopy(mpkgPath: string, displayName: string, mpkgBytes: number,
  resourceSource: WallpaperResourceSource): Promise<number> {
  const file: fileIo.File = fileIo.openSync(mpkgPath, fileIo.OpenMode.READ_ONLY);
  let mediaPath: string = '';
  let previewPath: string = '';
  let packageClosed: boolean = false;
  try {
    const opened: OpenedMpkg = openMpkgPlan(file, mpkgBytes);
    const plan: MpkgImportPlan = opened.plan;
    const baseName: string = displayName.replace(/\.mpkg$/i, '');

    if (plan.action !== 'extract') {
      if (plan.previewPath.length > 0) { requireLocalWallpaperDiskSpace(MPKG_PREVIEW_MAX_BYTES); }
      previewPath = await extractMpkgPreview(opened.reader, plan.previewPath, mpkgPath);
      const rowId: number = await insertWallpaper({
        fileName: displayNameFor(plan.title, baseName, '.mpkg'),
        filePath: mpkgPath,
        fileSizeBytes: mpkgBytes + fileSizeOrZero(previewPath),
        wallpaperType: projectKindToWallpaperType(plan.kind),
        tags: 'mpkg-package',
        resourceSource: resourceSource,
        compatStatus: plan.status,
        typeSource: plan.typeSource,
        previewPath: previewPath,
      });
      previewPath = '';
      return rowId;
    }

    const previewEntry: MpkgEntry | null = plan.previewPath.length > 0
      ? opened.reader.findEntry(plan.previewPath) : null;
    const previewBytes: number = previewEntry !== null && previewEntry.dataSize > 0 &&
      previewEntry.dataSize <= MPKG_PREVIEW_MAX_BYTES ? previewEntry.dataSize : 0;
    const extraBytes: number = (plan.keepPackage ? mpkgBytes : 0) + previewBytes;
    mediaPath = await extractMpkgMedia(opened.reader, plan, extraBytes, previewBytes, resourceSource);
    previewPath = await extractMpkgPreview(opened.reader, plan.previewPath, mediaPath);
    fileIo.closeSync(file);
    packageClosed = true;
    if (previewPath.length === 0 && plan.kind === 'video') {
      previewPath = await posterForVideo(mediaPath);
    }
    const extension: string = getSafeExtension(plan.entryPath);
    const mediaBytes: number = fileSizeOrZero(mediaPath) + fileSizeOrZero(previewPath);
    const rowId: number = await insertWallpaper({
      fileName: displayNameFor(plan.title, baseName, extension),
      filePath: mediaPath,
      fileSizeBytes: plan.keepPackage ? mediaBytes + mpkgBytes : mediaBytes,
      wallpaperType: projectKindToWallpaperType(plan.kind),
      tags: 'mpkg-package',
      resourceSource: resourceSource,
      compatStatus: plan.status,
      typeSource: plan.typeSource,
      sourcePackagePath: plan.keepPackage ? mpkgPath : '',
      previewPath: previewPath,
    });
    mediaPath = '';
    previewPath = '';
    if (!plan.keepPackage) {
      // 纯媒体包：媒体与预览已独立保存，原包不再需要。
      await removeOwnedFile(mpkgPath);
    }
    return rowId;
  } catch (error) {
    for (const leftover of [mediaPath, previewPath]) {
      if (leftover.length > 0) {
        try {
          await fileIo.unlink(leftover);
        } catch (_cleanupError) {
          // 保留原始错误。
        }
      }
    }
    throw error as Error;
  } finally {
    if (!packageClosed) {
      try {
        fileIo.closeSync(file);
      } catch (_closeError) {
        // 关闭失败不改变导入结果。
      }
    }
  }
}

interface MpkgRefreshRow {
  id: number;
  filePath: string;
  fileName: string;
  sourcePackagePath: string;
  wallpaperType: string;
  typeSource: string;
  resourceSource: WallpaperResourceSource;
}

/**
 * 旧版导入的 .mpkg 记录（preview_path 为空）补齐：清单标题作显示名、包内预览图或视频封面作缩略图；
 * 旧版未能播放的“场景导出视频”包提取视频；纯视频包删除重复的原包并校正占用。逐条处理，单条失败不影响其它。
 */
async function refreshMpkgRecords(store: relationalStore.RdbStore): Promise<void> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('preview_path', '');
  const resultSet: relationalStore.ResultSet = await store.query(predicates);
  const rows: MpkgRefreshRow[] = [];
  try {
    while (resultSet.goToNextRow()) {
      rows.push({
        id: resultSet.getLong(resultSet.getColumnIndex('id')),
        filePath: resultSet.getString(resultSet.getColumnIndex('file_path')) ?? '',
        fileName: resultSet.getString(resultSet.getColumnIndex('file_name')) ?? '',
        sourcePackagePath: readOptionalString(resultSet, 'source_package_path', ''),
        wallpaperType: resultSet.getString(resultSet.getColumnIndex('wallpaper_type')) ?? '',
        typeSource: readOptionalString(resultSet, 'type_source', ''),
        resourceSource: parseWallpaperResourceSource(readOptionalString(resultSet, 'resource_source', '')),
      });
    }
  } finally {
    resultSet.close();
  }
  let changed: number = 0;
  for (let i: number = 0; i < rows.length; i++) {
    try {
      if (await refreshOneRecord(store, rows[i])) {
        changed += 1;
      }
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'mpkg record refresh failed for one row');
    }
  }
  if (changed > 0) {
    notifyLocalWallpaperDataChanged();
    hilog.info(DOMAIN, TAG, `补齐本地库缩略图/标题: ${changed} 条`);
  }
}

async function refreshOneRecord(store: relationalStore.RdbStore, row: MpkgRefreshRow): Promise<boolean> {
  const isPackageRow: boolean = /\.mpkg$/i.test(row.filePath);
  const packagePath: string = row.sourcePackagePath.length > 0 ? row.sourcePackagePath : (isPackageRow ? row.filePath : '');
  if (packagePath.length === 0) {
    // 非包记录：视频补一张封面，其它记录标记为没有缩略图（图片本身就是缩略图）。
    const poster: string = row.wallpaperType === WallpaperType.VIDEO ? await posterForVideo(row.filePath) : '';
    try {
      await updateRecordColumns(store, row.id, { 'preview_path': poster.length > 0 ? poster : PREVIEW_NONE });
    } catch (error) {
      if (poster.length > 0) {
        try {
          await fileIo.unlink(poster);
        } catch (_cleanup) {
          // 清理孤儿封面失败不覆盖原始错误。
        }
      }
      throw error as Error;
    }
    return poster.length > 0;
  }
  let packageBytes: number = 0;
  try {
    packageBytes = fileIo.statSync(packagePath).size;
  } catch (_error) {
    await updateRecordColumns(store, row.id, { 'preview_path': PREVIEW_NONE });
    return false;
  }
  const file: fileIo.File = fileIo.openSync(packagePath, fileIo.OpenMode.READ_ONLY);
  let packageClosed: boolean = false;
  let opened: OpenedMpkg;
  let mediaPath: string = isPackageRow ? '' : row.filePath;
  let previewPath: string = '';
  try {
    opened = openMpkgPlan(file, packageBytes);
    const plan: MpkgImportPlan = opened.plan;
    if (isPackageRow && plan.action === 'extract') {
      // 旧版只登记了原包（例如场景导出视频被判为不支持）：现在提取视频，记录改为可播放。
      mediaPath = await extractMpkgMedia(opened.reader, plan, 0, 0, row.resourceSource);
    }
    previewPath = await extractMpkgPreview(opened.reader, plan.previewPath,
      mediaPath.length > 0 ? mediaPath : packagePath);
    fileIo.closeSync(file);
    packageClosed = true;
    if (previewPath.length === 0 && mediaPath.length > 0 && plan.kind === 'video') {
      previewPath = await posterForVideo(mediaPath);
    }
    const baseName: string = row.fileName.replace(/\.[A-Za-z0-9]+$/, '');
    if (mediaPath.length > 0) {
      const keep: boolean = plan.keepPackage;
      const mediaBytes: number = fileSizeOrZero(mediaPath) + fileSizeOrZero(previewPath);
      await updateRecordColumns(store, row.id, {
        'file_path': mediaPath,
        'file_name': displayNameFor(plan.title, baseName, getSafeExtension(mediaPath)),
        'wallpaper_type': projectKindToWallpaperType(plan.kind),
        'compat_status': plan.status,
        'type_source': plan.typeSource,
        'preview_path': previewPath.length > 0 ? previewPath : PREVIEW_NONE,
        'source_package_path': keep ? packagePath : '',
        'file_size_bytes': keep ? mediaBytes + packageBytes : mediaBytes,
      });
      previewPath = '';
      if (isPackageRow) {
        mediaPath = '';
      }
      if (!keep) {
        await removeOwnedFile(packagePath);
      }
    } else {
      await updateRecordColumns(store, row.id, {
        'file_name': displayNameFor(plan.title, baseName, '.mpkg'),
        'preview_path': previewPath.length > 0 ? previewPath : PREVIEW_NONE,
        'compat_status': plan.status,
        'file_size_bytes': packageBytes + fileSizeOrZero(previewPath),
      });
      previewPath = '';
    }
    return true;
  } catch (error) {
    if (previewPath.length > 0) {
      try {
        await fileIo.unlink(previewPath);
      } catch (_cleanup) {
        // 清理孤儿预览图失败不覆盖原始错误。
      }
    }
    if (isPackageRow && mediaPath.length > 0) {
      try {
        await fileIo.unlink(mediaPath);
      } catch (_cleanup) {
        // 保留原记录。
      }
    }
    throw error as Error;
  } finally {
    if (!packageClosed) {
      try {
        fileIo.closeSync(file);
      } catch (_closeError) {
        // 已关闭。
      }
    }
  }
}

/**
 * 插入本地壁纸记录。
 * @returns 新记录的 id
 */
export async function insertWallpaper(item: NewLocalWallpaper): Promise<number> {
  return await withQuotaMutex<number>(async (): Promise<number> => {
    const store: relationalStore.RdbStore = await getStore();
    return await insertWallpaperUnlocked(store, item);
  });
}

async function insertWallpaperUnlocked(store: relationalStore.RdbStore, item: NewLocalWallpaper): Promise<number> {
  const normalizedPath: string = normalizeOwnedWallpaperPath(item.filePath);
  if (normalizedPath.length === 0) {
    throw new Error('壁纸文件必须位于应用壁纸目录内');
  }
  const now: number = Date.now();

  const valueBucket: relationalStore.ValuesBucket = {
    'file_name': item.fileName,
    'file_path': normalizedPath,
    'file_size_bytes': item.fileSizeBytes,
    'wallpaper_type': item.wallpaperType,
    'imported_at': now,
    'last_accessed_at': now,
    'tags': item.tags,
    'resource_source': item.resourceSource ?? WallpaperResourceSource.LOCAL_IMPORT,
    'compat_status': item.compatStatus ?? 'ready',
    'type_source': item.typeSource ?? 'inspected',
  };
  // 容器提取记录关联原件（MPKG 或单文件动态 JPG），普通导入不依赖此列。
  const sourcePackagePath: string = normalizeOwnedWallpaperPath(item.sourcePackagePath ?? '');
  if (sourcePackagePath.length > 0) {
    valueBucket['source_package_path'] = sourcePackagePath;
  }
  const previewPath: string = item.previewPath === PREVIEW_NONE ? PREVIEW_NONE
    : normalizeOwnedWallpaperPath(item.previewPath ?? '');
  if (previewPath.length > 0) {
    valueBucket['preview_path'] = previewPath;
  }

  let rowId: number;
  if (item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT) {
    rowId = await store.insert(TABLE_NAME, valueBucket);
    if (rowId <= 0) { throw new Error('无法写入本地壁纸索引'); }
  } else {
    rowId = await commitWallpaperWithQuota(store, item.fileSizeBytes, -1,
      (transaction: relationalStore.Transaction | null): Promise<number> => transaction === null
        ? store.insert(TABLE_NAME, valueBucket) : transaction.insert(TABLE_NAME, valueBucket));
  }
  notifyLocalWallpaperDataChanged();
  hilog.info(DOMAIN, TAG, `插入壁纸: id=${rowId}`);
  return rowId;
}

interface LocalWallpaperQuotaCandidate {
  id: number;
  filePath: string;
  fileSizeBytes: number;
}

/** Only standalone, reproducible Workshop previews may be reclaimed automatically. */
function isReclaimablePreview(path: string, source: string, packagePath: string, previewPath: string): boolean {
  return source === WallpaperResourceSource.PUBLIC_PREVIEW && path.length > 0 && packagePath.length === 0 &&
    (previewPath.length === 0 || previewPath === path) && /^steam_\d+\.[a-z0-9]+$/i.test(path.slice(wallpaperRoot().length));
}

/** Checks admission without modifying the current library. The final write rechecks under the same mutex. */
export async function ensureLocalWallpaperCapacity(requiredBytes: number): Promise<void> {
  await withQuotaMutex<void>(async (): Promise<void> => {
    await planLocalWallpaperReclaim(await getStore(), requiredBytes, -1);
  });
}

async function planLocalWallpaperReclaim(
  store: relationalStore.RdbStore, requiredBytes: number, excludeId: number,
): Promise<LocalWallpaperQuotaCandidate[]> {
  if (requiredBytes <= 0) { return []; }
  const limitBytes: number = getLocalWallpaperLimitBytes();
  if (requiredBytes > limitBytes) {
    throw new Error(`文件大小超过本地缓存上限（${formatLocalWallpaperLimit(limitBytes)}），可在下载页扩容`);
  }
  const predicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.orderByAsc('last_accessed_at');
  predicates.orderByAsc('imported_at');
  const resultSet: relationalStore.ResultSet = await store.query(predicates);
  const candidates: LocalWallpaperQuotaCandidate[] = [];
  let remaining: number = requiredBytes - limitBytes;
  try {
    while (resultSet.goToNextRow()) {
      const id: number = resultSet.getLong(resultSet.getColumnIndex('id'));
      if (id === excludeId) { continue; }
      const source: string = readOptionalString(resultSet, 'resource_source', '');
      // 分享接收和手动导入的壁纸由用户管理，不占用本地缓存上限配额，也不会被自动淘汰。
      if (source === WallpaperResourceSource.LOCAL_IMPORT) { continue; }
      const bytes: number = Math.max(0, resultSet.getLong(resultSet.getColumnIndex('file_size_bytes')));
      remaining += bytes;
      const filePath: string = normalizeOwnedWallpaperPath(resultSet.getString(resultSet.getColumnIndex('file_path')) ?? '');
      if (bytes > 0 && isReclaimablePreview(filePath, source,
        readOptionalString(resultSet, 'source_package_path', ''), readablePreviewPath(readOptionalString(resultSet, 'preview_path', '')))) {
        candidates.push({ id, filePath, fileSizeBytes: bytes });
      }
    }
  } finally {
    resultSet.close();
  }
  const reclaim: LocalWallpaperQuotaCandidate[] = [];
  for (let i: number = 0; i < candidates.length && remaining > 0; i++) {
    reclaim.push(candidates[i]);
    remaining -= candidates[i].fileSizeBytes;
  }
  if (remaining > 0) {
    throw new Error('本地库空间不足，请在下载页扩容或手动删除壁纸后重试');
  }
  return reclaim;
}

/** Commit the new record and LRU index updates together. Remove cache bytes only after the database commit. */
async function commitWallpaperWithQuota(
  store: relationalStore.RdbStore, requiredBytes: number, excludeId: number,
  write: (transaction: relationalStore.Transaction | null) => Promise<number>,
): Promise<number> {
  const reclaim: LocalWallpaperQuotaCandidate[] = await planLocalWallpaperReclaim(store, requiredBytes, excludeId);
  if (reclaim.length === 0) {
    const rowId: number = await write(null);
    if (rowId <= 0) { throw new Error('无法写入本地壁纸索引'); }
    return rowId;
  }
  const transaction: relationalStore.Transaction = await store.createTransaction({
    transactionType: relationalStore.TransactionType.IMMEDIATE,
  });
  let rowId: number;
  try {
    rowId = await write(transaction);
    if (rowId <= 0) { throw new Error('无法写入本地壁纸索引'); }
    for (const candidate of reclaim) {
      const row = new relationalStore.RdbPredicates(TABLE_NAME);
      row.equalTo('id', candidate.id).equalTo('file_path', candidate.filePath)
        .equalTo('resource_source', WallpaperResourceSource.PUBLIC_PREVIEW);
      if (await transaction.delete(row) !== 1) { throw new Error('本地缓存已变化，请重试导入'); }
    }
    await transaction.commit();
  } catch (error) {
    try { await transaction.rollback(); } catch (_error) {}
    throw error as Error;
  }
  for (const candidate of reclaim) { await removeOwnedFile(candidate.filePath); }
  return rowId;
}

/**
 * 将 Picker 返回的临时 URI 复制到应用沙箱后再写入索引。
 *
 * DocumentViewPicker 默认只授予临时读取权限，URI 不能作为跨重启的文件路径保存。
 * 这里在授权仍有效时打开源文件 FD，并用 FD 复制到 filesDir/wallpapers；数据库只保存
 * 应用自己的副本，删除记录时可由 removeOwnedFile 安全清理。
 */
export async function importPickedWallpaper(
  uri: string,
  fileName: string,
  wallpaperType: WallpaperType,
  resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT,
): Promise<number> {
  if (uri.length === 0) {
    throw new Error('empty picker URI');
  }

  const context: Context = getAppContext();
  const wallpaperDir: string = `${context.filesDir}/wallpapers`;
  ensureDirectory(wallpaperDir);
  const sourceFile: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  let destinationFile: fileIo.File | null = null;
  let destinationPath: string = '';
  let moving: ImportedSingleFileVideo | null = null;
  let poster: string = '';
  let claim: DeviceSpaceClaim | null = null;
  try {
    const sourceStat: fileIo.Stat = fileIo.statSync(sourceFile.fd);
    if (!Number.isSafeInteger(sourceStat.size) || sourceStat.size <= 0) { throw new Error('导入文件为空或无法读取'); }
    if (resourceSource !== WallpaperResourceSource.LOCAL_IMPORT) {
      await ensureLocalWallpaperCapacity(sourceStat.size);
    }
    claim = claimLocalWallpaperDiskSpace(sourceStat.size,
      (): number => destinationFile === null ? 0 : fileIo.statSync(destinationFile.fd).size, context);
    const extension: string = getSafeExtension(fileName);
    importSequence = (importSequence + 1) % 1000000;
    destinationPath = `${wallpaperDir}/${Date.now()}_${importSequence}${extension}`;
    destinationFile = fileIo.openSync(
      destinationPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
    );
    await fileIo.copyFile(sourceFile.fd, destinationFile.fd);
    if (fileIo.statSync(destinationFile.fd).size !== sourceStat.size) {
      throw new Error('导入文件没有完整复制，请重试');
    }
    fileIo.fsyncSync(destinationFile.fd);
    fileIo.closeSync(destinationFile);
    destinationFile = null;
    claim.release();

    if (isMpkgFileName(fileName)) {
      return await importMpkgCopy(destinationPath, fileName, sourceStat.size, resourceSource);
    }
    if (extension === '.pkg' && !hasScenePackageHeader(destinationPath)) {
      throw new Error('这不是有效的场景包，请选择作品目录里的 scene.pkg');
    }
    moving = await extractImportedSingleFileVideo(destinationPath, context, async (videoBytes: number): Promise<void> => {
      claim = claimLocalWallpaperDiskSpace(videoBytes, (): number => 0, context);
      if (resourceSource !== WallpaperResourceSource.LOCAL_IMPORT) {
        await ensureLocalWallpaperCapacity(sourceStat.size + videoBytes);
      }
    });
    if (moving !== null) {
      const rowId: number = await insertWallpaper({
        fileName: fileName.length > 0 ? fileName : 'wallpaper.jpg',
        filePath: moving.path,
        fileSizeBytes: sourceStat.size + moving.bytes,
        wallpaperType: WallpaperType.VIDEO,
        tags: '', resourceSource, compatStatus: 'ready', typeSource: 'single-file-moving-photo',
        sourcePackagePath: destinationPath, previewPath: destinationPath,
      });
      moving = null;
      return rowId;
    }
    // 视频生成一张封面作为本地库缩略图（失败不影响导入）。
    poster = wallpaperType === WallpaperType.VIDEO ? await posterForVideo(destinationPath) : '';
    const rowId: number = await insertWallpaper({
      fileName: fileName.length > 0 ? fileName : `wallpaper${extension}`,
      filePath: destinationPath,
      fileSizeBytes: sourceStat.size + fileSizeOrZero(poster),
      wallpaperType: wallpaperType,
      tags: '',
      resourceSource: resourceSource,
      previewPath: poster.length > 0 ? poster : PREVIEW_NONE,
    });
    poster = '';
    return rowId;
  } catch (error) {
    if (moving !== null) { try { await fileIo.unlink(moving.path); } catch (_cleanupError) {} }
    if (poster.length > 0) { try { await fileIo.unlink(poster); } catch (_cleanupError) {} }
    if (destinationFile !== null) {
      try {
        fileIo.closeSync(destinationFile);
      } catch (_closeError) {
        // 继续尝试删除目标文件。
      }
      destinationFile = null;
    }
    if (destinationPath.length > 0) {
      try {
        await fileIo.unlink(destinationPath);
      } catch (_cleanupError) {
        // 保留原始导入错误，清理失败不会覆盖它。
      }
    }
    const importError: FileIoError = error as FileIoError;
    if (error instanceof SingleFileMovingPhotoError) {
      throw new Error('动态 JPG 结构不完整，无法读取内嵌视频，请重新获取原文件。');
    }
    throw new Error(importError.message ?? 'unable to import wallpaper');
  } finally {
    claim?.release();
    if (destinationFile !== null) {
      try {
        fileIo.closeSync(destinationFile);
      } catch (_closeError) {
        // 复制失败时仍继续关闭源文件。
      }
    }
    try {
      fileIo.closeSync(sourceFile);
    } catch (_closeError) {
      // 关闭失败不改变已经完成的索引结果。
    }
  }
}

function getSafeExtension(fileName: string): string {
  const dot: number = fileName.lastIndexOf('.');
  if (dot < 0) {
    return '.bin';
  }
  const extension: string = fileName.substring(dot).toLowerCase();
  const supported: string[] = ['.jpg', '.jpeg', '.png', '.apng', '.gif', '.webp', '.avif', '.avis', '.heic', '.heif',
    '.heifs', '.bmp', '.tif', '.tiff', '.jxl', '.mng', '.mp4', '.mov', '.m4v', '.mkv', '.ts', '.webm', '.html', '.htm', '.json', '.mpkg', '.pkg'];
  return supported.indexOf(extension) >= 0 ? extension : '.bin';
}

/** 同一个记录映射供列表与按ID读取使用，保留原标签、来源与导入/访问时间。 */
function localWallpaperRow(resultSet: relationalStore.ResultSet): LocalWallpaper {
  return {
    id: resultSet.getLong(resultSet.getColumnIndex('id')),
    fileName: resultSet.getString(resultSet.getColumnIndex('file_name')) ?? '',
    filePath: normalizeOwnedWallpaperPath(resultSet.getString(resultSet.getColumnIndex('file_path')) ?? ''),
    fileSizeBytes: resultSet.getLong(resultSet.getColumnIndex('file_size_bytes')),
    wallpaperType: (resultSet.getString(resultSet.getColumnIndex('wallpaper_type')) ?? 'image') as WallpaperType,
    importedAt: resultSet.getLong(resultSet.getColumnIndex('imported_at')),
    lastAccessedAt: resultSet.getLong(resultSet.getColumnIndex('last_accessed_at')),
    tags: resultSet.getString(resultSet.getColumnIndex('tags')) ?? '',
    resourceSource: parseWallpaperResourceSource(resultSet.getString(resultSet.getColumnIndex('resource_source')) ?? ''),
    recoveryDigest: readOptionalString(resultSet, 'recovery_digest', ''),
    collectionMask: Number(readOptionalString(resultSet, 'collection_mask', '0')) || 0,
    compatStatus: readOptionalString(resultSet, 'compat_status', 'uninspected'),
    typeSource: readOptionalString(resultSet, 'type_source', 'inspected'),
    sourcePackagePath: readOptionalString(resultSet, 'source_package_path', ''),
    previewPath: readablePreviewPath(readOptionalString(resultSet, 'preview_path', '')),
  };
}

async function localWallpaperById(store: relationalStore.RdbStore, id: number): Promise<LocalWallpaper | null> {
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('id', id);
  const result: relationalStore.ResultSet = await store.query(predicates);
  try { return result.goToNextRow() ? localWallpaperRow(result) : null; }
  finally { result.close(); }
}

export async function findLocalWallpaperById(id: number): Promise<LocalWallpaper | null> {
  if (!Number.isSafeInteger(id) || id < 1) { return null; }
  const item: LocalWallpaper | null = await localWallpaperById(await getStore(), id);
  return item !== null && item.filePath.length > 0 && fileSizeOrZero(item.filePath) > 0 ? item : null;
}

/** 打开旧图片时识别实况容器，不做全库扫描，也不为升级自动淘汰其它素材。 */
export async function prepareWallpaperForPreview(id: number, cancelled: () => boolean): Promise<LocalWallpaper> {
  if (!Number.isSafeInteger(id) || id < 1) { throw new Error('本地记录无效，请重新打开'); }
  const store: relationalStore.RdbStore = await getStore();
  const item: LocalWallpaper | null = await localWallpaperById(store, id);
  if (cancelled()) { throw new SingleFileMovingPhotoError('cancelled'); }
  if (item === null || item.filePath.length === 0) { throw new Error('壁纸已不在本地库，请重新导入'); }
  if (item.wallpaperType === WallpaperType.WEB && isMpkgFileName(item.filePath)) {
    return await unpackWebPackage(store, item, cancelled);
  }
  // ArkTS 禁止结构类型传参，显式构造候选判断所需字段。
  const record: LegacyMovingPhotoRecord = {
    wallpaperType: item.wallpaperType, sourcePackagePath: item.sourcePackagePath,
    compatStatus: item.compatStatus, filePath: item.filePath
  };
  if (!legacyMovingPhotoCandidate(record, wallpaperRoot())) { return item; }
  const context: Context = getAppContext();
  let extracted: ImportedSingleFileVideo | null = null;
  const space: DeviceSpaceSlot = new DeviceSpaceSlot();
  let committed: boolean = false;
  let totalBytes: number = 0;
  const preview: string = item.previewPath.length > 0 ? item.previewPath : item.filePath;
  const userOwned: boolean = (item.resourceSource as string) === 'local-import';
  try {
    extracted = await extractImportedSingleFileVideo(item.filePath, context, async (videoBytes: number): Promise<void> => {
      const sourceBytes: number = fileIo.statSync(item.filePath).size;
      totalBytes = sourceBytes + videoBytes + (preview !== item.filePath ? fileSizeOrZero(preview) : 0);
      if (!space.hold(claimDeviceSpace(getDeviceFreeBytes(context), videoBytes, DISK_HEADROOM_BYTES))) { throw new Error('设备剩余空间不足以识别实况照片，请清理后重试'); }
      if (!userOwned) {
        if (totalBytes > getLocalWallpaperLimitBytes()) { throw new Error('本地缓存空间不足以识别实况照片，请扩容或清理后重试'); }
        const usage: relationalStore.ResultSet = await store.querySql(LOCAL_WALLPAPER_USAGE_SQL);
        try {
          if (!usage.goToNextRow() || usage.getLong(usage.getColumnIndex('used_bytes')) - item.fileSizeBytes + totalBytes > getLocalWallpaperLimitBytes()) {
            throw new Error('本地缓存空间不足以识别实况照片，请扩容或清理后重试');
          }
        } finally { usage.close(); }
      }
    }, cancelled);
    if (cancelled()) { throw new SingleFileMovingPhotoError('cancelled'); }
    if (extracted === null) { return item; }
    const changes: relationalStore.ValueType = userOwned
      ? await store.execute(IMPORTED_MOVING_PHOTO_UPGRADE_SQL, [
        extracted.path, item.filePath, preview, totalBytes, item.id, item.filePath, item.fileSizeBytes,
      ])
      : await store.execute(LEGACY_MOVING_PHOTO_UPGRADE_SQL, [
        extracted.path, item.filePath, preview, totalBytes, item.id, item.filePath, item.fileSizeBytes,
        totalBytes, getLocalWallpaperLimitBytes(),
      ]);
    if (typeof changes !== 'number') {
      committed = true;
      const confirmed: LocalWallpaper | null = await localWallpaperById(store, id);
      if (confirmed !== null && confirmed.filePath === extracted.path) { notifyLocalWallpaperDataChanged();return confirmed; }
      committed = false;
      throw new Error('识别结果暂未确认，请重新打开');
    }
    if (changes !== 1) { throw new Error('本地记录或缓存空间已变化，请清理或重新打开'); }
    committed = true;
    notifyLocalWallpaperDataChanged();
    const updated: LocalWallpaper | null = await localWallpaperById(store, id);
    if (updated === null) { throw new Error('壁纸已不在本地库，请重新导入'); }
    return updated;
  } catch (error) {
    if (error instanceof SingleFileMovingPhotoError && (error as SingleFileMovingPhotoError).code !== 'cancelled') {
      throw new Error('动态 JPG 结构不完整，无法读取内嵌视频，请重新获取原文件。');
    }
    throw error as Error;
  } finally {
    space.release();
    if (extracted !== null && !committed) { await removeOwnedFile(extracted.path); }
  }
}

/** 场景包以“长度 + PKGV 版本号”开头。 */
function hasScenePackageHeader(path: string): boolean {
  const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const head: ArrayBuffer = new ArrayBuffer(8);
    if (fileIo.readSync(file.fd, head) !== 8) { return false; }
    const bytes: Uint8Array = new Uint8Array(head);
    return String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]) === 'PKGV';
  } finally {
    fileIo.closeSync(file);
  }
}

/**
 * 网页包首次打开：把全部条目解到 local_package_ 目录，让脚本、样式和图片的相对路径可用，
 * 再把记录改指向入口网页并删除原包。任何一步失败都保留原记录和原包。
 */
async function unpackWebPackage(store: relationalStore.RdbStore, item: LocalWallpaper, cancelled: () => boolean): Promise<LocalWallpaper> {
  const packageBytes: number = fileSizeOrZero(item.filePath);
  importSequence = (importSequence + 1) % 1000000;
  const directory: string = `${wallpaperRoot()}local_package_${Date.now()}_${importSequence}`;
  const file: fileIo.File = fileIo.openSync(item.filePath, fileIo.OpenMode.READ_ONLY);
  const space: DeviceSpaceSlot = new DeviceSpaceSlot();
  let committed: boolean = false;
  try {
    const opened: OpenedMpkg = openMpkgPlan(file, packageBytes);
    if (opened.plan.kind !== 'web' || opened.plan.entryPath.length === 0) { throw new Error('网页包缺少入口文件，无法打开'); }
    let total: number = 0;
    for (const entry of opened.reader.listEntries()) { total += entry.dataSize; }
    let written: number = 0;
    space.hold(claimLocalWallpaperDiskSpace(total, (): number => written));
    fileIo.mkdirSync(directory);
    for (const entry of opened.reader.listEntries()) {
      if (cancelled()) { throw new SingleFileMovingPhotoError('cancelled'); }
      const target: string = `${directory}/${entry.name}`;
      const folder: string = target.substring(0, target.lastIndexOf('/'));
      if (folder.length > directory.length) { ensureDirectoryTree(folder); }
      if (entry.dataSize === 0) {
        fileIo.closeSync(fileIo.openSync(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY));
      } else {
        await copyRangeToFile(opened.reader.openRange(entry.name), target, entry.dataSize);
      }
      written += entry.dataSize;
    }
    const entryFile: string = `${directory}/${opened.plan.entryPath}`;
    const values: relationalStore.ValuesBucket = { 'file_path': entryFile, 'compat_status': 'ready',
      'file_size_bytes': total + fileSizeOrZero(item.previewPath) };
    const where: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
    where.equalTo('id', item.id).equalTo('file_path', item.filePath);
    if (await store.update(values, where) !== 1) { throw new Error('壁纸已不在本地库，请重新导入'); }
    committed = true;
  } finally {
    fileIo.closeSync(file);
    space.release();
    if (!committed) { try { await fileIo.rmdir(directory); } catch (_error) {} }
  }
  await removeOwnedFile(item.filePath);
  notifyLocalWallpaperDataChanged();
  const updated: LocalWallpaper | null = await localWallpaperById(store, item.id);
  if (updated === null) { throw new Error('壁纸已不在本地库，请重新导入'); }
  return updated;
}

function ensureDirectoryTree(path: string): void {
  try { fileIo.mkdirSync(path, true); } catch (error) {
    if (!fileIo.accessSync(path)) { throw error as Error; }
  }
}

/** 查询所有本地壁纸，按最近访问时间、导入时间倒序。 */
export async function queryAllWallpapers(): Promise<LocalWallpaper[]> {
  const store: relationalStore.RdbStore = await getStore();

  const predicates: relationalStore.RdbPredicates =
    new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.orderByDesc('last_accessed_at');
  predicates.orderByDesc('imported_at');

  const resultSet: relationalStore.ResultSet = await store.query(predicates);

  const items: LocalWallpaper[] = [];
  const staleIds: number[] = [];
  try {
    while (resultSet.goToNextRow()) {
      const item: LocalWallpaper = localWallpaperRow(resultSet);
      try {
        if (item.filePath.length === 0) { throw new Error('invalid wallpaper path'); }
        fileIo.statSync(item.filePath);
        items.push(item);
      } catch (_error) {
        if (isReclaimablePreview(item.filePath, item.resourceSource, item.sourcePackagePath, item.previewPath)) {
          staleIds.push(item.id);
        } else {
          // A missing derived preview must leave the original and index available for recovery.
          item.compatStatus = 'missingLocalFile';
          items.push(item);
        }
      }
    }
  } finally {
    resultSet.close();
  }

  if (staleIds.length > 0) {
    for (let i: number = 0; i < staleIds.length; i++) {
      const stalePredicates: relationalStore.RdbPredicates =
        new relationalStore.RdbPredicates(TABLE_NAME);
      stalePredicates.equalTo('id', staleIds[i]);
      await store.delete(stalePredicates);
    }
    notifyLocalWallpaperDataChanged();
    hilog.info(DOMAIN, TAG, `清理失效壁纸索引: ${staleIds.length} 条`);
  }

  hilog.info(DOMAIN, TAG, `查询壁纸: ${items.length} 条`);
  return items;
}

/** preview_path 的哨兵值不对外暴露；只返回应用壁纸目录内的真实路径。 */
function readablePreviewPath(raw: string): string {
  return raw === PREVIEW_NONE ? '' : normalizeOwnedWallpaperPath(raw);
}

function parseWallpaperResourceSource(raw: string): WallpaperResourceSource {
  if (raw === WallpaperResourceSource.PUBLIC_PREVIEW) {
    return WallpaperResourceSource.PUBLIC_PREVIEW;
  }
  if (raw === WallpaperResourceSource.ORIGINAL_PACKAGE) {
    return WallpaperResourceSource.ORIGINAL_PACKAGE;
  }
  if (raw === WallpaperResourceSource.EXTRACTED_PACKAGE) {
    return WallpaperResourceSource.EXTRACTED_PACKAGE;
  }
  return WallpaperResourceSource.LOCAL_IMPORT;
}

/**
 * 删除指定 id 的本地壁纸。
 */
export async function deleteWallpaper(id: number): Promise<boolean> {
  return await withQuotaMutex<boolean>(async (): Promise<boolean> => deleteWallpaperUnlocked(await getStore(), id));
}

async function deleteWallpaperUnlocked(store: relationalStore.RdbStore, id: number): Promise<boolean> {

  let filePath: string = '';
  let sourcePackagePath: string = '';
  let previewFile: string = '';
  const lookup: relationalStore.RdbPredicates =
    new relationalStore.RdbPredicates(TABLE_NAME);
  lookup.equalTo('id', id);
  const resultSet: relationalStore.ResultSet = await store.query(lookup);
  try {
    if (resultSet.goToNextRow()) {
      filePath = resultSet.getString(resultSet.getColumnIndex('file_path')) ?? '';
      sourcePackagePath = readOptionalString(resultSet, 'source_package_path', '');
      previewFile = readablePreviewPath(readOptionalString(resultSet, 'preview_path', ''));
    }
  } finally {
    resultSet.close();
  }

  const predicates: relationalStore.RdbPredicates =
    new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('id', id);

  const deleted: number = await store.delete(predicates);
  if (deleted > 0) {
    await removeOwnedFile(filePath);
    if (sourcePackagePath.length > 0 && sourcePackagePath !== filePath) {
      // 容器提取媒体的原件只被这条记录引用，删除记录时一并清理。
      await removeOwnedFile(sourcePackagePath);
    }
    if (previewFile.length > 0 && previewFile !== filePath && previewFile !== sourcePackagePath) {
      await removeOwnedFile(previewFile);
    }
    notifyLocalWallpaperDataChanged();
  }
  hilog.info(DOMAIN, TAG, `删除壁纸: id=${id}, rows=${deleted}`);
  return deleted > 0;
}

/** 通知仍驻留在主壳 TabContent 内的本地壁纸页重新读取 RDB。 */
function notifyLocalWallpaperDataChanged(): void {
  try {
    const current: number = AppStorage.get<number>(LOCAL_WALLPAPER_DATA_VERSION) ?? 0;
    AppStorage.setOrCreate<number>(LOCAL_WALLPAPER_DATA_VERSION, current + 1);
  } catch (_error) {
    // Index changes are durable even if no page can receive a notification.
  }
}

/** Only standalone, user-owned media can be restored by selecting a file. */
export function supportsMediaRecovery(item: LocalWallpaper): boolean {
  return item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT && item.sourcePackagePath.length === 0 &&
    (item.wallpaperType === WallpaperType.IMAGE || item.wallpaperType === WallpaperType.VIDEO) &&
    item.filePath.length > 0 && normalizeOwnedWallpaperPath(item.filePath) === item.filePath &&
    !item.filePath.includes('/local_package_') && !item.filePath.endsWith('.mpkg');
}

export async function enableMediaRecovery(item: LocalWallpaper): Promise<boolean> {
  if (!supportsMediaRecovery(item) || item.recoveryDigest) { return false; }
  const digest: string = (await hash.hash(item.filePath, 'sha256')).toLowerCase();
  if (!/^[a-f0-9]{64}$/.test(digest)) { return false; }
  const store: relationalStore.RdbStore = await getStore();
  const where: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  where.equalTo('id', item.id);
  where.equalTo('file_path', item.filePath);
  where.equalTo('imported_at', item.importedAt);
  where.equalTo('recovery_digest', '');
  const changed: number = await store.update({ 'recovery_digest': digest }, where);
  if (changed === 1) { notifyLocalWallpaperDataChanged(); }
  return changed === 1;
}

export async function restoreMissingMedia(item: LocalWallpaper, uri: string, current: () => boolean): Promise<boolean> {
  const digest: string = item.recoveryDigest ?? '';
  if (!supportsMediaRecovery(item) || !/^[a-f0-9]{64}$/.test(digest) || !uri || !current()) { return false; }
  return withQuotaMutex<boolean>(async (): Promise<boolean> => {
    const store: relationalStore.RdbStore = await getStore();
    const existing: LocalWallpaper | null = await localWallpaperById(store, item.id);
    if (!existing || existing.recoveryDigest !== digest || existing.filePath !== item.filePath ||
      fileIo.accessSync(item.filePath) || !current()) { return false; }
    const source: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    let target: string = '';
    let committed: boolean = false;
    try {
      const bytes: number = fileIo.statSync(source.fd).size;
      if (!Number.isSafeInteger(bytes) || bytes <= 0 || bytes > existing.fileSizeBytes) { return false; }
      importSequence = (importSequence + 1) % 1000000;
      const candidate: string = wallpaperRoot() + 'restored_' + Date.now() + '_' + importSequence +
        getSafeExtension(item.filePath);
      if (fileIo.accessSync(candidate)) { return false; }
      const out: fileIo.File = fileIo.openSync(candidate, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      target = candidate;
      let claim: DeviceSpaceClaim | null = null;
      try {
        claim = claimLocalWallpaperDiskSpace(bytes, (): number => fileIo.statSync(out.fd).size);
        await fileIo.copyFile(source.fd, out.fd);
        fileIo.fsyncSync(out.fd);
        if (fileIo.statSync(out.fd).size !== bytes) { return false; }
      } finally {
        claim?.release();
        fileIo.closeSync(out);
      }
      if ((await hash.hash(target, 'sha256')).toLowerCase() !== digest || !current() ||
        fileIo.accessSync(item.filePath)) { return false; }
      const where: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
      where.equalTo('id', item.id);
      where.equalTo('file_path', item.filePath);
      where.equalTo('imported_at', item.importedAt);
      where.equalTo('recovery_digest', digest);
      committed = await store.update({ 'file_path': target }, where) === 1;
      if (committed) { notifyLocalWallpaperDataChanged(); }
      return committed;
    } finally {
      try { fileIo.closeSync(source); } catch (_error) {}
      if (!committed && target.length > 0) {
        try { await fileIo.unlink(target); } catch (_error) {}
      }
    }
  });
}

/** 记录一次本地壁纸打开，供最近访问排序使用。 */
export async function toggleWallpaperCollection(item: LocalWallpaper, flag: number): Promise<void> {
  if (flag !== 1 && flag !== 2) { throw new Error('无效的本地分组'); }
  const store: relationalStore.RdbStore = await getStore();
  const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
  const mask: number = item.collectionMask ?? 0;
  predicates.equalTo('id', item.id);
  predicates.equalTo('imported_at', item.importedAt);
  predicates.equalTo('collection_mask', mask);
  const count: number = await store.update({ 'collection_mask': mask ^ flag }, predicates);
  if (count !== 1) { throw new Error('请重新打开详情'); }
  notifyLocalWallpaperDataChanged();
}

export async function touchWallpaper(id: number): Promise<void> {
  const store: relationalStore.RdbStore = await getStore();
  const predicates: relationalStore.RdbPredicates =
    new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('id', id);
  await store.update({ 'last_accessed_at': Date.now() }, predicates);
}

/** 仅删除应用 filesDir/wallpapers 内部的副本，绝不删除用户原始或其它私有文件。 */
async function removeOwnedFile(filePath: string): Promise<void> {
  const normalized: string = normalizeOwnedWallpaperPath(filePath);
  if (normalized.length === 0) {
    return;
  }
  try {
    try {
      await fileIo.unlink(normalized);
    } catch (_error) {
      // 数据库索引仍可删除；下面继续尝试清理受控的 Workshop 解包目录。
    }
    const extractedPrefix: string = `${wallpaperRoot()}workshop_`;
    if (normalized.indexOf(extractedPrefix) === 0) {
      const relative: string = normalized.substring(extractedPrefix.length);
      const separator: number = relative.indexOf('/');
      const extractedId: string = separator >= 0 ? relative.substring(0, separator) : relative;
      if (/^\d+$/.test(extractedId)) {
        try {
          await fileIo.rmdir(`${extractedPrefix}${extractedId}`);
        } catch (_cleanupError) {
          // 仅处理本服务生成的 workshop_<数字> 目录，清理失败不扩大删除范围。
        }
      }
    }
    const localPackagePrefix: string = `${wallpaperRoot()}local_package_`;
    if (normalized.indexOf(localPackagePrefix) === 0) {
      const relative: string = normalized.substring(localPackagePrefix.length);
      const separator: number = relative.indexOf('/');
      const importId: string = separator >= 0 ? relative.substring(0, separator) : relative;
      if (/^\d+_\d+$/.test(importId)) {
        try {
          await fileIo.rmdir(`${localPackagePrefix}${importId}`);
        } catch (_cleanupError) {
          // 仅处理本服务生成的 local_package_<timestamp>_<sequence> 目录。
        }
      }
    }
  } catch (_e) {
    // URI 可能来自外部文档提供者，索引删除成功即可。
  }
}

/**
 * 检查文件路径是否对应有效的索引和沙箱文件。
 *
 * 只保留数据库索引但文件已被清理时，视为不存在并移除失效索引，
 * 让下一次 Workshop 保存可以重新建立完整记录。
 */
export async function existsByPath(filePath: string): Promise<boolean> {
  const normalizedPath: string = normalizeOwnedWallpaperPath(filePath);
  if (normalizedPath.length === 0) {
    return false;
  }
  const store: relationalStore.RdbStore = await getStore();

  const predicates: relationalStore.RdbPredicates =
    new relationalStore.RdbPredicates(TABLE_NAME);
  predicates.equalTo('file_path', normalizedPath);

  const resultSet: relationalStore.ResultSet = await store.query(predicates);
  let item: LocalWallpaper | null = null;
  try {
    if (resultSet.goToNextRow()) { item = localWallpaperRow(resultSet); }
  } finally {
    resultSet.close();
  }
  if (item === null) { return false; }
  try {
    fileIo.statSync(normalizedPath);
    return true;
  } catch (_error) {
    if (isReclaimablePreview(normalizedPath, item.resourceSource, item.sourcePackagePath, item.previewPath)) {
      await store.delete(predicates);
      notifyLocalWallpaperDataChanged();
    }
    return false;
  }
}

/** 归一化并校验本地壁纸路径，只接受 filesDir/wallpapers 下的文件。 */
function normalizeOwnedWallpaperPath(filePath: string): string {
  let normalized: string = filePath.trim();
  if (normalized.toLowerCase().indexOf('file://') === 0) {
    normalized = normalized.substring('file://'.length);
  }
  const root: string = wallpaperRoot();
  if (normalized.length === 0 || normalized.indexOf(root) !== 0 ||
    normalized.length <= root.length || normalized.indexOf('..') >= 0 ||
    normalized.indexOf('\\') >= 0 || normalized.indexOf('\u0000') >= 0 ||
    normalized.indexOf('://') >= 0 || normalized.indexOf('?') >= 0 ||
    normalized.indexOf('#') >= 0) {
    return '';
  }
  return normalized;
}

function wallpaperRoot(): string {
  const context: Context = getAppContext();
  const filesDir: string = context.filesDir.replace(/\/+$/, '');
  return `${filesDir}/${LOCAL_WALLPAPER_DIRECTORY}/`;
}
