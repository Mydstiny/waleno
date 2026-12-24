/**
 * WpSliderRow.ets — 深色编辑面板里的统一滑杆行：标题、当前值、滑杆、两端说明。
 *
 * 用 @Prop 组件而不是多参数 @Builder：@Builder 的多个原始参数按值传递，
 * 数值在首次渲染后不会刷新（如源加载后才确定的封面时间）。
 */
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { LiquidSurface } from './liquid/GlassSurface';
import { liquidSlider } from './liquid/LiquidSlider';

@Component
export struct WpSliderRow {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop title: string = '';
  @Prop valueText: string = '';
  @Prop current: number = 0;
  @Prop min: number = 0;
  @Prop max: number = 1;
  @Prop step: number = 1;
  @Prop leftHint: string = '';
  @Prop rightHint: string = '';
  @Prop isEnabled: boolean = true;
  onValueChange?: (value: number) => void;

  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  private sliderAccessibilityLabel(): string {
    const label: string = this.tr(this.title);
    if (this.valueText.length === 0) {
      return label;
    }
    const sep: string = this.appLanguage === 'en' ? ', ' : '，';
    return `${label}${sep}${this.valueText}`;
  }

  build() {
    Column({ space: 0 }) {
      Row() {
        Text(this.tr(this.title)).fontSize(14).fontColor('rgba(255,255,255,0.94)')
        Blank()
        Text(this.valueText).fontSize(13).fontWeight(FontWeight.Medium)
          .fontColor('rgba(255,255,255,0.94)').fontFeature('"tnum" 1')
      }
      .width('100%')
      Slider({
        value: Math.max(this.min, Math.min(this.max, this.current)),
        min: this.min,
        max: Math.max(this.min + this.step, this.max),
        step: this.step,
      })
        .width('100%')
        .enabled(this.isEnabled)
        .contentModifier(liquidSlider(this.pal().primary, LiquidSurface.PANEL))
        .accessibilityText(this.sliderAccessibilityLabel())
        .onChange((value: number): void => {
          if (this.onValueChange) {
            this.onValueChange(value);
          }
        })
      if (this.leftHint.length > 0 || this.rightHint.length > 0) {
        Row() {
          Text(this.tr(this.leftHint)).fontSize(11).fontColor('rgba(255,255,255,0.42)')
          Blank()
          Text(this.tr(this.rightHint)).fontSize(11).fontColor('rgba(255,255,255,0.42)')
        }
        .width('100%')
      }
    }
    .width('100%')
  }
}
