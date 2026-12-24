/** 在平台解包之前检查ZIP目录、文件类型、局部头、重叠及大小边界。只接收常规单卷ZIP。 */
import { ByteSource } from '../services/content/ContainerIo';
import { decodeUtf8Strict } from '../services/content/MpkgReader';
import { safeSharePath, ShareArchiveFile, SHARE_MAX_BYTES, SHARE_MAX_ENTRIES } from './WallpaperShareManifest';

interface ZipMemberRange { start: number; end: number; }

function read(source: ByteSource, offset: number, length: number): Uint8Array {
  if (!Number.isSafeInteger(offset) || !Number.isSafeInteger(length) || offset < 0 || length < 0 ||
      offset + length > source.length) { throw new Error('ZIP范围无效'); }
  const data: Uint8Array = source.readAt(offset, length);
  if (data.length !== length) { throw new Error('ZIP读取不完整'); }
  return data;
}

function view(bytes: Uint8Array): DataView { return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength); }

export function inspectWallpaperShareZip(source: ByteSource): ShareArchiveFile[] {
  if (!Number.isSafeInteger(source.length) || source.length < 22 || source.length > SHARE_MAX_BYTES + 4 * 1024 * 1024) {
    throw new Error('压缩包超过分享大小限制或不完整');
  }
  const tailStart: number = Math.max(0, source.length - 65557);
  const tail: Uint8Array = read(source, tailStart, source.length - tailStart);
  const td: DataView = view(tail);
  let end: number = -1;
  for (let i: number = tail.length - 22; i >= 0; i--) {
    if (td.getUint32(i, true) === 0x06054b50 && i + 22 + td.getUint16(i + 20, true) === tail.length) { end = i; break; }
  }
  if (end < 0 || td.getUint16(end + 4, true) !== 0 || td.getUint16(end + 6, true) !== 0) {
    throw new Error('不支持分卷或无效ZIP');
  }
  const count: number = td.getUint16(end + 10, true);
  const size: number = td.getUint32(end + 12, true);
  const offset: number = td.getUint32(end + 16, true);
  if (count < 1 || count > SHARE_MAX_ENTRIES || td.getUint16(end + 8, true) !== count ||
      size > 4 * 1024 * 1024 || offset + size !== tailStart + end) { throw new Error('ZIP目录超过限制或不完整'); }
  const central: Uint8Array = read(source, offset, size);
  const cd: DataView = view(central);
  const files: ShareArchiveFile[] = [];
  const ranges: ZipMemberRange[] = [];
  const seen: Set<string> = new Set<string>();
  let cursor: number = 0;
  let total: number = 0;
  for (let i: number = 0; i < count; i++) {
    if (cursor + 46 > size || cd.getUint32(cursor, true) !== 0x02014b50) { throw new Error('ZIP目录损坏'); }
    const flags: number = cd.getUint16(cursor + 8, true);
    const method: number = cd.getUint16(cursor + 10, true);
    const compressed: number = cd.getUint32(cursor + 20, true);
    const expanded: number = cd.getUint32(cursor + 24, true);
    const nameLength: number = cd.getUint16(cursor + 28, true);
    const extraLength: number = cd.getUint16(cursor + 30, true);
    const commentLength: number = cd.getUint16(cursor + 32, true);
    const attributes: number = cd.getUint32(cursor + 38, true);
    const local: number = cd.getUint32(cursor + 42, true);
    if ((flags & 1) !== 0 || (flags & 8) !== 0 || (method !== 0 && method !== 8) || nameLength < 1 || nameLength > 1024 ||
        cursor + 46 + nameLength + extraLength + commentLength > size ||
        cd.getUint16(cursor + 34, true) !== 0 || compressed === 0xffffffff || expanded === 0xffffffff || local === 0xffffffff) {
      throw new Error('ZIP使用不支持的封装');
    }
    const rawName: Uint8Array = central.subarray(cursor + 46, cursor + 46 + nameLength);
    const name: string = decodeUtf8Strict(rawName);
    const directory: boolean = name.endsWith('/');
    const canonical: string = directory ? name.slice(0, -1) : name;
    const mode: number = (attributes >>> 16) & 0xf000;
    if (!safeSharePath(canonical) || seen.has(canonical.toLowerCase()) ||
        (mode !== 0 && mode !== 0x8000 && mode !== 0x4000) ||
        (mode === 0x4000 && !directory) || (directory && expanded !== 0)) { throw new Error('ZIP包含不安全路径或链接'); }
    seen.add(canonical.toLowerCase());
    total += expanded;
    if (total > SHARE_MAX_BYTES || (expanded > 1024 * 1024 && expanded > Math.max(1, compressed) * 1000)) {
      throw new Error('ZIP展开内容超过限制');
    }
    const header: Uint8Array = read(source, local, 30);
    const lh: DataView = view(header);
    if (lh.getUint32(0, true) !== 0x04034b50 || lh.getUint16(6, true) !== flags ||
        lh.getUint16(8, true) !== method || lh.getUint16(26, true) !== nameLength ||
        ((flags & 8) === 0 && (lh.getUint32(18, true) !== compressed || lh.getUint32(22, true) !== expanded))) {
      throw new Error('ZIP局部头不符');
    }
    const localName: Uint8Array = read(source, local + 30, nameLength);
    for (let j: number = 0; j < nameLength; j++) {
      if (localName[j] !== rawName[j]) { throw new Error('ZIP路径不一致'); }
    }
    const dataEnd: number = local + 30 + nameLength + lh.getUint16(28, true) + compressed;
    if (dataEnd > offset || (method === 0 && compressed !== expanded)) { throw new Error('ZIP数据范围不符'); }
    ranges.push({ start: local, end: dataEnd });
    files.push({ name: canonical, bytes: expanded, directory });
    cursor += 46 + nameLength + extraLength + commentLength;
  }
  if (cursor !== size) { throw new Error('ZIP目录含额外内容'); }
  ranges.sort((a: ZipMemberRange, b: ZipMemberRange): number => a.start - b.start);
  for (let i: number = 1; i < ranges.length; i++) {
    if (ranges[i].start < ranges[i - 1].end) { throw new Error('ZIP数据范围重叠'); }
  }
  const lowerNames: string[] = files.map((file: ShareArchiveFile): string => file.name.toLowerCase());
  for (let i: number = 0; i < files.length; i++) {
    const prefix: string = `${lowerNames[i]}/`;
    if (!files[i].directory && lowerNames.some((otherName: string): boolean => otherName.startsWith(prefix))) {
      throw new Error('ZIP文件与目录路径冲突');
    }
  }
  return files;
}
