/**
 * DownloadButton.ets — 获取原件的主按钮：下载时底色随进度填充，文字原位更新，不另占一行进度条。
 */
import { LiquidMotion } from '../common/LiquidMotion';
import { hexToRgba, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

@Component
export struct DownloadButton {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop label: string = '';
  @Prop detail: string = '';
  /** 0 到 1；只在 busy 时显示。 */
  @Prop progress: number = 0;
  @Prop busy: boolean = false;
  @Prop isEnabled: boolean = true;
  onPress: () => void = (): void => {};

  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      Column().width('100%').height('100%').backgroundColor(this.busy ? hexToRgba(this.pal().primary, 0.35) : this.pal().primary)
        .animation({ duration: LiquidMotion.duration(220) })
      if (this.busy) {
        // 刚开始时也露出一小段，表示已经在进行。
        Column().height('100%').width(`${Math.max(4, Math.round(this.progress * 100))}%`).backgroundColor(this.pal().primary)
          .animation({ duration: LiquidMotion.duration(420), curve: Curve.FastOutSlowIn })
      }
      Row({ space: 10 }) {
        if (this.busy) { LoadingProgress().width(20).height(20).color(this.pal().onPrimary) }
        else { SymbolGlyph($r('sys.symbol.arrow_down_to_line')).fontSize(20).fontColor([this.pal().onPrimary]) }
        Column({ space: 1 }) {
          Text(this.tr(this.label)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.pal().onPrimary).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.detail.length > 0) { Text(this.tr(this.detail)).fontSize(11).fontColor(this.pal().onPrimary).opacity(0.82) }
        }.alignItems(HorizontalAlign.Start)
      }.width('100%').height('100%').justifyContent(FlexAlign.Center)
    }
    .width('100%').height(56).borderRadius(28).clip(true).opacity(this.isEnabled ? 1 : 0.5)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .accessibilityGroup(true).accessibilityText(this.tr(this.label)).enabled(this.isEnabled)
    .onClick((): void => { this.onPress(); })
  }
}

/** 次要操作：图标在上、文字在下。用 @Prop 组件，状态文字变化才会刷新。 */
@Component
export struct ActionTile {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  icon: Resource = $r('sys.symbol.info_circle');
  @Prop label: string = '';
  @Prop spoken: string = '';
  @Prop isEnabled: boolean = true;
  onPress: () => void = (): void => {};

  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  build() {
    Column({ space: 5 }) {
      SymbolGlyph(this.icon).fontSize(20).fontColor([this.pal().accentText])
      Text(this.tr(this.label)).fontSize(12).fontColor(this.pal().text2).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%').height(62).justifyContent(FlexAlign.Center).borderRadius(18).backgroundColor(hexToRgba(this.pal().primary, 0.08))
    .opacity(this.isEnabled ? 1 : 0.45).enabled(this.isEnabled)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
    .accessibilityGroup(true).accessibilityText(this.tr(this.spoken)).onClick((): void => { this.onPress(); })
  }
}
