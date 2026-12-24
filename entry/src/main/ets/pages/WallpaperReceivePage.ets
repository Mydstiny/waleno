import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { Want, common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { WpPage } from '../components/WpPage';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { getAppContext } from '../services/AppContext';
import { ReceivedWallpaperShare, inspectReceivedWallpaperShare, importReceivedWallpaperShare,
  disposeReceivedWallpaperShare, WallpaperShareImportResult } from '../services/WallpaperSharePackage';

@Entry({ useSharedStorage: true })
@Component
struct WallpaperReceivePage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @LocalStorageLink('wallpaperShareWant') @Watch('onIncomingWant') incomingWant: Want = {};
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('appInBackground') appInBackground: boolean = false;
  @State preparing: boolean = false;
  @State importing: boolean = false;
  @State names: string[] = [];
  @State status: string = '正在检查分享文件…';
  @State importedCount: number = -1;
  @State failedCount: number = 0;
  @State importReason: string = '';
  @State canImport: boolean = false;
  @State completed: boolean = false;
  @State hasNewShare: boolean = false;
  private active: boolean = false;
  private visible: boolean = true;
  private generation: number = 0;
  private needsRead: boolean = false;
  private received: ReceivedWallpaperShare | null = null;

  private tr(value: string): string { return translateAppText(value, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private statusDisplayText(): string {
    if (this.importedCount >= 0) {
      const counts: string = `${this.tr('已导入')} ${this.importedCount} ${this.tr('项')} · ${this.tr('未导入')} ${this.failedCount} ${this.tr('项')}`;
      return this.importReason.length > 0 ? counts + '\n' + this.tr(this.importReason) : counts;
    }
    return this.tr(this.status);
  }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }
  aboutToAppear(): void { this.active = true;this.readIncoming(); }
  onPageShow(): void {
    this.visible = true;
    if (this.active && this.needsRead && !this.importing) { this.readIncoming(); }
  }
  onPageHide(): void {
    this.visible = false;this.generation += 1;
    if (this.preparing) { this.needsRead = true;this.preparing = false; }
  }
  aboutToDisappear(): void {
    this.active = false;this.generation += 1;
    if (!this.importing) { this.clearReceived(); }
  }
  private clearReceived(): void {
    if (this.received !== null) { disposeReceivedWallpaperShare(this.received, getAppContext());this.received = null; }
  }
  private onIncomingWant(): void {
    if (!this.active) { return; }
    if (this.importing) { this.hasNewShare = true;return; }
    if (!this.visible) { this.needsRead = true;return; }
    this.readIncoming();
  }
  private async readIncoming(): Promise<void> {
    if (!this.active || !this.visible || this.importing) { return; }
    this.needsRead = false;
    const token: number = ++this.generation;this.clearReceived();
    this.preparing = true;this.canImport = false;this.completed = false;this.hasNewShare = false;this.names = [];
    this.importedCount = -1;this.failedCount = 0;
    this.status = '正在检查分享文件…';
    const current = (): boolean => this.active && this.visible && token === this.generation;
    try {
      let uri: string = '';
      // Share Kit getWant()生成的合法分享Want可能没有action/uri；数据由SDK的parameters解析。
      if (!this.incomingWant.action || this.incomingWant.action === 'ohos.want.action.sendData') {
        const data: systemShare.SharedData = await systemShare.getSharedData(this.incomingWant);
        const rows: systemShare.SharedRecord[] = data.getRecords();
        if (rows.length !== 1 || !rows[0].uri) { throw new Error('请一次打开一个壁纸分享包'); }
        uri = rows[0].uri;
      } else if (this.incomingWant.action === 'ohos.want.action.viewData') {
        uri = this.incomingWant.uri ?? '';
      } else { throw new Error('没有可导入的壁纸分享包'); }
      if (!current()) { return; }
      const received: ReceivedWallpaperShare = await inspectReceivedWallpaperShare(uri, getAppContext(), (): boolean => !current());
      if (!current()) { disposeReceivedWallpaperShare(received, getAppContext());return; }
      this.received = received;this.names = received.items.map((item): string => item.fileName);
      this.status = '文件校验完成，导入时会重新识别壁纸类型。';this.canImport = true;
    } catch (error) {
      if (current()) {
        const msg: string = error instanceof Error ? error.message : '';
        const actionable: string[] = [
          '请一次打开一个壁纸分享包',
          '没有可导入的壁纸分享包',
          '设备剩余空间不足以准备分享包',
          '分享暂存已满，请稍后重试',
          '分享暂存需要清理',
          '分享文件无效或超过 ZIP32 格式上限',
          '分享包超过 ZIP32 限制，请分批分享',
          '分享包含不支持的壁纸格式',
          '分享暂存已失效，请重新打开',
        ];
        this.status = actionable.indexOf(msg) >= 0
          ? msg
          : '无法读取分享文件，请重新发送完整的壁纸分享包或项目ZIP。';
      }
    } finally { if (this.active && token === this.generation) { this.preparing = false; } }
  }
  private async importFiles(): Promise<void> {
    if (!this.active || this.importing || !this.canImport || this.received === null) { return; }
    const received: ReceivedWallpaperShare = this.received;this.importing = true;this.canImport = false;
    this.importedCount = -1;this.failedCount = 0;
    this.status = '正在导入本地壁纸库…';
    try {
      const result: WallpaperShareImportResult = await importReceivedWallpaperShare(received, getAppContext(),
        (): boolean => !this.active || !this.visible || this.appInBackground);
      if (this.active) {
        this.completed = result.imported > 0;
        this.importedCount = result.imported;
        this.failedCount = result.failed;
        this.importReason = result.reason;
        this.status = `已导入 ${result.imported} 项 · 未导入 ${result.failed} 项`;
      }
    } catch (error) {
      if (this.active) {
        const msg: string = error instanceof Error ? error.message : '';
        const actionable: string[] = [
          '分享暂存已失效，请重新打开',
          '设备剩余空间不足以准备分享包',
          '分享包超过 ZIP32 限制，请分批分享',
        ];
        this.status = actionable.indexOf(msg) >= 0
          ? msg
          : '导入失败，请检查本地容量后重新打开分享包。';
      }
    } finally { this.clearReceived();if (this.active) { this.importing = false; } }
  }
  private async openLibrary(): Promise<void> {
    const context: common.UIAbilityContext = this.ctx();
    try {
      AppStorage.setOrCreate<number>('requestedMainTab', 1);
      await context.startAbility({ bundleName: context.abilityInfo.bundleName, abilityName: 'EntryAbility' });
      await context.terminateSelf();
    } catch (_error) {
      this.importedCount = -1;
      this.status = '请回到应用的下载页查看已导入壁纸。';
    }
  }
  build() {
    Column() {
    // 独立Ability使用系统默认避让，不重复叠加主窗口的全屏安全区。
    WpPage({ reserveBottom: false, reserveTop: false }) {
      Column({ space: 18 }) {
        Row() {
          Text(this.tr('接收壁纸')).fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.pal().text).layoutWeight(1)
          Button(this.tr('关闭')).fontSize(13).height(40).enabled(!this.importing)
            .backgroundColor(this.pal().surfaceSolid).fontColor(this.pal().text2)
            .onClick((): void => { this.ctx().terminateSelf().catch((): void => {}); })
        }.width('100%')
        Text(this.tr('确认后将资源复制到本地库，保留原始动态文件和项目依赖。'))
          .fontSize(14).fontColor(this.pal().text2).width('100%')
        if (this.preparing || this.importing) { LoadingProgress().width(36).height(36).color(this.pal().primary) }
        Text(this.statusDisplayText()).fontSize(14).fontColor(this.pal().text2).width('100%')
        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.names, (name: string, index: number): void => {
              Text(`${index + 1}. ${name}`).fontSize(15).fontColor(this.pal().text).width('100%').maxLines(3)
            }, (name: string, index: number): string => `${index}_${name}`)
          }.width('100%')
        }.layoutWeight(1).width('100%')
        if (this.canImport) {
          Button(this.tr('导入到本地库')).width('100%').height(48).fontColor(this.pal().onPrimary).backgroundColor(this.pal().primary)
            .onClick((): void => { this.importFiles(); })
        }
        if (this.hasNewShare && !this.importing) {
          Button(this.tr('读取新分享')).width('100%').height(44).onClick((): void => { this.readIncoming(); })
        }
        if (this.completed) {
          Button(this.tr('查看本地壁纸')).width('100%').height(48).fontColor(this.pal().onPrimary).backgroundColor(this.pal().primary)
            .onClick((): void => { this.openLibrary(); })
        }
      }.width('100%').constraintSize({ maxWidth: 720 }).height('100%').padding({ top: 20, bottom: 24 })
    }
    }.width('100%').height('100%')
    .overlay(mistVeilLayer({ amount: this.mist.amount }))
    .attributeModifier(this.mist)
  }

  /** 雾散雾聚：旧页在下方化成雾，新页在上方由雾变清；返回时相反。 */
  pageTransition() {
    PageTransitionEnter({ type: RouteType.Push, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistInCurve() })
      .opacity(0)
      .onEnter((_type?: RouteType, progress?: number): void => { this.mistRoute.enter(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionEnter({ type: RouteType.Pop, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistInCurve() })
      .opacity(1)
      .onEnter((_type?: RouteType, progress?: number): void => { this.mistRoute.enter(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionExit({ type: RouteType.Push, duration: LiquidMotion.duration(MIST_IN_MS), curve: mistOutCurve() })
      .opacity(1)
      .onExit((_type?: RouteType, progress?: number): void => { this.mistRoute.leave(this.getUIContext(), this.mist, progress ?? 1); })
    PageTransitionExit({ type: RouteType.Pop, duration: LiquidMotion.duration(MIST_OUT_MS), curve: mistOutCurve() })
      .opacity(0)
      .onExit((_type?: RouteType, progress?: number): void => { this.mistRoute.leave(this.getUIContext(), this.mist, progress ?? 1); })
  }
}
