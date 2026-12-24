/**
 * WpTopBar.ets — 通用顶部导航栏
 *
 * 统一二级页标题、返回和右侧操作。
 */
import { MistStage } from '../common/MistTransition';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { WpFont, WpLayout, WpSpacing, wpColor } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';

@Component
export struct WpTopBar {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop title: string = '';
  @Prop showBack: boolean = false;
  @Prop backLabel: string = '';
  onBack?: () => void;
  @BuilderParam rightAction: () => void;

  build() {
    Row() {
      if (this.showBack) {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(24)
            .fontColor([this.pal().text])
          if (this.backLabel !== '') {
            Text(this.tr(this.backLabel))
              .fontSize(WpFont.body)
              .fontColor(this.pal().text)
              .margin({ left: WpSpacing.xs })
          }
        }
        .constraintSize({ minWidth: 68 })
        .height(44)
        .padding({ right: WpSpacing.sm })
        .accessibilityText(this.tr(this.backLabel.length > 0 ? this.backLabel : '返回'))
        .onClick(() => {
          if (this.onBack) {
            this.onBack();
            return;
          }
          MistStage.back();
        })
      } else {
        Row().width(68)
      }

      Text(this.tr(this.title))
        .fontSize(WpFont.subtitle)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.rightAction) {
        Row() {
          this.rightAction();
        }
        .constraintSize({ minWidth: 68 })
        .justifyContent(FlexAlign.End)
      } else {
        Row().width(68)
      }
    }
    .width('100%')
    .height(WpLayout.navHeight + this.topRectHeight)
    .padding({ left: WpSpacing.md, right: WpSpacing.md, top: this.topRectHeight })
    // 系统 BACKGROUND_THIN 材质在浅色模式下自带灰色调，标题栏会显得发灰；
    // 改为 86% 页面底色 + 无色调背景模糊，保留滚动时的毛玻璃效果。
    .backgroundColor(hexToRgba(wpColor().bg, 0.86))
    .backdropBlur(24)
    .border({
      width: { bottom: 0.5 },
      color: this.pal().divider,
      style: BorderStyle.Solid,
    })
  }
}
