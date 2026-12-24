/**
 * ErrorSheet.ets — 错误说明面板
 */
import { WpButtonKind, WpFont, WpRadius, WpSpacing } from '../common/DesignTokens';
import { WpButton } from './WpButton';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

@Component
export struct ErrorSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop title: string = '操作失败';
  @Prop message: string = '';
  @Prop primaryLabel: string = '重试';
  @Prop secondaryLabel: string = '关闭';
  @Prop showPrimary: boolean = true;
  onPrimaryPress?: () => void;
  onSecondaryPress?: () => void;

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
          .width(26)
          .height(26)
          .fillColor(this.pal().danger)
      }
      .width(56)
      .height(56)
      .borderRadius(WpRadius.lg)
      .backgroundColor(hexToRgba(this.pal().danger, 0.12))
      .justifyContent(FlexAlign.Center)
      .margin({ bottom: WpSpacing.md })

      Text(this.tr(this.title))
        .fontSize(WpFont.bodyLarge)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .textAlign(TextAlign.Center)
        .width('100%')

      Text(this.tr(this.message))
        .fontSize(WpFont.body)
        .fontColor(this.pal().text2)
        .textAlign(TextAlign.Center)
        .maxLines(5)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: WpSpacing.sm, bottom: WpSpacing.lg })

      if (this.showPrimary) {
        WpButton({
          label: this.primaryLabel,
          kind: WpButtonKind.Primary,
          buttonHeight: 48,
          onPress: () => {
            if (this.onPrimaryPress) {
              this.onPrimaryPress();
            }
          },
        })
        .margin({ bottom: WpSpacing.sm })
      }

      WpButton({
        label: this.secondaryLabel,
        kind: WpButtonKind.Secondary,
        buttonHeight: 48,
        onPress: () => {
          if (this.onSecondaryPress) {
            this.onSecondaryPress();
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
