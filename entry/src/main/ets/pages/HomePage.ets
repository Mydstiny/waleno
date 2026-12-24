/**
 * HomePage.ets — Wallpaper Engine 首页。
 *
 * 首页负责产品入口和能力说明，Workshop 结果由“发现”页加载。
 * 它是历史可复用能力介绍组件，不注册为当前主壳底栏；当前底栏由
 * Index 统一提供“发现”“下载”“设置”三项。
 */
import { AppTheme, currentPalette, getAccentColor, hexToRgba } from '../common/Theme';
import { wpColor } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';

@Component
export struct HomePage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  onDiscover?: () => void;
  onProfile?: () => void;
  onDownloads?: () => void;

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Scroll() {
        Column() {
          this.hero();
          this.quickActions();
          this.capabilityCard();
          this.footerHint();
        }
        .width('100%')
        .padding({
          left: AppTheme.spacing.md,
          right: AppTheme.spacing.md,
          top: this.topRectHeight + AppTheme.spacing.lg,
          // HdsTabs overlaps the page with a translucent floating bar. Keep
          // the final explanation scrollable above that bar when reached.
          bottom: (AppTheme.layout.bottomSafe + this.bottomRectHeight) + AppTheme.spacing.xxl,
        })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)

      // Establish a quiet, theme-aware visual layer below the page content;
      // it prevents the floating navigation material from competing with the
      // capability note and privacy hint as they approach the viewport edge.
      Column()
        .width('100%')
        .height(AppTheme.layout.bottomSafe + AppTheme.spacing.xl)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [
            [hexToRgba(wpColor().bg, 0), 0],
            [hexToRgba(wpColor().bg, 0.78), 0.62],
            [wpColor().bg, 1],
          ],
        })
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(wpColor().bg)
  }

  @Builder
  hero(): void {
    Stack() {
      Column()
        .width('100%')
        .height(220)
        .borderRadius(28)
        .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [
            [hexToRgba(getAccentColor(), 0.92), 0],
            [hexToRgba(getAccentColor(), 0.48), 0.58],
            [hexToRgba(getAccentColor(), 0.66), 1],
          ],
        })

      Column() {
        Row() {
          Image($r('app.media.wallpaper_logo'))
            .width(52)
            .height(52)
            .borderRadius(16)
            .objectFit(ImageFit.Contain)
          Column() {
            Text(this.tr('Waleno'))
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(currentPalette().onPrimary)
            Text(this.tr('HarmonyOS Companion'))
              .fontSize(13)
              .fontColor(hexToRgba(currentPalette().onPrimary, 0.72))
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 12 })
        }
        .width('100%')

        Text(this.tr('把喜欢的 Workshop 壁纸带到鸿蒙设备'))
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(currentPalette().onPrimary)
          .margin({ top: 26 })
          .width('100%')

        Text(this.tr('浏览、收藏、下载、预览，并在系统能力允许时应用为壁纸'))
          .fontSize(12)
          .fontColor(hexToRgba(currentPalette().onPrimary, 0.70))
          .margin({ top: 7 })
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .height(220)
      .padding({ left: 24, right: 24, top: 28, bottom: 20 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height(220)
    .borderRadius(28)
    .clip(true)
    .shadow({ radius: 20, color: hexToRgba(getAccentColor(), 0.22), offsetY: 8 })
  }

  @Builder
  quickActions(): void {
    Column() {
      Row() {
        Text(this.tr('快速入口'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(wpColor().text)
        Blank()
        Row() {
          Text(this.tr('开始探索'))
            .fontSize(12)
            .fontColor(getAccentColor())
        }
        .height(44)
        .padding({ left: 8, right: 8 })
        .justifyContent(FlexAlign.Center)
        .accessibilityText(this.tr('开始探索'))
        .onClick(() => this.openDiscover())
      }
      .width('100%')
      .margin({ bottom: 12 })

      this.actionRow(
        $r('sys.symbol.magnifyingglass'),
        '发现 Workshop',
        '按类型、标签和关键词浏览公开壁纸',
        () => this.openDiscover(),
      )
      this.actionRow(
        $r('sys.symbol.person_fill'),
        '同步我的资源',
        '登录 Steam 后读取订阅、收藏和购买记录',
        () => this.openProfile(),
      )
      this.actionRow(
        $r('sys.symbol.arrow_down_to_line'),
        '管理本地壁纸',
        '导入图片、GIF、WebP、视频或 HTML，并在本地预览与清理',
        () => this.openDownloads(),
      )
    }
    .width('100%')
    .margin({ top: 16 })
  }

  @Builder
  actionRow(icon: Resource, title: string, desc: string, onPress: () => void): void {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(44)
          .height(44)
          .borderRadius(14)
          .backgroundColor(hexToRgba(getAccentColor(), 0.12))
        SymbolGlyph(icon)
          .fontSize(21)
          .fontColor([getAccentColor()])
      }
      .width(44)
      .height(44)

      Column() {
        Text(this.tr(title))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(wpColor().text)
        Text(this.tr(desc))
          .fontSize(11)
          .fontColor(wpColor().text3)
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(17)
        .fontColor([wpColor().text3])
    }
    .width('100%')
    .padding({ left: 16, right: 14, top: 9, bottom: 9 })
    .margin({ bottom: 8 })
    .borderRadius(18)
    .backgroundColor(wpColor().card)
    .border({ width: 0.5, color: wpColor().cardBorder, style: BorderStyle.Solid })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`${title}，${desc}`))
    .onClick(onPress)
  }

  @Builder
  capabilityCard(): void {
    Column() {
      Row() {
        SymbolGlyph($r('sys.symbol.info_circle_fill'))
          .fontSize(19)
          .fontColor([getAccentColor()])
        Text(this.tr('使用提示'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(wpColor().text)
          .margin({ left: 8 })
      }
      .width('100%')

      Text(this.tr('图片壁纸可按当前构图保存到图库，再由你确认设为桌面或锁屏。Web、视频和 Scene 内容按设备能力提供预览、导入和转换入口。'))
        .fontSize(12)
        .fontColor(wpColor().text3)
        .lineHeight(20)
        .margin({ top: 10 })
        .width('100%')
    }
    .width('100%')
    .padding(18)
    .margin({ top: 10 })
    .borderRadius(20)
    .backgroundColor(wpColor().surface)
    .border({ width: 0.5, color: wpColor().cardBorder, style: BorderStyle.Solid })
  }

  @Builder
  footerHint(): void {
    Text(this.tr('内容来自 Steam Workshop，应用不保存 Steam Cookie 或 Token'))
      .fontSize(11)
      .fontColor(wpColor().text3)
      .textAlign(TextAlign.Center)
      .width('100%')
      .margin({ top: 18 })
  }

  private openDiscover(): void {
    if (this.onDiscover) {
      this.onDiscover();
    }
  }

  private openProfile(): void {
    if (this.onProfile) {
      this.onProfile();
    }
  }

  private openDownloads(): void {
    if (this.onDownloads) {
      this.onDownloads();
    }
  }
}
