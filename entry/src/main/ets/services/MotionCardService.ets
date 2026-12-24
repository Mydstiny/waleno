/**
 * MotionCardService.ets — 把本地库里的视频做成桌面动态卡片。
 *
 * 图集和说明写在应用目录 motion_card/ 下，由应用和卡片扩展两个进程共用；换内容时先写新的一套，再替换说明文件。
 * 不申请权限，不经过图库，也不修改系统壁纸。
 */
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { CARD_COLUMNS, CARD_ROWS, CARD_TILE, cardCell, MotionCardPlan, planMotionCard } from '../model/MotionCard';
import { probeVideoInfo, VideoFrameSession, VideoInfo } from './VideoThumbnailService';

const FOLDER: string = 'motion_card';
const CURRENT: string = 'current.json';
const FORMS: string = 'forms';
const FORM_NAME: string = 'motion';
const ABILITY: string = 'WallpaperFormAbility';

interface CardRecord {
  stamp: string;
  title: string;
  sheets: number;
  frames: number;
  loopMs: number;
}

/** 与卡片页的 LocalStorage 字段一一对应。 */
class CardData {
  sheets: string[] = [];
  frames: number = 0;
  loopMs: number = 0;
  title: string = '';
  formImages: Record<string, number> = {};
}

function root(ctx: common.Context): string {
  const path: string = `${ctx.filesDir}/${FOLDER}`;
  if (!fileIo.accessSync(path)) { fileIo.mkdirSync(path); }
  return path;
}

function readRecord(ctx: common.Context): CardRecord | null {
  try {
    const record: CardRecord = JSON.parse(fileIo.readTextSync(`${root(ctx)}/${CURRENT}`)) as CardRecord;
    return /^\d+$/.test(record.stamp) && record.sheets > 0 && record.sheets <= 20 && record.frames > 1 ? record : null;
  } catch (_error) {
    return null;
  }
}

/** 当前内容的卡片数据；文件描述符由系统在卡片取走图片后关闭。 */
export function motionCardData(ctx: common.Context): formBindingData.FormBindingData {
  const data: CardData = new CardData();
  const record: CardRecord | null = readRecord(ctx);
  if (record !== null) {
    try {
      for (let i: number = 0; i < record.sheets; i++) {
        // 名称带上时间戳：同名图片不会重新读取。
        const name: string = `m${record.stamp}_${i}`;
        data.formImages[name] = fileIo.openSync(`${root(ctx)}/${record.stamp}_${i}.jpg`, fileIo.OpenMode.READ_ONLY).fd;
        data.sheets.push(`memory://${name}`);
      }
      data.frames = record.frames;
      data.loopMs = record.loopMs;
      data.title = record.title;
    } catch (_error) {
      return formBindingData.createFormBindingData(new CardData());
    }
  }
  return formBindingData.createFormBindingData(data);
}

/** 记下桌面上的卡片，换内容时逐张更新。 */
export function rememberMotionCard(ctx: common.Context, formId: string, present: boolean): void {
  if (!/^\d+$/.test(formId)) { return; }
  const folder: string = `${root(ctx)}/${FORMS}`;
  try {
    if (!fileIo.accessSync(folder)) { fileIo.mkdirSync(folder); }
    const path: string = `${folder}/${formId}`;
    if (present) { fileIo.closeSync(fileIo.openSync(path, fileIo.OpenMode.CREATE)); }
    else if (fileIo.accessSync(path)) { fileIo.unlinkSync(path); }
  } catch (_error) {
    // 记录失败只影响之后的自动更新。
  }
}

async function refreshCards(ctx: common.Context): Promise<number> {
  let count: number = 0;
  const folder: string = `${root(ctx)}/${FORMS}`;
  const ids: string[] = fileIo.accessSync(folder) ? fileIo.listFileSync(folder) : [];
  for (const id of ids) {
    try {
      await formProvider.updateForm(id, motionCardData(ctx));
      count++;
    } catch (_error) {
      rememberMotionCard(ctx, id, false);
    }
  }
  return count;
}

async function writeSheet(map: image.PixelMap, path: string): Promise<void> {
  const packer: image.ImagePacker = image.createImagePacker();
  const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
  try {
    await packer.packToFile(map, file.fd, { format: 'image/jpeg', quality: 82 });
  } finally {
    fileIo.closeSync(file);
    packer.release().catch((): void => {});
  }
}

/** 取帧并排成图集；返回 false 表示视频读不出来或已取消，原有卡片内容不变。 */
export async function buildMotionCard(ctx: common.Context, videoPath: string, title: string, onProgress: (share: number) => void,
  cancelled: () => boolean): Promise<boolean> {
  const info: VideoInfo = await probeVideoInfo(videoPath);
  const plan: MotionCardPlan | null = planMotionCard(info.width, info.height, info.durationMs);
  if (plan === null) { return false; }
  const folder: string = root(ctx);
  const stamp: string = `${Date.now()}`;
  const session: VideoFrameSession = new VideoFrameSession();
  const written: string[] = [];
  let sheet: image.PixelMap | null = null;
  let done: boolean = false;
  try {
    if (!(await session.open(videoPath, plan.maxEdge, info))) { return false; }
    for (let i: number = 0; i < plan.frames; i++) {
      if (cancelled()) { return false; }
      const cell: number[] = cardCell(i);
      if (sheet === null) {
        sheet = image.createPixelMapSync({ size: { width: CARD_COLUMNS * CARD_TILE, height: CARD_ROWS * CARD_TILE }, editable: true,
          pixelFormat: image.PixelMapFormat.RGBA_8888, alphaType: image.AlphaType.OPAQUE });
      }
      const frame: image.PixelMap | null = await session.fetch(i * plan.loopMs / plan.frames);
      if (frame === null) { return false; }
      try {
        const size: image.Size = frame.getImageInfoSync().size;
        // 源画面小于方格时先放大，再取中间的正方形。
        const grow: number = CARD_TILE / Math.min(size.width, size.height);
        if (grow > 1) { frame.scaleSync(grow, grow); }
        const now: image.Size = frame.getImageInfoSync().size;
        const side: number = Math.min(CARD_TILE, now.width, now.height);
        const pixels: ArrayBuffer = new ArrayBuffer(side * side * 4);
        frame.readPixelsSync({ pixels, offset: 0, stride: side * 4,
          region: { size: { width: side, height: side }, x: Math.floor((now.width - side) / 2), y: Math.floor((now.height - side) / 2) } });
        sheet.writePixelsSync({ pixels, offset: 0, stride: side * 4,
          region: { size: { width: side, height: side }, x: cell[1] * CARD_TILE, y: cell[2] * CARD_TILE } });
      } finally {
        frame.release().catch((): void => {});
      }
      if (i === plan.frames - 1 || cardCell(i + 1)[0] !== cell[0]) {
        const path: string = `${folder}/${stamp}_${cell[0]}.jpg`;
        written.push(path);
        await writeSheet(sheet, path);
        sheet.release().catch((): void => {});
        sheet = null;
      }
      onProgress((i + 1) / plan.frames);
    }
    const before: CardRecord | null = readRecord(ctx);
    const record: CardRecord = { stamp, title, sheets: written.length, frames: plan.frames, loopMs: plan.loopMs };
    const draft: string = `${folder}/${CURRENT}.new`;
    const file: fileIo.File = fileIo.openSync(draft, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    fileIo.writeSync(file.fd, JSON.stringify(record));
    fileIo.closeSync(file);
    fileIo.renameSync(draft, `${folder}/${CURRENT}`);
    done = true;
    await refreshCards(ctx);
    if (before !== null) {
      for (let i: number = 0; i < before.sheets; i++) { try { fileIo.unlinkSync(`${folder}/${before.stamp}_${i}.jpg`); } catch (_missing) {} }
    }
    return true;
  } catch (_error) {
    return done;
  } finally {
    await session.close();
    sheet?.release().catch((): void => {});
    if (!done) { for (const path of written) { try { fileIo.unlinkSync(path); } catch (_missing) {} } }
  }
}

export function motionCardPlaced(ctx: common.Context): boolean {
  try { return fileIo.listFileSync(`${root(ctx)}/${FORMS}`).length > 0; } catch (_error) { return false; }
}

/** 打开系统的卡片页，由用户选择“添加至桌面”。 */
export function openMotionCardPicker(ctx: common.UIAbilityContext): boolean {
  try {
    formProvider.openFormManager({ bundleName: ctx.abilityInfo.bundleName, abilityName: ABILITY, parameters: {
      'ohos.extra.param.key.form_dimension': formInfo.FormDimension.Dimension_4_4,
      'ohos.extra.param.key.form_name': FORM_NAME,
      'ohos.extra.param.key.module_name': 'entry',
    } });
    return true;
  } catch (_error) {
    return false;
  }
}
