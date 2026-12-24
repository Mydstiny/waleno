/**
 * WpButton.ets — 统一按钮组件
 */
import { WpButtonKind, WpFont, WpRadius, WpSpacing } from '../common/DesignTokens';
import { Palette, paletteFor, pickOnColor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { liquidPressLight, liquidPressMotion, liquidPressOpacity, liquidPressScale, liquidPressShadow, liquidRimColor } from './liquid/LiquidPress';

@Component
export struct WpButton {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop label: string = '';
  @Prop kind: WpButtonKind = WpButtonKind.Primary;
  @Prop buttonHeight: number = 52;
  @Prop @Watch('onEnabledChange') isEnabled: boolean = true;
  @Prop accessibilityLabel: string = '';
  @State private pressed: boolean = false;
  onPress?: () => void;

  /** 按住期间被禁用时收不到抬起事件，这里主动复位。 */
  private onEnabledChange(): void {
    if (!this.isEnabled) { this.pressed = false; }
  }

  build() {
    Button(this.tr(this.label))
      // 按压反馈放在最前，只有它参与弹簧动画，布局与主题变化仍直接到位。
      .scale(liquidPressScale(this.pressed))
      .brightness(liquidPressLight(this.lifted()))
      .shadow(liquidPressShadow(this.lifted(), this.currentTheme === 'dark'))
      .animation(liquidPressMotion())
      .stateEffect(false)
      .fontSize(WpFont.bodyLarge)
      // 窄按钮放不下较长的文字（多为英文）时先缩小，再省略。
      .labelStyle({ maxLines: 1, minFontSize: WpFont.caption, maxFontSize: WpFont.bodyLarge })
      .fontWeight(FontWeight.Medium)
      .fontColor(this.textColor())
      .width('100%')
      .height(this.buttonHeight)
      .backgroundColor(this.buttonBgColor())
      .border({ width: this.buttonBorderWidth(), color: this.buttonBorderColor(), style: BorderStyle.Solid })
      .borderRadius(WpRadius.lg)
      .enabled(this.isEnabled)
      .opacity(this.isEnabled ? (this.kind === WpButtonKind.Ghost && this.pressed ? 0.7 : liquidPressOpacity(this.pressed)) : 0.45)
      .padding({ left: WpSpacing.lg, right: WpSpacing.lg })
      .accessibilityText(this.tr(this.accessibilityLabel.length > 0 ? this.accessibilityLabel : this.label))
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

  /** 幽灵按钮没有实体可以浮起，只缩放并变淡。 */
  private lifted(): boolean {
    return this.pressed && this.kind !== WpButtonKind.Ghost;
  }

  private buttonBgColor(): string {
    const pal: Palette = this.pal();
    if (this.kind === WpButtonKind.Secondary) {
      return pal.card;
    }
    if (this.kind === WpButtonKind.Danger) {
      return pal.danger;
    }
    if (this.kind === WpButtonKind.Ghost) {
      return 'rgba(0,0,0,0)';
    }
    return pal.primary;
  }

  private textColor(): string {
    const pal: Palette = this.pal();
    if (this.kind === WpButtonKind.Secondary || this.kind === WpButtonKind.Ghost) {
      return pal.text;
    }
    if (this.kind === WpButtonKind.Danger) {
      return pickOnColor(pal.danger);
    }
    return pal.onPrimary;
  }

  private buttonBorderColor(): string {
    const pal: Palette = this.pal();
    if (this.lifted()) {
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

  private buttonBorderWidth(): number {
    return this.kind === WpButtonKind.Primary && !this.pressed ? 0 : 1;
  }
}
