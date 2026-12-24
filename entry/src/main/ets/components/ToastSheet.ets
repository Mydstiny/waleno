/**
 * ToastSheet.ets — 轻量结果提示面板
 *
 * 用于替代页面里分散的 promptAction.showToast。
 */
import { WpButtonKind, WpFont, WpRadius, WpSpacing } from '../common/DesignTokens';
import { WpButton } from './WpButton';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

@Component
export struct ToastSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop title: string = '提示';
  @Prop message: string = '';
  @Prop actionLabel: string = '知道了';
  onClosePress?: () => void;

  build() {
    Column() {
      Row()
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(this.pal().divider)
        .margin({ top: WpSpacing.sm, bottom: WpSpacing.lg })

      Row() {
        Image($r('app.media.icon_info'))
          .width(24)
          .height(24)
          .fillColor(this.pal().primary)
      }
      .width(52)
      .height(52)
      .borderRadius(WpRadius.lg)
      .backgroundColor(hexToRgba(this.pal().primary, 0.12))
      .justifyContent(FlexAlign.Center)
      .margin({ bottom: WpSpacing.md })

      Text(this.tr(this.title))
        .fontSize(WpFont.bodyLarge)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .textAlign(TextAlign.Center)
        .width('100%')

      if (this.message.length > 0) {
        Text(this.tr(this.message))
          .fontSize(WpFont.body)
          .fontColor(this.pal().text2)
          .textAlign(TextAlign.Center)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: WpSpacing.sm, bottom: WpSpacing.lg })
      } else {
        Row().height(WpSpacing.lg)
      }

      WpButton({
        label: this.actionLabel,
        kind: WpButtonKind.Primary,
        buttonHeight: 48,
        onPress: () => {
          if (this.onClosePress) {
            this.onClosePress();
          }
        },
      })
    }
    .width('100%')
    .padding({ left: WpSpacing.lg, right: WpSpacing.lg, bottom: WpSpacing.xl })
    .backgroundColor(this.pal().floatBg)
    .borderRadius({ topLeft: WpRadius.xxl, topRight: WpRadius.xxl })
  }
}
