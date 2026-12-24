/**
 * ProxySubscriptionSheet.ets — 代理订阅添加/管理面板。
 *
 * 添加和管理是两个独立 sheet 内容，不在弹窗内部再做 Tab。
 * 完整订阅 URL 只在输入态短暂持有，保存交给 Asset Store Kit。
 */
import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppTheme, Palette, hexToRgba, paletteFor } from '../common/Theme';
import {
  ProxySubscriptionImportResult,
  ProxySubscriptionRefreshAllResult,
  proxySubscriptionService,
} from '../services/proxy/ProxySubscriptionService';
import { ProxySubscriptionPublic } from '../model/ProxyModels';
import { translateAppText } from '../common/AppI18n';

/** 自定义更新间隔滚轮档位（分钟），范围与 parseRefreshIntervalDraft 的 5–10080 一致。 */
const REFRESH_MINUTE_OPTIONS: string[] = [
  '5', '10', '15', '20', '30', '45', '60', '90', '120', '180', '240', '300', '360',
  '480', '600', '720', '900', '1080', '1440', '2160', '2880', '4320', '7200', '10080',
];

@Component
export struct ProxySubscriptionAddSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  /** 面板内容区最大高度，支持宿主按 Pad/PC 可视窗口高度自适应收敛。 */
  @Prop listMaxHeight: number = 620;
  onImported: (result: ProxySubscriptionImportResult) => void = () => {};

  @State url: string = '';
  @State name: string = '';
  @State urlError: string = '';
  @State isImporting: boolean = false;
  @State importMessage: string = '';
  @State importOk: boolean = false;
  @State refreshIntervalMinutes: number = 720;
  @State disableUpdate: boolean = false;
  @State autoUpdate: boolean = true;
  @State refreshIntervalMinutesDraft: string = '720';
  private importSequence: number = 0;
  private isActive: boolean = false;

  aboutToAppear(): void {
    this.isActive = true;
    this.importSequence += 1;
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.importSequence += 1;
    this.isImporting = false;
  }

  build() {
    // 整体可滚动：键盘弹起时仍能滚到“导入并解析”按钮。
    Scroll() {
      Column() {
        this.clashAddConfigHeader()

        // 订阅链接：最重要的输入放在最上方，右侧提供系统安全粘贴按钮（无需剪贴板权限）。
        Row() {
          TextInput({ text: this.url, placeholder: this.tr('粘贴订阅链接 https://…') })
            .fontSize(AppTheme.fontSize.body)
            .fontColor(this.pal().text)
            .placeholderColor(this.pal().text3)
            .backgroundColor(Color.Transparent)
            .layoutWeight(1)
            .height(52)
            .padding({ left: 16, right: 8 })
            .enabled(!this.isImporting)
            .enterKeyType(EnterKeyType.Done)
            .accessibilityText(this.tr(this.url.length > 0 ? '订阅 URL，已填写，内容已隐藏' : '订阅 URL，输入订阅链接'))
            .onChange((v: string) => {
              this.url = this.sanitizeSubscriptionUrl(v);
              this.urlError = '';
              this.importMessage = '';
            })
            .onSubmit(() => {
              this.handleImport();
            })
          if (this.url.length > 0) {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                .fontSize(17)
                .fontColor([this.pal().text3])
            }
            .width(40)
            .height(44)
            .justifyContent(FlexAlign.Center)
            .accessibilityText(this.tr('清除订阅链接'))
            .onClick(() => {
              this.url = '';
              this.urlError = '';
              this.importMessage = '';
            })
          } else {
            // 安全控件不支持 margin，用外层容器留边距。
            Row() {
              PasteButton({ text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
                .fontSize(13)
                .fontColor(this.pal().onPrimary)
                .backgroundColor(this.pal().primary)
                .height(34)
                .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.pasteFromClipboard();
                  }
                })
            }
            .padding({ right: 9 })
          }
        }
        .width('100%')
        .height(56)
        .backgroundColor(this.pal().searchBg)
        .borderRadius(28)
        .border({
          width: 1,
          color: this.urlError.length > 0 ? this.pal().danger : this.pal().searchBorder,
          style: BorderStyle.Solid,
        })
        .margin({ bottom: 8 })

        Row() {
          Text(this.tr(this.urlError.length > 0 ? this.urlError : this.subscriptionHostPreview()))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.urlError.length > 0 ? this.pal().danger : this.pal().text3)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row() {
            SymbolGlyph($r('sys.symbol.lock_fill'))
              .fontSize(11)
              .fontColor([this.pal().success])
              .margin({ right: 3 })
            Text(this.tr('本机安全保存'))
              .fontSize(10)
              .fontColor(this.pal().success)
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.pal().surface)
          .borderRadius(10)
        }
        .width('100%')
        .padding({ left: 6, right: 2 })
        .margin({ bottom: 18 })

        this.fieldLabel('名称（可选）')
        TextInput({ text: this.name, placeholder: this.tr('我的订阅') })
          .fontSize(AppTheme.fontSize.body)
          .fontColor(this.pal().text)
          .placeholderColor(this.pal().text3)
          .backgroundColor(this.pal().searchBg)
          .borderRadius(26)
          .border({ width: 1, color: this.pal().searchBorder, style: BorderStyle.Solid })
          .height(52)
          .padding({ left: 16, right: 16 })
          .width('100%')
          .enabled(!this.isImporting)
          .accessibilityText(this.tr(this.name.length > 0 ? '配置名，已填写' : '配置名，输入订阅显示名称'))
          .onChange((v: string) => {
            this.name = v;
          })
          .margin({ bottom: 18 })

        this.clashUpdateSettingsCard()

        // 状态条直接读取 @State（不经 @Builder 按值传参），导入中/失败/成功都会实时刷新。
        if (this.isImporting || this.importMessage.length > 0) {
          Row() {
            if (this.isImporting) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(this.pal().primary)
                .margin({ right: 8 })
            } else {
              SymbolGlyph(this.importOk ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.exclamationmark_circle_fill'))
                .fontSize(16)
                .fontColor([this.importOk ? this.pal().success : this.pal().danger])
                .margin({ right: 8 })
            }
            Text(this.tr(this.isImporting ? '正在下载并解析订阅…' : this.importMessage))
              .fontSize(AppTheme.fontSize.caption)
              .lineHeight(18)
              .fontColor(this.isImporting ? this.pal().text2
                : (this.importOk ? this.pal().success : this.pal().danger))
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .backgroundColor(this.isImporting || this.importOk
            ? this.pal().surface
            : hexToRgba(this.pal().danger, 0.08))
          .borderRadius(16)
          .margin({ bottom: 12 })
          .accessibilityText(this.tr(this.isImporting ? '正在下载并解析订阅' : this.importMessage))
        }

        Button(this.tr(this.isImporting ? '解析中…' : '导入并解析'))
          .fontSize(AppTheme.fontSize.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onPrimary)
          .backgroundColor(this.pal().primary)
          .type(ButtonType.Capsule)
          .height(50)
          .width('100%')
          .enabled(!this.isImporting && this.url.length > 0)
          .opacity(!this.isImporting && this.url.length > 0 ? 1 : 0.5)
          .accessibilityText(this.tr(this.isImporting ? '正在解析订阅，请稍候' : '导入并解析订阅'))
          .onClick(() => {
            this.handleImport();
          })

        Text(this.tr('订阅链接加密保存在本机，节点密钥不写入普通配置，也不会上传。'))
          .fontSize(11)
          .lineHeight(16)
          .fontColor(this.pal().text3)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: 12 })
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 24 })
    }
    .width('100%')
    .constraintSize({ maxHeight: this.listMaxHeight })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  @Builder fieldLabel(label: string): void {
    Text(this.tr(label))
      .fontSize(13)
      .fontColor(this.pal().text2)
      .width('100%')
      .padding({ left: 6 })
      .margin({ bottom: 8 })
  }

  @Builder clashAddConfigHeader(): void {
    Row() {
      Column() {
        SymbolGlyph($r('sys.symbol.link'))
          .fontSize(20)
          .fontColor([this.pal().primary])
      }
      .width(40)
      .height(40)
      .borderRadius(12)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(hexToRgba(this.pal().primary, 0.13))
      Column() {
        Text(this.tr('从订阅链接导入'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Text(this.tr('支持 Clash YAML 和常见 base64 订阅，仅加速本 App'))
          .fontSize(11)
          .fontColor(this.pal().text3)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
    }
    .width('100%')
    .margin({ bottom: 18 })
  }

  @Builder refreshIntervalChip(label: string, value: number): void {
    Text(this.tr(label))
      .fontSize(13)
      .fontWeight(this.refreshChipSelected(value) ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.refreshChipSelected(value) ? this.pal().onPrimary : this.pal().text2)
      .layoutWeight(1)
      .height(36)
      .textAlign(TextAlign.Center)
      .borderRadius(18)
      .backgroundColor(this.refreshChipSelected(value) ? this.pal().primary : Color.Transparent)
      .responseRegion({ x: 0, y: -4, width: '100%', height: 44 })
      .enabled(!this.isImporting)
      .accessibilityText(this.tr(this.refreshChipSelected(value) ? `${label}，已选中` : `${label}，点击选择`))
      .onClick(() => {
        if (!this.isImporting) {
          this.disableUpdate = value === 0;
          this.autoUpdate = value > 0;
          this.refreshIntervalMinutes = value;
          this.refreshIntervalMinutesDraft = value > 0 ? `${value}` : '';
        }
      })
  }

  /** 自动更新：左侧快捷档位，右侧分钟滚轮可自定义任意档位（单位 mins）。 */
  @Builder clashUpdateSettingsCard(): void {
    Column() {
      Row() {
        Text(this.tr('自动更新'))
          .fontSize(13)
          .fontColor(this.pal().text2)
          .layoutWeight(1)
        Text(this.tr(this.disableUpdate || !this.autoUpdate ? '仅手动刷新' : `每 ${this.refreshIntervalMinutes} 分钟`))
          .fontSize(12)
          .fontColor(this.pal().primary)
      }
      .width('100%')
      .padding({ left: 6, right: 6 })
      .margin({ bottom: 8 })

      Row() {
        Column() {
          Row() {
            this.refreshIntervalChip('手动', 0)
            this.refreshIntervalChip('6 小时', 360)
          }
          .width('100%')
          .height(42)
          Row() {
            this.refreshIntervalChip('12 小时', 720)
            this.refreshIntervalChip('24 小时', 1440)
          }
          .width('100%')
          .height(42)
          .margin({ top: 6 })
        }
        .layoutWeight(1)
        .padding(4)
        .borderRadius(20)
        .backgroundColor(this.pal().surface)

        Row() {
          TextPicker({ range: REFRESH_MINUTE_OPTIONS, selected: this.refreshPickerIndex() })
            .canLoop(false)
            .defaultPickerItemHeight(30)
            .width(78)
            .height(98)
            .enabled(!this.isImporting)
            .selectedTextStyle({ color: this.pal().primary, font: { size: 18, weight: FontWeight.Medium } })
            .textStyle({ color: this.pal().text3, font: { size: 13 } })
            .disappearTextStyle({ color: this.pal().text3, font: { size: 11 } })
            .accessibilityText(this.tr(`自定义更新间隔，当前 ${this.refreshIntervalMinutes} 分钟`))
            .onChange((value: string | string[]) => {
              const text: string = Array.isArray(value) ? (value[0] ?? '') : value;
              const minutes: number = Number(text);
              if (!this.isImporting && Number.isFinite(minutes) && minutes > 0) {
                this.disableUpdate = false;
                this.autoUpdate = true;
                this.refreshIntervalMinutes = minutes;
                this.refreshIntervalMinutesDraft = `${minutes}`;
              }
            })
          Text(this.tr('mins'))
            .fontSize(12)
            .fontColor(this.pal().text2)
            .margin({ left: 2 })
        }
        .height(98)
        .padding({ left: 6, right: 10 })
        .margin({ left: 8 })
        .borderRadius(20)
        .backgroundColor(this.pal().surface)
        .opacity(this.disableUpdate || !this.autoUpdate ? 0.55 : 1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .margin({ bottom: 18 })
  }

  /** 滚轮选中项：精确匹配档位，否则取最接近的档位。 */
  private refreshPickerIndex(): number {
    const current: number = this.refreshIntervalMinutes > 0 ? this.refreshIntervalMinutes : 720;
    let best: number = 0;
    for (let i: number = 0; i < REFRESH_MINUTE_OPTIONS.length; i++) {
      if (Math.abs(Number(REFRESH_MINUTE_OPTIONS[i]) - current) <
        Math.abs(Number(REFRESH_MINUTE_OPTIONS[best]) - current)) {
        best = i;
      }
    }
    return best;
  }

  private refreshChipSelected(value: number): boolean {
    if (value === 0) {
      return this.disableUpdate || !this.autoUpdate;
    }
    return this.autoUpdate && !this.disableUpdate && this.refreshIntervalMinutes === value;
  }

  /** 安全粘贴按钮授权后读取剪贴板文本，只保留 http(s) 链接。 */
  private pasteFromClipboard(): void {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      board.getData().then((data: pasteboard.PasteData): void => {
        if (!this.isActive) {
          return;
        }
        const text: string = this.sanitizeSubscriptionUrl(data.getPrimaryText() ?? '');
        if (!this.isValidUrl(text)) {
          this.urlError = '剪贴板里没有 http/https 订阅链接';
          return;
        }
        this.url = text;
        this.urlError = '';
        this.importMessage = '';
      }).catch((): void => {
        if (this.isActive) {
          this.urlError = '读取剪贴板失败，请手动粘贴';
        }
      });
    } catch (_error) {
      this.urlError = '读取剪贴板失败，请手动粘贴';
    }
  }

  private async handleImport(): Promise<void> {
    if (!this.isActive || this.isImporting) {
      return;
    }
    const safeUrl = this.sanitizeSubscriptionUrl(this.url);
    if (!this.isValidUrl(safeUrl)) {
      this.urlError = '请输入有效的 URL (http/https)';
      return;
    }
    this.urlError = '';
    this.importMessage = '';
    this.importOk = false;
    this.isImporting = true;
    const operationSequence: number = this.importSequence + 1;
    this.importSequence = operationSequence;
    try {
      const result = await proxySubscriptionService.importSubscription(
        this.name.trim().length > 0 ? this.name.trim() : '我的订阅',
        safeUrl,
        this.effectiveRefreshIntervalMinutes(),
      );
      if (!this.isActive || operationSequence !== this.importSequence) {
        return;
      }
      this.importOk = result.ok;
      this.importMessage = result.message;
      this.onImported(result);
      if (result.ok) {
        this.url = '';
        this.name = '';
      }
    } catch (_error) {
      // 不记录或展示原始异常文本，避免泄露订阅链接或敏感路径。
      hilog.error(0x0010, 'ProxySubSheet', 'subscription import threw');
      if (!this.isActive || operationSequence !== this.importSequence) {
        return;
      }
      this.importOk = false;
      this.importMessage = '订阅导入失败，请稍后重试';
    } finally {
      if (this.isActive && operationSequence === this.importSequence) {
        this.isImporting = false;
      }
    }
  }

  private sanitizeSubscriptionUrl(value: string): string {
    return value.trim().replace(/\s+/g, '');
  }

  private isValidUrl(value: string): boolean {
    return value.startsWith('http://') || value.startsWith('https://');
  }

  private parseRefreshIntervalDraft(): number {
    const parsed = Number(this.refreshIntervalMinutesDraft);
    if (!Number.isFinite(parsed) || parsed <= 0) {
      return 720;
    }
    return Math.max(5, Math.min(10080, Math.round(parsed)));
  }

  private effectiveRefreshIntervalMinutes(): number {
    if (this.disableUpdate || !this.autoUpdate) {
      return 0;
    }
    return this.parseRefreshIntervalDraft();
  }

  private subscriptionHostPreview(): string {
    const safeUrl = this.sanitizeSubscriptionUrl(this.url);
    if (safeUrl.length === 0) {
      return '粘贴链接后仅在本机解析';
    }
    const withoutProtocol = safeUrl.replace(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//, '');
    const hostWithMaybePort = withoutProtocol.split('/')[0].split('?')[0].split('#')[0];
    const host = hostWithMaybePort.split('@').pop()?.split(':')[0] ?? hostWithMaybePort;
    if (host.length <= 6) {
      return `订阅源：${host.length > 0 ? '***' : '未识别'}`;
    }
    return `订阅源：${host.substring(0, 3)}***${host.substring(host.length - 3)}`;
  }
}

@Component
export struct ProxySubscriptionManageSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop listMaxHeight: number = 430;
  onChanged: () => void = () => {};

  @State isRefreshing: boolean = false;
  @State isLoading: boolean = true;
  @State isDeleteBusy: boolean = false;
  @State isRenaming: boolean = false;
  @State actionMessage: string = '';
  @State actionOk: boolean = false;
  @State subscriptions: ProxySubscriptionPublic[] = [];
  @State selectedSubscriptionIds: string[] = [];
  @State selectionMode: boolean = false;
  @State editingSubscriptionId: string = '';
  @State editingName: string = '';
  @State refreshUrlSubscriptionId: string = '';
  @State refreshUrlDraft: string = '';
  @State secureUrlIds: string[] = [];
  @State pendingRealtimeReload: boolean = false;
  @State refreshingSubscriptionId: string = '';
  @State subscriptionRenderVersion: number = 0;
  @StorageLink('proxyDataVersion') @Watch('onProxyDataVersionChange') proxyDataVersion: number = 0;
  private operationSequence: number = 0;
  private isActive: boolean = false;

  aboutToAppear(): void {
    this.isActive = true;
    this.operationSequence += 1;
    this.isLoading = true;
    this.actionMessage = '';
    this.actionOk = false;
    this.subscriptions = [];
    this.selectedSubscriptionIds = [];
    this.selectionMode = false;
    this.editingSubscriptionId = '';
    this.editingName = '';
    this.refreshUrlSubscriptionId = '';
    this.refreshUrlDraft = '';
    this.secureUrlIds = [];
    this.pendingRealtimeReload = false;
    this.refreshingSubscriptionId = '';
    this.loadSubscriptions();
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.operationSequence += 1;
    this.isRefreshing = false;
    this.isDeleteBusy = false;
    this.isRenaming = false;
    this.refreshingSubscriptionId = '';
    this.isLoading = false;
  }

  private onProxyDataVersionChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.isBusy()) {
      this.pendingRealtimeReload = true;
      return;
    }
    this.loadSubscriptions();
  }

  build() {
    Column() {
      this.manageToolbar()
      this.messageBar()

      if (this.isLoading && this.subscriptions.length === 0) {
        Column() {
          LoadingProgress()
            .width(30)
            .height(30)
            .color(this.pal().primary)
          Text(this.tr('正在读取订阅配置…'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: 8 })
        }
        .width('100%')
        .height(118)
        .justifyContent(FlexAlign.Center)
      } else if (this.subscriptions.length === 0) {
        // 用外层容器留左右边距，避免 width('100%') 叠加 margin 产生水平溢出。
        Column() {
          Column() {
            Text(this.tr('还没有订阅'))
              .fontSize(AppTheme.fontSize.body)
              .fontColor(this.pal().text)
            Text(this.tr('先返回设置页点击“添加订阅”。'))
              .fontSize(AppTheme.fontSize.caption)
              .fontColor(this.pal().text3)
              .margin({ top: 6 })
          }
          .width('100%')
          .height(118)
          .backgroundColor(this.pal().card)
          .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
          .borderRadius(AppTheme.radius.md)
          .justifyContent(FlexAlign.Center)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12 })
      } else {
        List({ space: 8 }) {
          ForEach(this.subscriptions, (sub: ProxySubscriptionPublic) => {
            ListItem() {
              this.clashConfigCard(sub)
            }
          }, (sub: ProxySubscriptionPublic): string => `${sub.id}_${this.subscriptionRenderVersion}`)
        }
        // 高度随订阅数量自适应，超过上限再滚动，避免一个订阅时下方大片留白。
        .constraintSize({ maxHeight: this.listMaxHeight })
        .width('100%')
        .padding({ left: 20, right: 20 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .padding({ bottom: 22 })
  }

  @Builder manageToolbar(): void {
    Column() {
      Row() {
        Text(this.tr(`${this.subscriptions.length} 个订阅`))
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.pal().text3)
          .layoutWeight(1)
        if (this.subscriptions.length > 0) {
          this.toolbarAction(this.selectionMode ? '取消多选' : '多选', this.pal().primary, () => {
            this.toggleSelectionMode();
          })
          Blank().width(8)
          this.toolbarAction(this.isRefreshing ? '刷新中' : '刷新全部', this.isBusy() ? this.pal().text3 : this.pal().primary, () => {
            if (!this.isBusy()) {
              this.handleRefreshAll();
            }
          })
        }
      }
      .width('100%')

      if (this.selectionMode) {
        Row() {
          Text(this.tr(this.selectedSubscriptionIds.length === this.subscriptions.length ? '取消全选' : '全选'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().primary)
            .height(44)
            .textAlign(TextAlign.Center)
            .accessibilityText(this.tr(this.selectedSubscriptionIds.length === this.subscriptions.length ? '取消全选订阅' : '全选订阅'))
            .onClick(() => {
              this.toggleSelectAll();
            })
          Text(this.tr(`已选 ${this.selectedSubscriptionIds.length}`))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .layoutWeight(1)
            .margin({ left: 12 })
          Text(this.tr('删除所选'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.selectedSubscriptionIds.length > 0 ? this.pal().danger : this.pal().text3)
            .height(44)
            .textAlign(TextAlign.Center)
            .accessibilityText(this.tr(this.selectedSubscriptionIds.length > 0 ? '删除所选订阅' : '删除所选订阅，当前不可用'))
            .onClick(() => {
              if (this.selectedSubscriptionIds.length > 0 && !this.isBusy()) {
                this.handleDeleteSelected();
              }
            })
        }
        .width('100%')
        .padding({ top: 10 })
      }
    }
    .width('100%')
      .padding({ left: 20, right: 20, bottom: 8 })
  }

  @Builder toolbarAction(label: string, color: string, action: () => void): void {
    Text(this.tr(label))
      .fontSize(AppTheme.fontSize.caption)
      .fontColor(color)
      .height(36)
      .padding({ left: 14, right: 14 })
      .textAlign(TextAlign.Center)
      .backgroundColor(this.pal().surface)
      .borderRadius(18)
      .responseRegion({ x: 0, y: -4, width: '100%', height: 44 })
      .accessibilityText(this.tr(label))
      .onClick(() => {
        action();
      })
  }

  @Builder compactClashConfigCard(sub: ProxySubscriptionPublic): void {
    Column() {
      Row() {
        if (this.selectionMode) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.isSelected(sub.id)) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(13)
                .fontColor([this.pal().onPrimary])
            }
          }
            .width(22)
            .height(22)
            .backgroundColor(this.isSelected(sub.id) ? this.pal().primary : this.pal().surface)
            .border({ width: 1, color: this.isSelected(sub.id) ? this.pal().primary : this.pal().cardBorder, style: BorderStyle.Solid })
            .borderRadius(11)
            .margin({ right: 10 })
            .accessibilityText(`${this.safeName(sub)}，${this.tr(this.isSelected(sub.id) ? '已选中' : '点击选择')}`)
            .onClick(() => {
              this.toggleSelected(sub.id);
            })
        }

        Column() {
          if (this.editingSubscriptionId === sub.id) {
            Row() {
              TextInput({ text: this.editingName, placeholder: sub.name })
                .fontSize(AppTheme.fontSize.body)
                .fontColor(this.pal().text)
                .backgroundColor(this.pal().searchBg)
                .borderRadius(AppTheme.radius.sm)
                .height(44)
                .layoutWeight(1)
                .onChange((v: string) => {
                  this.editingName = v;
                })
              this.inlineAction('保存', this.pal().primary, () => {
                this.handleRename(sub.id);
              })
              this.inlineAction('取消', this.pal().text3, () => {
                this.editingSubscriptionId = '';
                this.editingName = '';
              })
            }
          } else {
            Row() {
              Text(this.safeName(sub))
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.pal().text)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              this.configCheckedMark(sub)
            }
          }

          Text(this.tr(`${sub.nodeCount} 个节点 · ${this.refreshPolicyLabel(sub)} · 更新于 ${this.formatTime(sub.lastUpdatedAt)}`))
            .fontSize(12)
            .fontColor(this.pal().text3)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 3 })

          if (this.shouldShowAttention(sub)) {
            Row() {
              Text(this.tr(this.attentionText(sub)))
                .fontSize(10)
                .fontColor(this.statusColor(sub))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .margin({ top: 4 })
          }

          Row() {
            if (this.isSubscriptionRefreshing(sub.id)) {
              LoadingProgress()
                .width(14)
                .height(14)
                .color(this.pal().primary)
                .margin({ right: 6 })
            }
            Text(this.tr(this.safeSubscriptionStatus(sub)))
              .fontSize(11)
              .fontColor(this.statusColor(sub))
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor(this.pal().surface)
              .borderRadius(AppTheme.radius.xs)
          }
          .margin({ top: 5 })

          this.configRefreshProgress(sub)

          if (!this.selectionMode && this.editingSubscriptionId !== sub.id) {
            // 操作胶囊允许自动换行，窄屏或英文模式下不会溢出裁切。
            Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
              this.inlineAction('编辑名称', this.pal().primary, () => {
                this.editingSubscriptionId = sub.id;
                this.editingName = this.safeName(sub);
              })
              this.inlineAction('刷新订阅', this.hasSecureUrl(sub.id) ? this.pal().primary : this.pal().text3, () => {
                this.handleRefreshSubscription(sub.id);
              })
              this.inlineAction('粘贴链接刷新', this.pal().text3, () => {
                this.refreshUrlSubscriptionId = this.refreshUrlSubscriptionId === sub.id ? '' : sub.id;
                this.refreshUrlDraft = '';
              })
              this.inlineAction('删除', this.pal().danger, () => {
                this.handleDeleteOne(sub.id);
              })
            }
            .width('100%')
            .margin({ top: 5 })
          }

          if (this.refreshUrlSubscriptionId === sub.id) {
            Row({ space: 6 }) {
              TextInput({ text: this.refreshUrlDraft, placeholder: this.tr('重新粘贴订阅链接') })
                .fontSize(AppTheme.fontSize.caption)
                .fontColor(this.pal().text)
                .placeholderColor(this.pal().text3)
                .backgroundColor(this.pal().searchBg)
                .borderRadius(AppTheme.radius.sm)
                .height(44)
                .layoutWeight(1)
                .onChange((v: string) => {
                  this.refreshUrlDraft = this.sanitizeSubscriptionUrl(v);
                })
              PasteButton({ text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
                .fontSize(12)
                .fontColor(this.pal().onPrimary)
                .backgroundColor(this.pal().primary)
                .height(34)
                .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.pasteRefreshUrlFromClipboard();
                  }
                })
              this.inlineAction('刷新', this.pal().primary, () => {
                this.handleRefreshWithUrl(sub);
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ top: 5 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width(this.subscriptionCardWidth())
    .padding({ left: 16, right: 14, top: 14, bottom: 12 })
    .backgroundColor(this.pal().card)
    .border({ width: 1, color: this.isSelected(sub.id) ? this.pal().primary : this.pal().cardBorder, style: BorderStyle.Solid })
    .borderRadius(22)
  }

  @Builder clashConfigCard(sub: ProxySubscriptionPublic): void {
    Row() {
      this.compactClashConfigCard(sub)
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder configCheckedMark(sub: ProxySubscriptionPublic): void {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width(28)
        .height(28)
        .borderRadius(14)
        .backgroundColor(this.cardChecked(sub) ? this.pal().primary : 'rgba(0,0,0,0)')
        .border({
          width: 2,
          color: this.cardChecked(sub) ? this.pal().primary : this.pal().cardBorder,
          style: BorderStyle.Solid,
        })
      if (this.cardChecked(sub)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(16)
          .fontColor([this.pal().onPrimary])
      }
    }
    .width(32)
    .height(32)
    .margin({ left: 10 })
  }

  @Builder configRefreshProgress(sub: ProxySubscriptionPublic): void {
    Stack({ alignContent: Alignment.Start }) {
      Column()
        .height(3)
        .width('100%')
        .borderRadius(2)
        .backgroundColor(this.pal().surface)
      Column()
        .height(3)
        .width(`${this.configRefreshProgressValue(sub)}%`)
        .borderRadius(3)
        .backgroundColor(this.statusColor(sub))
    }
    .width('100%')
    .height(4)
    .margin({ top: 7 })
  }

  /** 卡片内操作：低调的胶囊按钮，视觉高 30vp，触控热区 44vp。 */
  @Builder inlineAction(label: string, color: string, action: () => void): void {
    Text(this.tr(label))
      .fontSize(12)
      .fontColor(color)
      .height(44)
      .padding({ left: 12, right: 12 })
      .textAlign(TextAlign.Center)
      .backgroundColor(hexToRgba(color.startsWith('#') ? color : this.pal().primary, 0.10))
      .borderRadius(15)
      .margin({ right: 6, top: 7, bottom: 7 })
      .constraintSize({ maxHeight: 30 })
      .responseRegion({ x: 0, y: -7, width: '100%', height: 44 })
      .accessibilityText(this.tr(label))
      .onClick(() => {
        if (!this.isBusy()) {
          action();
        }
      })
  }

  /** 直接读取 @State：@Builder 按值传参不会随状态刷新，曾导致提示永远不出现。 */
  @Builder messageBar(): void {
    if (this.actionMessage.length > 0 || this.isBusy()) {
      Row() {
      Row() {
        if (this.isBusy()) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.pal().primary)
            .margin({ right: 8 })
        }
        Text(this.tr(this.actionMessage))
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.isBusy() ? this.pal().text2 : (this.actionOk ? this.pal().success : this.pal().danger))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .padding({ left: 14, right: 14, top: 9, bottom: 9 })
      .backgroundColor(this.pal().surface)
      .borderRadius(16)
      .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 10 })
    }
  }

  /** 安全粘贴控件授权后读取剪贴板中的 http(s) 链接填入刷新输入框。 */
  private pasteRefreshUrlFromClipboard(): void {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      board.getData().then((data: pasteboard.PasteData): void => {
        if (!this.isActive) {
          return;
        }
        const text: string = this.sanitizeSubscriptionUrl(data.getPrimaryText() ?? '');
        if (!this.isValidUrl(text)) {
          this.actionOk = false;
          this.actionMessage = '剪贴板里没有 http/https 订阅链接';
          return;
        }
        this.refreshUrlDraft = text;
        this.actionMessage = '';
      }).catch((): void => {
        if (this.isActive) {
          this.actionOk = false;
          this.actionMessage = '读取剪贴板失败，请手动粘贴';
        }
      });
    } catch (_error) {
      this.actionOk = false;
      this.actionMessage = '读取剪贴板失败，请手动粘贴';
    }
  }

  private async handleRefreshSubscription(id: string): Promise<void> {
    if (!this.isActive || this.isBusy()) {
      return;
    }
    if (!this.hasSecureUrl(id)) {
      this.actionOk = false;
      this.actionMessage = '缺少安全 URL，请粘贴链接刷新';
      return;
    }
    this.isRefreshing = true;
    const operationSequence: number = this.operationSequence;
    this.refreshingSubscriptionId = id;
    this.actionOk = false;
    this.actionMessage = '正在刷新订阅...';
    try {
      const result = await proxySubscriptionService.refreshSubscriptionById(id);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = result.ok;
      this.actionMessage = result.message;
      await this.loadSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.onChanged();
    } catch (_e) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = false;
      this.actionMessage = '刷新订阅失败';
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRefreshing = false;
        this.refreshingSubscriptionId = '';
      }
    }
    if (this.isCurrentOperation(operationSequence)) {
      await this.reloadAfterBusy();
    }
  }

  private async handleRefreshWithUrl(sub: ProxySubscriptionPublic): Promise<void> {
    if (!this.isActive || this.isBusy()) {
      return;
    }
    const safeUrl = this.sanitizeSubscriptionUrl(this.refreshUrlDraft);
    if (!this.isValidUrl(safeUrl)) {
      this.actionOk = false;
      this.actionMessage = '请输入有效的订阅链接';
      return;
    }
    this.isRefreshing = true;
    const operationSequence: number = this.operationSequence;
    this.refreshingSubscriptionId = sub.id;
    this.actionOk = false;
    this.actionMessage = '正在使用新链接刷新...';
    try {
      const result = await proxySubscriptionService.refreshSubscription(sub.id, this.safeName(sub), safeUrl, sub.refreshIntervalMinutes);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = result.ok;
      this.actionMessage = result.message;
      if (result.ok) {
        this.refreshUrlSubscriptionId = '';
        this.refreshUrlDraft = '';
      }
      await this.loadSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.onChanged();
    } catch (_e) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = false;
      this.actionMessage = '使用链接刷新失败';
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRefreshing = false;
        this.refreshingSubscriptionId = '';
      }
    }
    if (this.isCurrentOperation(operationSequence)) {
      await this.reloadAfterBusy();
    }
  }

  private async handleRefreshAll(): Promise<void> {
    if (!this.isActive || this.isBusy()) {
      return;
    }
    this.isRefreshing = true;
    const operationSequence: number = this.operationSequence;
    this.refreshingSubscriptionId = '__all__';
    this.actionOk = false;
    this.actionMessage = '正在刷新全部订阅...';
    try {
      const result: ProxySubscriptionRefreshAllResult = await proxySubscriptionService.refreshAllSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = result.failed === 0;
      this.actionMessage = result.message;
      await this.loadSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.onChanged();
    } catch (_e) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = false;
      this.actionMessage = '刷新全部订阅失败';
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRefreshing = false;
        this.refreshingSubscriptionId = '';
      }
    }
    if (this.isCurrentOperation(operationSequence)) {
      await this.reloadAfterBusy();
    }
  }

  private async handleRename(id: string): Promise<void> {
    if (!this.isActive || this.isBusy()) {
      return;
    }
    const safeName = this.editingName.trim();
    if (safeName.length === 0) {
      this.actionOk = false;
      this.actionMessage = '订阅名称不能为空';
      return;
    }
    this.isRenaming = true;
    const operationSequence: number = this.operationSequence;
    try {
      const ok = await proxySubscriptionService.renameSubscription(id, safeName);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = ok;
      this.actionMessage = ok ? '订阅名称已更新' : '订阅名称更新失败';
      this.editingSubscriptionId = '';
      this.editingName = '';
      await this.loadSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.onChanged();
    } catch (_e) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = false;
      this.actionMessage = '订阅名称更新失败';
    } finally {
      // 无论成功还是抛错都必须释放重命名锁，防止管理面板永久卡死。
      if (this.isCurrentOperation(operationSequence)) {
        this.isRenaming = false;
      }
    }
    if (this.isCurrentOperation(operationSequence)) {
      await this.reloadAfterBusy();
    }
  }

  private async handleDeleteOne(id: string): Promise<void> {
    await this.deleteIds([id]);
  }

  private async handleDeleteSelected(): Promise<void> {
    await this.deleteIds(this.selectedSubscriptionIds);
  }

  private async deleteIds(ids: string[]): Promise<void> {
    if (!this.isActive || this.isBusy() || ids.length === 0) {
      return;
    }
    this.isDeleteBusy = true;
    const operationSequence: number = this.operationSequence;
    this.actionOk = false;
    this.actionMessage = '正在删除订阅...';
    try {
      await proxySubscriptionService.deleteSubscriptions(ids);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = true;
      this.actionMessage = `已删除 ${ids.length} 个订阅`;
      this.selectedSubscriptionIds = [];
      this.selectionMode = false;
      await this.loadSubscriptions();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.onChanged();
    } catch (_e) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.actionOk = false;
      this.actionMessage = '删除订阅失败';
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isDeleteBusy = false;
      }
    }
    if (this.isCurrentOperation(operationSequence)) {
      await this.reloadAfterBusy();
    }
  }

  private async loadSubscriptions(): Promise<void> {
    if (!this.isActive) {
      return;
    }
    const requestSequence: number = this.operationSequence;
    this.isLoading = true;
    try {
      const latest = await proxySubscriptionService.getSubscriptions();
      const secureUrlIds: string[] = await this.loadSecureUrlIds(latest);
      if (!this.isCurrentOperation(requestSequence)) {
        return;
      }
      this.subscriptions = latest.slice();
      this.selectedSubscriptionIds = this.selectedSubscriptionIds.filter((id: string): boolean =>
        latest.some((sub: ProxySubscriptionPublic): boolean => sub.id === id));
      if (latest.length === 0) {
        this.selectionMode = false;
        this.editingSubscriptionId = '';
        this.refreshUrlSubscriptionId = '';
      }
      this.secureUrlIds = secureUrlIds;
      this.subscriptionRenderVersion++;
      this.isLoading = false;
    } catch (_e) {
      if (!this.isCurrentOperation(requestSequence)) {
        return;
      }
      this.subscriptions = [];
      this.secureUrlIds = [];
      this.subscriptionRenderVersion++;
      this.isLoading = false;
    }
  }

  private async reloadAfterBusy(): Promise<void> {
    if (!this.isActive) {
      return;
    }
    this.pendingRealtimeReload = false;
    await this.loadSubscriptions();
    if (this.isActive) {
      this.onChanged();
    }
  }

  private async loadSecureUrlIds(subscriptions: ProxySubscriptionPublic[]): Promise<string[]> {
    const ids: string[] = [];
    for (let i = 0; i < subscriptions.length; i++) {
      const id = subscriptions[i].id;
      if (await proxySubscriptionService.hasSecureSubscriptionUrl(id)) {
        ids.push(id);
      }
    }
    return ids;
  }

  private toggleSelectionMode(): void {
    this.selectionMode = !this.selectionMode;
    if (!this.selectionMode) {
      this.selectedSubscriptionIds = [];
    }
  }

  private toggleSelected(id: string): void {
    if (this.selectedSubscriptionIds.includes(id)) {
      this.selectedSubscriptionIds = this.selectedSubscriptionIds.filter((item: string): boolean => item !== id);
      return;
    }
    this.selectedSubscriptionIds = this.selectedSubscriptionIds.concat([id]);
  }

  private toggleSelectAll(): void {
    if (this.selectedSubscriptionIds.length === this.subscriptions.length) {
      this.selectedSubscriptionIds = [];
      return;
    }
    this.selectedSubscriptionIds = this.subscriptions.map((sub: ProxySubscriptionPublic): string => sub.id);
  }

  private isSelected(id: string): boolean {
    return this.selectedSubscriptionIds.includes(id);
  }

  private isBusy(): boolean {
    return this.isRefreshing || this.isDeleteBusy || this.isRenaming;
  }

  private isCurrentOperation(sequence: number): boolean {
    return this.isActive && sequence === this.operationSequence;
  }

  private isSubscriptionRefreshing(id: string): boolean {
    return this.refreshingSubscriptionId === '__all__' || this.refreshingSubscriptionId === id;
  }

  private subscriptionCardWidth(): string {
    return '100%';
  }

  private hasSecureUrl(id: string): boolean {
    return this.secureUrlIds.includes(id);
  }

  private cardChecked(sub: ProxySubscriptionPublic): boolean {
    if (this.selectionMode) {
      return this.isSelected(sub.id);
    }
    return this.hasSecureUrl(sub.id) && this.safeSubscriptionStatus(sub).indexOf('失败') < 0;
  }

  private configRefreshProgressValue(sub: ProxySubscriptionPublic): number {
    if (!this.hasSecureUrl(sub.id)) {
      return 18;
    }
    if (this.isSubscriptionRefreshing(sub.id)) {
      return 72;
    }
    const status = this.safeSubscriptionStatus(sub);
    if (status.indexOf('失败') >= 0) {
      return 32;
    }
    if (sub.nodeCount > 0) {
      return 100;
    }
    return 56;
  }

  private secureUrlStatus(id: string): string {
    return this.hasSecureUrl(id) ? 'URL 已安全保存' : '缺少安全 URL';
  }

  private compactMetaLine(sub: ProxySubscriptionPublic): string {
    return `${this.safeHost(sub)} · ${this.formatTime(sub.lastUpdatedAt)} · ${this.refreshPolicyLabel(sub)}`;
  }

  private refreshPolicyLabel(sub: ProxySubscriptionPublic): string {
    const interval = Number(sub.refreshIntervalMinutes ?? 720);
    if (interval <= 0) {
      return '手动刷新';
    }
    if (interval % 1440 === 0) {
      return `${interval / 1440} 天刷新`;
    }
    if (interval % 60 === 0) {
      return `${interval / 60} 小时刷新`;
    }
    return `${interval} 分钟刷新`;
  }

  private shouldShowAttention(sub: ProxySubscriptionPublic): boolean {
    const status = this.safeSubscriptionStatus(sub);
    return !this.hasSecureUrl(sub.id) || status.indexOf('失败') >= 0 || status.indexOf('需要') >= 0;
  }

  private attentionText(sub: ProxySubscriptionPublic): string {
    if (!this.hasSecureUrl(sub.id)) {
      return this.secureUrlStatus(sub.id);
    }
    const message = String(sub.lastMessage ?? '');
    return message.length > 0 ? message : this.safeSubscriptionStatus(sub);
  }

  private statusColor(sub: ProxySubscriptionPublic): string {
    const status = this.safeSubscriptionStatus(sub);
    if (status.indexOf('失败') >= 0 || status.indexOf('需要') >= 0) {
      return this.pal().danger;
    }
    return this.pal().success;
  }

  private safeName(sub: ProxySubscriptionPublic): string {
    const name = String(sub.name ?? '');
    return name.length > 0 ? name : '我的订阅';
  }

  private safeHost(sub: ProxySubscriptionPublic): string {
    const host = String(sub.urlHostMasked ?? '');
    return host.length > 0 ? host : '未知';
  }

  private safeSubscriptionStatus(sub: ProxySubscriptionPublic): string {
    return String(sub.lastStatus ?? '').length > 0 ? String(sub.lastStatus ?? '') : '未刷新';
  }

  private sanitizeSubscriptionUrl(value: string): string {
    return value.trim().replace(/\s+/g, '');
  }

  private isValidUrl(value: string): boolean {
    return value.startsWith('http://') || value.startsWith('https://');
  }

  private formatTime(value: number): string {
    if (value <= 0) {
      return '未更新';
    }
    const d = new Date(value);
    return `${d.getMonth() + 1}/${d.getDate()} ${this.pad2(d.getHours())}:${this.pad2(d.getMinutes())}`;
  }

  private pad2(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }
}
