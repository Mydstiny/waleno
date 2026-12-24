/** 分享包暂存与接收：只复制已入库资源，不导出偏好、账号或应用数据库。 */
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { LocalWallpaper } from '../model/LocalWallpaper';
import { WallpaperShareItem, WallpaperShareManifest, ShareArchiveFile, WALLPAPER_SHARE_FORMAT,
  WALLPAPER_SHARE_MANIFEST, SHARE_MAX_ITEMS, SHARE_MAX_BYTES, SHARE_MAX_ENTRIES,
  SHARE_MANIFEST_MAX_BYTES, WALLPAPER_SHARE_EXTENSION, safeSharePath, shareFileName, parseWallpaperShareManifest } from '../model/WallpaperShareManifest';
import { inspectWallpaperShareZip } from '../model/WallpaperShareZipGuard';
import { FileByteSource } from './content/MpkgFileIo';
import { queryAllWallpapers, classifyLocalWallpaperFile, importPickedWallpaper, getDeviceFreeBytes,
  writtenTreeBytes } from './LocalWallpaperStore';
import { claimDeviceSpace, DeviceSpaceClaim, hasDeviceSpace } from '../model/DeviceSpaceLedger';
import { importPickedWorkshopPackage } from './WorkshopDownloadService';

const TTL_MS: number = 24 * 60 * 60 * 1000;
// Limit older jobs to one full ZIP32 archive. Active work checks actual free space per stage.
const CACHE_LIMIT: number = SHARE_MAX_BYTES + 4 * 1024 * 1024;
const pinned: Set<string> = new Set<string>();
let sequence: number = 0;
let preparing: boolean = false;

export interface PreparedWallpaperShare { path: string; count: number; bytes: number; }
export interface ReceivedWallpaperShare { root: string; items: WallpaperShareItem[]; expandedBytes: number; }
export interface WallpaperShareImportResult { imported: number; failed: number; reason: string; }
interface ShareTreeFile { relative: string; bytes: number; }
interface RetainedShareJob { path: string; stamp: number; seq: number; bytes: number; }

function cacheRoot(context: Context): string { return `${context.cacheDir}/wallpaper-share`; }
function mkdir(path: string): void {
  try { fileIo.mkdirSync(path, true); } catch (_error) {
    const stat: fileIo.Stat = fileIo.lstatSync(path);
    if (!stat.isDirectory() || stat.isSymbolicLink()) { throw new Error('分享暂存目录不可用'); }
  }
}
function check(cancelled: () => boolean): void { if (cancelled()) { throw new Error('已取消分享'); } }
function remove(path: string): void { try { fileIo.rmdirSync(path); } catch (_error) {} }

function tree(root: string, maxBytes: number = SHARE_MAX_BYTES): ShareTreeFile[] {
  const result: ShareTreeFile[] = [];
  let total: number = 0;
  let visited: number = 0;
  const walk = (relative: string, depth: number): void => {
    if (depth > 20) { throw new Error('壁纸目录层级过深'); }
    visited += 1;
    if (visited > SHARE_MAX_ENTRIES + 1) { throw new Error('壁纸资源数量过多'); }
    const path: string = relative ? `${root}/${relative}` : root;
    const st: fileIo.Stat = fileIo.lstatSync(path);
    if (st.isSymbolicLink()) { throw new Error('不能分享含符号链接的壁纸'); }
    if (st.isDirectory()) {
      const names: string[] = fileIo.listFileSync(path);
      if (names.length > SHARE_MAX_ENTRIES) { throw new Error('壁纸资源数量过多'); }
      for (let i: number = 0; i < names.length; i++) {
        const child: string = relative ? `${relative}/${names[i]}` : names[i];
        if (!safeSharePath(child)) { throw new Error('壁纸资源路径无效'); }
        walk(child, depth + 1);
      }
    } else if (st.isFile()) {
      total += st.size;
      if (total > maxBytes || result.length >= SHARE_MAX_ENTRIES) { throw new Error('壁纸资源超过分享限制'); }
      result.push({ relative, bytes: st.size });
    } else { throw new Error('壁纸包含不支持的文件'); }
  };
  walk('', 0);
  return result;
}

function ownedPath(path: string, context: Context): string {
  const root: string = `${context.filesDir}/wallpapers/`;
  if (!path.startsWith(root) || !safeSharePath(path.slice(root.length))) { throw new Error('只能分享本地库中的壁纸'); }
  const parts: string[] = path.slice(root.length).split('/');
  let current: string = root.slice(0, -1);
  for (let i: number = 0; i < parts.length; i++) {
    current += `/${parts[i]}`;
    if (fileIo.lstatSync(current).isSymbolicLink()) { throw new Error('壁纸路径包含链接'); }
  }
  return path;
}

function projectRoot(path: string, context: Context): string {
  const root: string = `${context.filesDir}/wallpapers/`;
  const first: string = path.slice(root.length).split('/')[0];
  return /^(local_package_[0-9]+_[0-9]+|workshop_[0-9]+)$/.test(first) ? `${root}${first}` : '';
}

function zipFiles(path: string): ShareArchiveFile[] {
  const source: FileByteSource = FileByteSource.openReadOnly(path);
  try { return inspectWallpaperShareZip(source); } finally { source.close(); }
}

async function copy(source: string, destination: string, expected: number): Promise<void> {
  const input: fileIo.File = fileIo.openSync(source, fileIo.OpenMode.READ_ONLY);
  let output: fileIo.File | null = null;
  try {
    if (!fileIo.statSync(input.fd).isFile() || fileIo.statSync(input.fd).size !== expected) { throw new Error('壁纸资源已变化，请重试'); }
    output = fileIo.openSync(destination, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    await fileIo.copyFile(input.fd, output.fd);
    if (fileIo.statSync(output.fd).size !== expected) { throw new Error('分享复制不完整'); }
  } finally { if (output !== null) { fileIo.closeSync(output); } fileIo.closeSync(input); }
}

const SHARE_HEADROOM_BYTES: number = 16 * 1024 * 1024;

function requireSpace(context: Context, bytes: number): void {
  if (!hasDeviceSpace(getDeviceFreeBytes(context), bytes, SHARE_HEADROOM_BYTES)) { throw new Error('设备剩余空间不足以准备分享包'); }
}

/** 复制、压缩或解包期间占住空间，结束后无论成败都释放。 */
async function withSpace(context: Context, bytes: number, written: () => number, work: () => Promise<void>): Promise<void> {
  const claim: DeviceSpaceClaim | null = claimDeviceSpace(getDeviceFreeBytes(context), bytes, SHARE_HEADROOM_BYTES, written);
  if (claim === null) { throw new Error('设备剩余空间不足以准备分享包'); }
  try { await work(); } finally { claim.release(); }
}

function fileBytes(path: string): number {
  try { return fileIo.statSync(path).size; } catch (_error) { return 0; }
}

function newJob(context: Context): string {
  const root: string = cacheRoot(context);mkdir(root);
  let retained: number = 0;
  const evictable: RetainedShareJob[] = [];
  const names: string[] = fileIo.listFileSync(root);
  for (let i: number = 0; i < names.length; i++) {
    if (!/^job_[0-9]+_[0-9]+$/.test(names[i])) { continue; }
    const path: string = `${root}/${names[i]}`;
    const segments: string[] = names[i].split('_');
    const stamp: number = Number(segments[1]);
    const seq: number = Number(segments[2]);
    const isPinned: boolean = pinned.has(path);
    if (!isPinned && Date.now() - stamp > TTL_MS) { remove(path); }
    let exists: boolean = false;
    try { exists = fileIo.accessSync(path); } catch (_error) {}
    if (!exists) { continue; }
    try {
      const jobBytes: number = tree(path, 2 * CACHE_LIMIT).reduce((sum: number, file: ShareTreeFile): number => sum + file.bytes, 0);
      retained += jobBytes;
      if (!isPinned) {
        evictable.push({ path: path, stamp: stamp, seq: seq, bytes: jobBytes });
      }
    } catch (_error) {
      // 损坏的非活跃暂存目录直接清理，避免卡死后续分享。
      if (!isPinned) {
        remove(path);
        continue;
      }
      throw new Error('分享暂存需要清理');
    }
  }
  // 仅回收最早的非活跃任务，当前任务按各阶段实际大小检查设备空间。
  if (retained > CACHE_LIMIT && evictable.length > 0) {
    evictable.sort((a: RetainedShareJob, b: RetainedShareJob): number => {
      return a.stamp !== b.stamp ? a.stamp - b.stamp : a.seq - b.seq;
    });
    for (let i: number = 0; i < evictable.length && retained > CACHE_LIMIT; i++) {
      remove(evictable[i].path);
      let stillExists: boolean = false;
      try { stillExists = fileIo.accessSync(evictable[i].path); } catch (_error) {}
      if (!stillExists) {
        retained = Math.max(0, retained - evictable[i].bytes);
      }
    }
  }
  if (retained > CACHE_LIMIT) { throw new Error('分享暂存已满，请稍后重试'); }
  requireSpace(context, 0);
  sequence += 1;
  const job: string = `${root}/job_${Date.now()}_${sequence}`;mkdir(job);pinned.add(job);return job;
}

/** 一次一个准备任务；已经交给系统的ZIP保留24小时，面板关闭不代表传输已完成。 */
export async function prepareWallpaperShare(ids: number[], context: Context, cancelled: () => boolean): Promise<PreparedWallpaperShare> {
  if (preparing) { throw new Error('正在准备另一个分享'); }
  if (ids.length < 1 || ids.length > SHARE_MAX_ITEMS || new Set<number>(ids).size !== ids.length) {
    throw new Error('一次请选择1至20张壁纸');
  }
  preparing = true;
  let job: string = '';
  let retained: boolean = false;
  try {
    const all: LocalWallpaper[] = await queryAllWallpapers();check(cancelled);
    const selected: LocalWallpaper[] = ids.map((id: number): LocalWallpaper => {
      const item: LocalWallpaper | undefined = all.find((row: LocalWallpaper): boolean => row.id === id);
      if (item === undefined) { throw new Error('所选壁纸已不在本地库'); }return item;
    });
    job = newJob(context);const payloadRoot: string = `${job}/bundle`;mkdir(payloadRoot);
    const manifest: WallpaperShareManifest = { format: WALLPAPER_SHARE_FORMAT, version: 1, items: [] };
    let totalSource: number = 0;
    for (let i: number = 0; i < selected.length; i++) {
      check(cancelled);const item: LocalWallpaper = selected[i];
      const source: string = ownedPath(item.sourcePackagePath || item.filePath, context);
      const project: string = item.sourcePackagePath ? '' : projectRoot(source, context);
      const directory: string = `${payloadRoot}/payload/${i}`;mkdir(directory);
      let path: string = '';let fileName: string = '';let kind: 'media' | 'projectZip' = 'media';
      if (project.length > 0) {
        const entries: ShareTreeFile[] = tree(project);const scratch: string = `${job}/project-snapshot-${i}`;mkdir(scratch);
        totalSource += entries.reduce((sum: number, entry: ShareTreeFile): number => sum + entry.bytes, 0);
        if (totalSource > SHARE_MAX_BYTES) { throw new Error('分享包超过 ZIP32 限制，请分批分享'); }
        const archivePath: string = `${directory}/wallpaper.zip`;path = archivePath;
        let copied: number = 0;
        await withSpace(context, entries.reduce((sum: number, entry: ShareTreeFile): number => sum + entry.bytes * 2, 0),
          (): number => copied + fileBytes(archivePath), async (): Promise<void> => {
            for (let j: number = 0; j < entries.length; j++) {
              check(cancelled);const relative: string = entries[j].relative;
              const slash: number = relative.lastIndexOf('/');if (slash >= 0) { mkdir(`${scratch}/${relative.slice(0, slash)}`); }
              await copy(ownedPath(`${project}/${relative}`, context), `${scratch}/${relative}`, entries[j].bytes);
              copied += entries[j].bytes;
            }
            await zlib.compressFile(scratch, archivePath, { level: zlib.CompressLevel.COMPRESS_LEVEL_BEST_SPEED });
          });
        zipFiles(path);remove(scratch);kind = 'projectZip';fileName = shareFileName(item.fileName, '.zip');
      } else {
        const extension: string = source.slice(source.lastIndexOf('.')).toLowerCase();
        if (!/^\.[a-z0-9]{1,8}$/.test(extension) || classifyLocalWallpaperFile(`wallpaper${extension}`) === null) {
          throw new Error('该壁纸需要完整项目包才能分享');
        }
        const stat: fileIo.Stat = fileIo.lstatSync(source);totalSource += stat.size;
        if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size < 1) { throw new Error('所选壁纸无效'); }
        if (totalSource + SHARE_MANIFEST_MAX_BYTES > SHARE_MAX_BYTES) { throw new Error('分享包超过 ZIP32 限制，请分批分享'); }
        const mediaPath: string = `${directory}/wallpaper${extension}`;path = mediaPath;
        fileName = shareFileName(item.fileName, extension);
        await withSpace(context, stat.size, (): number => fileBytes(mediaPath), (): Promise<void> => copy(source, mediaPath, stat.size));
      }
      manifest.items.push({ kind, payload: path.slice(payloadRoot.length + 1), fileName, bytes: fileIo.statSync(path).size });
    }
    check(cancelled);
    const metadata: fileIo.File = fileIo.openSync(`${payloadRoot}/${WALLPAPER_SHARE_MANIFEST}`, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    try { fileIo.writeSync(metadata.fd, JSON.stringify(manifest)); } finally { fileIo.closeSync(metadata); }
    const packed: string = `${job}/packed.zip`;
    const output: string = `${job}/Wallpaper-Share${WALLPAPER_SHARE_EXTENSION}`;
    const payloadBytes: number = manifest.items.reduce((sum: number, item: WallpaperShareItem): number => sum + item.bytes, 0);
    if (payloadBytes + SHARE_MANIFEST_MAX_BYTES > SHARE_MAX_BYTES) {
      throw new Error('分享包超过 ZIP32 限制，请分批分享');
    }
    await withSpace(context, payloadBytes + SHARE_MANIFEST_MAX_BYTES, (): number => fileBytes(packed), async (): Promise<void> => {
      await zlib.compressFile(payloadRoot, packed, { level: zlib.CompressLevel.COMPRESS_LEVEL_NO_COMPRESSION });
    });
    fileIo.renameSync(packed, output);
    check(cancelled);parseWallpaperShareManifest(JSON.stringify(manifest), zipFiles(output));
    remove(payloadRoot);retained = true;return { path: output, count: selected.length, bytes: fileIo.statSync(output).size };
  } finally { preparing = false;pinned.delete(job);if (job && !retained) { remove(job); } }
}

/** URI仍有临时授权时复制并校验；调用方确认后才持久入库。 */
export async function inspectReceivedWallpaperShare(uri: string, context: Context,
  cancelled: () => boolean): Promise<ReceivedWallpaperShare> {
  if (!/^file:\/\/[^/]+\//.test(uri) || uri.length > 4096 || /[\u0000-\u001f]/.test(uri)) { throw new Error('不是可读取的分享文件'); }
  const job: string = newJob(context);let kept: boolean = false;
  try {
    const input: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);let size: number = 0;
    try { const st: fileIo.Stat = fileIo.statSync(input.fd);size = st.size;
      if (!st.isFile() || size < 22 || size > SHARE_MAX_BYTES + 4 * 1024 * 1024) { throw new Error('分享文件无效或超过 ZIP32 格式上限'); }
    } finally { fileIo.closeSync(input); }
    const archive: string = `${job}/received.zip`;
    await withSpace(context, size, (): number => fileBytes(archive), (): Promise<void> => copy(uri, archive, size));check(cancelled);
    const entries: ShareArchiveFile[] = zipFiles(archive);
    if (!entries.some((entry: ShareArchiveFile): boolean => entry.name === WALLPAPER_SHARE_MANIFEST && !entry.directory)) {
      // 普通Workshop ZIP也交给既有导入器重新识别，不把任意ZIP当作可播放壁纸。
      const expanded: number = entries.reduce((sum: number, entry: ShareArchiveFile): number => sum + entry.bytes, 0);
      requireSpace(context, expanded + size);
      const payload: string = `${job}/received/payload/0`;mkdir(payload);
      fileIo.renameSync(archive, `${payload}/wallpaper.zip`);
      kept = true;return { root: job, items: [{ kind: 'projectZip', payload: 'payload/0/wallpaper.zip',
        fileName: 'Wallpaper.zip', bytes: size }], expandedBytes: expanded };
    }
    if (!entries.some((entry: ShareArchiveFile): boolean => entry.name === WALLPAPER_SHARE_MANIFEST && !entry.directory &&
        entry.bytes <= SHARE_MANIFEST_MAX_BYTES)) { throw new Error('分享清单过大'); }
    const unpacked: string = `${job}/received`;mkdir(unpacked);
    await withSpace(context, entries.reduce((sum: number, entry: ShareArchiveFile): number => sum + entry.bytes, 0),
      (): number => writtenTreeBytes(unpacked), async (): Promise<void> => {
        await zlib.decompressFile(archive, unpacked, { pathSeparatorStrategy: zlib.PathSeparatorStrategy.PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH });
      });
    check(cancelled);
    const actual: ShareTreeFile[] = tree(unpacked);
    if (actual.length !== entries.filter((entry: ShareArchiveFile): boolean => !entry.directory).length ||
        actual.some((file: ShareTreeFile): boolean => !entries.some((entry: ShareArchiveFile): boolean =>
          entry.name === file.relative && entry.bytes === file.bytes && !entry.directory))) { throw new Error('分享解包资源不完整'); }
    const manifest: WallpaperShareManifest = parseWallpaperShareManifest(
      fileIo.readTextSync(`${unpacked}/${WALLPAPER_SHARE_MANIFEST}`, { encoding: 'utf-8' }), entries);
    let expanded: number = 0;
    for (let i: number = 0; i < manifest.items.length; i++) {
      const item: WallpaperShareItem = manifest.items[i];
      if (item.kind === 'projectZip') { expanded += zipFiles(`${unpacked}/${item.payload}`)
        .reduce((sum: number, file: ShareArchiveFile): number => sum + file.bytes, 0); }
      else { if (classifyLocalWallpaperFile(item.fileName) === null) { throw new Error('分享包含不支持的壁纸格式'); }expanded += item.bytes; }
      if (expanded > SHARE_MAX_BYTES) { throw new Error('分享包超过 ZIP32 限制，请分批分享'); }
    }
    fileIo.unlinkSync(archive);
    requireSpace(context, expanded);
    kept = true;return { root: job, items: manifest.items, expandedBytes: expanded };
  } finally { if (!kept) { pinned.delete(job);remove(job); } }
}

export function disposeReceivedWallpaperShare(received: ReceivedWallpaperShare, context: Context): void {
  if (received.root.startsWith(`${cacheRoot(context)}/job_`) && pinned.has(received.root)) {
    pinned.delete(received.root);remove(received.root);
  }
}

export async function importReceivedWallpaperShare(received: ReceivedWallpaperShare, context: Context,
  cancelled: () => boolean): Promise<WallpaperShareImportResult> {
  if (!received.root.startsWith(`${cacheRoot(context)}/job_`) || !pinned.has(received.root)) { throw new Error('分享暂存已失效，请重新打开'); }
  requireSpace(context, received.expandedBytes);
  let imported: number = 0;let failed: number = 0;
  let reason: string = '';
  for (let i: number = 0; i < received.items.length; i++) {
    if (cancelled()) { failed += received.items.length - i;reason = '已取消导入';break; }
    const item: WallpaperShareItem = received.items[i];const path: string = `${received.root}/received/${item.payload}`;
    try {
      if (item.kind === 'projectZip') {
        const result = await importPickedWorkshopPackage(fileUri.getUriFromPath(path), item.fileName);
        if (!result.ok) { throw new Error(result.errorMessage); }
      } else {
        const kind = classifyLocalWallpaperFile(item.fileName);if (kind === null) { throw new Error('格式不支持'); }
        await importPickedWallpaper(fileUri.getUriFromPath(path), item.fileName, kind);
      }
      imported += 1;
    } catch (error) {
      failed += 1;
      // Map errors to known UI text. Native errors can contain private paths.
      const message: string = (error as Error).message ?? '';
      if (message.startsWith('设备剩余空间不足')) {
        reason = '设备剩余空间不足，请清理后重试';
      } else if (reason.length === 0) {
        reason = item.kind === 'projectZip' ? '项目包解压或入库失败，请检查项目文件' : '壁纸复制或入库失败，请检查源文件';
      }
    }
  }
  return { imported, failed, reason };
}
