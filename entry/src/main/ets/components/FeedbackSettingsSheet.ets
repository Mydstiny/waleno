/**
 * FeedbackSettingsSheet.ets — 邮箱反馈和 QQ 群反馈。
 *
 * 作为设置页的内容面板使用。QQ 二维码暂时随应用内置，保持长期可用。
 */
import { HdsTabs, HdsTabsController } from '@kit.UIDesignKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { currentDiagnosticsText } from '../services/DiagnosticsService';
import { AppConfig, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';

const FEEDBACK_QQ_GROUP_NUMBER: string = '1080915572';

@Component
export struct FeedbackSettingsSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @StorageLink('currentTheme') theme: string = 'light';
  @StorageLink('accentColor') accentColor: string = '#007DFF';
  @StorageProp('currentBreakpoint') breakpoint: string = 'sm';

  onOpenMail: () => void = (): void => {};

  @State activeTab: number = 0;
  @State diagnosticPreview: string = '';
  @State diagnosticCopyStatus: string = '';

  private readonly tabsController: HdsTabsController = new HdsTabsController();

  private pal(): Palette {
    return paletteFor(this.theme, this.accentColor);
  }

  private font(): string {
    return AppConfig.fontFamily;
  }


  build() {
    HdsTabs({ controller: this.tabsController }) {
      TabContent() { this.emailContent() }
        .focusable(false)
        .tabBar(this.emailTabBar)
      TabContent() { this.qqContent() }
        .focusable(false)
        .tabBar(this.qqTabBar)
      TabContent() { this.diagnosticsContent() }
        .tabBar(this.diagnosticsTabBar)
    }
    .barOverlap(false)
    .barPosition(BarPosition.Start)
    .barHeight(52)
    .vertical(false)
    .onChange((index: number): void => {
      this.activeTab = index;
      if (index === 2) {
        this.diagnosticPreview = currentDiagnosticsText();
        this.diagnosticCopyStatus = '';
      }
    })
    .width('100%')
    .height('100%')
  }

  @Builder emailTabBar() {
    Column() {
      SymbolGlyph($r('sys.symbol.envelope_fill')).fontSize(18)
        .fontColor([this.activeTab === 0 ? this.pal().accentText : this.pal().text3])
      Text(this.tr('邮箱反馈')).fontSize(12)
        .fontColor(this.activeTab === 0 ? this.pal().accentText : this.pal().text3)
        .margin({ top: 3 })
    }.alignItems(HorizontalAlign.Center)
  }

  @Builder qqTabBar() {
    Column() {
      SymbolGlyph($r('sys.symbol.person_2_fill')).fontSize(18)
        .fontColor([this.activeTab === 1 ? this.pal().accentText : this.pal().text3])
      Text(this.tr('QQ群')).fontSize(12)
        .fontColor(this.activeTab === 1 ? this.pal().accentText : this.pal().text3)
        .margin({ top: 3 })
    }.alignItems(HorizontalAlign.Center)
  }

  @Builder diagnosticsTabBar() {
    Column() {
      SymbolGlyph($r('sys.symbol.doc_text')).fontSize(18)
        .fontColor([this.activeTab === 2 ? this.pal().accentText : this.pal().text3])
      Text(this.tr('诊断')).fontSize(12)
        .fontColor(this.activeTab === 2 ? this.pal().accentText : this.pal().text3)
        .margin({ top: 3 })
    }.alignItems(HorizontalAlign.Center)
  }

  @Builder diagnosticsContent() {
    Column({ space: 10 }) {
      Scroll() {
        Text(this.diagnosticPreview)
          .fontSize(13).width('100%').fontColor(this.pal().text)
          .wordBreak(WordBreak.BREAK_WORD).padding(12)
      }.width('100%').layoutWeight(1)
      Button(this.tr('复制诊断报告')).width('100%').constraintSize({ minHeight: 44 })
        .enabled(this.diagnosticPreview.length > 0)
        .onClick((): void => { this.copyDiagnostics(); })
      if (this.diagnosticCopyStatus.length > 0) {
        Text(this.tr(this.diagnosticCopyStatus)).width('100%').fontSize(13).fontColor(this.pal().text2)
      }
    }.width('100%').height('100%').padding(16)
  }

  private async copyDiagnostics(): Promise<void> {
    if (this.diagnosticPreview.length === 0) { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.diagnosticPreview));
      this.diagnosticCopyStatus = '诊断报告已复制';
    } catch (_error) {
      this.diagnosticCopyStatus = '复制诊断报告失败';
    }
  }

  @Builder emailContent() {
    Scroll() {
      Column() {
        SymbolGlyph($r('sys.symbol.envelope_fill')).fontSize(42).fontColor([this.pal().accentText])
        Text(this.tr('通过邮箱反馈')).fontSize(21).fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text).fontFamily(this.font()).margin({ top: 16 })
        Text(this.tr('适合提交问题、功能建议和截图。点击后会打开系统邮件编辑器。'))
          .fontSize(14).lineHeight(22).textAlign(TextAlign.Center)
          .fontColor(this.pal().text2).fontFamily(this.font()).margin({ top: 10 })
        Column() {
          Text('lijiong1219@petalmail.com').fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text).fontFamily(this.font())
          Text(this.tr('主题：Waleno 用户反馈')).fontSize(12)
            .fontColor(this.pal().text3).fontFamily(this.font()).margin({ top: 6 })
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding(16).borderRadius(16).backgroundColor(this.pal().surface).margin({ top: 16 })
        Button(this.tr('打开邮件编辑器')).width('100%').height(46).fontSize(15)
          .backgroundColor(this.accentColor).fontColor(this.pal().onPrimary).borderRadius(14)
          .margin({ top: 18, bottom: 24 }).onClick((): void => { this.onOpenMail(); })
      }.width('100%').alignItems(HorizontalAlign.Center)
        .padding({ left: 20, right: 20, top: 34, bottom: 26 })
    }.width('100%').height('100%').scrollBar(BarState.Off)
  }

  @Builder qqContent() {
    Scroll() {
      Column() {
        Text(this.tr('加入 QQ 反馈群')).fontSize(20).fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text).fontFamily(this.font()).margin({ top: 18, bottom: 6 })
        Text(this.tr('QQ群：' + FEEDBACK_QQ_GROUP_NUMBER)).fontSize(15)
          .fontColor(this.pal().text2).fontFamily(this.font())
        Column() {
          Image($r('app.media.wallpaper_feedback_qq'))
            .width(this.breakpoint === 'sm' ? 250 : 286)
            .height(this.breakpoint === 'sm' ? 250 : 286)
            .objectFit(ImageFit.Contain)
        }.padding(12).margin({ top: 16, bottom: 24 }).backgroundColor(Color.White)
          .borderRadius(18).shadow({ radius: 12, color: 'rgba(0,0,0,0.12)', offsetY: 4 })
      }.width('100%').alignItems(HorizontalAlign.Center)
    }.width('100%').height('100%').scrollBar(BarState.Off)
  }
}
