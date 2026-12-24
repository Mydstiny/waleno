/**
 * BackendNeededSheet.ets — 想下载原件但还没有自己的后端时的说明，引导进入部署教程。
 */
import { Palette, paletteFor } from '../../common/Theme';
import { translateAppText } from '../../common/AppI18n';
import { WpButtonKind } from '../../common/DesignTokens';
import { WpButton } from '../WpButton';
import { JourneyScene } from './JourneyScene';

@Component
export struct BackendNeededSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  onStart: () => void = (): void => {};
  onHaveOne: () => void = (): void => {};
  onLater: () => void = (): void => {};
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  build() {
    Column({ space: 12 }) {
      JourneyScene({ flow: 'backend', reached: 0, mood: 'idle' })
      Text(this.tr('下载原件需要你自己的后端')).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.pal().text).textAlign(TextAlign.Center)
      Text(this.tr('网络加速只能看预览图。原件要由一台境外服务器用你自己的 Steam 账号取回，账号需要拥有 Wallpaper Engine。'))
        .fontSize(14).lineHeight(22).fontColor(this.pal().text2).textAlign(TextAlign.Center)
      Text(this.tr('教程会把部署交给 AI 完成，你只需要跟着确认。')).fontSize(14).lineHeight(22).fontColor(this.pal().text2).textAlign(TextAlign.Center)
      WpButton({ label: '开始部署', kind: WpButtonKind.Primary, buttonHeight: 48, onPress: (): void => { this.onStart(); } }).width('100%').margin({ top: 8 })
      WpButton({ label: '我已有后端，直接填写', kind: WpButtonKind.Secondary, buttonHeight: 46, onPress: (): void => { this.onHaveOne(); } }).width('100%')
      WpButton({ label: '暂时不用', kind: WpButtonKind.Ghost, buttonHeight: 42, onPress: (): void => { this.onLater(); } }).width('100%')
    }
    .width('100%').constraintSize({ maxWidth: 520 }).padding({ left: 24, right: 24, top: 12, bottom: 24 })
  }
}
