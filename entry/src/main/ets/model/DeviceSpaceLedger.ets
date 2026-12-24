/**
 * DeviceSpaceLedger.ets — 应用内所有大文件写入共用的磁盘预约。
 *
 * 系统只报告当前剩余空间，不知道哪些任务还会继续写。每个任务写入前登记总量，落盘后按实际字节扣减，
 * 导入、解包、分享和下载因此不会各自看到同一份余量。只在本进程内有效，重启后没有在途任务。
 */
export class DeviceSpaceClaim {
  private readonly total: number;
  private readonly written: () => number;
  private released: boolean = false;

  constructor(total: number, written: () => number) {
    this.total = total;
    this.written = written;
  }

  /** 还没有写到磁盘的字节；读不到进度时按全部未写处理。 */
  outstanding(): number {
    if (this.released) { return 0; }
    let done: number = 0;
    try { done = this.written(); } catch (_error) { done = 0; }
    return Number.isFinite(done) ? Math.max(0, this.total - Math.max(0, done)) : this.total;
  }

  /** 写入完成、失败或取消后都要释放；重复调用无影响。 */
  release(): void {
    this.released = true;
    claims.delete(this);
  }
}

/** 在回调里才能登记的预约：由外层持有，统一在 finally 中释放。 */
export class DeviceSpaceSlot {
  private claim: DeviceSpaceClaim | null = null;

  hold(next: DeviceSpaceClaim | null): boolean {
    this.release();
    this.claim = next;
    return next !== null;
  }

  release(): void {
    this.claim?.release();
    this.claim = null;
  }
}

const claims: Set<DeviceSpaceClaim> = new Set<DeviceSpaceClaim>();

/** 所有在途任务尚未落盘的字节。 */
export function pendingDeviceBytes(): number {
  let total: number = 0;
  claims.forEach((claim: DeviceSpaceClaim): void => { total += claim.outstanding(); });
  return total;
}

/** free 为系统报告的剩余字节；读取失败（负数或非数值）一律视为不足。 */
export function hasDeviceSpace(free: number, bytes: number, headroom: number): boolean {
  return Number.isFinite(free) && free >= 0 && Number.isFinite(bytes) && bytes >= 0 &&
    free >= pendingDeviceBytes() + bytes + headroom;
}

/** 空间足够时登记并返回预约，否则返回 null。检查与登记之间没有异步间隙。 */
export function claimDeviceSpace(free: number, bytes: number, headroom: number,
  written: () => number = (): number => 0): DeviceSpaceClaim | null {
  if (!hasDeviceSpace(free, bytes, headroom)) { return null; }
  const claim: DeviceSpaceClaim = new DeviceSpaceClaim(bytes, written);
  claims.add(claim);
  return claim;
}
