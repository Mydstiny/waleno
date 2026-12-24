/**
 * WpImmersiveSubPage.ets — 二级页面的沉浸光感外壳。
 *
 * 与发现/下载/设置一级页同一套顶栏：HDS 标题栏固定、材质铺进状态栏、
 * 滚动时系统沉浸渐变模糊；左侧圆形返回 + 标题/副标题。
 * 页面内容由 contentBuilder 提供，必须是绑定 scroller 的可滚动容器，并在顶部
 * 留出 immersiveHeaderInset(topRectHeight) 的空白，让内容从标题栏下方开始。
 */
import { MistStage } from '../common/MistTransition';
import { HdsNavigation, HdsNavigationTitleMode, hdsMaterial, ScrollEffectType } from '@kit.UIDesignKit';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

/** HDS MINI 标题栏行高，与一级页一致。 */
export const IMMERSIVE_TITLE_HEIGHT: number = 56;
const IMMERSIVE_HEADER_GAP: number = 8;

/** 标题栏展开态总高度（含状态栏）：内容顶部留白。 */
export function immersiveHeaderInset(topRectHeight: number): number {
  return topRectHeight + IMMERSIVE_TITLE_HEIGHT + IMMERSIVE_HEADER_GAP;
}

@Component
export struct WpImmersiveSubPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  scroller: Scroller = new Scroller();
  onBack?: () => void;
  @BuilderParam contentBuilder: () => void;

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  private statusBarContentColor(): string {
    return this.currentTheme === 'dark' ? '#E6E6E6' : '#1C1C1C';
  }

  @LocalBuilder
  headerRow(): void {
    Row({ space: 12 }) {
      Button() {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(22)
          .fontColor([this.pal().text])
      }
      .type(ButtonType.Circle)
      .width(40)
      .height(40)
      .backgroundColor(this.pal().surfaceSolid)
      .accessibilityText(this.tr('返回'))
      .onClick((): void => {
        if (this.onBack) {
          this.onBack();
          return;
        }
        MistStage.back();
      })

      Column({ space: 2 }) {
        Text(this.tr(this.title))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor(this.pal().text3)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .height(IMMERSIVE_TITLE_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 16, right: 16 })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 顶部主题色氛围光，与一级页一致，不拦截触摸。
      Column()
        .width('100%')
        .height(300)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [
            [hexToRgba(this.pal().primary, 0.14), 0],
            [hexToRgba(this.pal().primary, 0.045), 0.42],
            [hexToRgba(this.pal().bg, 0), 1],
          ],
        })
        .hitTestBehavior(HitTestMode.None)

      HdsNavigation() {
        if (this.contentBuilder) {
          this.contentBuilder()
        }
      }
      .titleBar({
        style: {
          scrollEffectOpts: {
            enableScrollEffect: true,
            scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
          },
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.IMMERSIVE,
            materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
          },
        },
        content: {
          title: { mainTitle: '', mainTitleAccessibilityText: this.tr(this.title) },
          stackBuilder: this.headerRow,
        },
        // 标题栏材质铺进状态栏，标题行自行避让状态栏。
        avoidLayoutSafeArea: true,
      })
      .titleMode(HdsNavigationTitleMode.MINI)
      .hideBackButton(true)
      .mode(NavigationMode.Stack)
      .bindToScrollable([this.scroller])
      .systemBarStyle({ statusBarContentColor: this.statusBarContentColor() },
        { statusBarContentColor: this.statusBarContentColor() })
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
