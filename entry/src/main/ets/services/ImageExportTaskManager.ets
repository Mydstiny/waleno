/**
 * ImageExportTaskManager.ets — 图片化任务目录、进度、取消与重启恢复。
 *
 * 任务状态只保存公开路径、格式和进度，不保存 Steam 凭据或用户输入文本。
 * 编码工作仍由 WallpaperImageExportService 执行；本模块只负责生命周期。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { getAppContext } from './AppContext';
import { exportWallpaperImage } from './WallpaperImageExportService';
import {
  ImageExportConfig,
  ImageExportFormat,
  ImageExportResult,
  ImageExportSourceType,
  ImageLoopMode,
} from '../model/ImageExport';

const TASKS_FILE: string = 'tasks.json';
/** 动态帧和报告属于可再生缓存，不能随任务数量无限增长。 */
const IMAGE_EXPORT_CACHE_LIMIT_BYTES: number = 256 * 1024 * 1024;
const IMAGE_EXPORT_CACHE_TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
let taskSequence: number = 0;

export type ImageExportTaskStatus = 'queued' | 'running' | 'paused' | 'cancelling'
  | 'completed' | 'failed' | 'cancelled';

export interface ImageExportTaskRecord {
  id: string;
  status: ImageExportTaskStatus;
  progress: number;
  phase: string;
  sourcePath: string;
  sourceName: string;
  format: ImageExportFormat;
  sourceType: ImageExportSourceType;
  startMs: number;
  targetDurationMs: number;
  fps: number;
  maxEdge: number;
  loopCount: number;
  loopMode: ImageLoopMode;
  result: ImageExportResult | null;
  errorCode: string;
  errorMessage: string;
  createdAt: string;
  updatedAt: string;
  resumable: boolean;
}

interface TaskControl {
  cancelled: boolean;
}

const controls: Map<string, TaskControl> = new Map<string, TaskControl>();
const records: Map<string, ImageExportTaskRecord> = new Map<string, ImageExportTaskRecord>();
let loadedContextRoot: string = '';

function tasksRoot(ctx: common.Context): string {
  return `${ctx.cacheDir}/image-export`;
}

function tasksPath(ctx: common.Context): string {
  return `${tasksRoot(ctx)}/${TASKS_FILE}`;
}

function ensureRoot(ctx: common.Context): void {
  try {
    fileIo.mkdirSync(tasksRoot(ctx), true);
  } catch (_error) {
    // 已存在。
  }
}

function nowIso(): string {
  return new Date().toISOString();
}

function readRecords(ctx: common.Context): void {
  ensureRoot(ctx);
  const path: string = tasksPath(ctx);
  try {
    const raw: string = fileIo.readTextSync(path, { encoding: 'utf-8' });
    const parsed: ImageExportTaskRecord[] = JSON.parse(raw) as ImageExportTaskRecord[];
    records.clear();
    for (let i: number = 0; i < parsed.length; i++) {
      if (parsed[i].id.length > 0) {
        records.set(parsed[i].id, parsed[i]);
      }
    }
  } catch (_error) {
    // 首次运行或旧文件损坏时从空任务集开始，不阻塞稳定导出。
    records.clear();
  }
  loadedContextRoot = ctx.cacheDir;
  cleanupImageExportCache(ctx);
}

function ensureLoaded(ctx: common.Context): void {
  if (loadedContextRoot !== ctx.cacheDir) {
    readRecords(ctx);
  }
}

function persist(ctx: common.Context): void {
  ensureRoot(ctx);
  const values: ImageExportTaskRecord[] = [];
  records.forEach((value: ImageExportTaskRecord): void => { values.push(value); });
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(tasksPath(ctx),
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    fileIo.writeSync(file.fd, JSON.stringify(values, null, 2));
  } catch (_error) {
    // 任务状态落盘失败不删除媒体输出，页面仍可查看当前进程状态。
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_error) {
        // 忽略关闭失败。
      }
    }
  }
}

interface CacheCandidate {
  id: string;
  path: string;
  size: number;
  modifiedAt: number;
  expired: boolean;
}

function isTerminal(status: ImageExportTaskStatus | undefined): boolean {
  return status === 'completed' || status === 'failed' || status === 'cancelled';
}

function directoryBytes(path: string): number {
  let total: number = 0;
  let names: string[] = [];
  try {
    names = fileIo.listFileSync(path);
  } catch (_error) {
    return 0;
  }
  for (let i: number = 0; i < names.length; i++) {
    const child: string = `${path}/${names[i].replace(/^\/+/, '')}`;
    try {
      const stat: fileIo.Stat = fileIo.statSync(child);
      if (stat.isDirectory()) {
        total += directoryBytes(child);
      } else {
        total += Math.max(0, stat.size);
      }
    } catch (_error) {
      // 并发导出/清理时跳过消失的条目。
    }
  }
  return total;
}

function removeDirectory(path: string): void {
  let names: string[] = [];
  try {
    names = fileIo.listFileSync(path);
  } catch (_error) {
    return;
  }
  for (let i: number = 0; i < names.length; i++) {
    const child: string = `${path}/${names[i].replace(/^\/+/, '')}`;
    try {
      const stat: fileIo.Stat = fileIo.statSync(child);
      if (stat.isDirectory()) {
        removeDirectory(child);
      } else {
        fileIo.unlinkSync(child);
      }
    } catch (_error) {
      // 单个文件被并发删除时继续收敛其它缓存。
    }
  }
  try {
    fileIo.rmdirSync(path);
  } catch (_error) {
    // 目录非空或正在使用时留到下一次清理。
  }
}

/** 清理已结束任务的过期/超额输出；运行中、暂停中任务以及实验隔离目录永不由配额清理。 */
function cleanupImageExportCache(ctx: common.Context, keepTaskId: string = ''): void {
  const root: string = tasksRoot(ctx);
  const now: number = Date.now();
  let names: string[] = [];
  try {
    names = fileIo.listFileSync(root);
  } catch (_error) {
    return;
  }
  const candidates: CacheCandidate[] = [];
  let totalBytes: number = 0;
  for (let i: number = 0; i < names.length; i++) {
    const name: string = names[i].replace(/^\/+/, '');
    if (name === TASKS_FILE || name === 'experiments' || !/^[A-Za-z0-9_-]{1,80}$/.test(name)) {
      continue;
    }
    const path: string = `${root}/${name}`;
    try {
      const stat: fileIo.Stat = fileIo.statSync(path);
      if (!stat.isDirectory()) {
        continue;
      }
      const task: ImageExportTaskRecord | undefined = records.get(name);
      if (name === keepTaskId || (task !== undefined && !isTerminal(task.status))) {
        continue;
      }
      const size: number = directoryBytes(path);
      totalBytes += size;
      const modifiedAt: number = task === undefined ? stat.mtime * 1000
        : (Date.parse(task.updatedAt) || stat.mtime * 1000);
      candidates.push({
        id: name,
        path,
        size,
        modifiedAt,
        expired: now - modifiedAt > IMAGE_EXPORT_CACHE_TTL_MS,
      });
    } catch (_error) {
      // 目录在导出刚启动时可能尚未完成创建。
    }
  }
  candidates.sort((a: CacheCandidate, b: CacheCandidate): number => a.modifiedAt - b.modifiedAt);
  let removedBytes: number = 0;
  for (let i: number = 0; i < candidates.length; i++) {
    const candidate: CacheCandidate = candidates[i];
    if (!candidate.expired && totalBytes - removedBytes <= IMAGE_EXPORT_CACHE_LIMIT_BYTES) {
      continue;
    }
    removeDirectory(candidate.path);
    removedBytes += candidate.size;
    records.delete(candidate.id);
  }
  if (removedBytes > 0) {
    persist(ctx);
  }
}

function newTaskId(): string {
  taskSequence = (taskSequence + 1) % 100000;
  return `image_${Date.now().toString(36)}_${taskSequence.toString(36)}`;
}

function taskConfig(ctx: common.Context, task: ImageExportTaskRecord, control: TaskControl): ImageExportConfig {
  return {
    format: task.format,
    sourceType: task.sourceType,
    startMs: task.startMs,
    targetDurationMs: task.targetDurationMs,
    fps: task.fps,
    maxEdge: task.maxEdge,
    loopCount: task.loopCount,
    loopMode: task.loopMode,
    taskId: task.id,
    progress: (progress: number, phase: string): void => {
      const current: ImageExportTaskRecord | undefined = records.get(task.id);
      if (current === undefined) {
        return;
      }
      current.progress = progress;
      current.phase = phase;
      current.updatedAt = nowIso();
      persist(ctx);
    },
    isCancelled: (): boolean => control.cancelled,
  };
}

function updateStatus(ctx: common.Context, task: ImageExportTaskRecord, status: ImageExportTaskStatus,
  phase: string): void {
  task.status = status;
  task.phase = phase;
  task.updatedAt = nowIso();
  persist(ctx);
}

async function executeTask(ctx: common.Context, task: ImageExportTaskRecord, control: TaskControl): Promise<ImageExportTaskRecord> {
  controls.set(task.id, control);
  updateStatus(ctx, task, 'running', '读取源资源');
  try {
    const result: ImageExportResult = await exportWallpaperImage(task.sourcePath, taskConfig(ctx, task, control), ctx);
    task.result = result;
    task.progress = result.ok ? 100 : task.progress;
    task.errorCode = result.errorCode;
    task.errorMessage = result.message;
    task.resumable = false;
    if (result.errorCode === 'cancelled' || control.cancelled) {
      updateStatus(ctx, task, 'cancelled', '已取消');
    } else if (result.ok) {
      updateStatus(ctx, task, 'completed', '已完成');
    } else {
      updateStatus(ctx, task, 'failed', result.message);
    }
  } catch (error) {
    task.errorCode = 'taskFailed';
    task.errorMessage = `${(error as Error).message}`;
    task.resumable = true;
    updateStatus(ctx, task, 'failed', '任务失败，可重试');
  } finally {
    controls.delete(task.id);
    if (isTerminal(task.status)) {
      cleanupImageExportCache(ctx, task.status === 'completed' ? task.id : '');
    }
  }
  return task;
}

function createRecord(id: string, sourcePath: string, sourceName: string, config: ImageExportConfig): ImageExportTaskRecord {
  const timestamp: string = nowIso();
  return {
    id: id,
    status: 'queued',
    progress: 0,
    phase: '等待开始',
    sourcePath: sourcePath,
    sourceName: sourceName,
    format: config.format,
    sourceType: config.sourceType,
    startMs: config.startMs,
    targetDurationMs: config.targetDurationMs,
    fps: config.fps,
    maxEdge: config.maxEdge,
    loopCount: config.loopCount,
    loopMode: config.loopMode ?? 'auto',
    result: null,
    errorCode: '',
    errorMessage: '',
    createdAt: timestamp,
    updatedAt: timestamp,
    resumable: true,
  };
}

export function listImageExportTasks(context?: common.Context): ImageExportTaskRecord[] {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  const result: ImageExportTaskRecord[] = [];
  records.forEach((value: ImageExportTaskRecord): void => { result.push(value); });
  return result.sort((a: ImageExportTaskRecord, b: ImageExportTaskRecord): number =>
    b.updatedAt.localeCompare(a.updatedAt));
}

export function getImageExportTask(id: string, context?: common.Context): ImageExportTaskRecord | null {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  return records.get(id) ?? null;
}

export async function startImageExportTask(sourcePath: string, sourceName: string,
  config: ImageExportConfig, context?: common.Context): Promise<ImageExportTaskRecord> {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  const task: ImageExportTaskRecord = createRecord(newTaskId(), sourcePath, sourceName, config);
  records.set(task.id, task);
  persist(ctx);
  return await executeTask(ctx, task, { cancelled: false });
}

/** 立即返回 taskId，编码在后台执行；页面可据此显示进度并取消。 */
export function enqueueImageExportTask(sourcePath: string, sourceName: string,
  config: ImageExportConfig, context?: common.Context): string {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  const task: ImageExportTaskRecord = createRecord(newTaskId(), sourcePath, sourceName, config);
  records.set(task.id, task);
  persist(ctx);
  executeTask(ctx, task, { cancelled: false }).catch((_error: Error): void => {
    // executeTask 已将失败状态写入任务记录。
  });
  return task.id;
}

export function cancelImageExportTask(id: string, context?: common.Context): boolean {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  const control: TaskControl | undefined = controls.get(id);
  const task: ImageExportTaskRecord | undefined = records.get(id);
  if (task === undefined || control === undefined || task.status !== 'running') {
    return false;
  }
  control.cancelled = true;
  updateStatus(ctx, task, 'cancelling', '正在取消');
  return true;
}

export async function resumeImageExportTask(id: string, context?: common.Context): Promise<ImageExportTaskRecord | null> {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  const task: ImageExportTaskRecord | undefined = records.get(id);
  if (task === undefined || !task.resumable || task.status === 'completed' || task.status === 'running' ||
      task.status === 'cancelling' || task.status === 'queued') {
    return task ?? null;
  }
  return await executeTask(ctx, task, { cancelled: false });
}

/** Ability 重启时把未收敛任务恢复为可继续状态；调用方可在后台显式 resume。 */
export function restoreImageExportTasks(context?: common.Context): ImageExportTaskRecord[] {
  const ctx: common.Context = context ?? getAppContext();
  ensureLoaded(ctx);
  records.forEach((task: ImageExportTaskRecord): void => {
    if (task.status === 'running' || task.status === 'queued' || task.status === 'cancelling') {
      task.status = 'paused';
      task.phase = '应用重启后等待恢复';
      task.updatedAt = nowIso();
    }
  });
  persist(ctx);
  return listImageExportTasks(ctx);
}

/** 冷启动后串行恢复仍有源文件的任务；输出目录唯一，不覆盖旧结果。 */
export function resumePendingImageExportTasks(context?: common.Context): void {
  const ctx: common.Context = context ?? getAppContext();
  const pending: ImageExportTaskRecord[] = restoreImageExportTasks(ctx).filter(
    (task: ImageExportTaskRecord): boolean => task.resumable && task.status === 'paused');
  const toResume: ImageExportTaskRecord[] = [];
  for (let i: number = 0; i < pending.length; i++) {
    try {
      fileIo.statSync(pending[i].sourcePath);
      toResume.push(pending[i]);
    } catch (_error) {
      pending[i].resumable = false;
      pending[i].status = 'failed';
      pending[i].phase = '源文件不可用';
      pending[i].errorCode = 'sourceMissing';
      pending[i].errorMessage = '源文件不可用，任务未恢复';
    }
  }
  persist(ctx);
  if (toResume.length === 0) {
    return;
  }
  const runSequentially = async (): Promise<void> => {
    for (let i: number = 0; i < toResume.length; i++) {
      try {
        await resumeImageExportTask(toResume[i].id, ctx);
      } catch (_error) {
        // 单个任务恢复失败不阻塞后续待恢复任务。
      }
    }
  };
  runSequentially().catch((_error: Error): void => {});
}
