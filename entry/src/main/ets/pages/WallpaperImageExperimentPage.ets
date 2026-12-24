/** WallpaperImageExperimentPage.ets — APNG/HEIF/复合图片独立实验室。 */
import { MistStage } from '../common/MistTransition';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { getAppContext } from '../services/AppContext';
import { AppTheme, Palette, paletteFor, hexToRgba } from '../common/Theme';
import { WpImmersiveSubPage, immersiveHeaderInset } from '../components/WpImmersiveSubPage';
import { WpButton } from '../components/WpButton';
import { liquidSwitch } from '../components/liquid/LiquidSwitch';
import { WpButtonKind, wpBottomSafePadding } from '../common/DesignTokens';
import { ImageExportConfig } from '../model/ImageExport';
import {
  exportExperimentalApng,
  exportExperimentalComposite,
  exportExperimentalHeifSequence,
  ExperimentalExportResult,
} from '../services/ExperimentalImageExportService';
import { translateAppText } from '../common/AppI18n';
import { probeImageCapabilities } from '../services/ImageCapabilityProbe';
import { CapabilityProfile } from '../model/CapabilityProfile';
import { restoreThemedChrome } from '../services/WindowChromeService';

@Entry
@Component
struct WallpaperImageExperimentPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageLink('experimentalMovingPhotoPackaging') experimentsEnabled: boolean = false;
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @State filePath: string = '';
  @State fileName: string = 'Wallpaper Engine';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  private pageScroller: Scroller = new Scroller();
  @State isRunning: boolean = false;
  @State result: ExperimentalExportResult | null = null;
  @State profile: CapabilityProfile | null = null;
  @State errorText: string = '';
  @State pageReveal: boolean = false;
  private isActive: boolean = false;
  private op: number = 0;
  private previewController: VideoController = new VideoController();
  private revealTimer: number = -1;

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.op += 1;
    this.pageReveal = false;
    this.revealTimer = setTimeout((): void => {
      if (this.isActive) {
        this.pageReveal = true;
      }
      this.revealTimer = -1;
    }, 40);
    // 状态栏文字随深浅色主题，由沉浸外壳的 systemBarStyle 维持。
    restoreThemedChrome(getContext(this) as common.UIAbilityContext).catch((): void => {});
    const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
    if (params !== null) {
      this.filePath = (params['filePath'] as string) ?? '';
      this.fileName = (params['fileName'] as string) ?? 'Waleno';
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.op += 1;
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    try {
      this.previewController.pause();
    } catch (_error) {
      // 预览尚未挂载或正在释放时由组件自身收敛。
    }
    restoreThemedChrome(getContext(this) as common.UIAbilityContext).catch((): void => {});
  }

  build() {
    Column() {
    WpImmersiveSubPage({ title: '复合图片实验室', subtitle: this.fileName, scroller: this.pageScroller,
      onBack: (): void => { MistStage.back(); } }) {
      Scroll(this.pageScroller) {
        Column({ space: 14 }) {
          Column().width('100%').height(immersiveHeaderInset(this.topRectHeight) - 30)
          this.labPreviewStage()
          this.labSourceSummary()
          Text(this.tr('实验格式默认关闭，不写入图库，不承诺 AOD、锁屏或系统动态壁纸入口。'))
            .fontSize(13).fontColor(this.pal().text2).width('100%')
          Row() {
            Column({ space: 3 }) {
              Text(this.tr('增强实验模式')).fontSize(14).fontColor(this.pal().text).width('100%')
              Text(this.tr(this.experimentsEnabled ? '实验按钮已解锁' : '开启后才会生成实验文件'))
                .fontSize(11).fontColor(this.pal().text3).width('100%')
            }
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.experimentsEnabled })
              .contentModifier(liquidSwitch(this.pal().primary))
              .accessibilityText(this.tr(this.experimentsEnabled ? '关闭增强实验模式' : '开启增强实验模式'))
              .onChange((value: boolean): void => { this.experimentsEnabled = value; })
          }
          .width('100%')
          .padding(14)
          .borderRadius(18)
          .backgroundColor(this.pal().card)
          .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
          Column({ space: 8 }) {
            Text(this.tr('实验格式')).fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor(this.pal().text).width('100%')
            Text(this.tr('开启增强模式后，选择一个输出样本进行结构与解码验证。'))
              .fontSize(11).fontColor(this.pal().text3).width('100%')
            this.experimentButton('生成 APNG 样本', (): void => this.run('apng'))
            this.experimentButton('测试 HEIF sequence', (): void => this.run('heif_sequence'))
            this.experimentButton('生成复合图片 manifest', (): void => this.run('composite'))
          }
          .width('100%').padding(14).borderRadius(18).backgroundColor(this.pal().card)
          WpButton({
            label: '探测当前设备能力',
            kind: WpButtonKind.Ghost,
            buttonHeight: AppTheme.btnMd,
            isEnabled: !this.isRunning,
            onPress: () => this.runProbe(),
          })
          if (this.profile === null && !this.isRunning) {
            Text(this.tr('尚未探测设备能力；先运行探测，再决定是否继续实验。'))
              .fontSize(11).fontColor(this.pal().text3).width('100%')
          }
          if (this.profile !== null) {
            this.profileCard(this.profile)
          }
          if (this.result !== null) {
            Column({ space: 8 }) {
              Text(this.tr(this.result.ok ? '实验输出已生成' : '实验未通过'))
                .fontSize(17).fontColor(this.result.ok ? this.pal().success : this.pal().danger)
              Text(`${this.result.format} · ${this.result.frameCount} 帧 · ${this.formatBytes(this.result.fileSizeBytes)}`)
                .fontSize(13).fontColor(this.pal().text)
              Text(`${this.tr('实际时长')} ${(this.result.outputDurationMs / 1000).toFixed(2)} s · ` +
                `${this.tr('通过层级')} ${this.result.structureValid ? 'L0' : ''}${this.result.imageDecodeValid ? ' · L1' : ''}`)
                .fontSize(12).fontColor(this.pal().text2)
              Text(this.tr(this.result.message)).fontSize(12).fontColor(this.pal().text2)
              Text(this.tr('实验报告已与输出分离保存；请以报告中的结构和设备字段为准。'))
                .fontSize(12).fontColor(this.pal().text3)
            }
            .width('100%').padding(16).borderRadius(18).backgroundColor(this.pal().card)
          }
          if (this.errorText.length > 0) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
                .fontSize(18).fontColor([this.pal().danger])
              Text(this.tr(this.errorText)).fontSize(12).fontColor(this.pal().danger)
                .layoutWeight(1).maxLines(3)
              WpButton({ label: '重试探测', kind: WpButtonKind.Ghost, buttonHeight: AppTheme.btnMd,
                isEnabled: !this.isRunning, onPress: () => this.runProbe() })
            }
            .width('100%').padding(14).borderRadius(16).backgroundColor(this.pal().card)
            .border({ width: 1, color: hexToRgba(this.pal().danger, 0.22), style: BorderStyle.Solid })
            .shadow({ radius: 14, color: 'rgba(0,0,0,0.08)', offsetY: 4 })
          }
        }
        .width('100%').padding({ left: 20, right: 20, top: 16, bottom: Math.max(32, this.bottomRectHeight + 24) })
        .opacity(this.pageReveal ? 1 : 0)
        .translate({ y: this.pageReveal ? 0 : 18 })
        .animation({ duration: 360, curve: Curve.FastOutSlowIn })
      }
      .width('100%').height('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
    }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private labPreviewStage(): void {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (this.filePath.length > 0) {
        Video({ src: this.toUri(this.filePath), controller: this.previewController })
          .autoPlay(true).loop(true).muted(true).controls(false)
          .objectFit(ImageFit.Cover).width('100%').height('100%')
      } else {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.info_circle')).fontSize(32).fontColor(['#72D6A2'])
          Text(this.tr('等待实验素材')).fontSize(14).fontColor('rgba(255,255,255,0.72)')
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center)
      }
      Column({ space: 3 }) {
        Text(this.tr('复合图片实验室')).fontSize(16).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
        Text(this.tr('仅生成实验样本，不写入图库'))
          .fontSize(11).fontColor('rgba(255,255,255,0.68)')
      }
      .width('100%').padding({ left: 16, right: 16, top: 16, bottom: 16 })
      .linearGradient({ direction: GradientDirection.Top,
        colors: [['rgba(0,0,0,0)', 0], ['rgba(0,0,0,0.8)', 1]] })
    }
    .width('100%').height(210).borderRadius(22).clip(true).backgroundColor('#101014')
    .shadow({ radius: 18, color: 'rgba(0,0,0,0.22)', offsetY: 6 })
  }

  @Builder
  private labSourceSummary(): void {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.info_circle')).fontSize(18).fontColor(['#72D6A2'])
      Column({ space: 2 }) {
        Text(this.fileName.length > 0 ? this.fileName : this.tr('未选择素材'))
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.tr('源文件只读；实验输出与报告分离保存'))
          .fontSize(11).fontColor(this.pal().text3)
      }
      .layoutWeight(1)
    }
    .width('100%').padding(14).borderRadius(18).backgroundColor(this.pal().card)
    .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
  }

  private toUri(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (_error) {
      return path;
    }
  }

  @Builder
  private experimentButton(label: string, action: () => void): void {
    WpButton({
      label: this.isRunning ? '实验运行中…' : label,
      kind: WpButtonKind.Secondary,
      buttonHeight: AppTheme.btnLg,
      isEnabled: !this.isRunning && this.experimentsEnabled && this.filePath.length > 0,
      onPress: action,
    })
  }

  private run(format: 'apng' | 'heif_sequence' | 'composite'): void {
    if (!this.experimentsEnabled || this.isRunning || this.filePath.length === 0) {
      return;
    }
    const seq: number = ++this.op;
    this.isRunning = true;
    this.errorText = '';
    this.result = null;
    const config: ImageExportConfig = {
      format: 'gif', sourceType: 'video', startMs: 0, targetDurationMs: 3000,
      fps: 10, maxEdge: 540, loopCount: 0, loopMode: 'auto', taskId: `experiment_${Date.now()}`,
      isCancelled: (): boolean => !this.isActive || seq !== this.op,
    };
    const task: Promise<ExperimentalExportResult> = format === 'apng'
      ? exportExperimentalApng(this.filePath, config, getAppContext())
      : format === 'heif_sequence'
        ? exportExperimentalHeifSequence(this.filePath, config, getAppContext())
        : exportExperimentalComposite(this.filePath, config, getAppContext());
    task.then((result: ExperimentalExportResult): void => {
      if (this.isActive && seq === this.op) {
        this.result = result;
        this.isRunning = false;
      }
    }).catch((): void => {
      if (this.isActive && seq === this.op) {
        this.errorText = '实验任务异常结束，请查看任务目录中的报告。';
        this.isRunning = false;
      }
    });
  }

  @Builder
  private profileCard(profile: CapabilityProfile): void {
    Column({ space: 6 }) {
      Text(`${profile.model} · HarmonyOS ${profile.harmonyVersion} · API ${profile.sdkApiVersion}`)
        .fontSize(13).fontColor(this.pal().text).width('100%')
      this.capabilityRow('GIF 解码', profile.gifDecode.state)
      this.capabilityRow('Animated WebP 解码', profile.animatedWebpDecode.state)
      this.capabilityRow('APNG', profile.apng.state)
      this.capabilityRow('HEIF sequence', profile.heifSequence.state)
      this.capabilityRow('Moving Photo', profile.movingPhoto.state)
      this.capabilityRow('锁屏', profile.movingPhotoLockscreen.state)
      Text(this.tr('AOD 和锁屏字段只有在系统入口实测后才会变为 verified。'))
        .fontSize(11).fontColor(this.pal().text3).width('100%')
    }
    .width('100%').padding(16).borderRadius(18).backgroundColor(this.pal().card)
  }

  @Builder
  private capabilityRow(label: string, state: string): void {
    Row({ space: 8 }) {
      Column() {
        SymbolGlyph(this.capabilityIcon(state))
          .fontSize(14).fontColor([this.capabilityColor(state)])
      }
      .width(26).height(26).justifyContent(FlexAlign.Center).borderRadius(13)
      .backgroundColor(hexToRgba(this.capabilityColor(state), 0.09))
      Text(this.tr(label)).fontSize(12).fontColor(this.pal().text).layoutWeight(1)
      Text(this.tr(this.stateLabel(state))).fontSize(11).fontColor(this.capabilityColor(state))
        .padding({ left: 8, right: 8, top: 4, bottom: 4 }).borderRadius(10)
        .backgroundColor(hexToRgba(this.capabilityColor(state), 0.08))
    }
    .width('100%').padding({ top: 5, bottom: 5 })
  }

  private capabilityIcon(state: string): Resource {
    if (state === 'verified') {
      return $r('sys.symbol.checkmark_circle_fill');
    }
    if (state === 'unsupported' || state === 'expired') {
      return $r('sys.symbol.xmark_circle_fill');
    }
    if (state === 'partial') {
      return $r('sys.symbol.exclamationmark_triangle_fill');
    }
    return $r('sys.symbol.info_circle');
  }

  private runProbe(): void {
    if (this.isRunning) {
      return;
    }
    const seq: number = ++this.op;
    this.isRunning = true;
    this.errorText = '';
    const samplePath: string = (this.result !== null && this.result.outputPath.length > 0)
      ? this.result.outputPath : this.filePath;
    probeImageCapabilities(samplePath, getAppContext()).then((profile: CapabilityProfile): void => {
      if (this.isActive && seq === this.op) {
        this.profile = profile;
        this.isRunning = false;
      }
    }).catch((): void => {
      if (this.isActive && seq === this.op) {
        this.errorText = '设备能力探测失败，请稍后重试。';
        this.isRunning = false;
      }
    });
  }

  private stateLabel(state: string): string {
    if (state === 'verified') {
      return '已验证';
    }
    if (state === 'partial') {
      return '部分验证';
    }
    if (state === 'expired') {
      return '已过期';
    }
    if (state === 'unsupported') {
      return '不支持';
    }
    return '未知';
  }

  private capabilityColor(state: string): string {
    if (state === 'verified') {
      return this.pal().success;
    }
    if (state === 'unsupported' || state === 'expired') {
      return this.pal().danger;
    }
    if (state === 'partial') {
      return this.pal().editColor;
    }
    return this.pal().text3;
  }

  private formatBytes(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
    }
    return `${Math.max(0, Math.round(bytes / 1024))} KB`;
  }
}
