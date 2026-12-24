/**
 * 设置页搜索胶囊（参照 RemoteDesktop 全新视觉）。放在 HDS 标题栏的底部构建器里，与「设置」标题一起悬浮，
 * 列表从下方滚过。查询词经 AppStorage('settingsSearchQuery') 与设置页共享，不依赖标题栏重建构建器刷新。
 */
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

@Component
export struct SettingsSearchField {
  @StorageLink('settingsSearchQuery') query: string = '';
  @StorageProp('currentTheme') theme: string = 'light';
  @StorageProp('accentColor') accent: string = '#007DFF';
  @StorageLink('appLanguage') appLanguage: string = 'zh';

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.theme, this.accent); }

  /** 玻璃高光：白色光泽自上而下淡出。 */
  private glassSheen(): LinearGradientOptions {
    const dark: boolean = this.theme === 'dark';
    return {
      angle: 180,
      colors: dark ? [['#24FFFFFF', 0], ['#08FFFFFF', 0.55], ['#00FFFFFF', 1]] :
        [['#B3FFFFFF', 0], ['#40FFFFFF', 0.55], ['#14FFFFFF', 1]],
    };
  }

  build() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(18)
        .fontColor([this.pal().text2])
      TextInput({ placeholder: this.tr('搜索设置'), text: this.query })
        .layoutWeight(1)
        .height(40)
        .fontSize(15)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(Color.Transparent)
        .enterKeyType(EnterKeyType.Search)
        .accessibilityText(this.tr('搜索设置'))
        .onChange((value: string): void => { this.query = value; })
      if (this.query.length > 0) {
        SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
          .fontSize(18)
          .fontColor([this.pal().text3])
          .width(40)
          .height(40)
          .accessibilityText(this.tr('清除搜索'))
          .onClick((): void => { this.query = ''; })
      }
    }
    .width('100%')
    .height(44)
    .padding({ left: 14, right: 4 })
    .borderRadius(22)
    .backgroundColor(this.pal().card)
    .linearGradient(this.glassSheen())
    .shadow({ radius: 16, color: this.theme === 'dark' ? '#40000000' : '#1A000000', offsetY: 4 })
  }
}
