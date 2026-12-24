/**
 * FeaturedCarousel.ets — 发现页顶部的精选大图：当前热门前几名自动轮播，可左右滑动。
 *
 * Workshop 预览多为方图，宽屏上用同一张图放大模糊作背景，方图浮在右侧，标题在左；手机上直接铺满。
 */
import { AppMotion, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { LiquidMotion } from '../common/LiquidMotion';
import { WallpaperItem, WallpaperType } from '../model/WallpaperItem';

const STAY_MS: number = 5200;

@Component
export struct FeaturedCarousel {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('appInBackground') appInBackground: boolean = false;
  @Prop items: WallpaperItem[] = [];
  onOpen: (item: WallpaperItem) => void = (_item: WallpaperItem): void => {};
  @State private index: number = 0;
  @State private pressed: boolean = false;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private compact(): boolean { return this.currentBreakpoint === 'sm'; }
  private typeLabel(type: WallpaperType): string {
    return type === WallpaperType.VIDEO ? '视频' : type === WallpaperType.SCENE ? '场景' : type === WallpaperType.WEB ? 'Web' : type === WallpaperType.AUDIO ? '音频' : '';
  }

  @Builder
  private words(item: WallpaperItem) {
    Column({ space: 8 }) {
      Text(this.typeLabel(item.wallpaperType).length > 0 ? `${this.tr('正在流行')} · ${this.tr(this.typeLabel(item.wallpaperType))}` : this.tr('正在流行')).fontSize(12).fontWeight(FontWeight.Medium).fontColor('rgba(255,255,255,0.86)')
        .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(12).backgroundColor('rgba(255,255,255,0.2)').backdropBlur(16)
      // 作品标题是用户内容，不翻译。
      Text(item.title).fontSize(this.compact() ? 22 : 30).lineHeight(this.compact() ? 29 : 38).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
        .maxLines(this.compact() ? 2 : 3).textOverflow({ overflow: TextOverflow.Ellipsis }).textShadow({ radius: 10, color: 'rgba(0,0,0,0.45)' })
    }.alignItems(HorizontalAlign.Start)
  }

  @Builder
  private slide(item: WallpaperItem) {
    Stack({ alignContent: Alignment.BottomStart }) {
      Image(item.previewUrl).width('100%').height('100%').objectFit(ImageFit.Cover).interpolation(ImageInterpolation.High)
        .blur(this.compact() ? 0 : 36).scale(this.compact() ? { x: 1, y: 1 } : { x: 1.15, y: 1.15 }).accessibilityLevel('no')
      Column().width('100%').height('100%').linearGradient({ angle: this.compact() ? 180 : 90,
        colors: this.compact() ? [['rgba(0,0,0,0)', 0.35], ['rgba(0,0,0,0.78)', 1]] : [['rgba(0,0,0,0.62)', 0], ['rgba(0,0,0,0.12)', 1]] })
      if (this.compact()) {
        Column() { this.words(item) }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 20, right: 20, bottom: 32 })
      } else {
        Row({ space: 28 }) {
          Column() { this.words(item) }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Image(item.previewUrl).height('100%').aspectRatio(1).objectFit(ImageFit.Cover).borderRadius(20).interpolation(ImageInterpolation.High)
            .shadow({ radius: 28, color: 'rgba(0,0,0,0.45)', offsetY: 10 }).accessibilityLevel('no')
        }.width('100%').height('100%').padding({ left: 36, right: 24, top: 24, bottom: 24 })
      }
    }
    .width('100%').height('100%').borderRadius(26).clip(true).backgroundColor(this.pal().surface)
    .accessibilityGroup(true).accessibilityText(`${this.tr('正在流行')}，${item.title}`)
    .onClick((): void => { this.onOpen(item); })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Swiper() {
        ForEach(this.items, (item: WallpaperItem) => { this.slide(item) }, (item: WallpaperItem): string => item.workshopId)
      }
      .width('100%').height('100%').index(this.index).loop(true).indicator(false).itemSpace(12)
      .autoPlay(!this.appInBackground && !this.pressed && !LiquidMotion.reduced()).interval(STAY_MS)
      .duration(LiquidMotion.duration(620)).curve(Curve.FastOutSlowIn)
      .onChange((index: number): void => { this.index = index; })
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) { this.pressed = true; }
        if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.pressed = false; }
      })
      Row({ space: 6 }) {
        ForEach(this.items, (item: WallpaperItem, index: number) => {
          Column().height(5).borderRadius(3).width(index === this.index ? 20 : 5)
            .backgroundColor(index === this.index ? '#FFFFFF' : 'rgba(255,255,255,0.5)')
            .animation({ duration: LiquidMotion.duration(AppMotion.gridEnter), curve: Curve.FastOutSlowIn })
        }, (item: WallpaperItem): string => `dot_${item.workshopId}`)
      }.margin({ bottom: 14 }).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
    }
    .width('100%').height(this.compact() ? 280 : 260)
  }
}
