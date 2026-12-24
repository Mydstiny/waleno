/** 转换页文案独立维护，避免并行编辑全局语言表。 */
const EN: [string, string][] = [
  ['可选取最多 10 秒，最多重复 3 次。', 'Select up to 10 seconds, with up to 3 repeats.'],
  ['运动补帧（实验）', 'Motion interpolation (experimental)'],
  ['尝试将30fps视频补至60fps；生成更慢，复杂画面可能出现重影。', 'Try converting 30fps motion to 60fps. Export takes longer; complex scenes may show artifacts.'],
  ['运动补帧：单轮新增', 'Motion interpolation: new frames per cycle'],
  ['本次未新增运动帧，已保留原有画面。', 'No new motion frames were added. The original frames were preserved.'],
  ['部分位置保留原有画面', 'Some positions preserve original frames'],
  ['打开已保存的动态照片', 'Open the saved motion photo'],
  ['打开已保存的图片', 'Open the saved image'],
  ['已保存，请在图库中打开这张动态照片。', 'Saved. Open this motion photo in Gallery.'],
  ['已保存，暂时无法打开图库，请稍后重试。', 'Saved. Gallery could not be opened. Try again later.'],
  ['正在分析…', 'Analyzing…'],
  ['处理一轮的首尾', 'Blend the ends of one cycle'],
  ['生成后可预览首尾接续效果，系统重播由系统决定。', 'Preview the blended boundary after generating. System replay is controlled by your device.'],
];
export function motionConversionText(text: string, language: string): string {
  if (language !== 'en') { return text; }
  for (const entry of EN) { if (entry[0] === text) { return entry[1]; } }
  return text;
}
