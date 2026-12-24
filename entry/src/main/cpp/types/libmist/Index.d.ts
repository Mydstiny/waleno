/** libmist.so：页面切换的雾化舞台。画面在独立线程绘制，页面初始化占用主线程时不会停顿。 */
import { image } from '@kit.ImageKit';

/** 舞台所在的 surface；尺寸为缓冲像素。旧 surface 会先释放。 */
export const mistAttach: (surfaceId: string, width: number, height: number) => boolean;
export const mistDetach: () => void;
/**
 * 开始让 page 失焦化开。params 依次为：起点 x、y（0..1）、宽高比、散开毫秒、重聚毫秒、时间倍率、
 * 保持清晰的矩形（左、上、右、下，0..1；全 0 表示没有）、矩形圆角（占高度）。
 */
export const mistGather: (page: image.PixelMap, params: number[]) => boolean;
/** 新页面已就绪：与新页面交融。 */
export const mistReveal: () => void;
/** 立即清空。 */
export const mistStop: () => void;
/** 0 空闲，1 正在散开，2 已盖满，3 正在散去。 */
export const mistPhase: () => number;
/** 本次切换的帧统计：帧数、平均与最长间隔（毫秒）、单帧最长绘制（毫秒）。 */
export const mistStats: () => number[];
