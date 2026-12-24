/**
 * SceneEngine.ets — libwpscene.so 的类型化封装。每个会话对应一条原生渲染线程，用完必须 close()。
 */
import scenenapi, { SceneSession } from 'libwpscene.so';

/** 渲染器报告的场景情况。 */
export interface SceneReport {
  width: number;
  height: number;
  /** 能绘制的图层数与总图层数。 */
  drawn: number;
  total: number;
  /** 未能还原的内容，形如 text、sound、missingTexture:名称。 */
  issues: string[];
}

/** 场景里的一段声音。 */
export interface SceneSound {
  index: number;
  loop: boolean;
  silent: boolean;
  volume: number;
  file: string;
}

interface RawReport {
  width?: number;
  height?: number;
  drawn?: number;
  total?: number;
  issues?: string[];
}

export function parseSceneReport(text: string): SceneReport {
  let raw: RawReport = {};
  try { raw = JSON.parse(text) as RawReport; } catch (_error) {}
  const size = (value: number | undefined): number => value !== undefined && Number.isFinite(value) && value > 0 ? Math.round(value) : 0;
  return { width: size(raw.width), height: size(raw.height), drawn: size(raw.drawn), total: size(raw.total),
    issues: Array.isArray(raw.issues) ? raw.issues : [] };
}

/** 把渲染器的问题代码归并为用户能看懂的几类；同类只说一次。 */
export function sceneIssueLabels(issues: string[]): string[] {
  const labels: string[] = [];
  const add = (label: string): void => { if (labels.indexOf(label) < 0) { labels.push(label); } };
  for (const issue of issues) {
    const code: string = issue.split(':')[0];
    if (code === 'text') { add('文字'); }
    else if (code === 'sound') { add('声音'); }
    else if (code === 'script') { add('脚本动画'); }
    else if (code === 'puppet') { add('骨骼动画'); }
    else if (code.toLowerCase().indexOf('video') >= 0) { add('视频贴图'); }
    else if (code === 'missingTexture') { add('缺失的贴图'); }
    else if (code === 'approximate') { add('部分粒子用近似图代替'); }
    else { add('部分特效'); }
  }
  return labels;
}

export class SceneEngine {
  report: SceneReport;
  private id: number;
  /** 预览时钟的近似值，截图时用来取到当前看到的画面。 */
  private clock: number = 0;
  private runningSince: number = 0;

  private constructor(id: number, report: SceneReport) {
    this.id = id;
    this.report = report;
  }

  /** 打开场景；没有任何图层能绘制时返回 null，资源已释放。 */
  static async open(path: string): Promise<SceneEngine | null> {
    const session: SceneSession = await scenenapi.sceneOpen(path);
    if (!session.ok) {
      scenenapi.sceneClose(session.id);
      return null;
    }
    return new SceneEngine(session.id, parseSceneReport(session.report));
  }

  show(surfaceId: string, width: number, height: number, cover: boolean): void {
    if (this.id > 0) { scenenapi.sceneShow(this.id, surfaceId, Math.round(width), Math.round(height), cover); }
  }
  hide(): void { if (this.id > 0) { scenenapi.sceneHide(this.id); } }
  play(on: boolean): void {
    this.clock = this.shownSeconds();
    this.runningSince = on ? Date.now() : 0;
    if (this.id > 0) {
      scenenapi.sceneSeek(this.id, this.clock);
      scenenapi.scenePlay(this.id, on);
    }
  }
  shownSeconds(): number { return this.clock + (this.runningSince > 0 ? (Date.now() - this.runningSince) / 1000 : 0); }
  /** x、y 为 0..1，左上为原点；down 会触发作品里的点击脚本。 */
  pointer(x: number, y: number, down: boolean): void { if (this.id > 0) { scenenapi.scenePointer(this.id, x, y, down); } }
  /** 作品自带、会持续播放的声音，按清单顺序。 */
  async sounds(): Promise<SceneSound[]> {
    if (this.id <= 0) { return []; }
    try {
      const list: SceneSound[] = JSON.parse((await scenenapi.sceneSound(this.id, -1, '')).report) as SceneSound[];
      return list.map((item: SceneSound, index: number): SceneSound => ({ index, loop: item.loop, silent: item.silent, volume: item.volume, file: item.file }))
        .filter((item: SceneSound): boolean => item.loop && !item.silent);
    } catch (_error) {
      return [];
    }
  }
  async saveSound(index: number, path: string): Promise<boolean> {
    return this.id > 0 && (await scenenapi.sceneSound(this.id, index, path)).ok;
  }
  async frame(seconds: number, width: number, height: number, nv12: boolean): Promise<ArrayBuffer | null> {
    return this.id > 0 ? await scenenapi.sceneFrame(this.id, seconds, width, height, true, nv12) : null;
  }
  close(): void {
    if (this.id > 0) { scenenapi.sceneClose(this.id); }
    this.id = 0;
  }
}

export function packNv12(pixels: ArrayBuffer, width: number, height: number, stride: number, bgra: boolean): ArrayBuffer | null {
  return scenenapi.packFrame(pixels, width, height, stride, bgra);
}
