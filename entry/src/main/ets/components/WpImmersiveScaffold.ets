/**
 * WpImmersiveScaffold.ets — 二级页面的 API26 沉浸光感背景。
 *
 * 页面内容保持在最上层，渐变层不拦截触摸；主题/光晕偏好变化时由
 * StorageProp 触发重绘，保证加载、空态和错误态也保持同一套材质语言。
 */
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { wpAccent } from '../common/DesignTokens';
import { translateAppText } from '../common/AppI18n';

@Component
export struct WpImmersiveScaffold {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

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

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.pal().bg)

      Column()
        .width('100%')
        .height(300)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [
            [hexToRgba(wpAccent(), 0.14), 0],
            [hexToRgba(this.pal().primary, 0.045), 0.42],
            [hexToRgba(this.pal().bg, 0), 1],
          ],
        })
        .hitTestBehavior(HitTestMode.None)

      Column() {
        if (this.contentBuilder) {
          this.contentBuilder();
        }
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
  }
}
