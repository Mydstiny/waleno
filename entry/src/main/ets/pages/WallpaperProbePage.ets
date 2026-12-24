/**
 * WallpaperProbePage.ets — 壁纸 API 探针页面 (v2)
 *
 * 应用 GlassmorphicCard + Indigo 品牌色 + 深色主题。
 */
import { MistStage } from '../common/MistTransition';
import {
  probeWallpaperApplyCapability,
  WallpaperApplyResult,
  WallpaperApplyCapability,
  WallpaperChannelCapability,
} from '../services/WallpaperApplyService';
import { GlassmorphicCard } from '../components/GlassmorphicCard';
import { AppTheme, Palette, paletteFor, hexToRgba } from '../common/Theme';
import { WpTopBar } from '../components/WpTopBar';
import { WpImmersiveScaffold } from '../components/WpImmersiveScaffold';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { translateAppText } from '../common/AppI18n';
import { common } from '@kit.AbilityKit';
import { runMovingPhotoDiagnostics } from '../services/MovingPhotoDiagnostics';

const DOMAIN = 0x0001;
const TAG = 'WallpaperProbePage';

@Entry
@Component
struct WallpaperProbePage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @State probeResults: WallpaperApplyResult[] = [];
  @State capability: WallpaperApplyCapability | null = null;
  @State hasRun: boolean = false;
  @State isRunning: boolean = false;
  @State errorMessage: string = '';
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  @State diagText: string = '';
  @State diagRunning: boolean = false;
  private probeTimer: number = -1;
  private probeSequence: number = 0;
  private diagSequence: number = 0;
  private isActive: boolean = false;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  aboutToAppear(): void {
    this.isActive = true;
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.probeSequence += 1;
    this.diagSequence += 1;
    this.clearProbeTimer();
  }

  build() {
    // 与订阅、收藏、最近浏览等二级页共用沉浸背景，标题栏材质不再直接压在纯色底上显得发灰。
    // @Entry 的根节点必须是容器组件，所以外层再套一个 Stack。
    Stack() {
    WpImmersiveScaffold() {
    Column() {
      WpTopBar({
        title: '壁纸系统能力',
        showBack: true,
        backLabel: '返回',
        onBack: () => MistStage.back(),
      })

      // 子标题与内容区：统一由容器 padding 控制水平留白，避免子项 width('100%') + margin 溢出。
      Scroll() {
        Column() {
          Text(this.tr(`设备系统 API ${deviceInfo.sdkApiVersion} · @kit.BasicServicesKit · wallpaper 模块`))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.getPalette().text3)
            .width('100%')
            .margin({ bottom: AppTheme.spacing.md })

          // 探测按钮 - 使用当前主题，不覆盖应用全局状态
          Button(this.tr(this.isRunning ? '探测中...' : '开始探测'))
            .fontSize(AppTheme.fontSize.body)
            .fontWeight(FontWeight.Medium)
            .type(ButtonType.Capsule)
            .backgroundColor(this.getPalette().primary)
            .fontColor(this.getPalette().onPrimary)
            .enabled(!this.isRunning)
            .accessibilityText(this.tr(this.isRunning ? '探测中，请稍候' : '开始探测'))
            .onClick((): void => { this.runProbe(); })
            .margin({ bottom: AppTheme.spacing.md })
            .height(AppTheme.btnMd)

          // 动态照片对比诊断：选择相机拍的与本应用导出的动态照片，导出原始图片/视频与媒体库字段到 files/mpdiag。
          Text(this.tr('选择最多 4 张动态照片；系统会记录媒体字段，并在 requestMovingPhoto 超时后尝试直接读取图片/视频资源。'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.getPalette().text3)
            .width('100%')
            .margin({ bottom: AppTheme.spacing.sm })
          Button(this.tr(this.diagRunning ? '正在导出…' : '动态照片对比诊断'))
            .fontSize(AppTheme.fontSize.body)
            .type(ButtonType.Capsule)
            .backgroundColor(this.getPalette().surface)
            .fontColor(this.getPalette().text)
            .enabled(!this.diagRunning)
            .height(AppTheme.btnMd)
            .margin({ bottom: AppTheme.spacing.md })
            .onClick((): void => { this.runMovingPhotoDiag(); })
          if (this.diagText.length > 0) {
            Text(this.diagText)
              .fontSize(12)
              .fontColor(this.getPalette().text2)
              .width('100%')
              .padding(AppTheme.spacing.md)
              .margin({ bottom: AppTheme.spacing.md })
              .borderRadius(AppTheme.radius.md)
              .backgroundColor(this.getPalette().card)
          }

          if (this.hasRun && this.capability === null) {
            Column() {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
                .fontSize(34)
                .fontColor([this.getPalette().danger])
                .margin({ bottom: AppTheme.spacing.sm })
              Text(this.tr('探测失败'))
                .fontSize(AppTheme.fontSize.bodyLarge)
                .fontColor(this.getPalette().text)
              Text(this.tr(this.errorMessage.length > 0 ? this.errorMessage : '系统能力探测未完成，请稍后重试'))
                .fontSize(AppTheme.fontSize.caption)
                .fontColor(this.getPalette().text3)
                .textAlign(TextAlign.Center)
                .margin({ top: AppTheme.spacing.xs })
              Button(this.tr('重新探测'))
                .fontSize(AppTheme.fontSize.body)
                .fontColor(this.getPalette().onPrimary)
                .backgroundColor(this.getPalette().primary)
                .borderRadius(AppTheme.radius.md)
                .margin({ top: AppTheme.spacing.md })
                .accessibilityText(this.tr('重新探测'))
                .onClick((): void => { this.runProbe(); })
            }
            .width('100%')
            .padding(AppTheme.spacing.lg)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .backgroundColor(this.getPalette().card)
            .border({ width: 1, color: this.getPalette().cardBorder, style: BorderStyle.Solid })
            .borderRadius(AppTheme.radius.lg)
            .margin({ bottom: AppTheme.spacing.md })
          }

          // 能力概览卡片
          if (this.hasRun && this.capability !== null) {
            Column() {
              GlassmorphicCard({ cardPadding: AppTheme.spacing.md }) {
                Column() {
                  Text(this.tr('编译时类型声明可用性'))
                    .fontSize(AppTheme.fontSize.body)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.getPalette().text)
                    .width('100%')
                    .margin({ bottom: AppTheme.spacing.sm })

                  Column() {
                    this.capRow('setWallpaper (API 7)', this.capability.setWallpaperInTypes)
                    this.capRow('reset', this.capability.resetInTypes)
                    this.capRow('getFile', this.capability.getFileInTypes)
                    this.capRow('setImage (API 9+)', this.capability.setImageInTypes)
                    this.capRow('setVideo', this.capability.setVideoInTypes)
                    this.capRow('setCustomWallpaper', this.capability.setCustomWallpaperInTypes)
                  }
                  .width('100%')
                  Text(this.tr(this.capability.dynamicWallpaperSupported
                    ? '动态壁纸能力已通过探针，可进入独立服务验收'
                    : `动态壁纸不可用：${this.capability.dynamicWallpaperReason}`))
                    .fontSize(AppTheme.fontSize.caption)
                    .fontColor(this.capability.dynamicWallpaperSupported
                      ? this.getPalette().score : this.getPalette().text3)
                    .width('100%')
                    .margin({ top: AppTheme.spacing.sm })
                    .accessibilityText(this.tr(this.capability.dynamicWallpaperSupported
                      ? '动态壁纸能力已通过探针，可进入独立服务验收'
                      : `动态壁纸不可用：${this.capability.dynamicWallpaperReason}`))
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }
            }
            .width('100%')
            .margin({ bottom: AppTheme.spacing.md })

            // 分层能力：编译 SDK / 设备 / 应用身份 / 本应用后端 / 本次操作，各通道分别判断
            Text(this.tr('分层能力（SDK · 设备 · 应用身份 · 后端 · 本次操作）'))
              .fontSize(AppTheme.fontSize.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().text)
              .width('100%')
              .margin({ bottom: AppTheme.spacing.sm })
            ForEach(this.capability.channels, (channel: WallpaperChannelCapability) => {
              this.channelCard(channel)
            }, (channel: WallpaperChannelCapability): string => `${channel.channel}_${channel.state}`)

            // 结论
            Text(this.tr(this.capability.summary))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.getPalette().score)
              .padding(AppTheme.spacing.md)
              .backgroundColor(hexToRgba(this.getPalette().score, 0.10))
              .borderRadius(AppTheme.radius.md)
              .width('100%')
              .margin({ bottom: AppTheme.spacing.md })
          }

          // 结果列表（直接展开在外层 Scroll 内，避免嵌套固定高度 List 抢占滚动）
          if (this.hasRun && this.probeResults.length > 0) {
            Text(this.tr('运行时探测结果'))
              .fontSize(AppTheme.fontSize.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().text)
              .width('100%')
              .margin({ bottom: AppTheme.spacing.sm })

            Column() {
              ForEach(this.probeResults, (result: WallpaperApplyResult, index: number) => {
                this.resultCard(result)
              }, (result: WallpaperApplyResult, index: number): string => {
                return `${result.operation}_${result.ok}_${result.errorCode}_${index}`;
              })
            }
            .width('100%')
          } else if (!this.hasRun) {
            Text(this.tr('运行探测后将显示设备返回的真实权限与错误码。'))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.getPalette().text3)
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: AppTheme.spacing.xl })
          }
        }
        .width('100%')
        // Scroll 的内容短于可视区时默认垂直居中；撑满可视区并顶部对齐，避免探测前大片空白在上方。
        .constraintSize({ minHeight: '100%' })
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Start)
        .padding({
          left: AppTheme.spacing.lg,
          right: AppTheme.spacing.lg,
          top: AppTheme.spacing.md,
          bottom: AppTheme.spacing.xl,
        })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  capRow(name: string, exists: boolean): void {
    Row() {
      Text(this.tr(name))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.getPalette().text2)
        .layoutWeight(1)
      Text(this.tr(exists ? '在类型声明中' : '不在类型声明中'))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(exists ? this.getPalette().success : this.getPalette().danger)
    }
    .width('100%')
    .margin({ bottom: AppTheme.spacing.xs })
  }

  @Builder
  channelCard(channel: WallpaperChannelCapability): void {
    Column() {
      GlassmorphicCard({ cardPadding: AppTheme.spacing.sm }) {
        Column() {
          Row() {
            Text(this.tr(channel.label))
              .fontSize(AppTheme.fontSize.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().text)
              .layoutWeight(1)
            Text(this.tr(this.channelStateLabel(channel.state)))
              .fontSize(AppTheme.fontSize.caption)
              .fontWeight(FontWeight.Bold)
              .fontColor(channel.state === 'verificationPending' ? this.getPalette().score : this.getPalette().danger)
          }
          .width('100%')
          this.layerRow('SDK', channel.sdkLayer)
          this.layerRow('设备', channel.deviceLayer)
          this.layerRow('身份', channel.identityLayer)
          this.layerRow('后端', channel.backendLayer)
          this.layerRow('操作', channel.operationLayer)
          Text(this.tr(channel.reason))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.getPalette().text3)
            .width('100%')
            .margin({ top: AppTheme.spacing.xs })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
    }
    .width('100%')
    .margin({ bottom: AppTheme.spacing.sm })
  }

  @Builder
  layerRow(layer: string, detail: string): void {
    Row() {
      Text(this.tr(layer))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.getPalette().text2)
        .width(40)
      Text(this.tr(detail))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.getPalette().text3)
        .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Top)
    .width('100%')
    .margin({ top: AppTheme.spacing.xs })
  }

  /** 通道状态文案：没有平台确认时最多显示“待实际设置验证”，不写成“支持”。 */
  private channelStateLabel(state: string): string {
    if (state === 'verificationPending') {
      return '待实际设置验证';
    }
    if (state === 'permissionRequired') {
      return '系统拒绝写入';
    }
    if (state === 'unavailableCapability') {
      return '不可用';
    }
    if (state === 'notImplemented') {
      return '未实现';
    }
    return '未知';
  }

  @Builder
  resultCard(result: WallpaperApplyResult): void {
    Column() {
      GlassmorphicCard({ cardPadding: AppTheme.spacing.sm }) {
        Row() {
          Column() {
            Text(this.tr(result.operation))
              .fontSize(AppTheme.fontSize.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().text)
            Text(this.tr(`code=${result.errorCode} | ${result.errorMessage}`))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(result.ok ? this.getPalette().success : this.getPalette().danger)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(this.tr(result.ok ? 'OK' : 'ERR'))
            .fontSize(AppTheme.fontSize.caption)
            .fontWeight(FontWeight.Bold)
            .fontColor(result.ok ? this.getPalette().success : this.getPalette().danger)
        }
        .width('100%')
      }
    }
    .width('100%')
    .margin({ bottom: AppTheme.spacing.sm })
  }

  private getPalette(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  private runMovingPhotoDiag(): void {
    if (!this.isActive || this.diagRunning) {
      return;
    }
    const sequence: number = this.diagSequence + 1;
    this.diagSequence = sequence;
    this.diagRunning = true;
    this.diagText = '正在导出…';
    runMovingPhotoDiagnostics(getContext(this) as common.UIAbilityContext).then((text: string): void => {
      if (!this.isActive || sequence !== this.diagSequence) {
        return;
      }
      this.diagText = text;
      this.diagRunning = false;
    }).catch((error: Error): void => {
      hilog.error(DOMAIN, TAG, 'runMovingPhotoDiagnostics failed');
      if (!this.isActive || sequence !== this.diagSequence) {
        return;
      }
      this.diagText = `失败：${error.message}`;
      this.diagRunning = false;
    });
  }

  private runProbe(): void {
    if (!this.isActive || this.appInBackground || this.isRunning) {
      return;
    }
    const sequence: number = this.probeSequence + 1;
    this.probeSequence = sequence;
    this.isRunning = true;
    this.hasRun = false;
    this.errorMessage = '';

    this.clearProbeTimer();
    this.probeTimer = setTimeout((): void => {
      this.probeTimer = -1;
      if (!this.isActive || sequence !== this.probeSequence) {
        return;
      }
      probeWallpaperApplyCapability().then((cap: WallpaperApplyCapability): void => {
        if (!this.isActive || sequence !== this.probeSequence) {
          return;
        }
        this.capability = cap;
        this.probeResults = cap.results;
        this.hasRun = true;
        this.isRunning = false;
      }).catch((_err: Error): void => {
        if (!this.isActive || sequence !== this.probeSequence) {
          return;
        }
        this.capability = null;
        this.probeResults = [];
        this.errorMessage = '系统能力探测未完成，请稍后重试';
        this.hasRun = true;
        this.isRunning = false;
      });
    }, 100);
  }

  private clearProbeTimer(): void {
    if (this.probeTimer !== -1) {
      clearTimeout(this.probeTimer);
      this.probeTimer = -1;
    }
  }
}
