/**
 * DownloadTestPage.ets — 媒体保存探针页面 (v2)
 *
 * T-004A: 验证 下载 → 保存到系统相册 的完整链路。
 * 应用 GlassmorphicCard + Indigo 品牌色 + 深色主题 + Lucide 图标。
 */
import { MistStage } from '../common/MistTransition';
import { saveImageToAlbum, downloadAndSaveToAlbum, MediaSaveResult } from '../services/MediaSaveService';
import { GlassmorphicCard } from '../components/GlassmorphicCard';
import { WpTopBar } from '../components/WpTopBar';
import { AppTheme, hexToRgba, Palette, paletteFor } from '../common/Theme';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0001;
const TAG = 'DownloadTestPage';

// 完整的 1x1 蓝色 PNG（含有效 IHDR + IDAT + IEND 及 CRC）
const TEST_PNG_BASE64: string =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgqP0PAAH9AX1iHOKSAAAAAElFTkSuQmCC';

@Entry
@Component
struct DownloadTestPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @State saveResult: string = '';
  @State isSaving: boolean = false;
  @State downloadUrl: string = 'http://10.0.2.2:8000/api/v1/storage/test.jpg';
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @State themeRefreshVersion: number = 0;
  private ctx: common.Context = getContext(this) as common.Context;
  private isActive: boolean = false;
  private saveSequence: number = 0;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  aboutToAppear(): void {
    // 诊断页跟随应用当前主题，不改变全局外观偏好。
    this.isActive = true;
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.saveSequence += 1;
  }

  build() {
    Column() {
      WpTopBar({
        title: '媒体保存探针',
        showBack: true,
        backLabel: '返回',
        onBack: () => MistStage.back(),
      })

      Scroll() {
        Column() {
          Text(this.tr('T-004A: 下载 → 相册 → 用户手动设壁纸'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.getPalette().text3)
            .width('100%')
            .margin({ bottom: AppTheme.spacing.lg })

          // 卡片 1: 内嵌测试图片
          Column() {
            GlassmorphicCard({ cardPadding: AppTheme.spacing.md }) {
              Column() {
                Row() {
                  Image($r('app.media.icon_image'))
                    .width(24)
                    .height(24)
                    .fillColor(this.getPalette().primary)
                  Text(this.tr('保存测试图片到相册'))
                    .fontSize(AppTheme.fontSize.bodyLarge)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.getPalette().text)
                    .margin({ left: AppTheme.spacing.sm })
                }
                .width('100%')
                .margin({ bottom: AppTheme.spacing.sm })

                Text(this.tr('内嵌 base64 PNG, 不需要网络'))
                  .fontSize(AppTheme.fontSize.caption)
                  .fontColor(this.getPalette().text3)
                  .width('100%')
                  .margin({ bottom: AppTheme.spacing.md })

                Button(this.tr(this.isSaving ? '保存中...' : '保存到相册'))
                  .fontSize(AppTheme.fontSize.body)
                  .type(ButtonType.Capsule)
                  .backgroundColor(this.getPalette().primary)
                  .fontColor(this.getPalette().onPrimary)
                  .enabled(!this.isSaving)
                  .height(AppTheme.btnMd)
                  .onClick((): void => { this.testEmbeddedImageSave(); })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: AppTheme.spacing.md })

          // 卡片 2: URL 下载
          Column() {
            GlassmorphicCard({ cardPadding: AppTheme.spacing.md }) {
              Column() {
                Row() {
                  Image($r('app.media.icon_download'))
                    .width(24)
                    .height(24)
                    .fillColor(this.getPalette().primary)
                  Text(this.tr('从 URL 下载并保存'))
                    .fontSize(AppTheme.fontSize.bodyLarge)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.getPalette().text)
                    .margin({ left: AppTheme.spacing.sm })
                }
                .width('100%')
                .margin({ bottom: AppTheme.spacing.sm })

                TextInput({ text: this.downloadUrl })
                  .fontSize(AppTheme.fontSize.caption)
                  .fontColor(this.getPalette().text)
                  .backgroundColor(this.getPalette().searchBg)
                  .borderRadius(AppTheme.radius.sm)
                  .onChange((value: string): void => { this.downloadUrl = value; })
                  .margin({ bottom: AppTheme.spacing.md })
                  .width('100%')

                Button(this.tr(this.isSaving ? '保存中...' : '下载并保存'))
                  .fontSize(AppTheme.fontSize.body)
                  .type(ButtonType.Capsule)
                  .backgroundColor(this.getPalette().primary)
                  .fontColor(this.getPalette().onPrimary)
                  .enabled(!this.isSaving)
                  .height(AppTheme.btnMd)
                  .onClick((): void => { this.testDownloadAndSave(); })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: AppTheme.spacing.md })

          // 结果
          if (this.saveResult !== '') {
            Text(this.tr(this.saveResult))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.saveResult.startsWith('成功')
                ? this.getPalette().success
                : this.getPalette().danger)
              .padding(AppTheme.spacing.md)
              .backgroundColor(this.saveResult.startsWith('成功')
                ? hexToRgba(this.getPalette().success, 0.10)
                : hexToRgba(this.getPalette().danger, 0.10))
              .borderRadius(AppTheme.radius.md)
              .width('100%')
              .margin({ bottom: AppTheme.spacing.md })
          }

          // 底部说明
          Text(this.tr('保存成功后: 系统设置 → 壁纸和风格 → 从相册选择'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.getPalette().text3)
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: AppTheme.spacing.sm })
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .justifyContent(FlexAlign.Start)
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
    .backgroundColor(this.getPalette().bg)
  }

  private getPalette(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  private testEmbeddedImageSave(): void {
    if (!this.isActive || this.isSaving) {
      return;
    }
    const sequence: number = this.saveSequence + 1;
    this.saveSequence = sequence;
    this.isSaving = true;
    this.saveResult = '';
    try {
      const base64Helper: util.Base64Helper = new util.Base64Helper();
      const decoded: Uint8Array = base64Helper.decodeSync(TEST_PNG_BASE64);
      const imageData: ArrayBuffer = decoded.buffer.slice(decoded.byteOffset, decoded.byteOffset + decoded.byteLength);
      saveImageToAlbum(this.ctx, imageData, 'wallpaper_test', 'png')
        .then((result: MediaSaveResult): void => {
          if (!this.isActive || sequence !== this.saveSequence) {
            return;
          }
          this.isSaving = false;
          this.saveResult = result.ok
            ? `成功! ${result.fileName}`
            : `失败: code=${result.errorCode} ${result.errorMessage}`;
        })
        .catch((error: Error): void => {
          if (!this.isActive || sequence !== this.saveSequence) {
            return;
          }
          this.isSaving = false;
          this.saveResult = `异常: ${error.message}`;
        });
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'testEmbeddedImageSave decode failed');
      if (!this.isActive || sequence !== this.saveSequence) {
        return;
      }
      this.isSaving = false;
      this.saveResult = `异常: ${err instanceof Error ? err.message : '测试图片解码失败'}`;
    }
  }

  private testDownloadAndSave(): void {
    if (!this.isActive || this.isSaving) {
      return;
    }
    const url: string = this.downloadUrl.trim();
    if (!url) {
      this.saveResult = '请输入下载 URL';
      return;
    }
    const sequence: number = this.saveSequence + 1;
    this.saveSequence = sequence;
    this.isSaving = true;
    this.saveResult = '';
    downloadAndSaveToAlbum(this.ctx, url, 'wallpaper_download')
      .then((result: MediaSaveResult): void => {
        if (!this.isActive || sequence !== this.saveSequence) {
          return;
        }
        this.isSaving = false;
        this.saveResult = result.ok
          ? `成功! ${result.fileName}`
          : `失败: code=${result.errorCode} ${result.errorMessage}`;
      })
      .catch((error: Error): void => {
        if (!this.isActive || sequence !== this.saveSequence) {
          return;
        }
        this.isSaving = false;
        this.saveResult = `异常: ${error.message}`;
      });
  }
}
