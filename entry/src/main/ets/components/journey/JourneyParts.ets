/**
 * JourneyParts.ets — 引导页的小部件：分段进度、需要逐条确认的清单、检查项状态。
 */
import { LiquidMotion } from '../../common/LiquidMotion';
import { hexToRgba, Palette, paletteFor } from '../../common/Theme';
import { translateAppText } from '../../common/AppI18n';
import { BackendCheckState } from '../../services/BackendAccess';

/** 顶部分段进度：完成的段填满，当前段填到一半。 */
@Component
export struct JourneyTrack {
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop total: number = 1;
  @Prop step: number = 0;
  /** 当前步骤已满足条件。 */
  @Prop ready: boolean = false;
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }

  build() {
    Row({ space: 6 }) {
      ForEach(Array.from({ length: this.total }, (_v: Object, i: number): number => i), (index: number) => {
        Stack({ alignContent: Alignment.Start }) {
          Column().width('100%').height(5).borderRadius(3).backgroundColor(hexToRgba(this.pal().primary, 0.16))
          Column().height(5).borderRadius(3).backgroundColor(this.pal().primary)
            .width(index < this.step ? '100%' : index === this.step ? (this.ready ? '100%' : '45%') : '0%')
            .animation({ duration: LiquidMotion.duration(420), curve: Curve.FastOutSlowIn })
        }.layoutWeight(1)
      }, (index: number): string => `${this.total}_${index}`)
    }.width('100%').accessibilityLevel('no-hide-descendants')
  }
}

/** 需要用户亲自确认的一条。 */
@Component
export struct JourneyConfirm {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop title: string = '';
  @Prop detail: string = '';
  @Prop on: boolean = false;
  onToggle: () => void = (): void => {};
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  build() {
    Row({ space: 14 }) {
      Stack() {
        Circle().width(26).height(26).fill(this.on ? this.pal().primary : Color.Transparent)
          .stroke(this.on ? this.pal().primary : this.pal().text3).strokeWidth(1.5)
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize(14).fontColor([this.pal().onPrimary])
          .scale(this.on ? { x: 1, y: 1 } : { x: 0, y: 0 })
      }.width(26).height(26).animation(LiquidMotion.spring())
      Column({ space: 3 }) {
        Text(this.tr(this.title)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        if (this.detail.length > 0) { Text(this.tr(this.detail)).fontSize(13).lineHeight(19).fontColor(this.pal().text2) }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }
    .width('100%').padding(16).borderRadius(18).alignItems(VerticalAlign.Top)
    .backgroundColor(this.on ? hexToRgba(this.pal().primary, 0.1) : this.pal().card)
    .border({ width: 1, color: this.on ? hexToRgba(this.pal().primary, 0.4) : this.pal().cardBorder })
    .animation({ duration: LiquidMotion.duration(180) })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .accessibilityGroup(true).accessibilityChecked(this.on)
    .onClick((): void => { this.onToggle(); })
  }
}

/** 自动检查的一项。 */
@Component
export struct JourneyCheckRow {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop title: string = '';
  @Prop state: BackendCheckState = 'waiting';
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  build() {
    Row({ space: 12 }) {
      Stack() {
        if (this.state === 'running') { LoadingProgress().width(22).height(22).color(this.pal().primary) }
        else if (this.state === 'waiting') { Circle().width(10).height(10).fill(this.pal().divider) }
        else {
          SymbolGlyph(this.state === 'ok' ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.xmark_circle_fill')).fontSize(22)
            .fontColor([this.state === 'ok' ? this.pal().success : this.pal().danger])
            .transition(TransitionEffect.scale({ x: 0.3, y: 0.3 }).combine(TransitionEffect.OPACITY).animation(LiquidMotion.spring()))
        }
      }.width(24).height(24)
      Text(this.tr(this.title)).fontSize(15).fontColor(this.state === 'waiting' ? this.pal().text3 : this.pal().text).layoutWeight(1)
    }.width('100%').height(40).accessibilityGroup(true)
  }
}
