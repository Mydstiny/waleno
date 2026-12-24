/**
 * SkeletonLoader.ets — 与 WallpaperCard 同结构的发现页骨架屏。
 */
import { AppMotion, AppTheme, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { LiquidMotion } from '../common/LiquidMotion';

const SKELETON_RATIOS: number[] = [1.0, 16 / 9, 4 / 5];
/** Pad 加载态不使用每行同高的固定模板，按列堆叠不同画幅制造真实瀑布节奏。 */
const PAD_SKELETON_RATIOS: number[] = [1.34, 0.78, 1.72, 0.96, 1.48, 0.7, 1.12, 1.58];

@Component
export struct SkeletonCard {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop previewRatio: number = 1.0;
  @State dimmed: boolean = false;
  @State isActive: boolean = true;

  aboutToAppear(): void {
    this.isActive = true;
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.dimmed = false;
  }

  build() {
    Column() {
      Column()
        .width('100%')
        .aspectRatio(this.previewRatio)
        .backgroundColor(this.pal().surface)

      Column() {
        Row()
          .width('80%')
          .height(12)
          .borderRadius(AppTheme.radius.sm)
          .backgroundColor(this.pal().surface)
        Row()
          .width('50%')
          .height(10)
          .borderRadius(AppTheme.radius.sm)
          .backgroundColor(this.pal().surface)
          .margin({ top: AppTheme.spacing.xs })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(AppTheme.spacing.sm)
    }
    .width('100%')
    .borderRadius(AppTheme.radius.lg)
    .clip(true)
    .backgroundColor(this.pal().card)
    .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .opacity(this.dimmed ? 0.55 : 1)
    .animation(this.isActive
      ? { duration: AppMotion.skeleton, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate }
      : { duration: 0 })
    .onAppear(() => {
      if (this.isActive && !LiquidMotion.reduced()) {
        this.dimmed = true;
      }
    })
    .accessibilityText(this.tr('正在加载'))
  }
}

@Component
export struct SkeletonGrid {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop count: number = 6;
  @Prop columns: number = 2;

  build() {
    if (this.columns > 2) {
      Scroll() {
        Row({ space: AppTheme.spacing.sm }) {
          ForEach(this.generateColumns(), (column: number): void => {
            Column({ space: AppTheme.spacing.sm }) {
              ForEach(this.indicesForColumn(column), (index: number): void => {
                SkeletonCard({ previewRatio: this.padRatioForIndex(index) })
              }, (index: number): string => `pad_skeleton_${column}_${index}`)
            }
            .layoutWeight(1)
          }, (column: number): string => `pad_skeleton_column_${column}`)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ bottom: AppTheme.layout.bottomSafe + 140 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else {
      Grid() {
        ForEach(this.generateIndices(), (index: number) => {
          GridItem() {
            SkeletonCard({ previewRatio: this.ratioForIndex(index) })
          }
        }, (index: number) => index.toString())
      }
      .columnsTemplate(this.getColumnsTemplate())
      .columnsGap(AppTheme.spacing.sm)
      .rowsGap(AppTheme.spacing.sm)
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
    }
  }

  private generateIndices(): number[] {
    const indices: number[] = [];
    for (let i: number = 0; i < this.count; i++) {
      indices.push(i);
    }
    return indices;
  }

  private ratioForIndex(index: number): number {
    const row: number = Math.floor(index / Math.max(1, this.columns));
    return SKELETON_RATIOS[row % SKELETON_RATIOS.length];
  }

  private generateColumns(): number[] {
    const result: number[] = [];
    const columnCount: number = Math.max(3, this.columns);
    for (let column: number = 0; column < columnCount; column++) {
      result.push(column);
    }
    return result;
  }

  private indicesForColumn(column: number): number[] {
    const result: number[] = [];
    const columnCount: number = Math.max(3, this.columns);
    for (let index: number = column; index < this.count; index += columnCount) {
      result.push(index);
    }
    return result;
  }

  private padRatioForIndex(index: number): number {
    return PAD_SKELETON_RATIOS[(index * 3 + 1) % PAD_SKELETON_RATIOS.length];
  }

  private getColumnsTemplate(): string {
    if (this.columns >= 5) {
      return '1fr 1fr 1fr 1fr 1fr';
    }
    if (this.columns === 4) {
      return '1fr 1fr 1fr 1fr';
    }
    if (this.columns === 3) {
      return '1fr 1fr 1fr';
    }
    return '1fr 1fr';
  }
}
