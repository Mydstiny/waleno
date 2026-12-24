/**
 * Mp4AverageBitrate.ets — 从成品 MP4 的样本表计算视频实际平均码率。
 *
 * 循环成品会让多个周期引用同一段编码数据，不能用“文件大小 ÷ 总时长”。这里只统计首次出现的样本及其时长，
 * 音轨、容器头和重复引用都不计入。结构不完整或超出上限时返回 0，由界面省略该项，不给估算值。
 */
import { ByteSource } from '../services/content/ContainerIo';

const MAX_SAMPLES: number = 200000;
const MAX_BOXES: number = 4096;
const READ_CHUNK: number = 64 * 1024;

interface Mp4Range {
  start: number;
  end: number;
}

/** 顺序读取 32 位表项，按块缓存。 */
class TableReader {
  private readonly reader: ByteSource;
  private block: Uint8Array = new Uint8Array(0);
  private blockStart: number = 0;

  constructor(reader: ByteSource) { this.reader = reader; }

  fork(): TableReader { return new TableReader(this.reader); }

  u32(position: number, end: number): number {
    if (position < 0 || position + 4 > end) { throw new Error('range'); }
    if (position < this.blockStart || position + 4 > this.blockStart + this.block.length) {
      this.block = this.reader.readAt(position, Math.min(READ_CHUNK, end - position));
      this.blockStart = position;
    }
    const at: number = position - this.blockStart;
    return this.block[at] * 0x1000000 + this.block[at + 1] * 0x10000 + this.block[at + 2] * 0x100 + this.block[at + 3];
  }
}

function children(table: TableReader, range: Mp4Range, type: string): Mp4Range[] {
  const code: number = type.charCodeAt(0) * 0x1000000 + type.charCodeAt(1) * 0x10000 +
    type.charCodeAt(2) * 0x100 + type.charCodeAt(3);
  const found: Mp4Range[] = [];
  let position: number = range.start;
  for (let i: number = 0; i < MAX_BOXES && position + 8 <= range.end; i++) {
    let size: number = table.u32(position, range.end);
    let header: number = 8;
    if (size === 1) {
      size = table.u32(position + 8, range.end) * 0x100000000 + table.u32(position + 12, range.end);
      header = 16;
    } else if (size === 0) {
      size = range.end - position;
    }
    if (size < header || position + size > range.end) { throw new Error('box'); }
    if (table.u32(position + 4, range.end) === code) { found.push({ start: position + header, end: position + size }); }
    position += size;
  }
  return found;
}

function only(table: TableReader, range: Mp4Range, type: string): Mp4Range {
  const found: Mp4Range[] = children(table, range, type);
  if (found.length !== 1) { throw new Error(type); }
  return found[0];
}

function trackBitrate(table: TableReader, media: Mp4Range): number {
  const header: Mp4Range = only(table, media, 'mdhd');
  const version: number = Math.floor(table.u32(header.start, header.end) / 0x1000000);
  const scale: number = table.u32(header.start + (version === 1 ? 20 : 12), header.end);
  const tables: Mp4Range = only(table, only(table, media, 'minf'), 'stbl');
  const sizes: Mp4Range = only(table, tables, 'stsz');
  const times: Mp4Range = only(table, tables, 'stts');
  const chunkMap: Mp4Range = only(table, tables, 'stsc');
  const wide: boolean = children(table, tables, 'co64').length === 1;
  const offsets: Mp4Range = only(table, tables, wide ? 'co64' : 'stco');
  const fixed: number = table.u32(sizes.start + 4, sizes.end);
  const samples: number = table.u32(sizes.start + 8, sizes.end);
  const chunks: number = table.u32(offsets.start + 4, offsets.end);
  const runs: number = table.u32(chunkMap.start + 4, chunkMap.end);
  const timeRuns: number = table.u32(times.start + 4, times.end);
  if (scale === 0 || samples === 0 || chunks === 0 || runs === 0 || timeRuns === 0) { return 0; }

  // 每张表各用一个读取器，避免交替访问时反复重读。
  const sizeTable: TableReader = table.fork();
  const offsetTable: TableReader = table.fork();
  const seen: Set<number> = new Set<number>();
  let run: number = 0;
  let sample: number = 0;
  let bytes: number = 0;
  for (let chunk: number = 0; chunk < chunks; chunk++) {
    const at: number = offsets.start + 8 + chunk * (wide ? 8 : 4);
    const offset: number = wide ? offsetTable.u32(at, offsets.end) * 0x100000000 + offsetTable.u32(at + 4, offsets.end)
      : offsetTable.u32(at, offsets.end);
    // 后续周期从首个数据块重新开始，此后都是重复引用。
    if (seen.has(offset)) { break; }
    seen.add(offset);
    while (run + 1 < runs && table.u32(chunkMap.start + 8 + (run + 1) * 12, chunkMap.end) <= chunk + 1) { run++; }
    const count: number = table.u32(chunkMap.start + 12 + run * 12, chunkMap.end);
    if (count === 0 || count > samples - sample || sample + count > MAX_SAMPLES) { return 0; }
    for (let i: number = 0; i < count; i++) {
      bytes += fixed > 0 ? fixed : sizeTable.u32(sizes.start + 12 + sample * 4, sizes.end);
      sample++;
    }
  }
  let ticks: number = 0;
  let timed: number = 0;
  for (let i: number = 0; i < timeRuns && timed < sample; i++) {
    const count: number = Math.min(sample - timed, table.u32(times.start + 8 + i * 8, times.end));
    ticks += count * table.u32(times.start + 12 + i * 8, times.end);
    timed += count;
  }
  return timed === sample && ticks > 0 ? Math.round(bytes * 8 * scale / ticks) : 0;
}

/** 视频轨的平均码率（bit/s）；无法准确计算时返回 0。 */
export function averageVideoBitrate(reader: ByteSource): number {
  try {
    const table: TableReader = new TableReader(reader);
    const movie: Mp4Range = only(table, { start: 0, end: reader.length }, 'moov');
    const tracks: Mp4Range[] = children(table, movie, 'trak');
    for (let i: number = 0; i < tracks.length; i++) {
      const media: Mp4Range = only(table, tracks[i], 'mdia');
      const handler: Mp4Range = only(table, media, 'hdlr');
      // 'vide'
      if (table.u32(handler.start + 8, handler.end) === 0x76696465) { return trackBitrate(table, media); }
    }
  } catch (_error) {
    // 结构不符合预期时省略码率，不影响成品。
  }
  return 0;
}
