/**
 * CaptureFrameButton.ets — Web / Scene 预览上的“截取画面”悬浮按钮。
 *
 * 宿主提供 capture()：返回当前画面的 PixelMap（WebviewController.webPageSnapshot 或 componentSnapshot），
 * 本组件把它编码为临时 JPEG（FrameCaptureService），再打开构图页（图片模式）设为系统静态壁纸。
 *
 * ArkTS strict mode: 禁止 any
 */
import { MistStage } from '../common/MistTransition';
import { image } from '@kit.ImageKit';
import { translateAppText } from '../common/AppI18n';
import { liquidPressLight, liquidPressMotion, liquidPressOpacity, liquidPressScale } from './liquid/LiquidPress';
import { newFramePath, removeTemporaryFrame, savePixelMapJpeg } from '../services/FrameCaptureService';

@Component
export struct CaptureFrameButton {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @Prop fileName: string = '';
  @Prop resourceSource: string = '';
  @Prop limitedNotice: string = '';
  @Prop tint: string = '#007DFF';
  @Prop buttonEnabled: boolean = true;
  capture: () => Promise<image.PixelMap | null> = (): Promise<image.PixelMap | null> => Promise.resolve(null);
  onFailed: (message: string) => void = (_message: string): void => {};
  @State private busy: boolean = false;
  @State private pressed: boolean = false;

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private async run(): Promise<void> {
    if (this.busy || !this.buttonEnabled) {
      return;
    }
    this.busy = true;
    let frame: image.PixelMap | null = null;
    let outPath: string = '';
    let pushed: boolean = false;
    try {
      frame = await this.capture();
      if (frame === null) {
        this.onFailed('当前画面截取失败，请稍后重试');
        return;
      }
      outPath = newFramePath();
      if (!(await savePixelMapJpeg(frame, outPath))) {
        removeTemporaryFrame(outPath);
        this.onFailed('当前画面保存失败，请稍后重试');
        return;
      }
      const name: string = this.fileName.trim().replace(/\.(html|htm|json|mpkg)$/i, '');
      await MistStage.push({
        url: 'pages/LocalWallpaperPreviewPage',
        params: {
          filePath: outPath,
          fileName: `${name.length > 0 ? name : this.tr('壁纸')} · ${this.tr('截取的画面')}`,
          wallpaperType: 'image',
          resourceSource: this.resourceSource,
          temporaryFrame: true,
          limitedNotice: this.limitedNotice,
        },
      });
      pushed = true;
    } catch (_error) {
      if (outPath.length > 0 && !pushed) {
        removeTemporaryFrame(outPath);
      }
      this.onFailed('无法打开构图页，请重试');
    } finally {
      if (frame !== null) {
        frame.release().catch((): void => {});
      }
      this.busy = false;
    }
  }

  build() {
    Row({ space: 6 }) {
      if (this.busy) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color('#FFFFFF')
      } else {
        SymbolGlyph($r('sys.symbol.picture_fill'))
          .fontSize(16)
          .fontColor(['#FFFFFF'])
      }
      Text(this.tr(this.busy ? '正在截取…' : '截取画面设为壁纸'))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
    }
    .scale(liquidPressScale(this.pressed))
    .brightness(liquidPressLight(this.pressed))
    .animation(liquidPressMotion())
    .height(46)
    .padding({ left: 18, right: 20 })
    .borderRadius(23)
    .backgroundColor(this.tint)
    .shadow({ radius: 16, color: 'rgba(0,0,0,0.3)', offsetY: 6 })
    .opacity(this.buttonEnabled ? liquidPressOpacity(this.pressed) : 0.5)
    .accessibilityText(this.tr('截取当前画面设为壁纸'))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.buttonEnabled && !this.busy) { this.pressed = true; }
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.pressed = false; }
    })
    .onClick(() => {
      this.run();
    })
  }
}
