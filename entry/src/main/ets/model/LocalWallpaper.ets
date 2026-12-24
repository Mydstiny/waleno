/**
 * LocalWallpaper.ets — 本地壁纸数据模型
 *
 * 对应 RDB local_wallpapers 表, ArkTS strict mode 兼容。
 */
import { WallpaperResourceSource, WallpaperType } from './WallpaperItem';

/** 本地壁纸记录 */
export interface LocalWallpaper {
  id: number;
  fileName: string;
  filePath: string;
  fileSizeBytes: number;
  wallpaperType: WallpaperType;
  collectionMask?: number;
  recoveryDigest?: string;
  importedAt: number;     // Unix timestamp ms
  lastAccessedAt: number; // 最近一次在本地库中打开的时间
  tags: string;
  resourceSource: WallpaperResourceSource;
  /**
   * 兼容状态（见 WallpaperProjectResolver 的 ProjectCompatStatus），另有 uninspected：
   * uninspected 表示旧记录尚未按清单重新识别；只有 ready / readyWithLimitations 的记录才能交给现有预览页打开，
   * requiresRuntime（场景需要运行时）、requiresConversion（需要整包物化）等状态必须拦截并显示原因。
   */
  compatStatus: string;
  /**
   * 类型来源：declared（清单声明）/ inspected（按入口实际内容或扩展名）/ legacy-fallback（无清单回退）/
   * mpkg-extracted（从 .mpkg 提取的媒体）/ single-file-moving-photo（单 JPG 内嵌视频）/ unknown。
   */
  typeSource: string;
  /** 提取媒体时保留的原件（MPKG 或动态 JPG，位于应用壁纸目录内）；分享优先保留原字节，删除时一并清理。 */
  sourcePackagePath: string;
  /** 卡片缩略图：包内 preview（gif/jpg）或视频封面（JPEG）的应用内路径；没有为空串。删除记录时一并清理。 */
  previewPath: string;
}

/** 新建本地壁纸的参数 */
export interface NewLocalWallpaper {
  fileName: string;
  filePath: string;
  fileSizeBytes: number;
  wallpaperType: WallpaperType;
  tags: string;
  resourceSource?: WallpaperResourceSource;
  compatStatus?: string;
  typeSource?: string;
  sourcePackagePath?: string;
  previewPath?: string;
}

/** RDB 表名 */
export const TABLE_NAME: string = 'local_wallpapers';

/** RDB 建表语句 */
export const CREATE_TABLE_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_NAME} (` +
  'id INTEGER PRIMARY KEY AUTOINCREMENT,' +
  'file_name TEXT NOT NULL,' +
  'file_path TEXT NOT NULL UNIQUE,' +
  'file_size_bytes INTEGER DEFAULT 0,' +
  'wallpaper_type TEXT DEFAULT \'image\',' +
  'imported_at INTEGER NOT NULL,' +
  'last_accessed_at INTEGER NOT NULL DEFAULT 0,' +
  'tags TEXT DEFAULT \'\',' +
  'resource_source TEXT DEFAULT \'local-import\',' +
  'compat_status TEXT NOT NULL DEFAULT \'uninspected\',' +
  'type_source TEXT NOT NULL DEFAULT \'inspected\',' +
  'source_package_path TEXT NOT NULL DEFAULT \'\',' +
  'preview_path TEXT NOT NULL DEFAULT \'\',' +
  'pc_job_id TEXT NOT NULL DEFAULT \'\'' +
  ')';
