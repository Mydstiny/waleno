import { systemShare } from '@kit.ShareKit';
import { Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { getAppContext } from '../services/AppContext';
import { takeWallpaperShare, hasPendingWallpaperShare, IncomingWallpaperShare } from '../services/WallpaperShareInbox';
import { ReceivedWallpaperShare, inspectReceivedWallpaperShare, importReceivedWallpaperShare,
  disposeReceivedWallpaperShare, WallpaperShareImportResult } from '../services/WallpaperSharePackage';

@Component
export struct WallpaperReceiveSheet {
  @Prop @Watch('onIncomingShare') requestRevision: number = 0;
  @Prop @Watch('onVisibilityChange') visible: boolean = true;
  @StorageProp('appLanguage') language: string = 'zh';
  @StorageProp('currentTheme') theme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('appInBackground') @Watch('onVisibilityChange') appInBackground: boolean = false;
  onClose: () => void = (): void => {};
  onBusyChange: (busy: boolean) => void = (_busy: boolean): void => {};
  @State preparing: boolean = true;
  @State importing: boolean = false;
  @State names: string[] = [];
  @State totalBytes: number = 0;
  @State status: string = '正在检查分享文件…';
  @State importedCount: number = -1;
  @State failedCount: number = 0;
  @State importReason: string = '';
  @State canImport: boolean = false;
  @State completed: boolean = false;
  @State hasNewShare: boolean = false;
  private active: boolean = false;
  private generation: number = 0;
  private received: ReceivedWallpaperShare | null = null;

  private tr(value: string): string { return translateAppText(value, this.language); }
  private pal(): Palette { return paletteFor(this.theme, this.accentColor); }
  private statusDisplayText(): string {
    if (this.importedCount >= 0) {
      const counts: string = `${this.tr('已导入')} ${this.importedCount} ${this.tr('项')} · ${this.tr('未导入')} ${this.failedCount} ${this.tr('项')}`;
      return this.importReason.length > 0 ? counts + '\n' + this.tr(this.importReason) : counts;
    }
    return this.tr(this.status);
  }
  aboutToAppear(): void { this.active = true;this.readIncoming(); }
  aboutToDisappear(): void {
    this.active = false;this.generation += 1;
    if (!this.importing) { this.clearReceived(); }
    this.onBusyChange(false);
  }
  private clearReceived(): void {
    if (this.received !== null) { disposeReceivedWallpaperShare(this.received, getAppContext());this.received = null; }
  }
  private onIncomingShare(): void {
    if (!this.active) { return; }
    if (this.importing) { this.hasNewShare = true;return; }
    this.readIncoming();
  }
  private onVisibilityChange(): void {
    if (!this.active) { return; }
    if (!this.visible || this.appInBackground) { return; }
    if (!this.importing && hasPendingWallpaperShare()) { this.readIncoming(); }
  }
  private async readIncoming(): Promise<void> {
    if (!this.active || !this.visible || this.appInBackground || this.importing) { return; }
    const incoming: IncomingWallpaperShare | null = takeWallpaperShare();
    if (incoming === null) { this.preparing = false;return; }
    const token: number = ++this.generation;this.clearReceived();
    this.preparing = true;this.canImport = false;this.completed = false;this.hasNewShare = false;
    this.importedCount = -1;this.failedCount = 0;
    this.names = [];this.totalBytes = 0;this.status = '正在检查分享文件…';
    // 检查只复制到私有暂存；暂时退后台不丢掉URI授权或留下永久加载状态。
    const current = (): boolean => this.active && token === this.generation;
    try {
      let uri: string = '';
      if (!incoming.want.action || incoming.want.action === 'ohos.want.action.sendData') {
        const data: systemShare.SharedData = await systemShare.getSharedData(incoming.want);
        const records: systemShare.SharedRecord[] = data.getRecords();
        if (records.length !== 1 || !records[0].uri) { throw new Error('请一次打开一个壁纸分享包'); }
        uri = records[0].uri;
      } else if (incoming.want.action === 'ohos.want.action.viewData') { uri = incoming.want.uri ?? ''; }
      else { throw new Error('没有可导入的壁纸分享包'); }
      if (!current()) { return; }
      const received: ReceivedWallpaperShare = await inspectReceivedWallpaperShare(uri, getAppContext(), (): boolean => !current());
      if (!current()) { disposeReceivedWallpaperShare(received, getAppContext());return; }
      this.received = received;this.names = received.items.map((item): string => item.fileName);
      this.totalBytes = received.expandedBytes;this.canImport = true;
      this.status = '文件已就绪，导入后可在下载页查看。';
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
    } finally {
      incoming.release();
      if (this.active && token === this.generation) { this.preparing = false; }
    }
  }
  private async importFiles(): Promise<void> {
    if (!this.active || !this.visible || this.appInBackground || this.importing || !this.canImport || this.received === null) { return; }
    const received: ReceivedWallpaperShare = this.received;this.importing = true;this.canImport = false;this.onBusyChange(true);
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
    } finally {
      this.clearReceived();this.onBusyChange(false);
      if (this.active) { this.importing = false;this.hasNewShare = hasPendingWallpaperShare(); }
    }
  }
  private sizeLabel(): string {
    return this.totalBytes >= 1024 * 1024 ? `${(this.totalBytes / 1024 / 1024).toFixed(1)} MB`
      : `${Math.max(1, Math.ceil(this.totalBytes / 1024))} KB`;
  }
  build() {
    Column({ space: 20 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph(this.completed ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.arrow_down_to_line'))
            .fontSize(24).fontColor([this.pal().accentText])
        }.width(48).height(48).borderRadius(15).backgroundColor(this.pal().surfaceSolid)
        Column({ space: 4 }) {
          Text(this.tr(this.completed ? '导入完成' : '接收壁纸')).fontSize(21).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
          Text(this.tr('保存到本地壁纸库')).fontSize(13).fontColor(this.pal().text2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button({ type: ButtonType.Circle }) { SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([this.pal().text2]) }
          .id('wallpaper_receive_close').width(44).height(44).backgroundColor(this.pal().surfaceSolid)
          .accessibilityText(this.tr('关闭')).enabled(!this.importing).onClick((): void => { this.onClose(); })
      }.width('100%')
      Row({ space: 10 }) {
        if (this.preparing || this.importing) { LoadingProgress().width(24).height(24).color(this.pal().primary) }
        Text(this.statusDisplayText()).id('wallpaper_receive_status').fontSize(14).fontColor(this.pal().text2)
          .layoutWeight(1).lineHeight(21)
      }.width('100%').constraintSize({ minHeight: 42 })
      if (this.names.length > 0) {
        Column({ space: 10 }) {
          Row() {
            Text(`${this.names.length} ${this.tr('项')}`).fontSize(13).fontColor(this.pal().text2).layoutWeight(1)
            Text(this.sizeLabel()).fontSize(13).fontColor(this.pal().text2)
          }.width('100%')
          Scroll() {
            Column() {
              ForEach(this.names, (name: string, index: number): void => {
                Row({ space: 12 }) {
                  Text(String(index + 1)).fontSize(13).fontColor(this.pal().text3).width(24)
                  Text(name).fontSize(15).fontColor(this.pal().text).layoutWeight(1)
                    .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 14, right: 14, top: 10, bottom: 10 })
              }, (name: string, index: number): string => `${index}_${name}`)
            }.width('100%')
          }.id('wallpaper_receive_items').width('100%').constraintSize({ maxHeight: 260 })
            .scrollBar(BarState.Auto).borderRadius(16).backgroundColor(this.pal().surfaceSolid)
        }.width('100%')
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })).animation({ duration: 180, curve: Curve.EaseOut }))
      }
      if (this.canImport || this.importing) {
        Button(this.tr(this.importing ? '正在导入…' : '导入到本地库')).id('wallpaper_receive_import')
          .width('100%').height(48).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onPrimary).backgroundColor(this.pal().primary).borderRadius(14)
          .enabled(this.canImport && !this.importing).onClick((): void => { this.importFiles(); })
      } else if (!this.preparing) {
        Button(this.tr(this.hasNewShare ? '读取新分享' : '完成')).id('wallpaper_receive_done')
          .width('100%').height(48).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onPrimary).backgroundColor(this.pal().primary).borderRadius(14)
          .onClick((): void => { if (this.hasNewShare) { this.readIncoming(); } else { this.onClose(); } })
      }
    }.id('wallpaper_receive_sheet').width('100%').padding({ left: 20, right: 20, top: 20, bottom: 24 })
      .backgroundColor(this.pal().floatBg).borderRadius(24).border({ width: 1, color: this.pal().floatBorder })
  }
}
