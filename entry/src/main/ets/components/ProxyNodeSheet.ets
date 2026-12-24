/**
 * ProxyNodeSheet.ets — 节点选择面板
 *
 * 只显示脱敏后的公开节点元数据，不读取节点密钥或原始服务器地址。
 */
import { AppTheme, Palette, hexToRgba, paletteFor } from '../common/Theme';
import { ProxyNodePublic } from '../model/ProxyModels';
import { proxyConfigStore } from '../services/proxy/ProxyConfigStore';
import { proxyLatencyService } from '../services/proxy/ProxyLatencyService';
import { translateAppText } from '../common/AppI18n';
import { LiquidSurface } from './liquid/GlassSurface';
import { WpSegmented } from './WpSegmented';

/** 节点列表最大高度（vp），超出后列表内滚动，避免面板占满全屏。 */
const NODE_LIST_MAX_HEIGHT: number = 430;
const NODE_FILTERS: string[] = ['全部', '可用', '异常', '当前订阅'];

@Component
export struct ProxyNodeSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop showTitle: boolean = true;
  @Prop selectedNodeName: string = '';
  /** 列表最大高度由宿主按可视高度传入，Pad/PC 居中弹窗较矮时避免把其它内容挤出面板。 */
  @Prop listMaxHeight: number = NODE_LIST_MAX_HEIGHT;
  /** 点选节点即保存并切换，不再需要单独确认。 */
  onSelect: (node: ProxyNodePublic) => void = () => {};

  @State nodes: ProxyNodePublic[] = [];
  @State isLoading: boolean = true;
  @State isMeasuring: boolean = false;
  @State selectedNodeId: string = '';
  @State selectedName: string = '';
  @State activeFilter: string = '全部';
  @State searchQuery: string = '';
  @State pendingRealtimeReload: boolean = false;
  @State latencyMessage: string = '';
  @State switchedNodeName: string = '';
  @State latencyOk: boolean = false;
  @StorageLink('proxyDataVersion') @Watch('onProxyDataVersionChange') proxyDataVersion: number = 0;
  private loadSequence: number = 0;
  private isActive: boolean = false;

  aboutToAppear(): void {
    this.isActive = true;
    this.resetRouteState();
    this.loadNodes();
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.loadSequence += 1;
    if (this.isMeasuring) {
      proxyLatencyService.cancelMeasurement();
    }
    this.nodes = [];
  }

  private onProxyDataVersionChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.isMeasuring) {
      this.pendingRealtimeReload = true;
      return;
    }
    this.loadNodes();
  }

  /** 重新展示面板时先清掉上一轮节点、筛选和测速状态。 */
  private resetRouteState(): void {
    this.loadSequence += 1;
    this.nodes = [];
    this.isLoading = true;
    this.isMeasuring = false;
    this.selectedNodeId = '';
    this.selectedName = '';
    this.activeFilter = '全部';
    this.searchQuery = '';
    this.pendingRealtimeReload = false;
    this.latencyMessage = '';
    this.switchedNodeName = '';
    this.latencyOk = false;
  }

  build() {
    // 高度随内容自适应：节点少时面板变矮，节点多时列表在上限内滚动，底部操作栏始终可见。
    Column() {
      this.headerBar()

      if (this.isLoading) {
        Column() {
          LoadingProgress()
            .width(32)
            .height(32)
            .color(this.pal().primary)
          Text(this.tr('加载节点…'))
            .fontSize(AppTheme.fontSize.body)
            .fontColor(this.pal().text3)
            .margin({ top: 8 })
        }
        .width('100%')
        .height(200)
        .justifyContent(FlexAlign.Center)
      } else if (this.nodes.length === 0) {
        Column() {
          SymbolGlyph($r('sys.symbol.bolt_fill'))
            .fontSize(32)
            .fontColor([this.pal().text3])
          Text(this.tr('暂无节点'))
            .fontSize(AppTheme.fontSize.body)
            .fontColor(this.pal().text2)
            .margin({ top: 10 })
          Text(this.tr('请先导入订阅并解析节点'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: 4 })
        }
        .width('100%')
        .height(200)
        .justifyContent(FlexAlign.Center)
      } else {
        this.nodeFilterChips()
        this.nodeSearchBar()
        this.latencyStatusBar()

        if (this.filteredNodes().length === 0) {
          this.filteredEmptyView()
        } else {
          List({ space: 8 }) {
            ForEach(this.sortedFilteredNodes(), (node: ProxyNodePublic) => {
              ListItem() {
                this.nodeGridCard(node)
              }
            }, (node: ProxyNodePublic): string => `${node.id}|${node.delayMs}|${node.name}`)
          }
          .width('100%')
          .constraintSize({ maxHeight: this.listMaxHeight })
          .padding({ left: 20, right: 20 })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
      }

    }
    .width('100%')
  }

  @Builder
  headerBar(): void {
    Row() {
      Column() {
        if (this.showTitle) {
          Text(this.tr('选择节点'))
            .fontSize(AppTheme.fontSize.bodyLarge)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
        }
        this.unifiedDelayPill()
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      // 测速放在标题行，任何弹窗高度下都可见。
      Row() {
        if (this.isMeasuring) {
          LoadingProgress().width(16).height(16).color(this.pal().onPrimary)
        } else {
          SymbolGlyph($r('sys.symbol.bolt_fill'))
            .fontSize(15)
            .fontColor([this.pal().onPrimary])
        }
        Text(this.tr(this.isMeasuring ? '测速中…' : '全部测速'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onPrimary)
          .margin({ left: 4 })
      }
      .height(44)
      .padding({ left: 12, right: 14 })
      .borderRadius(22)
      .backgroundColor(this.pal().primary)
      .opacity(!this.isMeasuring && this.nodes.length > 0 ? 1 : 0.6)
      .margin({ right: 8 })
      .accessibilityText(this.tr(this.isMeasuring ? '测速中，请稍候' : '全部测速'))
      .onClick(() => {
        if (!this.isMeasuring && this.nodes.length > 0) {
          this.measureAllNodeDelays();
        }
      })

      // 只重读本地缓存的节点，不重新下载订阅。
      Row() {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(16)
          .fontColor([this.isLoading ? this.pal().text3 : this.pal().primary])
        Text(this.tr(this.isLoading ? '加载中…' : '重新加载'))
          .fontSize(12)
          .fontColor(this.isLoading ? this.pal().text3 : this.pal().primary)
          .margin({ left: 4 })
      }
      .height(44)
      .padding({ left: 10, right: 12 })
      .borderRadius(22)
      .backgroundColor(this.pal().surface)
      .accessibilityText(this.tr(this.isLoading ? '正在加载代理节点' : '重新加载代理节点（本地缓存）'))
      .onClick(() => {
        if (!this.isLoading) {
          this.loadNodes();
        }
      })
    }
    .width('100%')
    .height(this.showTitle ? 54 : 44)
    .padding({ left: 20, right: 20 })
    .margin({ bottom: 10 })
  }

  @Builder unifiedDelayPill(): void {
    Text(this.tr(this.delaySummaryText()))
      .fontSize(12)
      .fontColor(this.pal().text2)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .margin({ top: this.showTitle ? 4 : 0 })
  }

  /** 分段筛选：四段等宽，胶囊在选项之间滑动，也可直接拖动。 */
  @Builder nodeFilterChips(): void {
    Row() {
      WpSegmented({
        labels: NODE_FILTERS,
        selected: Math.max(0, NODE_FILTERS.indexOf(this.activeFilter)),
        surface: LiquidSurface.APP,
        itemHeight: 36,
        onSelect: (index: number): void => { this.activeFilter = NODE_FILTERS[index]; },
      })
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  /** 轻量节点关键词搜索框：按节点名称、地区或协议即时过滤。 */
  @Builder nodeSearchBar(): void {
    Row() {
      Row() {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(15)
          .fontColor([this.pal().text3])
          .margin({ left: 12, right: 6 })
        TextInput({ text: this.searchQuery, placeholder: this.tr('搜索节点名称或地区') })
          .fontSize(13)
          .fontColor(this.pal().text)
          .placeholderColor(this.pal().text3)
          .backgroundColor(Color.Transparent)
          .height(38)
          .layoutWeight(1)
          .padding({ left: 0, right: 6 })
          .accessibilityText(this.tr('搜索节点名称或地区'))
          .onChange((value: string): void => {
            this.searchQuery = value;
          })
        if (this.searchQuery.length > 0) {
          Row() {
            SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
              .fontSize(16)
              .fontColor([this.pal().text3])
          }
          .width(36)
          .height(38)
          .justifyContent(FlexAlign.Center)
          .accessibilityText(this.tr('清除'))
          .onClick((): void => {
            this.searchQuery = '';
          })
        }
      }
      .width('100%')
      .height(40)
      .backgroundColor(this.pal().searchBg)
      .borderRadius(20)
      .border({ width: 1, color: this.pal().searchBorder, style: BorderStyle.Solid })
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  @Builder filteredEmptyView(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(32)
        .fontColor([this.pal().text3])
        .margin({ bottom: 10 })
      Text(this.tr('当前筛选没有节点'))
        .fontSize(AppTheme.fontSize.body)
        .fontColor(this.pal().text2)
      Text(this.tr(this.filteredEmptyMessage()))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
      Button(this.tr('显示全部'))
        .type(ButtonType.Capsule)
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().onPrimary)
        .backgroundColor(this.pal().primary)
        .height(44)
        .margin({ top: 16 })
        .accessibilityText(this.tr('显示全部代理节点'))
        .onClick(() => {
          this.activeFilter = '全部';
          this.searchQuery = '';
        })
    }
    .width('100%')
    .height(240)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 28, right: 28 })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`当前筛选${this.activeFilter}没有节点，可显示全部节点`))
  }

  private filteredEmptyMessage(): string {
    if (this.activeFilter === '可用') {
      return '先点击“全部测速”，可用节点会显示在这里。';
    }
    if (this.activeFilter === '异常') {
      return '当前测速结果没有异常节点。';
    }
    return '当前订阅或筛选条件下暂无可显示节点。';
  }

  private displayLatencyStatus(): string {
    if (this.isMeasuring) {
      return this.tr('正在启动内核并逐个测速，约需 10–20 秒…');
    }
    if (this.switchedNodeName.length > 0) {
      return `${this.tr('已切换到 ')}${this.switchedNodeName} · ${this.tr('已自动保存')}`;
    }
    return this.tr(this.latencyMessage);
  }

  @Builder latencyStatusBar(): void {
    if (this.latencyMessage.length > 0 || this.switchedNodeName.length > 0 || this.isMeasuring) {
      Row() {
      Row() {
        if (this.isMeasuring) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.pal().primary)
            .margin({ right: 8 })
        }
        Text(this.displayLatencyStatus())
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.isMeasuring ? this.pal().text2
            : (this.latencyOk ? this.pal().success : this.pal().danger))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .padding({ left: 14, right: 14, top: 9, bottom: 9 })
      .backgroundColor(this.pal().surface)
      .borderRadius(16)
      }
      // 外层留左右边距，避免 width('100%') 叠加 margin 溢出到屏幕边缘。
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 10 })
    }
  }

  /** 单列节点行：完整名称（最多两行）、协议标签、延迟/失败原因与选中标记。 */
  @Builder
  compactNodeGridCard(item: ProxyNodePublic): void {
    Row() {
      Column() {
        Text(item.type.toUpperCase())
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor(match_type_color(item.type))
      }
      .width(56)
      .height(24)
      .justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .backgroundColor(hexToRgba(match_type_color(item.type), 0.14))

      Column() {
        Text(item.name)
          .fontSize(15)
          .fontWeight(this.selectedNodeId === item.id ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.pal().text)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.safeSubscriptionName(item).length > 0) {
          Text(this.safeSubscriptionName(item))
            .fontSize(11)
            .fontColor(this.pal().text3)
            .maxLines(1)
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12, right: 10 })

      Text(this.tr(this.getDelayText(item.delayMs)))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.getDelayColor(item.delayMs))
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(10)
        .backgroundColor(hexToRgba(this.getDelayColor(item.delayMs), 0.12))

      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(22)
          .height(22)
          .borderRadius(11)
          .backgroundColor(this.selectedNodeId === item.id ? this.pal().primary : 'rgba(0,0,0,0)')
          .border({
            width: 2,
            color: this.selectedNodeId === item.id ? this.pal().primary : this.pal().cardBorder,
            style: BorderStyle.Solid,
          })
        if (this.selectedNodeId === item.id) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(13)
            .fontColor([this.pal().onPrimary])
        }
      }
      .width(28)
      .height(28)
      .margin({ left: 10 })
    }
    .width('100%')
    .constraintSize({ minHeight: 60 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(18)
    .backgroundColor(this.selectedNodeId === item.id ? hexToRgba(this.pal().primary, 0.10) : this.pal().card)
    .border({ width: 1, color: this.selectedNodeId === item.id ? this.pal().primary : this.pal().cardBorder, style: BorderStyle.Solid })
    .accessibilityGroup(true)
    .accessibilityText(`${item.name}，${item.type.toUpperCase()}，${this.tr(this.getDelayText(item.delayMs))}，${this.tr(this.selectedNodeId === item.id ? '已选中' : '点击选择')}`)
    .onClick(() => {
      if (this.selectedNodeId === item.id) {
        return;
      }
      this.selectedNodeId = item.id;
      this.selectedName = item.name;
      this.latencyOk = true;
      this.switchedNodeName = item.name;
      this.latencyMessage = '';
      this.onSelect(item);
    })
  }

  @Builder
  nodeGridCard(item: ProxyNodePublic): void {
    this.compactNodeGridCard(item)
  }

  private async loadNodes(): Promise<void> {
    if (!this.isActive) {
      return;
    }
    if (this.isMeasuring) {
      this.pendingRealtimeReload = true;
      return;
    }
    this.loadSequence += 1;
    const requestSequence: number = this.loadSequence;
    this.isLoading = true;
    try {
      const nodes: ProxyNodePublic[] = await proxyConfigStore.getNodes();
      if (!this.isActive || requestSequence !== this.loadSequence) {
        return;
      }
      this.nodes = nodes;
      if (this.nodes.length > 0) {
        const savedNode = this.nodes.find((node: ProxyNodePublic) => node.id === this.selectedNodeId) ??
          this.nodes.find((node: ProxyNodePublic) => node.selected) ??
          this.nodes.find((node: ProxyNodePublic) => node.name === this.selectedNodeName) ?? this.nodes[0];
        this.selectedNodeId = savedNode.id;
        this.selectedName = savedNode.name;
      } else {
        this.selectedNodeId = '';
        this.selectedName = '';
      }
    } catch (_e) {
      if (!this.isActive || requestSequence !== this.loadSequence) {
        return;
      }
      this.nodes = [];
      this.selectedNodeId = '';
      this.selectedName = '';
    }
    if (this.isActive && requestSequence === this.loadSequence) {
      this.isLoading = false;
    }
  }

  private markSelectedNodePendingTest(): void {
    this.nodes = this.nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: node.id === this.selectedNodeId ? 0 : node.delayMs,
        selected: node.selected,
        subscriptionId: node.subscriptionId,
        subscriptionName: node.subscriptionName,
      };
    });
  }

  private async measureAllNodeDelays(): Promise<void> {
    if (!this.isActive || this.isMeasuring) {
      return;
    }
    const requestSequence: number = this.loadSequence + 1;
    this.loadSequence = requestSequence;
    this.isMeasuring = true;
    this.latencyMessage = '';
    this.switchedNodeName = '';
    this.latencyOk = false;
    this.nodes = this.nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
      return {
        id: node.id,
        name: node.name,
        runtimeName: node.runtimeName ?? node.name,
        type: node.type,
        serverMasked: node.serverMasked,
        port: node.port,
        delayMs: 0,
        selected: node.selected,
        subscriptionId: node.subscriptionId,
        subscriptionName: node.subscriptionName,
      };
    });
    try {
      const measuredNodes: ProxyNodePublic[] = await proxyLatencyService.measureAllNodes(
        (progress: Record<string, number>): void => {
          if (!this.isActive || requestSequence !== this.loadSequence) {
            return;
          }
          // 每测完一批立即增量刷新界面，无需等全部节点结束才更新。
          this.nodes = this.nodes.map((node: ProxyNodePublic): ProxyNodePublic => {
            const updatedDelay: number | undefined = progress[node.id];
            if (updatedDelay === undefined || updatedDelay === node.delayMs) {
              return node;
            }
            return {
              id: node.id,
              name: node.name,
              runtimeName: node.runtimeName ?? node.name,
              type: node.type,
              serverMasked: node.serverMasked,
              port: node.port,
              delayMs: updatedDelay,
              selected: node.selected,
              subscriptionId: node.subscriptionId,
              subscriptionName: node.subscriptionName,
            };
          });
        },
      );
      if (!this.isActive || requestSequence !== this.loadSequence) {
        return;
      }
      this.nodes = measuredNodes;
      const savedNode = this.nodes.find((node: ProxyNodePublic): boolean => node.id === this.selectedNodeId) ??
        this.nodes.find((node: ProxyNodePublic): boolean => node.selected);
      if (savedNode) {
        this.selectedNodeId = savedNode.id;
        this.selectedName = savedNode.name;
      }
      this.latencyOk = this.measuredDelayCount() > 0;
      this.latencyMessage = `测速完成：正常 ${this.measuredDelayCount()}，异常 ${this.abnormalDelayCount()}`;
    } catch (_e) {
      if (!this.isActive || requestSequence !== this.loadSequence) {
        return;
      }
      try {
        const fallbackNodes: ProxyNodePublic[] = await proxyConfigStore.getNodes();
        if (!this.isActive || requestSequence !== this.loadSequence) {
          return;
        }
        this.nodes = fallbackNodes;
        this.latencyOk = false;
        this.latencyMessage = '测速失败，请检查订阅配置或代理核心状态';
      } catch (_fallbackError) {
        if (!this.isActive || requestSequence !== this.loadSequence) {
          return;
        }
        this.latencyOk = false;
        this.latencyMessage = '测速失败，节点状态暂时无法读取，请稍后重试';
      }
    }
    if (!this.isActive || requestSequence !== this.loadSequence) {
      return;
    }
    this.isMeasuring = false;
    if (this.pendingRealtimeReload) {
      this.pendingRealtimeReload = false;
      await this.loadNodes();
    }
  }

  private safeSubscriptionName(item: ProxyNodePublic): string {
    return String(item.subscriptionName ?? '');
  }

  private filteredNodes(): ProxyNodePublic[] {
    let base: ProxyNodePublic[] = this.nodes;
    if (this.activeFilter === '可用') {
      base = this.nodes.filter((node: ProxyNodePublic): boolean => node.delayMs > 0);
    } else if (this.activeFilter === '异常') {
      base = this.nodes.filter((node: ProxyNodePublic): boolean => node.delayMs < 0);
    } else if (this.activeFilter === '当前订阅') {
      const selectedNode = this.nodes.find((node: ProxyNodePublic): boolean => node.id === this.selectedNodeId);
      const selectedSubscriptionId = selectedNode ? String(selectedNode.subscriptionId ?? '') : '';
      if (selectedSubscriptionId.length > 0) {
        base = this.nodes.filter((node: ProxyNodePublic): boolean => String(node.subscriptionId ?? '') === selectedSubscriptionId);
      }
    }
    const keyword: string = this.searchQuery.trim().toLowerCase();
    if (keyword.length === 0) {
      return base;
    }
    return base.filter((node: ProxyNodePublic): boolean => {
      return node.name.toLowerCase().indexOf(keyword) >= 0 ||
        node.type.toLowerCase().indexOf(keyword) >= 0 ||
        this.safeSubscriptionName(node).toLowerCase().indexOf(keyword) >= 0;
    });
  }

  /** 测过速后按“可用延迟从低到高 → 待测 → 异常”排序，最快节点排在最上面。 */
  private sortedFilteredNodes(): ProxyNodePublic[] {
    const rank = (delay: number): number => delay > 0 ? delay : (delay === 0 ? 1000000 : 2000000 - delay);
    return this.filteredNodes().slice().sort((a: ProxyNodePublic, b: ProxyNodePublic): number =>
      rank(a.delayMs) - rank(b.delayMs));
  }

  private delaySummaryText(): string {
    if (this.nodes.length === 0) {
      return '暂无节点';
    }
    const measured = this.measuredDelayCount();
    const abnormal = this.abnormalDelayCount();
    if (measured === 0) {
      return abnormal > 0 ? `${this.nodes.length} 个节点 · 异常 ${abnormal}` : `${this.nodes.length} 个节点 · 未测速`;
    }
    const abnormalText = abnormal > 0 ? ` · 异常 ${abnormal}` : '';
    return `${this.nodes.length} 个节点 · 已测 ${measured}${abnormalText} · 最佳 ${this.bestDelayMs()}ms · 平均 ${this.averageDelayMs()}ms`;
  }

  private measuredDelayCount(): number {
    let count = 0;
    for (let i = 0; i < this.nodes.length; i++) {
      if (this.nodes[i].delayMs > 0) {
        count++;
      }
    }
    return count;
  }

  private abnormalDelayCount(): number {
    let count = 0;
    for (let i = 0; i < this.nodes.length; i++) {
      if (this.nodes[i].delayMs < 0) {
        count++;
      }
    }
    return count;
  }

  private bestDelayMs(): number {
    let best = 0;
    for (let i = 0; i < this.nodes.length; i++) {
      const delay = this.nodes[i].delayMs;
      if (delay > 0 && (best === 0 || delay < best)) {
        best = delay;
      }
    }
    return best;
  }

  private averageDelayMs(): number {
    let total = 0;
    let count = 0;
    for (let i = 0; i < this.nodes.length; i++) {
      const delay = this.nodes[i].delayMs;
      if (delay > 0) {
        total += delay;
        count++;
      }
    }
    if (count === 0) {
      return 0;
    }
    return Math.round(total / count);
  }

  private getDelayText(delay: number): string {
    if (delay === undefined || delay < 0) {
      if (delay === -3) {
        return 'DNS 失败';
      }
      return delay === -2 ? '超时' : '异常';
    }
    if (delay === 0) {
      return '待测';
    }
    return `${delay}ms`;
  }

  private getDelayColor(delay: number): string {
    if (delay === undefined || delay === 0) {
      return this.pal().text3;
    }
    if (delay < 0) {
      return this.pal().danger;
    }
    if (delay <= 250) {
      return this.pal().success;
    }
    if (delay <= 600) {
      return this.pal().editColor;
    }
    return this.pal().danger;
  }

  private typeColor(nodeType: string): string {
    return match_type_color(nodeType);
  }
}

function match_type_color(nodeType: string): string {
  switch (nodeType.toLowerCase()) {
    case 'ss': return '#34C759';
    case 'ssr': return '#5AC8FA';
    case 'vmess': return '#FF9500';
    case 'vless': return '#AF52DE';
    case 'trojan': return '#FF3B30';
    case 'tuic': return '#FFD60A';
    case 'hysteria': return '#FF6B6B';
    case 'hysteria2': return '#E8A5B0';
    case 'anytls': return '#06B6D4';
    default: return '#6E6E73';
  }
}
