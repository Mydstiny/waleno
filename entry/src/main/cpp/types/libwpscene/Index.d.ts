/** libwpscene.so：场景渲染。每个会话一条渲染线程。 */
export interface SceneSession {
  id: number;
  /** 至少有一个图层可以绘制。 */
  ok: boolean;
  /** JSON：width、height、drawn、total、issues。 */
  report: string;
}
/** path 可以是 scene.pkg、.mpkg、解包目录或其中的 project.json。失败时也要 sceneClose。 */
export const sceneOpen: (path: string) => Promise<SceneSession>;
/** 渲染指定时刻，返回首行在上的 RGBA，或编码器使用的 NV12（宽高须为偶数）；失败为 null。 */
export const sceneFrame: (id: number, seconds: number, width: number, height: number, cover: boolean, nv12: boolean) => Promise<ArrayBuffer | null>;
export const sceneShow: (id: number, surfaceId: string, width: number, height: number, cover: boolean) => void;
/** 返回时渲染线程已不再使用 Surface。 */
export const sceneHide: (id: number) => void;
export const scenePlay: (id: number, playing: boolean) => void;
export const sceneSeek: (id: number, seconds: number) => void;
/** 触点位置 0..1（左上为原点）。 */
export const scenePointer: (id: number, x: number, y: number, down: boolean) => void;
/** index 为 -1 时 report 是声音清单 JSON；否则把该声音写到 path，结果看 ok。 */
export const sceneSound: (id: number, index: number, path: string) => Promise<SceneSession>;
/** RGBA / BGRA 像素转 NV12；尺寸不合法时为 null。 */
export const packFrame: (pixels: ArrayBuffer, width: number, height: number, stride: number, bgra: boolean) => ArrayBuffer | null;
export const sceneClose: (id: number) => void;
