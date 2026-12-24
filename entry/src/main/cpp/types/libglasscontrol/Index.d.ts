/** libglasscontrol.so：玻璃控件渲染。参数含义见 cpp/glasscontrol/glass_control.h 的 Param。 */

/** 在 surface 上建立一个控件（kind：0 滑块、1 开关、2 复选框、3 分段），返回编号；无法绘制时返回 0。 */
export const glassCreate: (surfaceId: string, kind: number, widthPx: number, heightPx: number, params: number[]) => number;
export const glassSet: (id: number, params: number[]) => void;
/** 分段的文字图：整张画布大小的 RGBA，首行在上，只取每个像素的覆盖度。 */
export const glassLabels: (id: number, rgba: ArrayBuffer, widthPx: number, heightPx: number) => void;
export const glassDrawn: (id: number) => boolean;
/** 在后台线程提前编译着色器。 */
export const glassWarm: () => void;
export const glassDestroy: (id: number) => void;
