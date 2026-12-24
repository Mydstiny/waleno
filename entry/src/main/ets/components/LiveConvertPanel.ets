/**
 * LiveConvertPanel.ets — 场景与网页预览共用的底部操作台：截取画面，或逐帧转换成视频。
 *
 * 宿主提供取帧能力（begin / read / end），本组件负责参数、进度、取消与结果去向。
 * 转换结果是普通视频：可以继续做成动态照片，也可以存进本地壁纸。
 */
import { MistStage } from '../common/MistTransition';
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { CaptureFrameButton } from './CaptureFrameButton';
import { WpSegmented } from './WpSegmented';
import { LiveClipPlan, LIVE_CLIP_SECONDS } from '../model/LiveClipPlan';
import { encodeLiveClip, LiveClipResult, LiveFrameReader } from '../services/LiveClipService';
import { movingPhotoWorkDir, removeWorkFile } from '../services/MovingPhotoService';
import { importPickedWallpaper } from '../services/LocalWallpaperStore';
import { WallpaperResourceSource, WallpaperType } from '../model/WallpaperItem';

const PANEL_BG: string = 'rgba(24,24,30,0.82)';
const CHIP_BG: string = 'rgba(255,255,255,0.1)';
const TEXT_1: string = 'rgba(255,255,255,0.94)';
const TEXT_2: string = 'rgba(255,255,255,0.64)';
const PANEL_MAX_WIDTH: number = 560;

export interface LiveConvertOptions {
  seconds: number;
  fps: number;
  /** 按本机屏幕比例；否则按作品原始比例。 */
  screen: boolean;
  high: boolean;
}

type PanelStage = 'idle' | 'setup' | 'busy' | 'done';

@Component
export struct LiveConvertPanel {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('haloColor') haloColor: string = '#FFFFFF';
  @Prop fileName: string = '';
  @Prop resourceSource: WallpaperResourceSource = WallpaperResourceSource.LOCAL_IMPORT;
  /** 作品有自己的画幅时可选“原始比例”。 */
  @Prop hasOwnShape: boolean = false;
  @Prop buttonEnabled: boolean = true;
  /** 应用离开前台或页面不可见时停止转换。 */
  @Prop @Watch('onSuspended') suspended: boolean = false;
  @Link converting: boolean;
  capture: () => Promise<image.PixelMap | null> = (): Promise<image.PixelMap | null> => Promise.resolve(null);
  begin: (options: LiveConvertOptions) => Promise<LiveClipPlan | null> =
    (_options: LiveConvertOptions): Promise<LiveClipPlan | null> => Promise.resolve(null);
  read: LiveFrameReader = (_index: number, _seconds: number, _plan: LiveClipPlan): Promise<ArrayBuffer | null> => Promise.resolve(null);
  end: () => void = (): void => {};
  @State private stage: PanelStage = 'idle';
  @State private secondsIndex: number = 1;
  @State private fpsIndex: number = 0;
  @State private shapeIndex: number = 0;
  @State private qualityIndex: number = 0;
  @State private progress: number = 0;
  @State private summary: string = '';
  @State private saving: boolean = false;
  @State private stored: boolean = false;
  private outputPath: string = '';
  private cancelled: boolean = false;
  private alive: boolean = true;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor('dark', this.accentColor, this.haloColor); }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }
  private toast(message: string): void { promptAction.showToast({ message: this.tr(message), duration: 2400 }); }

  aboutToDisappear(): void {
    this.alive = false;
    this.cancelled = true;
    if (!this.converting && !this.saving) { this.dropOutput(); }
  }

  private onSuspended(): void {
    if (this.suspended && this.converting) { this.cancelled = true; }
  }

  private dropOutput(): void {
    if (this.outputPath.length > 0) { removeWorkFile(this.ctx(), this.outputPath); }
    this.outputPath = '';
    this.stored = false;
  }

  private async convert(): Promise<void> {
    if (this.converting || !this.buttonEnabled) { return; }
    this.dropOutput();
    this.cancelled = false;
    this.converting = true;
    this.progress = 0;
    this.stage = 'busy';
    let result: LiveClipResult | null = null;
    try {
      const plan: LiveClipPlan | null = await this.begin({ seconds: LIVE_CLIP_SECONDS[this.secondsIndex], fps: this.fpsIndex === 1 ? 60 : 30,
        screen: !this.hasOwnShape || this.shapeIndex === 0, high: this.qualityIndex === 1 });
      if (plan !== null && !this.cancelled) {
        result = await encodeLiveClip(this.read, plan, `${movingPhotoWorkDir(this.ctx())}/live_${Date.now()}.mp4`,
          (value: number): void => { this.progress = value; }, (): boolean => this.cancelled);
      }
    } catch (_error) {
      result = null;
    }
    this.end();
    this.converting = false;
    if (result !== null && result.ok) {
      this.outputPath = result.path;
      this.summary = `${result.plan.width}×${result.plan.height} · ${result.plan.fps} ${this.tr('帧')} · ${(result.bytes / 1048576).toFixed(1)} MB`;
      if (!this.alive) { this.dropOutput(); return; }
      this.stage = 'done';
      return;
    }
    if (!this.alive) { return; }
    this.stage = 'setup';
    if (!this.cancelled) { this.toast(result !== null && result.message.length > 0 ? result.message : '画面读取中断，请重试'); }
  }

  private clipName(): string {
    const name: string = this.fileName.trim().replace(/\.(html|htm|json|mpkg|pkg)$/i, '');
    return `${name.length > 0 ? name : this.tr('壁纸')}.mp4`;
  }

  private openMotion(): void {
    MistStage.push({ url: 'pages/MotionWallpaperPage',
      params: { filePath: this.outputPath, fileName: this.clipName(), sourceType: 'video', startMs: 0 } })
      .catch((): void => { this.toast('页面打开失败，请稍后重试'); });
  }

  private async store(): Promise<void> {
    if (this.saving || this.stored || this.outputPath.length === 0) { return; }
    this.saving = true;
    try {
      await importPickedWallpaper(fileUri.getUriFromPath(this.outputPath), this.clipName(), WallpaperType.VIDEO);
      this.stored = true;
      this.toast('已存到本地壁纸');
    } catch (_error) {
      this.toast('保存失败，请检查剩余空间后重试');
    } finally {
      this.saving = false;
      if (!this.alive) { this.dropOutput(); }
    }
  }

  /** 主按钮；可用状态由调用处的 .enabled 控制，避免按值传参不刷新。 */
  @Builder
  private primary(label: string, action: () => void) {
    Button(this.tr(label)).width('100%').height(48).fontSize(16).fontWeight(FontWeight.Medium)
      .fontColor(this.pal().onPrimary).backgroundColor(this.pal().primary)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 }).onClick(action)
  }

  @Builder
  private card() {
    Column({ space: 14 }) {
      Row() {
        Text(this.tr(this.stage === 'done' ? '转换完成' : '转为动态壁纸')).fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor(TEXT_1).layoutWeight(1)
        if (this.stage !== 'busy') {
          Button() { SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([TEXT_1]) }
            .type(ButtonType.Circle).width(32).height(32).backgroundColor(CHIP_BG).accessibilityText(this.tr('关闭'))
            .onClick((): void => { this.getUIContext().animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, (): void => { this.stage = 'idle'; }); })
        }
      }.width('100%')
      if (this.stage === 'busy') {
        Row({ space: 12 }) {
          Text(this.tr('正在逐帧转换，请保持此页面打开')).fontSize(13).fontColor(TEXT_2).layoutWeight(1)
          Text(`${Math.round(this.progress * 100)}%`).fontSize(13).fontColor(TEXT_1).fontFeature('"tnum" 1')
        }.width('100%')
        Progress({ value: Math.round(this.progress * 100), total: 100, type: ProgressType.Capsule })
          .width('100%').height(6).color(this.pal().primary).backgroundColor('rgba(255,255,255,0.14)')
        Button(this.tr('取消')).width('100%').height(44).fontSize(15).fontColor(TEXT_1).backgroundColor(CHIP_BG)
          .onClick((): void => { this.cancelled = true; })
      } else if (this.stage === 'done') {
        Text(this.summary).fontSize(13).fontColor(TEXT_2).width('100%').fontFeature('"tnum" 1')
        Column() { this.primary('制作动态照片', (): void => { this.openMotion(); }) }.width('100%').enabled(!this.saving)
        Row({ space: 10 }) {
          Button(this.tr(this.stored ? '已存到本地壁纸' : '存到本地壁纸')).height(44).fontSize(15).layoutWeight(1)
            .fontColor(TEXT_1).backgroundColor(CHIP_BG).enabled(!this.saving && !this.stored)
            .onClick((): void => { this.store(); })
          Button(this.tr('重新转换')).height(44).fontSize(15).layoutWeight(1).fontColor(TEXT_1).backgroundColor(CHIP_BG)
            .enabled(!this.saving).onClick((): void => { this.stage = 'setup'; })
        }.width('100%')
      } else {
        LiveOption({ title: '时长', labels: LIVE_CLIP_SECONDS.map((value: number): string => `${value} ${this.tr('秒')}`), selected: this.secondsIndex,
          onSelect: (index: number): void => { this.secondsIndex = index; } })
        LiveOption({ title: '流畅度', labels: ['30 帧', '60 帧'], selected: this.fpsIndex,
          onSelect: (index: number): void => { this.fpsIndex = index; } })
        if (this.hasOwnShape) {
          LiveOption({ title: '画幅', labels: ['本机屏幕', '原始比例'], selected: this.shapeIndex,
          onSelect: (index: number): void => { this.shapeIndex = index; } })
        }
        LiveOption({ title: '清晰度', labels: ['标准', '高清'], selected: this.qualityIndex,
          onSelect: (index: number): void => { this.qualityIndex = index; } })
        Column() { this.primary('开始转换', (): void => { this.convert(); }) }.width('100%').enabled(this.buttonEnabled)
      }
    }
    .width('100%').padding(18).borderRadius(28).backgroundColor(PANEL_BG).backdropBlur(30)
    .border({ width: 0.5, color: 'rgba(255,255,255,0.16)' })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 24 })).animation({ duration: 260, curve: Curve.FastOutSlowIn }))
  }

  build() {
    Column() {
      if (this.stage === 'idle') {
        Row({ space: 10 }) {
          CaptureFrameButton({ fileName: this.fileName, resourceSource: this.resourceSource, tint: 'rgba(40,40,48,0.86)',
            buttonEnabled: this.buttonEnabled, capture: this.capture, onFailed: (message: string): void => { this.toast(message); } })
          Button() {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.play_circle_fill')).fontSize(17).fontColor([this.pal().onPrimary])
              Text(this.tr('转为动态壁纸')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.pal().onPrimary).maxLines(1)
            }
          }
          .height(46).padding({ left: 18, right: 20 }).backgroundColor(this.pal().primary).enabled(this.buttonEnabled)
          .opacity(this.buttonEnabled ? 1 : 0.5).clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
          .onClick((): void => {
            this.getUIContext().animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, (): void => { this.stage = this.outputPath.length > 0 ? 'done' : 'setup'; });
          })
        }.justifyContent(FlexAlign.Center)
      } else {
        this.card()
      }
    }
    .width('100%').constraintSize({ maxWidth: PANEL_MAX_WIDTH }).padding({ left: 12, right: 12 })
  }
}

/** 一行选项：标题 + 分段选择。 */
@Component
struct LiveOption {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @Prop title: string = '';
  @Prop labels: string[] = [];
  @Prop selected: number = 0;
  onSelect: (index: number) => void = (_index: number): void => {};

  build() {
    Row({ space: 12 }) {
      Text(translateAppText(this.title, this.appLanguage)).fontSize(14).fontColor(TEXT_2).width(64)
      WpSegmented({ labels: this.labels, selected: this.selected, onSelect: (index: number): void => { this.onSelect(index); } }).layoutWeight(1)
    }.width('100%')
  }
}
