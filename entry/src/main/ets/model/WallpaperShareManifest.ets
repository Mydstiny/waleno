/** 便携壁纸分享包。接收端重新识别内容，不相信发送方的兼容性/资源来源声明。 */
export const WALLPAPER_SHARE_FORMAT: string = 'wallpaper-engine-share';
export const WALLPAPER_SHARE_MANIFEST: string = 'wallpaper-share.json';
/** 专用后缀/UTD使文件打开关联指向本App，内容仍为可校验的ZIP。 */
export const WALLPAPER_SHARE_EXTENSION: string = '.wpewall';
export const WALLPAPER_SHARE_UTD: string = 'com.wallpaperengine.probe.wallpaper-package';
export const SHARE_MAX_ITEMS: number = 20;
// ZIP32 reserves 0xffffffff for ZIP64. Leave room for directory records and headers.
export const SHARE_MAX_BYTES: number = 0xfffffffe - 4 * 1024 * 1024;
export const SHARE_MAX_ENTRIES: number = 4096;
export const SHARE_MANIFEST_MAX_BYTES: number = 128 * 1024;

export interface WallpaperShareItem {
  kind: 'media' | 'projectZip';
  payload: string;
  fileName: string;
  bytes: number;
}

export interface WallpaperShareManifest {
  format: string;
  version: number;
  items: WallpaperShareItem[];
}

export interface ShareArchiveFile {
  name: string;
  bytes: number;
  directory: boolean;
}

/** 用于文件路径，不做URI解码；拒绝绝对路径、空段、遍历和平台分隔歧义。 */
export function safeSharePath(value: string): boolean {
  if (!value || value.length > 1024 || /[\\:\u0000-\u001f\u007f]/.test(value) || value.startsWith('/')) { return false; }
  const parts: string[] = value.split('/');
  return parts.length <= 20 && parts.every((part: string): boolean => part.length > 0 && part !== '.' && part !== '..');
}

export function shareFileName(name: string, extension: string): string {
  const clean: string = name.replace(/[\\/:*?"<>|\u0000-\u001f\u007f]/g, ' ').trim().slice(0, 120);
  const base: string = clean.length > 0 ? clean : 'Wallpaper';
  return base.toLowerCase().endsWith(extension) ? base : `${base}${extension}`;
}

export function parseWallpaperShareManifest(text: string, files: ShareArchiveFile[]): WallpaperShareManifest {
  if (text.length > SHARE_MANIFEST_MAX_BYTES) { throw new Error('分享清单过大'); }
  const raw: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
  if (raw === null || raw['format'] !== WALLPAPER_SHARE_FORMAT || raw['version'] !== 1 ||
      !Array.isArray(raw['items']) || (raw['items'] as Object[]).length < 1 ||
      (raw['items'] as Object[]).length > SHARE_MAX_ITEMS) { throw new Error('不是支持的壁纸分享包'); }
  const rows: Object[] = raw['items'] as Object[];
  const result: WallpaperShareItem[] = [];
  const used: Set<string> = new Set<string>();
  let total: number = 0;
  for (let i: number = 0; i < rows.length; i++) {
    const row: Record<string, Object> = rows[i] as Record<string, Object>;
    if (row === null || typeof row !== 'object') { throw new Error('分享条目无效'); }
    const kind: Object = row['kind'];
    const payload: Object = row['payload'];
    const name: Object = row['fileName'];
    const size: Object = row['bytes'];
    if ((kind !== 'media' && kind !== 'projectZip') || typeof payload !== 'string' ||
        !/^payload\/[0-9]{1,2}\/wallpaper\.[a-z0-9]{1,8}$/.test(payload) || !safeSharePath(payload) ||
        typeof name !== 'string' || name.length < 1 || name.length > 128 ||
        /[\\/:\u0000-\u001f\u007f]/.test(name) || typeof size !== 'number' ||
        !Number.isSafeInteger(size) || size < 1 || size > SHARE_MAX_BYTES || used.has(payload.toLowerCase())) {
      throw new Error('分享条目无效');
    }
    if ((kind === 'projectZip') !== payload.endsWith('.zip') ||
        name.slice(name.lastIndexOf('.')).toLowerCase() !== payload.slice(payload.lastIndexOf('.'))) {
      throw new Error('分享条目类型不符');
    }
    const file: ShareArchiveFile | undefined = files.find((entry: ShareArchiveFile): boolean => entry.name === payload);
    if (file === undefined || file.directory || file.bytes !== size) { throw new Error('分享包缺少完整资源'); }
    total += size;
    if (total > SHARE_MAX_BYTES) { throw new Error('分享包超过 ZIP32 限制，请分批分享'); }
    used.add(payload.toLowerCase());
    result.push({ kind: kind as 'media' | 'projectZip', payload, fileName: name, bytes: size });
  }
  const extras: ShareArchiveFile[] = files.filter((entry: ShareArchiveFile): boolean =>
    !entry.directory && entry.name !== WALLPAPER_SHARE_MANIFEST && !used.has(entry.name.toLowerCase()));
  if (extras.length > 0) { throw new Error('分享包包含未声明的资源'); }
  return { format: WALLPAPER_SHARE_FORMAT, version: 1, items: result };
}
