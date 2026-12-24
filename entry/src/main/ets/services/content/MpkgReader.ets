/**
 * MpkgReader.ets — Wallpaper Engine .mpkg 容器只读索引（纯函数，无平台依赖）
 *
 * 字节契约（全部 u32 为 little-endian，《壁纸动态核心.md》§2.1 / 附录 A.1）：
 *   u32 magicSize; byte[magicSize] magic (PKGM....)
 *   u32 fileCount
 *   repeat(fileCount): u32 nameLength; byte[nameLength] name(UTF-8); u32 dataOffset; u32 dataSize
 *   dataStart = 文件表读取完成的位置；absoluteOffset = dataStart + dataOffset（不是目录序号，也不是已读字节累计）
 *
 * 校验顺序：先检查表边界与数量上限，再分配条目；任何越界、重叠、重名、路径冲突都在暴露条目前失败。
 * 偏移在 JS number（53 位安全整数）中计算，u32 + u32 + 表长不会回绕，另有 isSafeInteger 兜底。
 * strict profile（PKGM0012/0014/0018，报告 9 个样本验证）分别要求两项：
 *   ① 按绝对位置排序后从 dataStart 起首尾相接、无空洞无重叠；② dataStart + Σsize == 文件长度。
 * 二者独立判定，任何一项不成立都拒绝；Σsize 碰巧等于文件长度不能替代区间检查。
 * 未知版本（含握手声明的 PKGM0020，Q03）只做边界、重叠、重名校验，标记 unknownVersion，不自动判为完全支持。
 *
 * ArkTS strict mode: 禁止 any
 */
import { ByteSource, ContainerError, VirtualFileRange, isolateBytes } from './ContainerIo';
import { entryCollisionKey, entryNameProblem, parentPrefixes } from './ContentPath';

export const MPKG_PREFIX: string = 'PKGM';
/** 报告样本与本地复跑验证过的容器版本；握手里的 PKGM0020 只是线上声明，不在此列。 */
export const MPKG_VERIFIED_VERSIONS: string[] = ['PKGM0012', 'PKGM0014', 'PKGM0018'];

/** 资料样本 magicSize 恒为 8；上限只用于拒绝异常值，不代表其它长度已验证。 */
export const MPKG_MAX_MAGIC_SIZE: number = 64;
export const MPKG_MAX_NAME_LENGTH: number = 4096;
export const MPKG_MAX_ENTRY_COUNT: number = 200000;
/** namelen(4) + 至少 1 字节名称 + dataOffset(4) + dataSize(4)。 */
const MIN_ENTRY_BYTES: number = 13;

export interface MpkgEntry {
  /** 包内相对路径（已校验为规范形式，UTF-8）。 */
  name: string;
  /** 相对于 dataStart 的偏移，按目录里写的值保留。 */
  dataOffset: number;
  dataSize: number;
  /** dataStart + dataOffset，已做溢出与边界检查。 */
  absoluteOffset: number;
}

export interface MpkgIndex {
  magic: string;
  /** verified：报告样本版本，执行 strict 布局检查；unknownVersion：只读枚举并告警。 */
  profile: string;
  dataStart: number;
  fileLength: number;
  /** 目录顺序的条目，不因样本恰好连续而改变读取位置。 */
  entries: MpkgEntry[];
  /** 按绝对位置排序后首尾相接、无空洞。 */
  contiguous: boolean;
  /** dataStart + Σ dataSize == 文件长度；只有与 contiguous 同时成立才可称为完整布局。 */
  sumMatchesFile: boolean;
  /** unknownVersion、notContiguous、dataRegionMismatch（后两项只会出现在未知版本上）。 */
  warnings: string[];
}

function readU32(source: ByteSource, position: number, limit: number): number {
  if (position < 0 || position + 4 > limit || position + 4 > source.length) {
    throw new ContainerError('truncated');
  }
  const bytes: Uint8Array = source.readAt(position, 4);
  if (bytes.length !== 4) {
    throw new ContainerError('truncated');
  }
  // 乘法代替位移处理最高字节，避免 32 位有符号回绕。
  return (bytes[0] | (bytes[1] << 8) | (bytes[2] << 16)) + bytes[3] * 0x1000000;
}

/** 严格 UTF-8 解码：拒绝截断、过长编码、代理项与超出 U+10FFFF 的码点。 */
export function decodeUtf8Strict(bytes: Uint8Array): string {
  const parts: string[] = [];
  let i: number = 0;
  while (i < bytes.length) {
    const lead: number = bytes[i];
    let codePoint: number = 0;
    let extra: number = 0;
    if (lead < 0x80) {
      codePoint = lead;
    } else if (lead >= 0xC2 && lead <= 0xDF) {
      codePoint = lead & 0x1F;
      extra = 1;
    } else if (lead >= 0xE0 && lead <= 0xEF) {
      codePoint = lead & 0x0F;
      extra = 2;
    } else if (lead >= 0xF0 && lead <= 0xF4) {
      codePoint = lead & 0x07;
      extra = 3;
    } else {
      throw new ContainerError('badName');
    }
    if (extra > 0 && i + extra >= bytes.length) {
      throw new ContainerError('badName');
    }
    for (let k: number = 1; k <= extra; k++) {
      const continuation: number = bytes[i + k];
      if ((continuation & 0xC0) !== 0x80) {
        throw new ContainerError('badName');
      }
      codePoint = (codePoint << 6) | (continuation & 0x3F);
    }
    if ((extra === 2 && codePoint < 0x800) || (extra === 3 && codePoint < 0x10000) ||
      (codePoint >= 0xD800 && codePoint <= 0xDFFF) || codePoint > 0x10FFFF) {
      throw new ContainerError('badName');
    }
    parts.push(String.fromCodePoint(codePoint));
    i += extra + 1;
  }
  return parts.join('');
}

function asciiMagic(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    const value: number = bytes[i];
    if (value < 0x20 || value > 0x7E) {
      throw new ContainerError('badMagic');
    }
    out += String.fromCharCode(value);
  }
  return out;
}

/**
 * 只看文件头判断是否像 .mpkg（magicSize 合理且 magic 以 PKGM 开头）。不做完整校验，
 * 用于识别文件类型；真正读取前仍必须调用 openMpkgIndex / new MpkgReader。
 */
export function looksLikeMpkg(source: ByteSource): boolean {
  if (source.length < 12) {
    return false;
  }
  try {
    const magicSize: number = readU32(source, 0, source.length);
    if (magicSize < MPKG_PREFIX.length || magicSize > MPKG_MAX_MAGIC_SIZE || 8 + magicSize > source.length) {
      return false;
    }
    const head: Uint8Array = source.readAt(4, MPKG_PREFIX.length);
    for (let i: number = 0; i < MPKG_PREFIX.length; i++) {
      if (head[i] !== MPKG_PREFIX.charCodeAt(i)) {
        return false;
      }
    }
    return true;
  } catch (_error) {
    return false;
  }
}

/** 排序比较：先按绝对位置，再按大小，保证零长度条目与同位置条目的判定结果确定。 */
function compareByPosition(left: MpkgEntry, right: MpkgEntry): number {
  if (left.absoluteOffset !== right.absoluteOffset) {
    return left.absoluteOffset - right.absoluteOffset;
  }
  return left.dataSize - right.dataSize;
}

/**
 * 解析并校验 .mpkg 目录。失败时抛出 ContainerError，code 说明具体原因（truncated、badMagic、
 * badCount、badName、unsafeName、duplicateName、pathConflict、outOfBounds、overlap、layoutNotContiguous）。
 */
export function openMpkgIndex(source: ByteSource): MpkgIndex {
  const fileLength: number = source.length;
  if (!Number.isSafeInteger(fileLength) || fileLength < 8) {
    throw new ContainerError('truncated');
  }
  const magicSize: number = readU32(source, 0, fileLength);
  if (magicSize < 1 || magicSize > MPKG_MAX_MAGIC_SIZE || 4 + magicSize > fileLength) {
    throw new ContainerError('badMagic');
  }
  const magic: string = asciiMagic(source.readAt(4, magicSize));
  if (!magic.startsWith(MPKG_PREFIX)) {
    throw new ContainerError('badMagic');
  }
  let pos: number = 4 + magicSize;
  const fileCount: number = readU32(source, pos, fileLength);
  pos += 4;
  if (fileCount < 1 || fileCount > MPKG_MAX_ENTRY_COUNT) {
    throw new ContainerError('badCount');
  }
  // 表至少需要 fileCount*MIN_ENTRY_BYTES 字节；先证明能放下再分配，防止包内数字撑爆内存。
  if (fileCount * MIN_ENTRY_BYTES > fileLength - pos) {
    throw new ContainerError('badCount');
  }

  const names: string[] = [];
  const dataOffsets: number[] = [];
  const dataSizes: number[] = [];
  for (let i: number = 0; i < fileCount; i++) {
    const nameLength: number = readU32(source, pos, fileLength);
    pos += 4;
    if (nameLength < 1 || nameLength > MPKG_MAX_NAME_LENGTH || pos + nameLength + 8 > fileLength) {
      throw new ContainerError('badName');
    }
    const name: string = decodeUtf8Strict(source.readAt(pos, nameLength));
    pos += nameLength;
    if (entryNameProblem(name).length > 0) {
      throw new ContainerError('unsafeName');
    }
    names.push(name);
    dataOffsets.push(readU32(source, pos, fileLength));
    pos += 4;
    dataSizes.push(readU32(source, pos, fileLength));
    pos += 4;
  }
  const dataStart: number = pos;

  // 重名：大小写与 Unicode 组合形式折叠后比较；文件名与另一条目的父目录同名也拒绝（解包时会互相覆盖）。
  const seen: Set<string> = new Set<string>();
  for (let i: number = 0; i < fileCount; i++) {
    const key: string = entryCollisionKey(names[i]);
    if (seen.has(key)) {
      throw new ContainerError('duplicateName');
    }
    seen.add(key);
  }
  for (let i: number = 0; i < fileCount; i++) {
    const prefixes: string[] = parentPrefixes(names[i]);
    for (let k: number = 0; k < prefixes.length; k++) {
      if (seen.has(entryCollisionKey(prefixes[k]))) {
        throw new ContainerError('pathConflict');
      }
    }
  }

  const entries: MpkgEntry[] = [];
  for (let i: number = 0; i < fileCount; i++) {
    const absoluteOffset: number = dataStart + dataOffsets[i];
    const end: number = absoluteOffset + dataSizes[i];
    if (!Number.isSafeInteger(absoluteOffset) || !Number.isSafeInteger(end) || end > fileLength) {
      throw new ContainerError('outOfBounds');
    }
    entries.push({
      name: names[i],
      dataOffset: dataOffsets[i],
      dataSize: dataSizes[i],
      absoluteOffset: absoluteOffset,
    });
  }

  // 按绝对位置检查重叠与空洞；目录顺序本身不参与判断。
  const byPosition: MpkgEntry[] = entries.slice().sort(compareByPosition);
  let contiguous: boolean = true;
  let cursor: number = dataStart;
  let sum: number = 0;
  for (let i: number = 0; i < byPosition.length; i++) {
    const entry: MpkgEntry = byPosition[i];
    if (entry.absoluteOffset < cursor) {
      if (entry.dataSize > 0) {
        throw new ContainerError('overlap');
      }
      // 零长度条目落在其它条目内部：不占字节，但不是首尾相接的布局。
      contiguous = false;
      continue;
    }
    if (entry.absoluteOffset !== cursor) {
      contiguous = false;
    }
    cursor = entry.absoluteOffset + entry.dataSize;
    sum += entry.dataSize;
  }
  const sumMatchesFile: boolean = dataStart + sum === fileLength;

  const verified: boolean = MPKG_VERIFIED_VERSIONS.indexOf(magic) >= 0;
  const warnings: string[] = [];
  if (verified) {
    if (!contiguous || !sumMatchesFile) {
      throw new ContainerError('layoutNotContiguous');
    }
  } else {
    warnings.push('unknownVersion');
    if (!contiguous) {
      warnings.push('notContiguous');
    }
    if (!sumMatchesFile) {
      warnings.push('dataRegionMismatch');
    }
  }
  return {
    magic: magic,
    profile: verified ? 'verified' : 'unknownVersion',
    dataStart: dataStart,
    fileLength: fileLength,
    entries: entries,
    contiguous: contiguous,
    sumMatchesFile: sumMatchesFile,
    warnings: warnings,
  };
}

/** 已校验的 .mpkg 读取器：按条目打开独立范围读者，或在上限内整体读取一个条目。 */
export class MpkgReader {
  readonly index: MpkgIndex;
  private readonly source: ByteSource;
  private readonly byName: Map<string, MpkgEntry> = new Map<string, MpkgEntry>();
  private readonly byKey: Map<string, MpkgEntry> = new Map<string, MpkgEntry>();

  constructor(source: ByteSource) {
    this.source = source;
    this.index = openMpkgIndex(source);
    for (let i: number = 0; i < this.index.entries.length; i++) {
      const listed: MpkgEntry = this.index.entries[i];
      // 内部查找表保存独立副本：调用方改动 listEntries() 返回的对象不会改变实际读取范围。
      const entry: MpkgEntry = {
        name: listed.name,
        dataOffset: listed.dataOffset,
        dataSize: listed.dataSize,
        absoluteOffset: listed.absoluteOffset,
      };
      this.byName.set(entry.name, entry);
      this.byKey.set(entryCollisionKey(entry.name), entry);
    }
  }

  listEntries(): MpkgEntry[] {
    return this.index.entries;
  }

  /** 精确名称查找。 */
  findEntry(name: string): MpkgEntry | null {
    const entry: MpkgEntry | undefined = this.byName.get(name);
    return entry === undefined ? null : entry;
  }

  /**
   * 解析清单里引用的路径：先精确匹配，再按大小写/Unicode 折叠匹配（索引已保证折叠后唯一）。
   * 调用方负责先把清单路径规范化（反斜杠、./ 等）；这里不改写名称。
   */
  resolveEntry(path: string): MpkgEntry | null {
    const exact: MpkgEntry | null = this.findEntry(path);
    if (exact !== null) {
      return exact;
    }
    const folded: MpkgEntry | undefined = this.byKey.get(entryCollisionKey(path));
    return folded === undefined ? null : folded;
  }

  /** 为条目创建独立读者；范围固定在该条目内，不能越界读到相邻资源。 */
  openRange(name: string): VirtualFileRange {
    const entry: MpkgEntry | null = this.findEntry(name);
    if (entry === null) {
      throw new ContainerError('entryNotFound');
    }
    return new VirtualFileRange(this.source, entry.absoluteOffset, entry.dataSize);
  }

  /**
   * 为已在本索引中的条目创建读者；onClose 在读者关闭时调用一次（平台层用它释放包引用）。
   * 传入的条目必须来自本读取器，防止调用方伪造任意偏移。
   */
  openEntryRange(entry: MpkgEntry, onClose: (() => void) | null): VirtualFileRange {
    const own: MpkgEntry | null = this.findEntry(entry.name);
    if (own === null || own.absoluteOffset !== entry.absoluteOffset || own.dataSize !== entry.dataSize) {
      throw new ContainerError('entryNotFound');
    }
    return new VirtualFileRange(this.source, own.absoluteOffset, own.dataSize, onClose);
  }

  /** 整体读取一个条目；超过 maxBytes 直接拒绝，避免包内声明的大小撑爆内存。 */
  readEntry(name: string, maxBytes: number): Uint8Array {
    const entry: MpkgEntry | null = this.findEntry(name);
    if (entry === null) {
      throw new ContainerError('entryNotFound');
    }
    if (!Number.isSafeInteger(maxBytes) || maxBytes < 0) {
      throw new ContainerError('invalidRange');
    }
    if (entry.dataSize > maxBytes) {
      throw new ContainerError('entryTooLarge');
    }
    const bytes: Uint8Array = this.source.readAt(entry.absoluteOffset, entry.dataSize);
    if (bytes.length !== entry.dataSize) {
      throw new ContainerError('shortRead');
    }
    return isolateBytes(bytes);
  }

  /** 读取条目并按严格 UTF-8 解码（去掉开头 BOM）。用于 project.json 等小文本。 */
  readEntryText(name: string, maxBytes: number): string {
    const bytes: Uint8Array = this.readEntry(name, maxBytes);
    const hasBom: boolean = bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF;
    try {
      return decodeUtf8Strict(hasBom ? bytes.subarray(3) : bytes);
    } catch (_error) {
      throw new ContainerError('badText');
    }
  }
}
