/**
 * GlassmorphicCard.ets — 通用玻璃拟态卡片
 *
 * 继承 RemoteDesktop 设计, 适配 Wallpaper Engine Indigo 品牌色。
 * 深色背景上 translucent card + blur, 浅色背景上白色卡片 + 细边框。
 */
import { AppTheme, Palette, paletteFor } from '../common/Theme';

@Component
export struct GlassmorphicCard {
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  cardRadius: number = AppTheme.radius.xl;
  cardPadding: number = AppTheme.spacing.md;
  @BuilderParam contentBuilder: () => void;

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  build() {
    Column() {
      if (this.contentBuilder) {
        this.contentBuilder();
      }
    }
    .width('100%')
    .padding(this.cardPadding)
    .borderRadius(this.cardRadius)
    .backgroundColor(this.getCardBg())
    .border({ width: 1, color: this.getCardBorder(), style: BorderStyle.Solid })
    .shadow({
      radius: 16,
      color: 'rgba(0,0,0,0.08)',
      offsetY: 4,
    })
  }

  private getCardBg(): string {
    try {
      return this.pal().card;
    } catch (_e) {
      return 'rgba(255,255,255,0.08)'; // dark mode fallback
    }
  }

  private getCardBorder(): string {
    try {
      return this.pal().cardBorder;
    } catch (_e) {
      return 'rgba(255,255,255,0.10)'; // dark mode fallback
    }
  }
}
