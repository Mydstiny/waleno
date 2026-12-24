import { Palette, paletteFor } from '../../common/Theme';
import { translateAppText } from '../../common/AppI18n';
import { DeviceSupportItem, deviceSupportHue, deviceSupportItems } from '../../services/DeviceSupportRegistry';
import { guideSymbol, tint } from './GuideStyle';

/** 动态壁纸设备开放状态：每类设备一行，图标、名称、状态标签与说明。介绍与能力检测共用。 */
@Component
export struct DeviceSupportList {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  /** 紧凑模式只显示设备与状态，用于空间有限的弹窗。 */
  @Prop compact: boolean = false;
  private items: DeviceSupportItem[] = deviceSupportItems();

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }

  build() {
    Column({ space: this.compact ? 8 : 12 }) {
      ForEach(this.items, (item: DeviceSupportItem): void => {
        Row({ space: 12 }) {
          Column() {
            SymbolGlyph(guideSymbol(item.symbol)).fontSize(this.compact ? 16 : 20)
              .fontColor([deviceSupportHue(item.kind)])
          }
          .width(this.compact ? 32 : 40).height(this.compact ? 32 : 40).borderRadius(this.compact ? 10 : 12)
          .justifyContent(FlexAlign.Center).backgroundColor(tint(deviceSupportHue(item.kind), '1F'))
          Column({ space: 3 }) {
            Row({ space: 8 }) {
              Text(this.tr(item.device)).fontSize(this.compact ? 14 : 15).fontWeight(FontWeight.Medium)
                .fontColor(this.pal().text)
              Text(this.tr(item.status)).fontSize(11).fontColor(deviceSupportHue(item.kind))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 }).borderRadius(8)
                .backgroundColor(tint(deviceSupportHue(item.kind), '1A'))
            }
            if (!this.compact) {
              Text(this.tr(item.desc)).fontSize(12).lineHeight(18).fontColor(this.pal().text2)
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        .width('100%').alignItems(this.compact ? VerticalAlign.Center : VerticalAlign.Top)
        .accessibilityGroup(true)
      }, (item: DeviceSupportItem): string => item.id)
    }
    .width('100%')
  }
}
