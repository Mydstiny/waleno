/**
 * SearchPage.ets — Workshop 壁纸搜索页
 *
 * 功能:
 *   - 搜索框 + 500ms 防抖
 *   - 类型标签筛选 (全部/视频/场景/图片)
 *   - 2 列瀑布网格
 *   - 滚动到底部自动加载下一页
 *   - 状态覆盖: loading / error / empty / result
 *
 * ArkTS strict mode: 禁止 any
 */
import { MistStage } from '../common/MistTransition';
import { FeaturedCarousel } from '../components/FeaturedCarousel';
import { journeySheetHeight, journeySheetWidth, SetupJourney } from '../components/journey/SetupJourney';
import { AppTheme, currentPalette, hexToRgba, Palette, paletteFor } from '../common/Theme';
import { WallpaperItem, SearchResult, isWorkshopLinkInput, workshopReferenceId } from '../model/WallpaperItem';
import { ApiClient, getBackendBaseUrl, getSteamCommunityBaseUrl } from '../services/ApiClient';
import { isNetworkAvailable, NetworkWatcher } from '../services/NetworkStatus';
import { WallpaperGrid } from '../components/WallpaperGrid';
import { WpStateView } from '../components/WpStateView';
import { SkeletonGrid } from '../components/SkeletonLoader';
import { WpStateKind, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { WpPage } from '../components/WpPage';
import {
  HdsNavigation,
  HdsNavigationTitleMode,
  hdsMaterial,
  ScrollEffectType,
} from '@kit.UIDesignKit';
import { curves } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ToastSheet } from '../components/ToastSheet';
import {
  buildWorkshopBrowseCacheKey,
  readWorkshopBrowseCache,
  saveWorkshopBrowseCacheSync,
} from '../services/WorkshopBrowseCache';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0003;
const TAG = 'SearchPage';

/** 搜索防抖延迟 (毫秒) */
const DEBOUNCE_MS: number = 500;
const FLOATING_TAB_BAR_CLEARANCE: number = 100;
const END_HINT_DURATION_MS: number = 2000;

/** 类型筛选项 */
interface TypeFilter {
  label: string;
  value: string; // 空字符串 = 全部, 对应 tags 参数
}

const TYPE_FILTERS: TypeFilter[] = [
  { label: '全部', value: '' },
  { label: '视频', value: 'video' },
  { label: '音频', value: 'audio' },
  { label: '场景', value: 'scene' },
  { label: 'Web', value: 'web' },
  { label: '图片', value: 'image' },
];

/** 浏览排序：steam 为 Workshop browsesort，backend 为后端 sort 参数。 */
interface SortOption {
  label: string;
  steam: string;
  backend: string;
}

const SORT_OPTIONS: SortOption[] = [
  { label: '热门', steam: 'trend', backend: 'trend' },
  { label: '最新', steam: 'mostrecent', backend: 'recent' },
  { label: '最多订阅', steam: 'totaluniquesubscribers', backend: 'popular' },
];
/** 顶部精选的作品数。 */
const FEATURED_COUNT: number = 5;
const REFRESH_HINT_DURATION_MS: number = 2200;
const REFRESH_INDICATOR_HEIGHT: number = 56;

/** 搜索状态枚举 */
/** 标题栏下方搜索行：行高与下边距（vp）。 */
const SEARCH_HEADER_ROW_HEIGHT: number = 42;
const SEARCH_HEADER_BOTTOM_GAP: number = 8;
/** 本次进程内是否已播放过加速就绪动画（AppStorage 键，进程重启自然清空）。 */
const PROXY_CAPSULE_READY_SHOWN: string = 'proxyCapsuleReadyShown';
/** HDS 单行（MINI）标题栏高度（vp），列表顶部按此留白，首行卡片正好接在搜索行下方。 */
const HDS_MINI_TITLE_HEIGHT: number = 56;

enum SearchState {
  IDLE,     // 初始/未搜索
  LOADING,  // 加载中
  RESULT,   // 有结果
  EMPTY,    // 无结果
  REFERENCE, // 等待确认作品链接
  ERROR,    // 出错
}

enum FooterState {
  NONE,
  LOADING,
  FAILED,
  END,
}

@Component
export struct SearchPage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  /** 搜索文本 (双向绑定) */
  @State searchText: string = '';
  /** 当前选中的类型筛选索引；筛选通过底部面板选择，不占用主导航 Tab。 */
  @State selectedTypeIndex: number = 0;
  @State selectedSortIndex: number = 0;
  /** 下拉刷新结果提示（如“已是最新”），短暂显示在搜索行下方。 */
  @State refreshHint: string = '';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }
  /** 结果网格的滚动控制器，绑定到 HdsNavigation 标题栏驱动滚动模糊。 */
  private gridScroller: Scroller = new Scroller();
  /** 搜索状态 */
  @State state: SearchState = SearchState.IDLE;
  @State private showNetworkGuide: boolean = false;
  @State private pageWidth: number = 0;
  @State private pageHeight: number = 0;
  /** 搜索结果列表 */
  @State items: WallpaperItem[] = [];
  /** 下一页 cursor */
  @State nextCursor: string = '';
  /** 错误消息 */
  @State errorMessage: string = '';
  /** 是否正在加载更多 */
  @State loadingMore: boolean = false;
  @State footerState: FooterState = FooterState.NONE;
  @State showNoticeSheet: boolean = false;
  @State showTypeFilterSheet: boolean = false;
  @State noticeTitle: string = '提示';
  @State noticeMessage: string = '';
  @State visibleItemCount: number = 0;
  @State isRefreshing: boolean = false;
  @StorageProp('contentEveryoneOnly') @Watch('onContentFilterChange') everyoneOnly: boolean = true;
  @StorageProp('steamCommunityBaseUrl') @Watch('onSteamSourceChange') steamCommunityBaseUrl: string = '';
  @StorageProp('apiBaseUrl') @Watch('onSteamSourceChange') apiBaseUrl: string = '';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  /** 应用内加速运行时，来源标签说明请求经代理而非直连。 */
  @StorageProp('proxyEnabled') @Watch('onProxyEnabledChange') proxyEnabled: boolean = false;
  /** 加速启动阶段：starting / ready / failed，由 ProxyRuntimeService 写入。 */
  @StorageProp('proxyStartPhase') @Watch('onProxyStartPhaseChange') proxyStartPhase: string = '';
  @State proxyCapsuleVisible: boolean = false;
  @State proxyCapsuleMode: string = 'starting';
  /** 对勾动画：圆点缩放与对勾描线进度（0→1）。 */
  @State checkCircleScale: number = 0;
  @State checkProgress: number = 0;
  private checkAnimTimer: number = -1;
  private capsuleHideTimer: number = -1;
  /** 搜索防抖定时器 */
  private debounceTimer: number = -1;
  private revealTimer: number = -1;
  private endHintTimer: number = -1;
  private refreshHintTimer: number = -1;
  private refreshInFlight: boolean = false;
  private activeRefreshSequence: number = 0;
  private suppressNextSearchChange: boolean = false;
  private requestSequence: number = 0;
  private resultCacheKey: string = '';
  @State private snapshotTime: string = '';
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** 当前结果是否来自 Steam 直连；状态变化需要驱动来源提示重绘。 */
  @State isDirectSource: boolean = true;
  /** 网络不可用时使用有界本地结果；必须与实时来源明确区分。 */
  @State isCachedSource: boolean = false;
  /** 设备当前没有可用网络；用于区分“离线”与“Steam 不可达”两种失败态。 */
  @State isOffline: boolean = false;
  private networkWatcher: NetworkWatcher = new NetworkWatcher();

  aboutToAppear(): void {
    this.isActive = true;
    this.backgroundPaused = this.appInBackground;
    this.isOffline = !isNetworkAvailable();
    if (this.proxyStartPhase === 'starting' && AppStorage.get<boolean>(PROXY_CAPSULE_READY_SHOWN) !== true) {
      this.proxyCapsuleMode = 'starting';
      this.proxyCapsuleVisible = true;
    }
    this.networkWatcher.start(
      (): void => this.onNetworkAvailable(),
      (): void => this.onNetworkLost(),
    );
    // 启动时直接加载 Steam Workshop 公共热门壁纸。
    if (!this.appInBackground) {
      this.loadTrending();
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.backgroundPaused = false;
    this.requestSequence++;
    this.loadingMore = false;
    this.refreshInFlight = false;
    this.isRefreshing = false;
    this.showTypeFilterSheet = false;
    this.networkWatcher.stop();
    this.clearProxyCapsuleTimers();
    this.clearTimers();
  }

  private clearProxyCapsuleTimers(): void {
    if (this.checkAnimTimer !== -1) {
      clearInterval(this.checkAnimTimer);
      this.checkAnimTimer = -1;
    }
    if (this.capsuleHideTimer !== -1) {
      clearTimeout(this.capsuleHideTimer);
      this.capsuleHideTimer = -1;
    }
  }

  private onProxyStartPhaseChange(): void {
    if (!this.isActive) {
      return;
    }
    // 本次启动已展示过“加速已就绪”：订阅刷新、测速、切节点等后台重启内核时不再重播启动动画。
    if (AppStorage.get<boolean>(PROXY_CAPSULE_READY_SHOWN) === true && !this.proxyCapsuleVisible) {
      return;
    }
    this.clearProxyCapsuleTimers();
    if (this.proxyStartPhase === 'starting') {
      this.proxyCapsuleMode = 'starting';
      this.checkCircleScale = 0;
      this.checkProgress = 0;
      this.proxyCapsuleVisible = true;
      return;
    }
    if (!this.proxyCapsuleVisible) {
      // 没有展示过“启动中”（例如在其它页面切换开关）就不额外打扰。
      return;
    }
    if (this.proxyStartPhase === 'ready') {
      this.proxyCapsuleMode = 'ready';
      AppStorage.setOrCreate<boolean>(PROXY_CAPSULE_READY_SHOWN, true);
      this.playCheckAnimation();
      this.scheduleCapsuleHide(1700);
    } else if (this.proxyStartPhase === 'failed') {
      this.proxyCapsuleMode = 'failed';
      this.scheduleCapsuleHide(2600);
    }
  }

  /** Apple 风格对勾：圆点弹性放大，随后对勾一笔描出（逐帧推进描线进度，ease-out）。 */
  private playCheckAnimation(): void {
    this.checkCircleScale = 0;
    this.checkProgress = 0;
    animateTo({ duration: 420, curve: curves.springMotion(0.35, 0.62) }, (): void => {
      this.checkCircleScale = 1;
    });
    const startAt: number = Date.now() + 140;
    const duration: number = 320;
    this.checkAnimTimer = setInterval((): void => {
      const t: number = Math.min(1, Math.max(0, (Date.now() - startAt) / duration));
      this.checkProgress = 1 - Math.pow(1 - t, 3);
      if (t >= 1 && this.checkAnimTimer !== -1) {
        clearInterval(this.checkAnimTimer);
        this.checkAnimTimer = -1;
      }
    }, 16);
  }

  private scheduleCapsuleHide(delayMs: number): void {
    this.capsuleHideTimer = setTimeout((): void => {
      this.capsuleHideTimer = -1;
      this.proxyCapsuleVisible = false;
    }, delayMs);
  }

  /**
   * 启动时自动恢复加速约需数秒，首个直连请求可能已在代理就绪前发出并被阻断；
   * 加速一就绪，若仍在加载、失败或显示缓存，就经代理重新加载。
   */
  private onProxyEnabledChange(): void {
    if (!this.isActive || this.appInBackground || !this.proxyEnabled) {
      return;
    }
    if (this.state === SearchState.LOADING || this.state === SearchState.ERROR || this.isCachedSource) {
      this.doSearch();
    }
  }

  /** 网络恢复：离线失败页或离线缓存结果自动重新加载。 */
  private onNetworkAvailable(): void {
    if (!this.isActive || !this.isOffline) {
      return;
    }
    this.isOffline = false;
    if (this.appInBackground) {
      return;
    }
    if (this.state === SearchState.ERROR || this.isCachedSource) {
      this.doSearch();
    }
  }

  private onNetworkLost(): void {
    if (!this.isActive) {
      return;
    }
    // Wi-Fi 与蜂窝切换时会先收到 lost，再确认一次是否真的没有默认网络。
    this.isOffline = !isNetworkAvailable();
  }

  /** 离线时不发请求（避免直连与后端兜底各等一次超时），直接展示缓存或离线态。 */
  private async applyOfflineFallback(requestSequence: number, cacheKey: string): Promise<void> {
    this.isOffline = true;
    const cached: SearchResult | null = await readWorkshopBrowseCache(cacheKey);
    if (requestSequence !== this.requestSequence) {
      return;
    }
    if (cached !== null) {
      this.isDirectSource = false;
      this.isCachedSource = true;
      this.applySearchResult(cached, cacheKey);
      return;
    }
    this.errorMessage = '';
    this.state = SearchState.ERROR;
  }

  private onContentFilterChange(): void {
    if (this.isActive && !this.appInBackground) {
      this.doSearch();
    }
  }

  /** 更换 Workshop 地址后，旧来源的游标不能继续用于分页。 */
  private onSteamSourceChange(): void {
    if (this.isActive && !this.appInBackground) {
      this.doSearch();
    }
  }

  /**
   * 切到后台不取消进行中的搜索、分页和渐进显示，结果与滚动位置保持原样；
   * 回到前台只在“从未加载”“上次失败”或联网状态下的缓存兜底时重新请求，已有实时结果不被替换。
   */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      this.backgroundPaused = true;
      return;
    }
    if (!this.backgroundPaused) {
      return;
    }
    this.backgroundPaused = false;
    this.isOffline = !isNetworkAvailable();
    if (this.state === SearchState.IDLE) {
      this.loadTrending();
    } else if (this.resultCacheKey !== this.currentCacheKey()) {
      this.doSearch();
    } else if (this.state === SearchState.ERROR || (this.isCachedSource && !this.isOffline)) {
      this.refreshCurrent();
    }
  }

  /** 加载热门壁纸 */
  private async loadTrending(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const requestSequence: number = this.requestSequence + 1;
    this.requestSequence = requestSequence;
    this.state = SearchState.LOADING;
    this.items = [];
    this.visibleItemCount = 0;
    this.nextCursor = '';
    this.loadingMore = false;
    this.footerState = FooterState.NONE;
    this.refreshInFlight = false;
    this.isRefreshing = false;
    this.isCachedSource = false;
    const sort: SortOption = this.currentSort();
    const tags: string[] = this.currentTags();
    const cacheKey: string = this.currentCacheKey(tags);
    if (!isNetworkAvailable()) {
      await this.applyOfflineFallback(requestSequence, cacheKey);
      return;
    }
    this.isOffline = false;
    this.showSnapshotWhileLoading(requestSequence, cacheKey).catch((): void => {});

    try {
      const result: SearchResult = await ApiClient.trendingDirect(1, tags, sort.steam);
      if (requestSequence !== this.requestSequence) {
        return;
      }
      this.isDirectSource = true;
      this.isCachedSource = false;
      saveWorkshopBrowseCacheSync(cacheKey, result);
      this.applySearchResult(result, cacheKey);
      return;
    } catch (directError) {
      hilog.warn(DOMAIN, TAG, 'Direct Steam trending failed, falling back to backend');
    }
    // 已被更新的请求（如加速就绪后重新加载）取代时，不再继续后端兜底。
    if (requestSequence !== this.requestSequence) {
      return;
    }

    try {
      const result: SearchResult = await ApiClient.search('', sort.backend, '*', 24, tags);
      if (requestSequence !== this.requestSequence) {
        return;
      }
      this.isDirectSource = false;
      this.isCachedSource = false;
      saveWorkshopBrowseCacheSync(cacheKey, result);
      this.applySearchResult(result, cacheKey);
    } catch (backendError) {
      if (requestSequence !== this.requestSequence) {
        return;
      }
      const cached: SearchResult | null = await readWorkshopBrowseCache(cacheKey);
      if (requestSequence !== this.requestSequence) {
        return;
      }
      if (cached !== null) {
        this.isDirectSource = false;
        this.isCachedSource = true;
        this.applySearchResult(cached, cacheKey);
        return;
      }
      hilog.warn(DOMAIN, TAG, 'Backend trending fallback failed');
      this.errorMessage = '无法获取 Steam Workshop 热门壁纸。请确认手机网络能访问当前 Workshop 访问源，或在设置中改为可用镜像/自建反代。';
      this.state = SearchState.ERROR;
    }
  }

  private applySearchResult(result: SearchResult, cacheKey: string): void {
    this.resultCacheKey = cacheKey;
    const cachedAt: number = result.cachedAt ?? 0;
    this.snapshotTime = cachedAt > 0 ? new Date(cachedAt).toLocaleTimeString() : '';
    this.errorMessage = '';
    this.loadingMore = false;
    this.footerState = FooterState.NONE;
    this.nextCursor = this.isCachedSource ? '' : result.nextCursor;
    if (result.items.length === 0) {
      this.items = [];
      this.visibleItemCount = 0;
      this.state = SearchState.EMPTY;
      return;
    }
    this.items = result.items;
    this.state = SearchState.RESULT;
    this.revealItems(0, this.items.length);
  }

  build() {
    // 使用 HDS 官方导航标题栏：大标题“发现”+ 标题下方的搜索/筛选行，
    // 滚动时由系统沉浸渐变模糊和沉浸光感材质处理顶栏，与底部 HdsTabs 浮动栏同一套材质。
    Column() {
    // 引导弹窗单独挂载：同一节点只能绑定一个半模态。
    Column().width(0).height(0)
      .bindSheet($$this.showNetworkGuide, this.networkGuide(), {
        height: journeySheetHeight(this.currentBreakpoint, this.pageHeight), width: journeySheetWidth(this.currentBreakpoint, this.pageWidth),
        preferType: this.currentBreakpoint === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
        dragBar: this.currentBreakpoint === 'sm', showClose: false, backgroundColor: this.pal().bg,
      })
    HdsNavigation() {
      WpPage({ padded: true, reserveBottom: false, reserveTop: false }) {
        Stack({ alignContent: Alignment.Top }) {
        Column() {
          // 列表内容在标题栏下方滚动（由系统渐变模糊透出），非列表状态直接让出标题栏高度。
          if (this.state !== SearchState.RESULT) {
            Column().width('100%').height(this.headerInset())
          }
          // 内容区
          if (this.state === SearchState.IDLE) {
            this.idleView()
          } else if (this.state === SearchState.LOADING) {
            this.loadingView()
          } else if (this.state === SearchState.REFERENCE) {
            WpStateView({
              kind: WpStateKind.Empty,
              title: 'Workshop 作品链接',
              message: workshopReferenceId(this.searchText).length > 0
                ? '打开作品后可查看详情和可用的获取方式。' : '请输入 Steam 社区作品详情页链接或作品编号。',
              actionLabel: workshopReferenceId(this.searchText).length > 0 ? '打开作品' : '',
              onAction: (): void => this.submitSearch(),
            })
          } else if (this.state === SearchState.EMPTY) {
            this.emptyView()
          } else if (this.state === SearchState.ERROR) {
            this.errorView()
          } else {
            this.resultView()
          }
        }
        .width('100%')
        .height('100%')

        // 加速器启动状态胶囊：浮在搜索行下方，不拦截列表触摸。
        if (this.proxyCapsuleVisible) {
          Column() {
            this.proxyStartCapsule()
          }
          .width('100%')
          .padding({ top: this.headerInset() + 6 })
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.Transparent)
          .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -10 }))
            .animation({ duration: 260, curve: Curve.FastOutSlowIn }))
        }
        }
        .width('100%')
        .height('100%')
      }
    }
    .titleBar({
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.IMMERSIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
        },
      },
      content: {
        // 官方标题置空，由 stackBuilder 在同一行放置“发现”、搜索框和筛选按钮；
        // 背景材质与滚动渐变模糊仍由系统标题栏负责。
        title: { mainTitle: '', mainTitleAccessibilityText: this.tr('发现') },
        stackBuilder: this.searchHeaderRow,
      },
      // 标题栏材质铺进状态栏，标题行自行避让状态栏；顶部不再出现一条纯底色截断。
      avoidLayoutSafeArea: true,
    })
    .titleMode(HdsNavigationTitleMode.MINI)
    .hideBackButton(true)
    .mode(NavigationMode.Stack)
    .bindToScrollable([this.gridScroller])
    // 标题栏覆盖状态栏后由 HDS 管理状态栏颜色：始终按深浅色使用可读的文字色。
    .systemBarStyle({ statusBarContentColor: this.statusBarContentColor() },
      { statusBarContentColor: this.statusBarContentColor() })
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    }
    // 导航铺满到屏幕顶部：标题栏材质覆盖状态栏，内容顶部留白计入状态栏高度（headerInset）。
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    .onAreaChange((_old: Area, next: Area): void => { this.pageWidth = Number(next.width); this.pageHeight = Number(next.height); })
    .backgroundColor(this.pal().bg)
    .bindSheet($$this.showNoticeSheet, this.noticeSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.4)',
      onDisappear: () => {
        this.showNoticeSheet = false;
      },
    })
  }

  // ==================== 搜索框 ====================

  @Builder
  searchBar(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(20)
        .fontColor([this.pal().text2])
        .margin({ left: AppTheme.spacing.sm, right: AppTheme.spacing.sm })

      TextInput({ text: this.searchText, placeholder: this.tr('搜索壁纸、作品编号或链接') })
        .fontSize(AppTheme.fontSize.body)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(Color.Transparent)
        .border({ width: 0 })
        .layoutWeight(1)
        .height(AppTheme.btnMd)
        .enterKeyType(EnterKeyType.Search)
        .onChange((value: string) => {
          if (this.suppressNextSearchChange && value === this.searchText) {
            this.suppressNextSearchChange = false;
            return;
          }
          this.suppressNextSearchChange = false;
          this.searchText = value;
          this.onSearchTextChanged(value);
        })
        .onSubmit(() => this.submitSearch())

      if (/^\d+$/.test(this.searchText.trim()) && workshopReferenceId(this.searchText).length > 0) {
        Button(this.tr('打开作品')).height(32).fontSize(13)
          .onClick(() => this.submitSearch())
      }

      // 清除按钮
      if (this.searchText.length > 0) {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(16)
            .fontColor([this.pal().text2])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .accessibilityText(this.tr('清除搜索内容'))
        .onClick(() => {
          this.suppressNextSearchChange = true;
          this.searchText = '';
          this.doSearch();
          })
      }
    }
    .layoutWeight(1)
    .height(SEARCH_HEADER_ROW_HEIGHT)
    .backgroundColor(hexToRgba(this.pal().surfaceSolid, 0.72))
    .borderRadius(SEARCH_HEADER_ROW_HEIGHT / 2)
    .border({ width: 0.5, color: this.pal().searchBorder, style: BorderStyle.Solid })
  }

  /** 状态栏文字色：与 EntryAbility.updateStatusBar 一致。 */
  private statusBarContentColor(): string {
    return this.currentTheme === 'dark' ? '#E6E6E6' : '#1C1C1C';
  }

  /** 标题栏展开态总高度（含状态栏）：列表与状态视图的顶部留白。 */
  private headerInset(): number {
    return this.topRectHeight + HDS_MINI_TITLE_HEIGHT + SEARCH_HEADER_BOTTOM_GAP;
  }

  /** 标题栏下方的搜索 + 筛选行；@LocalBuilder 保证作为参数传给 HdsNavigation 时 this 仍指向本页。 */
  @LocalBuilder
  searchHeaderRow(): void {
    Row() {
      Text(this.tr('发现'))
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .margin({ right: AppTheme.spacing.md })
        .accessibilityLevel('no')
      this.searchBar()
      this.typeFilters()
    }
    .width('100%')
    .height(HDS_MINI_TITLE_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .padding({ left: AppTheme.spacing.lg, right: AppTheme.spacing.md })
  }

  // ==================== 类型筛选 ====================

  @Builder
  typeFilters(): void {
    // 紧凑的类型筛选胶囊：放在搜索框右侧，选中非“全部”时用主题色高亮。
    Row() {
      SymbolGlyph($r('sys.symbol.funnel'))
        .fontSize(18)
        .fontColor([!this.filterActive() ? this.pal().text2 : this.pal().onPrimary])
      Text(this.tr(this.filterPillLabel()))
        .fontSize(AppTheme.fontSize.body)
        .fontWeight(FontWeight.Medium)
        .fontColor(!this.filterActive() ? this.pal().text : this.pal().onPrimary)
        .maxLines(1)
        .margin({ left: 4 })
    }
    .height(SEARCH_HEADER_ROW_HEIGHT)
    .padding({ left: 14, right: 16 })
    .margin({ left: AppTheme.spacing.sm })
    .borderRadius(SEARCH_HEADER_ROW_HEIGHT / 2)
    .backgroundColor(!this.filterActive()
      ? hexToRgba(this.pal().surfaceSolid, 0.72)
      : this.pal().primary)
    .border({ width: 0.5, color: this.pal().searchBorder, style: BorderStyle.Solid })
    .accessibilityText(this.tr(`当前排序：${this.currentSort().label}，类型：${this.selectedTypeLabel()}，点击打开筛选`))
    .accessibilityDescription(this.selectedTypeDescription())
    .onClick(() => {
      this.showTypeFilterSheet = true;
    })
    .bindSheet($$this.showTypeFilterSheet, this.typeFilterSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.4)',
      onDisappear: () => {
        this.showTypeFilterSheet = false;
      },
    })
  }

  @Builder
  typeFilterSheet(): void {
    Column() {
      Row() {
        Column() {
          Text(this.tr('排序与类型'))
            .fontSize(AppTheme.fontSize.subtitle)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
          Text(this.tr('选择后会重新加载；搜索关键词时按相关度排序'))
            .fontSize(AppTheme.fontSize.caption)
            .fontColor(this.pal().text3)
            .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        // 当前选中项已在下方列表用对勾标出，标题栏不再重复显示同一个标签。
      }
      .width('100%')
      .margin({ bottom: AppTheme.spacing.lg })

      Row() {
        ForEach(SORT_OPTIONS, (option: SortOption, index: number) => {
          Text(this.tr(option.label))
            .fontSize(AppTheme.fontSize.body)
            .fontWeight(index === this.selectedSortIndex ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(index === this.selectedSortIndex ? this.pal().onPrimary : this.pal().text2)
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(38)
            .borderRadius(19)
            .backgroundColor(index === this.selectedSortIndex ? this.pal().primary : Color.Transparent)
            .responseRegion({ x: 0, y: -3, width: '100%', height: 44 })
            .accessibilityText(this.tr(`排序${option.label}${index === this.selectedSortIndex ? '，已选中' : '，点击选择'}`))
            .onClick(() => {
              this.selectSortOption(index);
            })
        }, (option: SortOption): string => option.steam)
      }
      .width('100%')
      .height(44)
      .padding(3)
      .borderRadius(22)
      .backgroundColor(this.pal().surface)
      .margin({ bottom: AppTheme.spacing.lg })

      Text(this.tr('壁纸类型'))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ bottom: AppTheme.spacing.sm })

      ForEach(TYPE_FILTERS, (filter: TypeFilter, index: number) => {
        Row() {
          Text(this.tr(filter.label))
            .fontSize(AppTheme.fontSize.bodyLarge)
            .fontColor(this.pal().text)
            .fontWeight(index === this.selectedTypeIndex ? FontWeight.Medium : FontWeight.Normal)
          Blank()
          if (index === this.selectedTypeIndex) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(18)
              .fontColor([this.pal().primary])
          }
        }
        .width('100%')
        .height(52)
        .padding({ left: AppTheme.spacing.md, right: AppTheme.spacing.md })
        .backgroundColor(index === this.selectedTypeIndex && this.pal().primary.length > 0
          ? hexToRgba(currentPalette().primary, 0.094)
          : this.pal().card)
        .borderRadius(AppTheme.radius.lg)
        .margin({ bottom: AppTheme.spacing.sm })
        .accessibilityText(this.tr(filter.label + (index === this.selectedTypeIndex ? '，已选中' : '')))
        .onClick(() => {
          this.selectTypeFilter(index);
        })
      }, (filter: TypeFilter): string => filter.value.length > 0 ? filter.value : 'all')
    }
    .width('100%')
    // 弹窗没有拖拽条，标题需要自己留出顶部空间，避免贴着圆角顶边。
    .padding({
      left: AppTheme.spacing.lg,
      right: AppTheme.spacing.lg,
      top: AppTheme.spacing.xl + AppTheme.spacing.xs,
      bottom: AppTheme.spacing.xl,
    })
    .backgroundColor(this.pal().floatBg)
    .borderRadius({ topLeft: AppTheme.radius.xxl, topRight: AppTheme.radius.xxl })
  }

  // ==================== 内容状态视图 ====================

  /** 初始/空闲状态 */
  @Builder
  idleView(): void {
    Column() {
      Image($r('app.media.tab_search'))
        .width(64)
        .height(64)
        .fillColor(this.pal().tagText)
        .margin({ bottom: AppTheme.spacing.lg })
      Text(this.tr('搜索 Steam Workshop 壁纸'))
        .fontSize(AppTheme.fontSize.subtitle)
        .fontColor(this.pal().text2)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  /** 加载中 */
  @Builder
  loadingView(): void {
    Column() {
      Button(this.tr('停止等待')).height(44).onClick((): void => {
        this.requestSequence++;
        this.clearTimers();
        this.loadingMore = false;
        this.isRefreshing = false;
        this.refreshInFlight = false;
        this.state = SearchState.IDLE;
      })
      SkeletonGrid({ count: 8, columns: this.skeletonColumns() })
    }
    .width('100%')
    .layoutWeight(1)
  }

  /** 空结果 */
  @Builder
  emptyView(): void {
    WpStateView({
      kind: WpStateKind.Empty,
      title: this.emptyTitle(),
      message: this.emptyMessage(),
      verticalOffset: -96,
    })
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  private networkGuide(): void {
    SetupJourney({ flow: 'network', onClose: (done: boolean): void => {
      this.showNetworkGuide = false;
      if (done) { this.doSearch(); }
    } })
  }

  /** 出错：离线与 Steam 不可达分开呈现，各自给出可执行的下一步。 */
  @Builder
  errorView(): void {
    Column() {
      Stack() {
        Column()
          .width(132)
          .height(132)
          .borderRadius(66)
          .backgroundColor(hexToRgba(this.pal().primary, 0.08))
        Column()
          .width(92)
          .height(92)
          .borderRadius(46)
          .backgroundColor(hexToRgba(this.pal().primary, 0.14))
        SymbolGlyph(this.isOffline ? $r('sys.symbol.wifi_slash') : $r('sys.symbol.cloud_fill'))
          .fontSize(40)
          .fontColor([this.pal().primary])
      }
      .width(132)
      .height(132)
      .margin({ bottom: 22 })

      Text(this.tr(this.isOffline ? '网络未连接' : '暂时连不上 Steam Workshop'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
      Text(this.tr(this.isOffline
        ? '发现页需要联网浏览 Workshop。已下载的壁纸不受影响，仍可离线预览和设为壁纸。'
        : (this.errorMessage.length > 0 ? this.errorMessage : '网络可用，但 Steam 没有响应。可以稍后重试，或开启应用内加速。')))
        .fontSize(13)
        .lineHeight(20)
        .fontColor(this.pal().text2)
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })
        .padding({ left: 28, right: 28 })

      // 连不上 Steam 时先引导配置加速，重试放在第二位；离线时加速没有用，先重新检查网络。
      Button(this.tr(this.isOffline ? '重新检查网络' : '一步步配置网络加速'))
        .type(ButtonType.Capsule)
        .height(48)
        .width(240)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().onPrimary)
        .backgroundColor(this.pal().primary)
        .margin({ top: 26 })
        .accessibilityText(this.tr(this.isOffline ? '重新检查网络并加载' : '打开网络加速配置引导'))
        .onClick(() => {
          if (this.isOffline) { this.doSearch(); } else { this.showNetworkGuide = true; }
        })
      Button(this.tr(this.isOffline ? '查看已下载' : '重试'))
        .type(ButtonType.Capsule)
        .height(44)
        .width(240)
        .fontSize(15)
        .fontColor(this.pal().accentText)
        .backgroundColor(hexToRgba(this.pal().primary, 0.12))
        .margin({ top: 10 })
        .accessibilityText(this.tr(this.isOffline ? '打开下载页查看已下载壁纸' : '重试加载 Workshop'))
        .onClick(() => {
          if (this.isOffline) { AppStorage.setOrCreate<number>('requestedMainTab', 1); } else { this.doSearch(); }
        })
      if (this.isOffline) {
        Row() {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(12)
            .fontColor([this.pal().text3])
            .margin({ right: 4 })
          Text(this.tr('联网后会自动刷新'))
            .fontSize(11)
            .fontColor(this.pal().text3)
        }
        .margin({ top: 18 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ bottom: 120 })
  }

  /** 结果列表 */
  @Builder
  resultView(): void {
    Stack({ alignContent: Alignment.Bottom }) {
      Refresh({ refreshing: $$this.isRefreshing, builder: this.refreshIndicator() }) {
        Column() {
          WallpaperGrid({
            items: this.featured().length > 0 ? this.items.slice(FEATURED_COUNT) : this.items,
            visibleItemCount: this.visibleItemCount - this.featured().length,
            gridScroller: this.gridScroller,
            topInset: this.headerInset(),
            headerBuilder: (): void => {
              this.discoverHeader()
            },
            onCardClick: (clickedItem: WallpaperItem) => {
              this.onCardClick(clickedItem);
            },
            onReachEnd: () => {
              this.onGridReachEnd();
            },
          })
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .pullToRefresh(true)
      // 自定义指示器下移到搜索行下方，否则默认转圈被沉浸标题栏挡住。
      .refreshOffset(this.headerInset() + REFRESH_INDICATOR_HEIGHT)
      .onRefreshing(() => {
        this.refreshCurrent();
      })
      if (this.footerState !== FooterState.NONE) {
        this.footerPill()
      }
      if (this.refreshHint.length > 0) {
        Column() {
          this.refreshHintPill()
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.headerInset() + 8 })
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  /** 浏览热门且没有搜索词时，前几名放进顶部精选；其余情况全部留在网格里。 */
  private featured(): WallpaperItem[] {
    return this.searchText.trim().length === 0 && this.items.length >= FEATURED_COUNT * 2 ? this.items.slice(0, FEATURED_COUNT) : [];
  }

  @Builder
  discoverHeader(): void {
    Column({ space: 12 }) {
      if (this.featured().length > 0) {
        FeaturedCarousel({ items: this.featured(), onOpen: (item: WallpaperItem): void => { this.onCardClick(item); } })
          .margin({ top: 8 })
      }
      // 类型直接一点即选，不必先打开筛选面板；排序仍在右上角的筛选里。
      Scroll() {
        Row({ space: 8 }) {
          ForEach(TYPE_FILTERS, (filter: TypeFilter, index: number) => {
            Text(this.tr(filter.label)).fontSize(14).height(36).padding({ left: 16, right: 16 }).borderRadius(18)
              .fontWeight(index === this.selectedTypeIndex ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(index === this.selectedTypeIndex ? this.pal().onPrimary : this.pal().text2)
              .backgroundColor(index === this.selectedTypeIndex ? this.pal().primary : this.pal().surface)
              .responseRegion({ x: 0, y: -4, width: '100%', height: 44 })
              .animation({ duration: 180, curve: Curve.FastOutSlowIn })
              .accessibilityText(this.tr(filter.label + (index === this.selectedTypeIndex ? '，已选中' : '')))
              .onClick((): void => { if (index !== this.selectedTypeIndex) { this.selectTypeFilter(index); } })
          }, (filter: TypeFilter): string => `chip_${filter.value}`)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).align(Alignment.Start).edgeEffect(EdgeEffect.Spring)
      this.sourceIndicator()
    }.width('100%')
  }

  @Builder
  proxyStartCapsule(): void {
    Row() {
      if (this.proxyCapsuleMode === 'starting') {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.pal().primary)
      } else if (this.proxyCapsuleMode === 'ready') {
        Stack() {
          Column()
            .width(20)
            .height(20)
            .borderRadius(10)
            .backgroundColor('#34C759')
            .scale({ x: this.checkCircleScale, y: this.checkCircleScale })
          Path()
            .width(20)
            .height(20)
            .commands(this.checkPathCommands())
            .stroke(Color.White)
            .strokeWidth(2.2)
            .strokeLineCap(LineCapStyle.Round)
            .strokeLineJoin(LineJoinStyle.Round)
            .fillOpacity(0)
            .strokeDashArray([this.checkPathLength(), this.checkPathLength()])
            .strokeDashOffset(this.checkPathLength() * (1 - this.checkProgress))
        }
        .width(20)
        .height(20)
      } else {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(18)
          .fontColor([this.pal().danger])
      }
      Text(this.tr(this.proxyCapsuleMode === 'starting' ? '加速器启动中'
        : (this.proxyCapsuleMode === 'ready' ? '加速已就绪' : '加速未开启 · 暂时直连')))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().text)
        .margin({ left: 8 })
    }
    .height(36)
    .padding({ left: 12, right: 16 })
    .borderRadius(18)
    .backgroundColor(this.pal().floatBg)
    .border({ width: 0.5, color: this.pal().floatBorder, style: BorderStyle.Solid })
    .shadow({ radius: 14, color: this.pal().fabShadow, offsetY: 3 })
    .animation({ duration: 240, curve: Curve.FastOutSlowIn })
    .accessibilityText(this.tr(this.proxyCapsuleMode === 'starting' ? '加速器启动中'
      : (this.proxyCapsuleMode === 'ready' ? '加速已就绪' : '加速未开启，暂时直连')))
  }

  /** 对勾路径（Path 命令使用 px）：短边 (5.5,10.5)→(8.8,13.6)，长边 →(14.6,7)。 */
  private checkPathCommands(): string {
    return `M${vp2px(5.5)} ${vp2px(10.5)} L${vp2px(8.8)} ${vp2px(13.6)} L${vp2px(14.6)} ${vp2px(7)}`;
  }

  private checkPathLength(): number {
    const first: number = Math.hypot(3.3, 3.1);
    const second: number = Math.hypot(5.8, 6.6);
    return vp2px(first + second);
  }

  @Builder
  refreshIndicator(): void {
    Column() {
      Row() {
        LoadingProgress()
          .width(22)
          .height(22)
          .color(this.pal().primary)
        Text(this.tr(this.isRefreshing ? '正在刷新' : '下拉刷新'))
          .fontSize(AppTheme.fontSize.caption)
          .fontColor(this.pal().text2)
          .margin({ left: 6 })
      }
      .padding({ left: 12, right: 14, top: 6, bottom: 6 })
      .borderRadius(AppTheme.radius.full)
      .backgroundColor(this.pal().floatBg)
      .border({ width: 0.5, color: this.pal().floatBorder, style: BorderStyle.Solid })
    }
    .width('100%')
    .height(this.headerInset() + REFRESH_INDICATOR_HEIGHT)
    .justifyContent(FlexAlign.End)
    .alignItems(HorizontalAlign.Center)
    .padding({ bottom: 10 })
  }

  @Builder
  refreshHintPill(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
        .fontSize(16)
        .fontColor([this.pal().primary])
        .margin({ right: 6 })
      Text(this.tr(this.refreshHint))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.pal().text)
    }
    .padding({ left: 12, right: 14, top: 8, bottom: 8 })
    .borderRadius(AppTheme.radius.full)
    .backgroundColor(this.pal().floatBg)
    .border({ width: 0.5, color: this.pal().floatBorder, style: BorderStyle.Solid })
    .shadow({ radius: 12, color: this.pal().fabShadow, offsetY: 2 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -8 })))
    .accessibilityText(this.tr(this.refreshHint))
  }

  @Builder
  footerPill(): void {
    Row() {
      if (this.footerState === FooterState.LOADING) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.pal().primary)
          .margin({ right: AppTheme.spacing.sm })
      }
      Text(this.tr(this.footerText()))
        .fontSize(AppTheme.fontSize.caption)
        .fontColor(this.footerState === FooterState.FAILED
          ? this.pal().accentText : this.pal().text)
    }
    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    .borderRadius(AppTheme.radius.full)
    .backgroundColor(this.pal().floatBg)
    .border({ width: 0.5, color: this.pal().floatBorder, style: BorderStyle.Solid })
    .shadow({ radius: 12, color: this.pal().fabShadow, offsetY: 2 })
    .margin({ bottom: FLOATING_TAB_BAR_CLEARANCE + this.bottomRectHeight })
    .accessibilityText(this.tr(this.footerText()))
    .onClick(() => {
      if (this.footerState === FooterState.FAILED) {
        this.loadMore();
      }
    })
  }

  private footerText(): string {
    if (this.footerState === FooterState.LOADING) {
      return '正在加载更多';
    }
    if (this.footerState === FooterState.FAILED) {
      return '加载失败，点击重试';
    }
    return '已经到底了';
  }

  /** 明确标识数据来源，避免用户把后端兜底结果误认为实时直连结果。 */
  @Builder
  sourceIndicator(): void {
    Row() {
      SymbolGlyph(this.isCachedSource && this.isOffline
        ? $r('sys.symbol.wifi_slash')
        : (this.isDirectSource
          ? $r('sys.symbol.checkmark_shield_fill')
          : $r('sys.symbol.exclamationmark_triangle_fill')))
        .fontSize(15)
        .fontColor([this.isCachedSource ? this.pal().text2
          : (this.isDirectSource ? this.pal().primary : this.pal().danger)])

      Text(this.tr(this.isCachedSource
        ? (this.isOffline ? '离线 · 上次浏览的缓存' : '本地缓存结果')
        : (this.isDirectSource
          ? (this.proxyEnabled ? 'Steam Workshop · 经应用内加速' : 'Steam Workshop 直连')
          : '后端兜底结果')) + (this.isCachedSource && this.snapshotTime ? ' · ' + this.snapshotTime : ''))
        .fontSize(11)
        .fontColor(this.isCachedSource
          ? this.pal().text2
          : (this.isDirectSource ? this.pal().text3 : this.pal().danger))
        .margin({ left: 5 })

      Blank()

      Text(this.tr(this.isCachedSource
        ? (this.isOffline ? '联网后自动刷新' : '网络恢复后可刷新')
        : (this.isDirectSource ? '实时公共数据' : '可能存在延迟')))
        .fontSize(10)
        .fontColor(this.pal().text3)
    }
    .width('100%')
    .height(28)
    .padding({ left: AppTheme.spacing.xs, right: AppTheme.spacing.xs })
  }

  // ==================== 交互逻辑 ====================

  private submitSearch(): void {
    const id: string = workshopReferenceId(this.searchText);
    if (id.length === 0) {
      this.doSearch();
      return;
    }
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    MistStage.push({ url: 'pages/DetailPage', params: { workshopId: id, fromWorkshopReference: true } })
      .catch(() => this.openNotice('无法打开详情页', '路由跳转失败，请稍后重试'));
  }

  private showReference(): void {
    this.requestSequence++;
    this.items = [];
    this.visibleItemCount = 0;
    this.nextCursor = '';
    this.loadingMore = false;
    this.isRefreshing = false;
    this.refreshInFlight = false;
    this.isCachedSource = false;
    this.state = SearchState.REFERENCE;
  }

  /** 搜索防抖 — 用户输入后延迟触发 */
  private onSearchTextChanged(value: string): void {
    if (this.appInBackground) {
      return;
    }
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.requestSequence++;
    this.activeRefreshSequence = -1;
    this.loadingMore = false;
    this.isRefreshing = false;
    this.refreshInFlight = false;
    this.nextCursor = '';
    this.items = [];
    this.visibleItemCount = 0;
    this.state = SearchState.LOADING;
    if (isWorkshopLinkInput(value)) {
      this.showReference();
      return;
    }
    this.debounceTimer = setTimeout(() => {
      this.doSearch();
    }, DEBOUNCE_MS);
  }

  /** 执行搜索 */
  private async showSnapshotWhileLoading(sequence: number, key: string): Promise<void> {
    const cached: SearchResult | null = await readWorkshopBrowseCache(key);
    if (cached === null || !this.isActive || this.appInBackground || this.requestSequence !== sequence ||
      this.state !== SearchState.LOADING || key !== this.currentCacheKey()) { return; }
    this.isCachedSource = true;
    this.isDirectSource = false;
    this.applySearchResult(cached, key);
  }

  private async doSearch(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    // 清空防抖定时器
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }

    const query: string = this.searchText.trim();
    if (isWorkshopLinkInput(query)) {
      this.showReference();
      return;
    }
    // 空搜索词 → 重新加载热门
    if (query.length === 0) {
      this.loadTrending();
      return;
    }

    const requestSequence: number = this.requestSequence + 1;
    this.requestSequence = requestSequence;
    this.state = SearchState.LOADING;
    this.items = [];
    this.visibleItemCount = 0;
    this.nextCursor = '';
    this.loadingMore = false;
    this.footerState = FooterState.NONE;
    this.refreshInFlight = false;
    this.isRefreshing = false;
    this.isCachedSource = false;

    const sort: SortOption = this.currentSort();
    const tags: string[] = this.currentTags();
    const cacheKey: string = this.currentCacheKey(tags);
    if (!isNetworkAvailable()) {
      await this.applyOfflineFallback(requestSequence, cacheKey);
      return;
    }
    this.isOffline = false;
    this.showSnapshotWhileLoading(requestSequence, cacheKey).catch((): void => {});

    try {
      const result: SearchResult = await ApiClient.searchDirect(query, 1, tags, sort.steam);
      if (requestSequence !== this.requestSequence) {
        return;
      }
      this.isDirectSource = true;
      this.isCachedSource = false;
      saveWorkshopBrowseCacheSync(cacheKey, result);
      this.applySearchResult(result, cacheKey);
      return;
    } catch (directError) {
      hilog.warn(DOMAIN, TAG, 'Direct Steam search failed, falling back to backend');
    }
    // 已被更新的请求（如加速就绪后重新加载）取代时，不再继续后端兜底。
    if (requestSequence !== this.requestSequence) {
      return;
    }

    try {
      const result: SearchResult = await ApiClient.search(
        query, sort.backend, '*', 24, tags
      );
      if (requestSequence !== this.requestSequence) {
        return;
      }
      this.isDirectSource = false;
      this.isCachedSource = false;
      saveWorkshopBrowseCacheSync(cacheKey, result);
      this.applySearchResult(result, cacheKey);
    } catch (backendError) {
      if (requestSequence !== this.requestSequence) {
        return;
      }
      const cached: SearchResult | null = await readWorkshopBrowseCache(cacheKey);
      if (requestSequence !== this.requestSequence) {
        return;
      }
      if (cached !== null) {
        this.isDirectSource = false;
        this.isCachedSource = true;
        this.applySearchResult(cached, cacheKey);
        return;
      }
      this.errorMessage = '无法连接 Steam Workshop。请确认手机网络能访问当前 Workshop 访问源，或在设置中改为可用镜像/自建反代。';
      this.state = SearchState.ERROR;
    }
  }

  private onGridReachEnd(): void {
    if (this.nextCursor.length === 0) {
      if (this.items.length > 0 && this.footerState === FooterState.NONE) {
        this.showEndHint();
      }
      return;
    }
    this.loadMore();
  }

  private showEndHint(): void {
    this.footerState = FooterState.END;
    if (this.endHintTimer !== -1) {
      clearTimeout(this.endHintTimer);
    }
    this.endHintTimer = setTimeout((): void => {
      this.endHintTimer = -1;
      if (this.footerState === FooterState.END) {
        this.footerState = FooterState.NONE;
      }
    }, END_HINT_DURATION_MS);
  }

  /** 加载更多 (分页) */
  private async loadMore(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.loadingMore || this.refreshInFlight || this.isOffline ||
      this.isCachedSource || this.state !== SearchState.RESULT || this.resultCacheKey !== this.currentCacheKey()) {
      return;
    }
    if (this.nextCursor.length === 0) {
      return; // 没有更多页
    }

    const requestSequence: number = this.requestSequence;
    const query: string = this.searchText.trim();
    const sort: SortOption = this.currentSort();
    const tags: string[] = this.currentTags();
    const cursor: string = this.nextCursor;
    const directSource: boolean = this.isDirectSource;
    const cacheKey: string = this.currentCacheKey(tags);

    if (directSource) {
      const nextPage: number = Number(cursor);
      if (!Number.isInteger(nextPage) || nextPage < 1) {
        this.nextCursor = '';
        this.footerState = FooterState.NONE;
        return;
      }
    }

    this.loadingMore = true;
    this.footerState = FooterState.LOADING;

    try {
      let result: SearchResult;
      if (directSource) {
        const nextPage: number = Number(cursor);
        result = query.length === 0
          ? await ApiClient.trendingDirect(nextPage, tags, sort.steam)
          : await ApiClient.searchDirect(query, nextPage, tags, sort.steam);
      } else {
        result = await ApiClient.search(
          query, sort.backend, cursor, 24, tags
        );
      }
      if (requestSequence !== this.requestSequence) { return; }
      if (this.currentCacheKey() !== cacheKey || this.nextCursor !== cursor || this.isDirectSource !== directSource ||
        this.isOffline) {
        this.loadingMore = false;
        this.footerState = FooterState.NONE;
        return;
      }
      const currentIds: Set<string> = new Set();
      for (let i: number = 0; i < this.items.length; i++) {
        currentIds.add(this.items[i].workshopId);
      }
      const previousLength: number = this.items.length;
      const mergedItems: WallpaperItem[] = this.items.slice();
      for (let j: number = 0; j < result.items.length; j++) {
        if (!currentIds.has(result.items[j].workshopId)) {
          mergedItems.push(result.items[j]);
          currentIds.add(result.items[j].workshopId);
        }
      }
      this.items = mergedItems;
      this.nextCursor = result.nextCursor === cursor ? '' : result.nextCursor;
      saveWorkshopBrowseCacheSync(cacheKey, {
        items: mergedItems,
        nextCursor: this.nextCursor,
        total: mergedItems.length,
      });
      this.footerState = FooterState.NONE;
      if (this.items.length > previousLength) {
        this.revealItems(previousLength, this.items.length);
      }
    } catch (error) {
      if (requestSequence !== this.requestSequence) {
        return;
      }
      this.footerState = FooterState.FAILED;
    }
    if (requestSequence === this.requestSequence) {
      this.loadingMore = false;
    }
  }

  private async refreshCurrent(): Promise<void> {
    // 不能用 isRefreshing 做防重入：Refresh 组件通过 $$ 双向绑定会先把它置为 true 再回调 onRefreshing，
    // 旧实现因此直接 return，下拉刷新从未真正请求。改用独立的进行中标记。
    if (!this.isActive || this.appInBackground) {
      this.isRefreshing = false;
      return;
    }
    if (isWorkshopLinkInput(this.searchText)) {
      this.showReference();
      return;
    }
    if (this.refreshInFlight) {
      return;
    }
    if (!isNetworkAvailable()) {
      this.isOffline = true;
      this.isRefreshing = false;
      this.showRefreshHint('网络未连接 · 联网后会自动刷新');
      return;
    }
    this.isOffline = false;
    this.refreshInFlight = true;
    this.isRefreshing = true;
    this.loadingMore = false;
    this.footerState = FooterState.NONE;
    const requestSequence: number = this.requestSequence + 1;
    this.requestSequence = requestSequence;
    this.activeRefreshSequence = requestSequence;
    const query: string = this.searchText.trim();
    const sort: SortOption = this.currentSort();
    const tags: string[] = this.currentTags();
    const cacheKey: string = this.currentCacheKey(tags);
    try {
      let result: SearchResult;
      let directSucceeded: boolean = true;
      try {
        result = query.length === 0
          ? await ApiClient.trendingDirect(1, tags, sort.steam)
          : await ApiClient.searchDirect(query, 1, tags, sort.steam);
        if (requestSequence !== this.requestSequence) {
          return;
        }
        directSucceeded = true;
      } catch (directError) {
        if (requestSequence !== this.requestSequence) {
          return;
        }
        hilog.warn(DOMAIN, TAG, 'Direct Steam refresh failed, falling back to backend');
        result = await ApiClient.search(query, sort.backend, '*', 24, tags);
        if (requestSequence !== this.requestSequence) {
          return;
        }
        directSucceeded = false;
      }
      if (requestSequence !== this.requestSequence) {
        return;
      }
      const previousIds: string = this.leadingIds(this.items);
      this.isDirectSource = directSucceeded;
      this.isCachedSource = false;
      saveWorkshopBrowseCacheSync(cacheKey, result);
      this.applySearchResult(result, cacheKey);
      // 热门榜单短时间内通常不变，刷新后明确告诉用户结果，而不是看起来“没反应”。
      this.showRefreshHint(previousIds === this.leadingIds(result.items)
        ? `已是最新 · ${this.currentSort().label}榜单暂无变化`
        : '已更新');
    } catch (error) {
      if (requestSequence !== this.requestSequence) {
        return;
      }
      if (this.items.length === 0) {
        const cached: SearchResult | null = await readWorkshopBrowseCache(cacheKey);
        if (requestSequence !== this.requestSequence) {
          return;
        }
        if (cached !== null) {
          this.isDirectSource = false;
          this.isCachedSource = true;
          this.applySearchResult(cached, cacheKey);
        } else {
          this.errorMessage = '刷新失败。请确认手机网络能访问当前 Workshop 访问源，或在设置中改为可用镜像/自建反代。';
          this.state = SearchState.ERROR;
        }
      } else {
        this.openNotice('刷新失败', '当前列表已保留，请稍后重试或检查 Workshop 访问源。');
      }
    } finally {
      // 仅由最近一次启动的刷新代次收起下拉刷新胶囊并释放防重入标记，
      // 避免旧刷新结束时误清新一轮刷新的状态；被普通搜索取代时仍可靠收起。
      if (this.activeRefreshSequence === requestSequence) {
        this.refreshInFlight = false;
        this.isRefreshing = false;
      }
    }
  }

  private currentTags(): string[] {
    const selectedFilter: TypeFilter = TYPE_FILTERS[this.selectedTypeIndex];
    return selectedFilter.value.length > 0 ? [selectedFilter.value] : [];
  }

  private currentCacheKey(tags: string[] = this.currentTags()): string {
    return buildWorkshopBrowseCacheKey(this.searchText, tags, this.currentSort().steam, this.everyoneOnly,
      getSteamCommunityBaseUrl(), getBackendBaseUrl());
  }

  private currentSort(): SortOption {
    const safeIndex: number = Math.max(0, Math.min(this.selectedSortIndex, SORT_OPTIONS.length - 1));
    return SORT_OPTIONS[safeIndex];
  }

  private leadingIds(items: WallpaperItem[]): string {
    const ids: string[] = [];
    for (let i: number = 0; i < Math.min(8, items.length); i++) {
      ids.push(items[i].workshopId);
    }
    return ids.join(',');
  }

  private showRefreshHint(text: string): void {
    this.refreshHint = text;
    if (this.refreshHintTimer !== -1) {
      clearTimeout(this.refreshHintTimer);
    }
    this.refreshHintTimer = setTimeout((): void => {
      this.refreshHintTimer = -1;
      this.refreshHint = '';
    }, REFRESH_HINT_DURATION_MS);
  }

  private selectSortOption(index: number): void {
    if (index < 0 || index >= SORT_OPTIONS.length) {
      return;
    }
    const changed: boolean = this.selectedSortIndex !== index;
    this.selectedSortIndex = index;
    this.showTypeFilterSheet = false;
    if (changed) {
      this.doSearch();
    }
  }

  /** 筛选胶囊文案：默认显示“全部”，改过排序或类型时显示当前组合。 */
  private filterPillLabel(): string {
    if (this.selectedSortIndex === 0) {
      return this.selectedTypeLabel();
    }
    return this.selectedTypeIndex === 0
      ? this.currentSort().label
      : `${this.currentSort().label}·${this.selectedTypeLabel()}`;
  }

  private filterActive(): boolean {
    return this.selectedTypeIndex !== 0 || this.selectedSortIndex !== 0;
  }

  private selectedTypeLabel(): string {
    const safeIndex: number = Math.max(0, Math.min(this.selectedTypeIndex, TYPE_FILTERS.length - 1));
    return TYPE_FILTERS[safeIndex].label;
  }

  private selectedTypeDescription(): string {
    return this.selectedTypeIndex === 0
      ? '保留全部壁纸类型'
      : `按“${this.selectedTypeLabel()}”标签筛选`;
  }

  private emptyTitle(): string {
    return this.selectedTypeIndex === 0
      ? '没有找到相关壁纸'
      : `没有找到${this.selectedTypeLabel()}壁纸`;
  }

  private emptyMessage(): string {
    if (this.isCachedSource) {
      return '上次联网时没有符合当前条件的壁纸，联网后可刷新。';
    }
    const scope: string = this.selectedTypeIndex === 0
      ? '当前条件'
      : `当前筛选“${this.selectedTypeLabel()}”`;
    return this.everyoneOnly
      ? `${scope}没有可显示的 Workshop 资源。当前仅显示大众级内容，可在设置中调整。`
      : `${scope}没有找到壁纸，试试其他类型或关键词。`;
  }

  private selectTypeFilter(index: number): void {
    if (index < 0 || index >= TYPE_FILTERS.length) {
      this.showTypeFilterSheet = false;
      return;
    }
    const changed: boolean = this.selectedTypeIndex !== index;
    this.selectedTypeIndex = index;
    this.showTypeFilterSheet = false;
    if (changed) {
      this.doSearch();
    }
  }

  private skeletonColumns(): number {
    const breakpoint: string = this.currentBreakpoint;
    if (breakpoint === 'xl') {
      return 5;
    }
    if (breakpoint === 'lg') {
      return 4;
    }
    if (breakpoint === 'md') {
      return 3;
    }
    return 2;
  }

  private revealItems(fromCount: number, totalCount: number): void {
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    if (this.endHintTimer !== -1) {
      clearTimeout(this.endHintTimer);
      this.endHintTimer = -1;
    }
    this.visibleItemCount = Math.max(0, Math.min(fromCount, totalCount));
    this.revealTimer = setTimeout(() => {
      this.visibleItemCount = totalCount;
      this.revealTimer = -1;
    }, 24);
  }

  private clearTimers(): void {
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    if (this.endHintTimer !== -1) {
      clearTimeout(this.endHintTimer);
      this.endHintTimer = -1;
    }
    if (this.refreshHintTimer !== -1) {
      clearTimeout(this.refreshHintTimer);
      this.refreshHintTimer = -1;
    }
  }

  /** 卡片点击 → 跳转详情页 */
  private onCardClick(item: WallpaperItem): void {
    hilog.info(DOMAIN, TAG, '点击壁纸');
    MistStage.push({
      url: 'pages/DetailPage',
      params: {
        workshopId: item.workshopId,
        title: item.title,
        author: item.author,
        previewUrl: item.previewUrl,
        fileSizeBytes: item.fileSizeBytes,
        score: item.score,
        wallpaperType: item.wallpaperType,
        resourceSource: item.resourceSource ?? 'public-preview',
      },
    }).catch(() => {
      this.openNotice('无法打开详情页', '路由跳转失败，请稍后重试');
    });
  }

  private openNotice(title: string, message: string): void {
    this.noticeTitle = title;
    this.noticeMessage = message;
    this.showNoticeSheet = true;
  }

  @Builder
  noticeSheet(): void {
    ToastSheet({
      title: this.noticeTitle,
      message: this.noticeMessage,
      onClosePress: () => {
        this.showNoticeSheet = false;
      },
    })
  }
}
