/**
 * WpStateView.ets — 加载、空、错误、需登录等统一状态视图
 */
import { WpButtonKind, WpFont, WpRadius, WpSpacing, WpStateKind } from '../common/DesignTokens';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { WpButton } from './WpButton';
import { translateAppText } from '../common/AppI18n';

@Component
export struct WpStateView {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop kind: WpStateKind = WpStateKind.Empty;
  @Prop title: string = '';
  @Prop message: string = '';
  @Prop actionLabel: string = '';
  @Prop verticalOffset: number = 0;
  onAction?: () => void;

  build() {
    Column() {
      if (this.kind === WpStateKind.Loading) {
        LoadingProgress()
          .width(40)
          .height(40)
          .color(this.pal().primary)
          .margin({ bottom: WpSpacing.md })
      } else {
        Row() {
          Image(this.iconResource())
            .width(34)
            .height(34)
            .fillColor(this.kind === WpStateKind.Error ? this.pal().danger : this.pal().primary)
        }
        .width(68)
        .height(68)
        .borderRadius(WpRadius.xl)
        .backgroundColor(this.iconBackground())
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: WpSpacing.lg })
      }

      Text(this.tr(this.titleText()))
        .fontSize(WpFont.bodyLarge)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().text)
        .textAlign(TextAlign.Center)
        .margin({ bottom: WpSpacing.xs })

      if (this.messageText().length > 0) {
        Text(this.tr(this.messageText()))
          .fontSize(WpFont.body)
          .fontColor(this.pal().text3)
          .textAlign(TextAlign.Center)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('78%')
      }

      if (this.actionLabel.length > 0) {
        Row() {
          WpButton({
            label: this.actionLabel,
            kind: this.kind === WpStateKind.Error ? WpButtonKind.Secondary : WpButtonKind.Primary,
            buttonHeight: 44,
            onPress: () => {
              if (this.onAction) {
                this.onAction();
              }
            },
          })
        }
        .width(180)
        .margin({ top: WpSpacing.xl })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .translate({ y: this.verticalOffset })
  }

  private titleText(): string {
    if (this.title.length > 0) {
      return this.title;
    }
    if (this.kind === WpStateKind.Loading) {
      return '加载中';
    }
    if (this.kind === WpStateKind.Error) {
      return '加载失败';
    }
    if (this.kind === WpStateKind.LoginRequired) {
      return '需要登录 Steam';
    }
    return '暂无内容';
  }

  private messageText(): string {
    if (this.message.length > 0) {
      return this.message;
    }
    if (this.kind === WpStateKind.Loading) {
      return '正在获取最新内容';
    }
    if (this.kind === WpStateKind.Error) {
      return '请检查网络或稍后重试';
    }
    if (this.kind === WpStateKind.LoginRequired) {
      return '登录后查看订阅、收藏和个性化内容';
    }
    return '稍后再来看看，或尝试导入本地壁纸';
  }

  private iconResource(): Resource {
    if (this.kind === WpStateKind.Error) {
      return $r('app.media.icon_info');
    }
    if (this.kind === WpStateKind.LoginRequired) {
      return $r('app.media.tab_profile');
    }
    return $r('app.media.icon_image');
  }

  private iconBackground(): string {
    const pal: Palette = this.pal();
    if (this.kind === WpStateKind.Error) {
      return hexToRgba(pal.danger, 0.12);
    }
    return hexToRgba(pal.primary, 0.12);
  }
}
