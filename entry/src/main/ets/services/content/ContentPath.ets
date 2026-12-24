/**
 * ContentPath.ets — 容器条目名称的安全规则（纯函数，无平台依赖）
 *
 * MPKG 条目名来自包内数据，必须在暴露条目前完成校验。规则只依据字节契约与安全要求，
 * 不做“修正”：名称必须本身就是规范形式，任何需要改写才能安全的名称直接拒绝。
 *   - 非空、UTF-8 已严格解码（由调用方保证）；
 *   - 不含 NUL 与其它 C0 控制字符、DEL；
 *   - 不含反斜杠（不把 Windows 分隔符静默转换）与冒号（盘符、URL scheme、NTFS 流）；
 *   - 不以 / 开头，不含空段（// 或末尾 /），不含 . 或 .. 段。
 *
 * 碰撞键：NFC 规范化后转小写。大小写或 Unicode 组合形式不同但在不区分大小写/会规范化的
 * 文件系统上指向同一文件的两个名称视为重名，在建立索引时拒绝。
 *
 * ArkTS strict mode: 禁止 any
 */

/** 条目名称最大 UTF-16 长度（与解析时的字节上限配合，防止异常长名称）。 */
export const ENTRY_NAME_MAX_CHARS: number = 4096;

/**
 * 校验条目名称。合法时返回空串，非法时返回原因码：
 * empty、tooLong、controlChar、backslash、colon、absolute、emptySegment、dotSegment。
 */
export function entryNameProblem(name: string): string {
  if (name.length === 0) {
    return 'empty';
  }
  if (name.length > ENTRY_NAME_MAX_CHARS) {
    return 'tooLong';
  }
  for (let i: number = 0; i < name.length; i++) {
    const code: number = name.charCodeAt(i);
    if (code < 0x20 || code === 0x7F) {
      return 'controlChar';
    }
    if (code === 0x5C) {
      return 'backslash';
    }
    if (code === 0x3A) {
      return 'colon';
    }
  }
  if (name.charCodeAt(0) === 0x2F) {
    return 'absolute';
  }
  const parts: string[] = name.split('/');
  for (let i: number = 0; i < parts.length; i++) {
    const part: string = parts[i];
    if (part.length === 0) {
      return 'emptySegment';
    }
    if (part === '.' || part === '..') {
      return 'dotSegment';
    }
  }
  return '';
}

/** 名称是否满足 entryNameProblem 的全部规则。 */
export function isSafeEntryName(name: string): boolean {
  return entryNameProblem(name).length === 0;
}

/** 重名比较键：NFC 规范化 + 小写。只用于比较，不用于对外展示或拼接路径。 */
export function entryCollisionKey(name: string): string {
  return name.normalize('NFC').toLowerCase();
}

/** 返回名称的全部父目录前缀（不含名称本身），例如 a/b/c → [a, a/b]。 */
export function parentPrefixes(name: string): string[] {
  const prefixes: string[] = [];
  let index: number = name.indexOf('/');
  while (index > 0) {
    prefixes.push(name.substring(0, index));
    index = name.indexOf('/', index + 1);
  }
  return prefixes;
}
