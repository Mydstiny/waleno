/**
 * WpPage.ets — 页面基础容器
 *
 * 统一背景、横向边距和底部悬浮 Tab 避让。
 */
import { WpLayout, WpSpacing } from '../common/DesignTokens';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

@Component
export struct WpPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @Prop padded: boolean = true;
  @Prop reserveBottom: boolean = true;
  /** 为 false 时内容延伸到状态栏下方，由页面自己的悬浮顶栏负责避让（如发现页毛玻璃顶栏）。 */
  @Prop reserveTop: boolean = true;
  /**
   * 统一页面壳订阅外观偏好，确保二级页在颜色/深浅模式/光晕切换后重新构建。
   * 页面内容仍由调用方持有，只有主题依赖发生变化时才递增刷新栅栏。
   */
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @State themeRefreshVersion: number = 0;
  @BuilderParam contentBuilder: () => void;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  private horizontalPadding(): number {
    if (this.currentBreakpoint === 'xl') { return 32; }
    if (this.currentBreakpoint === 'lg') { return 28; }
    return WpSpacing.md;
  }

  build() {
    Column() {
      if (this.contentBuilder) {
        this.contentBuilder();
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      left: this.padded ? this.horizontalPadding() : 0,
      right: this.padded ? this.horizontalPadding() : 0,
      top: this.reserveTop ? this.topRectHeight : 0,
      bottom: this.reserveBottom ? WpLayout.bottomSafe + this.bottomRectHeight : 0,
    })
    .backgroundColor(this.pal().bg)
  }
}
