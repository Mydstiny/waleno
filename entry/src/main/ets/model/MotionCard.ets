/**
 * MotionCard.ets — 桌面动态卡片的取帧方案（纯计算，Node 可测）。
 *
 * 卡片不能放视频，但可以显示应用给的图片。这里把一段画面排成几张图集，由卡片按时间切换位置，
 * 因此只占几张图片的额度（系统每张卡片最多 20 张、合计 10 MB）。
 */
export const CARD_TILE: number = 480;
export const CARD_COLUMNS: number = 4;
export const CARD_ROWS: number = 4;
export const CARD_SHEETS: number = 4;
export const CARD_FRAMES: number = CARD_COLUMNS * CARD_ROWS * CARD_SHEETS;
/** 一轮最长 4 秒：再长每秒的画面就不够流畅。 */
export const CARD_LOOP_MS: number = 4000;

export interface MotionCardPlan {
  frames: number;
  loopMs: number;
  /** 取帧时放大的倍数，使较短的一边正好填满方格。 */
  maxEdge: number;
}

export function planMotionCard(width: number, height: number, durationMs: number): MotionCardPlan | null {
  if (![width, height, durationMs].every((one: number): boolean => Number.isFinite(one) && one > 0) || durationMs < 200) { return null; }
  const loopMs: number = Math.min(CARD_LOOP_MS, durationMs);
  // 每秒不超过 24 帧；很短的动图不重复取相同画面。
  const frames: number = Math.max(2, Math.min(CARD_FRAMES, Math.round(loopMs * 24 / 1000)));
  return { frames, loopMs, maxEdge: Math.ceil(CARD_TILE * Math.max(width, height) / Math.min(width, height)) };
}

/** 第 index 帧所在的图集与格子。 */
export function cardCell(index: number): number[] {
  const per: number = CARD_COLUMNS * CARD_ROWS;
  const cell: number = index % per;
  return [Math.floor(index / per), cell % CARD_COLUMNS, Math.floor(cell / CARD_COLUMNS)];
}
