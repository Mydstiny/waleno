/**
 * BackendPanel.ets — “我的后端”：Steam 会话、磁盘空间、正在进行的下载、服务器上已存的作品。
 *
 * 只在打开时读取，有下载进行时每 2 秒刷新一次；关闭即停止。
 */
import { LiquidMotion } from '../../common/LiquidMotion';
import { WpButtonKind } from '../../common/DesignTokens';
import { hexToRgba, Palette, paletteFor } from '../../common/Theme';
import { translateAppText } from '../../common/AppI18n';
import { ApiClient, ServerPackage, ServerStatus } from '../../services/ApiClient';
import { WpButton } from '../WpButton';

const REFRESH_MS: number = 2000;
const GB: number = 1024 * 1024 * 1024;
const MB: number = 1024 * 1024;

function sizeText(bytes: number): string {
  return bytes >= GB ? `${(bytes / GB).toFixed(1)} GB` : `${Math.max(0.1, bytes / MB).toFixed(1)} MB`;
}

@Component
export struct BackendPanel {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('apiBaseUrl') private address: string = '';
  @State private status: ServerStatus | null = null;
  @State private items: ServerPackage[] = [];
  @State private failed: string = '';
  @State private loading: boolean = true;
  @State private removing: string = '';
  @State private confirming: boolean = false;
  onSetup: () => void = (): void => {};
  onClose: () => void = (): void => {};
  private alive: boolean = false;
  private timer: number = -1;
  private scroller: Scroller = new Scroller();

  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private tr(text: string): string { return translateAppText(text, this.appLanguage); }

  aboutToAppear(): void { this.alive = true; this.refresh(true); }
  aboutToDisappear(): void { this.alive = false; clearTimeout(this.timer); }

  private async refresh(withItems: boolean): Promise<void> {
    clearTimeout(this.timer);
    const working: number = this.status?.tasks.length ?? 0;
    try {
      const status: ServerStatus = await ApiClient.serverStatus();
      if (!this.alive) { return; }
      // 有下载刚结束时，清单也要更新。
      const items: ServerPackage[] | null = withItems || status.tasks.length < working ? await ApiClient.serverPackages() : null;
      if (!this.alive) { return; }
      this.status = status;
      if (items !== null) { this.items = items; }
      this.failed = '';
      if (status.tasks.length > 0) { this.timer = setTimeout((): void => { this.refresh(false); }, REFRESH_MS); }
    } catch (error) {
      if (!this.alive) { return; }
      this.failed = (error as Error).message.indexOf('NOT_FOUND') >= 0 ? '后端版本较旧，请让 AI 用新的部署包更新' : '暂时连不上后端，请检查服务器是否在运行';
    } finally {
      this.loading = false;
    }
  }

  private async remove(id: string): Promise<void> {
    if (this.removing.length > 0) { return; }
    this.removing = id;
    try {
      if (id === 'all') { await ApiClient.clearServerPackages(); } else { await ApiClient.removeServerPackage(id); }
    } catch (_error) {
      // 刷新后以服务器的实际清单为准。
    }
    this.confirming = false;
    this.removing = '';
    if (this.alive) { await this.refresh(true); }
  }

  private steamLine(): string {
    const state: string = this.status?.steamState ?? 'unknown';
    return state === 'ready' ? 'Steam 登录有效' : state === 'expired' ? 'Steam 登录已失效，需要重新扫码'
      : state === 'missing' ? '还没有登录 Steam' : 'Steam 已登录，下次下载时确认是否有效';
  }

  private steamNeedsLogin(): boolean { return this.status?.steamState === 'expired' || this.status?.steamState === 'missing'; }

  private host(): string { return this.address.replace(/^https?:\/\//, '').replace(/\/+$/, ''); }

  private titleOf(item: ServerPackage): string { return item.title.length > 0 ? item.title : `${this.tr('作品')} ${item.workshopId}`; }

  @Styles
  cardLook() {
    .width('100%').padding(18).borderRadius(20).backgroundColor(this.pal().card).border({ width: 1, color: this.pal().cardBorder })
  }

  @Builder
  private stateBody() {
    Row({ space: 12 }) {
      Circle().width(10).height(10).fill(this.steamNeedsLogin() ? this.pal().danger : this.pal().success)
      Column({ space: 3 }) {
        Text(this.host()).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.pal().text).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.tr(this.steamLine())).fontSize(13).fontColor(this.steamNeedsLogin() ? this.pal().danger : this.pal().text2)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%')
    if (this.steamNeedsLogin()) {
      Text(this.tr('在服务器上运行 sudo waleno-steam-login，用 Steam 手机 App 扫码即可。也可以把这句话发给你的 AI。'))
        .fontSize(13).lineHeight(20).fontColor(this.pal().text2).width('100%').copyOption(CopyOptions.LocalDevice)
    }
  }

  @Builder
  private spaceBody() {
    Row() {
      Text(this.tr('已存作品')).fontSize(14).fontColor(this.pal().text2).layoutWeight(1)
      Text(`${sizeText(this.status?.cacheUsed ?? 0)} / ${sizeText(this.status?.cacheQuota ?? 0)}`).fontSize(14).fontColor(this.pal().text).fontFeature('"tnum" 1')
    }.width('100%')
    Stack({ alignContent: Alignment.Start }) {
      Column().width('100%').height(6).borderRadius(3).backgroundColor(hexToRgba(this.pal().primary, 0.16))
      Column().height(6).borderRadius(3).backgroundColor(this.pal().primary)
        .width(`${Math.min(100, Math.max(1, (this.status?.cacheUsed ?? 0) * 100 / Math.max(1, this.status?.cacheQuota ?? 1)))}%`)
        .animation({ duration: LiquidMotion.duration(500), curve: Curve.FastOutSlowIn })
    }.width('100%')
    Text(`${this.tr('服务器剩余空间')} ${sizeText(this.status?.diskFree ?? 0)}`).fontSize(13).fontColor(this.pal().text3).width('100%')
  }

  @Builder
  private taskBody() {
    Text(this.tr('正在下载')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).width('100%')
    ForEach(this.status?.tasks ?? [], (task: ServerPackage) => {
      Row({ space: 12 }) {
        Text(this.titleOf(task)).fontSize(14).fontColor(this.pal().text2).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Progress({ value: task.progress, total: 100, type: ProgressType.Capsule }).width(120).height(6).color(this.pal().primary)
          .backgroundColor(hexToRgba(this.pal().primary, 0.16))
        Text(`${task.progress}%`).fontSize(13).fontColor(this.pal().text).fontFeature('"tnum" 1').width(42).textAlign(TextAlign.End)
      }.width('100%').height(32)
    }, (task: ServerPackage): string => `${task.workshopId}_${task.progress}`)
  }

  @Builder
  private itemRow(item: ServerPackage) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(this.titleOf(item)).fontSize(15).fontColor(this.pal().text).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(sizeText(item.sizeBytes)).fontSize(12).fontColor(this.pal().text3)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button() { SymbolGlyph($r('sys.symbol.trash')).fontSize(17).fontColor([this.pal().text2]) }
        .type(ButtonType.Circle).width(40).height(40).backgroundColor(hexToRgba(this.pal().text3, 0.12))
        .enabled(this.removing.length === 0).opacity(this.removing === item.workshopId ? 0.4 : 1)
        .accessibilityText(`${this.tr('从服务器删除')} ${this.titleOf(item)}`)
        .onClick((): void => { this.remove(item.workshopId); })
    }.width('100%').height(60)
  }

  build() {
    Column() {
      Row() {
        Text(this.tr('我的后端')).fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.pal().text).layoutWeight(1)
        Button() { SymbolGlyph($r('sys.symbol.xmark')).fontSize(17).fontColor([this.pal().text2]) }
          .type(ButtonType.Circle).width(40).height(40).backgroundColor(hexToRgba(this.pal().text3, 0.14)).accessibilityText(this.tr('关闭'))
          .onClick((): void => { this.onClose(); })
      }.width('100%').padding({ left: 24, right: 20, top: 20, bottom: 8 })

      if (this.loading) {
        Column() { LoadingProgress().width(40).height(40).color(this.pal().primary) }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.failed.length > 0) {
        Column({ space: 14 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(40).fontColor([this.pal().text3])
          Text(this.tr(this.failed)).fontSize(15).fontColor(this.pal().text2).textAlign(TextAlign.Center)
          WpButton({ label: '重试', kind: WpButtonKind.Primary, buttonHeight: 46, onPress: (): void => { this.loading = true; this.refresh(true); } }).width(220)
          WpButton({ label: '重新配置', kind: WpButtonKind.Secondary, buttonHeight: 46, onPress: (): void => { this.onSetup(); } }).width(220)
        }.width('100%').layoutWeight(1).padding(32).justifyContent(FlexAlign.Center)
      } else {
        Scroll(this.scroller) {
          Column({ space: 14 }) {
            Column({ space: 12 }) { this.stateBody() }.cardLook()
            if ((this.status?.tasks.length ?? 0) > 0) { Column({ space: 12 }) { this.taskBody() }.cardLook() }
            Column({ space: 12 }) { this.spaceBody() }.cardLook()
            if (this.items.length > 0) {
              Column() {
                ForEach(this.items, (item: ServerPackage, index: number) => {
                  if (index > 0) { Divider().color(this.pal().divider) }
                  this.itemRow(item)
                }, (item: ServerPackage): string => item.workshopId)
              }.width('100%').padding({ left: 18, right: 12, top: 4, bottom: 4 }).borderRadius(20).backgroundColor(this.pal().card)
              .border({ width: 1, color: this.pal().cardBorder })
              Text(this.tr('删除服务器上的副本不影响已下载到本机的作品，需要时会重新从 Steam 获取。')).fontSize(12).lineHeight(18).fontColor(this.pal().text3).width('100%')
              WpButton({ label: this.confirming ? '再点一次，删除全部副本' : '清空服务器上的副本', kind: WpButtonKind.Ghost, buttonHeight: 44, isEnabled: this.removing.length === 0,
                onPress: (): void => { if (this.confirming) { this.remove('all'); } else { this.confirming = true; } } }).width('100%')
            } else {
              Text(this.tr('服务器上还没有作品。在详情页点“获取原始资源”后会出现在这里。')).fontSize(14).lineHeight(21).fontColor(this.pal().text3).width('100%').textAlign(TextAlign.Center)
                .padding(20)
            }
            WpButton({ label: '重新配置', kind: WpButtonKind.Secondary, buttonHeight: 46, onPress: (): void => { this.onSetup(); } }).width('100%')
          }.width('100%').padding({ left: 24, right: 24, top: 10, bottom: 28 })
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring).align(Alignment.Top)
      }
    }.width('100%').height('100%')
  }
}
