/**
 * WpIconButton.ets — 统一图标按钮
 */
import { WpButtonKind, WpRadius } from '../common/DesignTokens';
import { Palette, paletteFor, pickOnColor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { liquidPressLight, liquidPressMotion, liquidPressOpacity, liquidPressScale, liquidPressShadow, liquidRimColor } from './liquid/LiquidPress';

@Component
export struct WpIconButton {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop symbol: Resource = $r('sys.symbol.chevron_right');
  @Prop kind: WpButtonKind = WpButtonKind.Secondary;
  @Prop boxSize: number = 44;
  @Prop iconSize: number = 22;
  @Prop @Watch('onEnabledChange') isEnabled: boolean = true;
  @Prop accessibilityLabel: string = '图标按钮';
  @State private pressed: boolean = false;
  onPress?: () => void;

  /** 按住期间被禁用时收不到抬起事件，这里主动复位。 */
  private onEnabledChange(): void {
    if (!this.isEnabled) { this.pressed = false; }
  }

  build() {
    Row() {
      SymbolGlyph(this.symbol)
        .fontSize(this.iconSize)
        .fontColor([this.iconColor()])
    }
    // 按压反馈放在最前，只有它参与弹簧动画。
    .scale(liquidPressScale(this.pressed, true))
    .brightness(liquidPressLight(this.pressed))
    .shadow(liquidPressShadow(this.pressed && this.kind !== WpButtonKind.Ghost, this.currentTheme === 'dark'))
    .animation(liquidPressMotion())
    .width(this.boxSize)
    .height(this.boxSize)
    .borderRadius(WpRadius.md)
    .backgroundColor(this.iconBgColor())
    .border({ width: this.iconBorderWidth(), color: this.iconBorderColor(), style: BorderStyle.Solid })
    .justifyContent(FlexAlign.Center)
    .enabled(this.isEnabled)
    .opacity(this.isEnabled ? liquidPressOpacity(this.pressed) : 0.45)
    .accessibilityText(this.tr(this.accessibilityLabel))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.isEnabled) { this.pressed = true; }
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.pressed = false; }
    })
    .onClick(() => {
      if (this.isEnabled && this.onPress) {
        this.onPress();
      }
    })
  }

  private iconBgColor(): string {
    const pal: Palette = this.pal();
    if (this.kind === WpButtonKind.Primary) {
      return pal.primary;
    }
    if (this.kind === WpButtonKind.Danger) {
      return pal.danger;
    }
    if (this.kind === WpButtonKind.Ghost) {
      return 'rgba(0,0,0,0)';
    }
    return pal.card;
  }

  private iconColor(): string {
    const pal: Palette = this.pal();
    if (this.kind === WpButtonKind.Primary) {
      return pal.onPrimary;
    }
    if (this.kind === WpButtonKind.Danger) {
      return pickOnColor(pal.danger);
    }
    return pal.text;
  }

  private iconBorderColor(): string {
    const pal: Palette = this.pal();
    if (this.pressed && this.kind !== WpButtonKind.Ghost) {
      return liquidRimColor(true, this.currentTheme === 'dark');
    }
    if (this.kind === WpButtonKind.Primary) {
      return pal.primary;
    }
    if (this.kind === WpButtonKind.Danger) {
      return pal.danger;
    }
    return pal.cardBorder;
  }

  private iconBorderWidth(): number {
    return this.kind === WpButtonKind.Primary ? 0 : 1;
  }
}
