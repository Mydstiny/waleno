/**
 * WallpaperGrid.ets — Workshop 壁纸响应式网格
 */
import { AppMotion } from '../common/Theme';
import { Palette, paletteFor } from '../common/Theme';
import { WpSpacing } from '../common/DesignTokens';
import { WallpaperItem } from '../model/WallpaperItem';
import { WallpaperCard } from './WallpaperCard';
import { translateAppText } from '../common/AppI18n';
import { LiquidMotion } from '../common/LiquidMotion';

@Component
export struct WallpaperGrid {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop items: WallpaperItem[] = [];
  @Prop visibleItemCount: number = 0;
  onCardClick?: (item: WallpaperItem) => void;
  onReachEnd?: () => void;
  /** 列表顶部留白：悬浮顶栏的高度，卡片向上滚动时从顶栏下方透过。 */
  @Prop topInset: number = 0;
  /** 外部传入的滚动控制器，供 HdsNavigation 标题栏绑定滚动联动效果。 */
  gridScroller: Scroller = new Scroller();
  /** 列表头部内容（跨满整行，随列表滚动），如数据来源提示。 */
  @BuilderParam headerBuilder: () => void = this.emptyHeader;
  // 悬浮底栏会覆盖列表末端，预留足够空间让最后一行完整滚到底栏上方。
  private readonly homeBottomImmersiveSpacerHeight: number = 220;

  @Builder
  emptyHeader(): void {
  }

  build() {
    Grid(this.gridScroller) {
      GridItem() {
        Column() {
          Column().width('100%').height(this.topInset)
          this.headerBuilder()
        }
        .width('100%')
      }
      .columnStart(0)
      .columnEnd(this.gridLastColumnIndex())

      ForEach(this.items, (item: WallpaperItem, index: number) => {
        GridItem() {
          WallpaperCard({
            item: item,
            onCardClick: (clickedItem: WallpaperItem) => {
              if (this.onCardClick) {
                this.onCardClick(clickedItem);
              }
            },
          })
        }
        .width('100%')
        .opacity(index < this.visibleItemCount ? 1 : 0)
        .translate({ y: index < this.visibleItemCount ? 0 : 28 })
        .scale({
          x: index < this.visibleItemCount ? 1.0 : 0.96,
          y: index < this.visibleItemCount ? 1.0 : 0.96,
        })
        .animation({
          duration: LiquidMotion.duration(AppMotion.gridEnter),
          curve: Curve.Friction,
          // 仅首屏前 10 张卡片错峰入场，分页新加载的卡片立即显现不附加 240ms 延迟。
          delay: index < 10 && !LiquidMotion.reduced() ? index * 24 : 0,
        })
      }, (item: WallpaperItem) => item.workshopId)

      if (this.items.length > 0) {
        GridItem() {
          Column()
            .width('100%')
            .height(this.homeBottomImmersiveSpacerHeight)
        }
        .columnStart(0)
        .columnEnd(this.gridLastColumnIndex())
      }
    }
    .columnsTemplate(this.gridColumns())
    .columnsGap(WpSpacing.md)
    .rowsGap(WpSpacing.md)
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .scrollBarColor(this.pal().text3)
    .onReachEnd(() => {
      if (this.onReachEnd) {
        this.onReachEnd();
      }
    })
  }

  /** GridItem 的结束列是从 0 开始的，必须与当前响应式列数同步。 */
  private gridLastColumnIndex(): number {
    const breakpoint: string = this.currentBreakpoint;
    if (breakpoint === 'xl') {
      return 4;
    }
    if (breakpoint === 'lg') {
      return 3;
    }
    if (breakpoint === 'md') {
      return 2;
    }
    return 1;
  }

  private gridColumns(): string {
    return new Array<string>(this.gridLastColumnIndex() + 1).fill('1fr').join(' ');
  }
}
