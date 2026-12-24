import { Want } from '@kit.AbilityKit';

/** 仅内存中转；接收Ability保留URI授权，直到检查任务复制完或取消。 */
export interface IncomingWallpaperShare {
  revision: number;
  want: Want;
  release: () => void;
}
let sequence: number = 0;
let pending: IncomingWallpaperShare | null = null;

export function offerWallpaperShare(want: Want, release: () => void): number {
  if (pending !== null) { pending.release(); }
  const revision: number = ++sequence;
  let released: boolean = false;
  pending = { revision, want, release: (): void => {
    if (!released) { released = true;release(); }
  } };
  AppStorage.setOrCreate<number>('requestedMainTab', 1);
  AppStorage.setOrCreate<number>('wallpaperShareRequest', revision);
  return revision;
}

export function hasPendingWallpaperShare(): boolean { return pending !== null; }

export function takeWallpaperShare(): IncomingWallpaperShare | null {
  const result: IncomingWallpaperShare | null = pending;pending = null;return result;
}

/** 旧弹窗的延迟关闭不能清除后来收到的新包。 */
export function discardWallpaperShare(revision: number): void {
  if (pending !== null && pending.revision === revision) {
    const item: IncomingWallpaperShare = pending;pending = null;item.release();
  }
}
