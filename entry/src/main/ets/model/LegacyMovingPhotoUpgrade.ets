export interface LegacyMovingPhotoRecord {
  wallpaperType: string;
  sourcePackagePath: string;
  compatStatus: string;
  filePath: string;
}

/** 只升级独立导入的旧图片，项目树和保留原包的入口仍由项目解析器负责。 */
export function legacyMovingPhotoCandidate(item: LegacyMovingPhotoRecord, root: string): boolean {
  if (item.wallpaperType !== 'image' || item.sourcePackagePath.length > 0 ||
    !['ready', 'readyWithLimitations', 'uninspected'].includes(item.compatStatus) || !item.filePath.startsWith(root)) {
    return false;
  }
  const relative: string = item.filePath.slice(root.length);
  return relative.length > 0 && !/[\\/\x00-\x1f\x7f]/.test(relative) && relative !== '.' && relative !== '..';
}


/**
 * 比较原记录及总配额的条件更新。配额判断与元数据切换属于同一条 SQLite 写语句，
 * 并发删除/替换或其它入库占用空间后，不复活旧记录，也不触发其它素材的 LRU 删除。
 * 所有路径和数值通过 bindArgs 传入。
 */
export const LEGACY_MOVING_PHOTO_UPGRADE_SQL: string =
  "UPDATE local_wallpapers SET file_path=?, wallpaper_type='video', " +
  "type_source='single-file-moving-photo', compat_status='ready', source_package_path=?, preview_path=?, file_size_bytes=? " +
  "WHERE id=? AND file_path=? AND wallpaper_type='image' AND file_size_bytes=? " +
  "AND COALESCE(source_package_path,'')='' " +
  "AND (SELECT COALESCE(SUM(CASE WHEN file_size_bytes>0 THEN file_size_bytes ELSE 0 END),0) FROM local_wallpapers WHERE COALESCE(resource_source,'') <> 'local-import') " +
  '- file_size_bytes + ? <= ?';

/** 用户导入的单文件动态照片的条件更新：保留并发 CAS 校验，不受受限缓存上限约束。 */
export const IMPORTED_MOVING_PHOTO_UPGRADE_SQL: string =
  "UPDATE local_wallpapers SET file_path=?, wallpaper_type='video', " +
  "type_source='single-file-moving-photo', compat_status='ready', source_package_path=?, preview_path=?, file_size_bytes=? " +
  "WHERE id=? AND file_path=? AND wallpaper_type='image' AND file_size_bytes=? " +
  "AND COALESCE(source_package_path,'')=''";

export const LOCAL_WALLPAPER_USAGE_SQL: string =
  "SELECT COALESCE(SUM(CASE WHEN file_size_bytes>0 THEN file_size_bytes ELSE 0 END),0) AS used_bytes FROM local_wallpapers WHERE COALESCE(resource_source,'') <> 'local-import'";
