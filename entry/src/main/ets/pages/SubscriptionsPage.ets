/**
 * SubscriptionsPage.ets — Steam 订阅壁纸列表
 *
 * 通过本地 WebView JS 注入读取 Steam 社区订阅。
 * 不上传 Cookie/Token, 仅提取 workshop ID 列表。
 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Palette, paletteFor } from '../common/Theme';
import { WallpaperItem } from '../model/WallpaperItem';
import {
  getLoginState,
  isSteamSessionExpiredMessage,
  SteamUserInfo,
} from '../services/SteamAuthService';
import { WallpaperGrid } from '../components/WallpaperGrid';
import { WpStateView } from '../components/WpStateView';
import { WpButton } from '../components/WpButton';
import { WpTopBar } from '../components/WpTopBar';
import { WpImmersiveScaffold } from '../components/WpImmersiveScaffold';
import {
  WpButtonKind,
  WpStateKind,
  WpSpacing,
  WpFont,
  wpSheetType,
  wpSheetWidth,
} from '../common/DesignTokens';
import { SteamLoginSheet } from '../components/SteamLoginSheet';
import {
  SteamLibraryBridge,
  SteamLibraryCursor,
  firstLibraryCursor,
  STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT,
} from '../components/SteamLibraryBridge';
import { resolveLibraryItems } from '../services/WallpaperLibraryService';
import {
  readSteamLibraryCache,
  saveSteamLibraryCacheSync,
  SteamLibraryCacheResult,
} from '../services/SteamLibraryCache';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x000E;
const TAG = 'SubscriptionsPage';
/** 桥接无进展超时：每个页面有进展时重新计时，多页读取总耗时较长也不会被固定时长切断。 */
const BRIDGE_LOAD_TIMEOUT_MS: number = 20000;
const RESOLVE_LOAD_TIMEOUT_MS: number = 90000;

@Entry
@Component
struct SubscriptionsPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @State items: WallpaperItem[] = [];
  @State isLoading: boolean = true;
  @State needsLogin: boolean = false;
  @State hasSession: boolean = false;
  @State visibleItemCount: number = 0;
  @State loadError: string = '';
  @State isShowingCachedItems: boolean = false;
  @State loadProgressText: string = '';
  @State showLoginSheet: boolean = false;
  @State loginTitle: string = '需要登录 Steam';
  @State loginMessage: string = '登录 Steam 后即可在此查看订阅内容。';
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private bridgeRef: SteamLibraryBridge | null = null;
  @State private continuation: SteamLibraryCursor | null = null;
  @State private laterWindow: boolean = false;
  private displayedCursor: SteamLibraryCursor = firstLibraryCursor();
  private requestedCursor: SteamLibraryCursor = firstLibraryCursor();
  private bridgeLoadTimer: number = -1;
  private resolveLoadTimer: number = -1;
  private loadSequence: number = 0;
  @State private retryingItem: boolean = false;
  private retrySequence: number = 0;

  private missingItem(): string {
    const row: WallpaperItem | undefined = this.items.find((item: WallpaperItem): boolean =>
      item.previewUrl.length === 0 && item.author.length === 0 && item.title === `Workshop 壁纸 ${item.workshopId}`);
    return row?.workshopId ?? '';
  }

  private async retryMissingItem(): Promise<void> {
    const id: string = this.missingItem();
    if (id.length === 0 || this.retryingItem || !this.isActive || this.isLoading ||
      this.appInBackground || this.steamId.length === 0 || this.isShowingCachedItems) { return; }
    const owner: string = this.steamId;
    const sequence: number = this.loadSequence;
    const attempt: number = ++this.retrySequence;
    const stale = (): boolean => !this.isActive || this.appInBackground || this.isLoading ||
      sequence !== this.loadSequence || owner !== this.steamId || attempt !== this.retrySequence;
    this.retryingItem = true;
    try {
      const result: WallpaperItem[] = await resolveLibraryItems([id], undefined, stale);
      if (stale()) { return; }
      if (result.length !== 1 || result[0].workshopId !== id ||
        (result[0].author.length === 0 && result[0].previewUrl.length === 0)) {
        this.loadError = '暂时无法补全这项作品';
        return;
      }
      this.items = this.items.map((item: WallpaperItem): WallpaperItem => item.workshopId === id ? result[0] : item);
      this.loadError = '';
      if (!this.laterWindow) {
        try {
          saveSteamLibraryCacheSync(owner, 'subscriptions', this.items.map((item: WallpaperItem): string => item.workshopId), this.items);
        } catch (_error) { /* preserve the resolved row */ }
      }
    } catch (_error) {
      if (!stale()) { this.loadError = '暂时无法补全这项作品'; }
    } finally {
      if (attempt === this.retrySequence) { this.retryingItem = false; }
    }
  }
  private accessSequence: number = 0;
  private isActive: boolean = false;
  private steamId: string = '';
  /** 当前同步首批详情到达前保留旧列表；首批到达时再原子替换。 */
  private renderedSequence: number = -1;
  /** 后台期间保留加载态，但暂停页面超时计时器。 */
  private backgroundPaused: boolean = false;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  /** 页面计时器不能在后台把仍在进行的 Steam 同步误判为超时。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      if (this.isLoading && !this.backgroundPaused) {
        this.backgroundPaused = true;
        // 令后台前已经进入 resolveLibraryItems 的 Promise 失效；前台从
        // 当前账号重新提取，避免旧批次与新批次混合写入同一列表。
        this.loadSequence += 1;
        this.clearBridgeLoadTimeout();
        this.clearResolveLoadTimeout();
      }
      return;
    }
    if (!this.backgroundPaused || !this.isLoading) {
      return;
    }
    this.backgroundPaused = false;
    if (!this.hasSession) {
      this.retryAccess();
      return;
    }
    if (this.bridgeRef === null) {
      this.armBridgeLoadTimeout(this.loadSequence);
    } else if (!this.bridgeRef.isBusy) {
      this.startBridgeLoad(this.bridgeRef);
    }
  }

  /** 进入页面时清空上一账号的可见数据，避免加载新会话期间串出旧订阅。 */
  private resetWindow(): void {
    this.continuation = null;
    this.laterWindow = false;
    this.displayedCursor = firstLibraryCursor();
    this.requestedCursor = this.displayedCursor;
  }

  private readWindow(cursor: SteamLibraryCursor): void {
    if (!this.isActive || this.isLoading || !this.hasSession) { return; }
    if (cursor.page === 1 && cursor.after.length === 0) {
      this.resetWindow();
      this.items = [];
      this.visibleItemCount = 0;
    }
    this.requestedCursor = cursor;
    this.refreshData();
  }

  private resetRouteState(): void {
    this.resetWindow();
    this.accessSequence += 1;
    this.loadSequence += 1;
    this.items = [];
    this.visibleItemCount = 0;
    this.isLoading = true;
    this.needsLogin = false;
    this.hasSession = false;
    this.loadError = '';
    this.isShowingCachedItems = false;
    this.loadProgressText = '';
    this.showLoginSheet = false;
    this.loginTitle = '需要登录 Steam';
    this.loginMessage = '登录 Steam 后即可在此查看订阅内容。';
    this.renderedSequence = -1;
    this.steamId = '';
    this.backgroundPaused = false;
    this.clearBridgeLoadTimeout();
    this.clearResolveLoadTimeout();
    if (this.bridgeRef !== null) {
      this.bridgeRef.cancelLoad();
    }
    this.bridgeRef = null;
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.resetRouteState();
    const accessSequence: number = this.accessSequence + 1;
    this.accessSequence = accessSequence;
    this.checkAccess(accessSequence);
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.accessSequence += 1;
    this.loadSequence += 1;
    this.isLoading = false;
    this.backgroundPaused = false;
    this.clearBridgeLoadTimeout();
    this.clearResolveLoadTimeout();
    if (this.bridgeRef !== null) {
      this.bridgeRef.cancelLoad();
    }
    this.bridgeRef = null;
  }

  build() {
    Stack() {
      WpImmersiveScaffold() {
      Column() {
      WpTopBar({
        title: '我的订阅',
        showBack: true,
        backLabel: '返回',
        onBack: () => {
          router.back();
        },
      })

      // 隐藏桥接 WebView
      SteamLibraryBridge({
        onReady: (bridge: SteamLibraryBridge) => {
          if (!this.isActive) {
            return;
          }
          this.bridgeRef = bridge;
          // checkAccess() 与 WebView 创建是异步的。任一方先完成时，另一方
          // 完成后都会在这里或 refreshData() 中补发一次加载，避免首屏竞态。
          if (this.hasSession && !this.needsLogin && this.isLoading && !this.appInBackground) {
            this.startBridgeLoad(bridge);
          }
        },
        onIdsExtracted: (ids: string[], ownerId: string, continuation: SteamLibraryCursor | null) => {
          this.onSubscriptionsExtracted(ids, ownerId, continuation);
        },
        onProgress: (pageNumber: number, collectedCount: number) => {
          this.onLibraryProgress(pageNumber, collectedCount);
        },
        onResumed: (_operation: string) => {
          this.onLibraryBridgeResumed();
        },
        onError: (message: string) => {
          this.handleBridgeError(message);
        },
      })
        .width('100%')
        // 给 ArkWeb 一个真实且仍在渲染的视口；极低透明度避免完全透明节点
        // 进入 invisible throttling，同时不向用户暴露 Steam 页面内容。
        .height(this.needsLogin ? 0 : (this.isLoading ? STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT : 0))
        .position({ x: 0, y: -STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT / 2 })
        .opacity(0.01)
        .hitTestBehavior(HitTestMode.None)

      if (this.needsLogin) {
        this.loginPrompt()
      } else if (this.isLoading && this.items.length === 0) {
        WpStateView({
          kind: WpStateKind.Loading,
          title: '正在加载订阅',
          // 空列表阶段也展示当前进度，避免用户误以为卡死在固定文案上。
          message: this.loadProgressText.length > 0 ? this.loadProgressText : '正在同步 Steam Workshop 订阅',
        })
          .width('100%')
          .layoutWeight(1)
      } else if (this.items.length === 0 && this.loadError.length > 0) {
        this.errorView()
      } else if (this.items.length === 0) {
        this.emptyView()
      } else {
        this.gridView()
      }
    }
    .width('100%')
    .height('100%')
      .bindSheet($$this.showLoginSheet, this.steamLoginPanel(), {
      height: SheetSize.LARGE,
      preferType: wpSheetType(),
      width: wpSheetWidth(),
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.45)',
      onDisappear: () => {
        this.showLoginSheet = false;
      },
      })
      }
    }
    .width('100%')
    .height('100%')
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

  @Builder
  gridView(): void {
    Column() {
      Row() {
        Text(this.tr(this.isLoading
          ? (this.loadProgressText.length > 0 ? this.loadProgressText : '正在同步订阅')
          : (this.isShowingCachedItems ? `本地缓存 · ${this.items.length} 项订阅` : (this.laterWindow || this.continuation !== null
            ? `本组 ${this.items.length} 项` : `共 ${this.items.length} 项订阅`))))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
        Blank()
        Text(this.tr(this.isLoading ? '同步中' : (this.isShowingCachedItems ? '重试刷新' : '刷新')))
          .fontSize(WpFont.caption)
          .fontColor(this.isLoading ? this.pal().text3 : this.pal().text2)
          .padding({ left: WpSpacing.md, right: WpSpacing.md })
      }
      .width('100%')
      .height(44)
      .padding({
        left: WpSpacing.md,
        right: WpSpacing.md,
      })
      .onClick(() => {
        if (!this.isLoading) {
          this.requestedCursor = this.displayedCursor;
          this.refreshData();
        }
      })
      .accessibilityText(this.tr(this.isLoading
        ? '正在同步订阅列表'
        : (this.isShowingCachedItems ? '刷新订阅列表，当前显示本地缓存' : '刷新订阅列表')))

      if (this.laterWindow || this.continuation !== null) {
        Row({ space: WpSpacing.sm }) {
          if (this.laterWindow || this.loadError.length > 0) {
            Button(this.tr('返回开头')).height(44).enabled(!this.isLoading)
              .onClick(() => this.readWindow(firstLibraryCursor()))
          }
          if (this.continuation !== null) {
            Button(this.tr('继续读取')).height(44).enabled(!this.isLoading && !this.appInBackground && !this.isShowingCachedItems)
              .onClick(() => {
                if (this.continuation !== null) { this.readWindow(this.continuation); }
              })
          }
        }.width('100%').padding({ left: WpSpacing.md, right: WpSpacing.md })
      }

      if (this.isShowingCachedItems) {
        Text(this.tr('当前显示上次同步的公开列表，网络恢复后点击“重试刷新”获取最新数据。'))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
          .width('100%')
          .padding({ left: WpSpacing.md, right: WpSpacing.md, bottom: WpSpacing.sm })
      }

      if (this.loadError.length > 0) {
        Text(this.tr(this.loadError))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().danger)
          .width('100%')
          .padding({ left: WpSpacing.md, right: WpSpacing.md, bottom: WpSpacing.sm })
      }

      if (!this.isLoading && !this.isShowingCachedItems && this.missingItem().length > 0) {
        Button(this.tr('重试缺失详情') + ' · ' + this.missingItem()).height(44)
          .enabled(!this.retryingItem && !this.appInBackground)
          .onClick((): void => { this.retryMissingItem(); })
      }
      WallpaperGrid({
        items: this.items,
        visibleItemCount: this.visibleItemCount,
        onCardClick: (clickedItem: WallpaperItem) => {
          router.pushUrl({
            url: 'pages/DetailPage',
            params: {
              workshopId: clickedItem.workshopId,
              title: clickedItem.title,
              author: clickedItem.author,
              previewUrl: clickedItem.previewUrl,
              fileSizeBytes: clickedItem.fileSizeBytes,
              score: clickedItem.score,
              wallpaperType: clickedItem.wallpaperType,
              resourceSource: clickedItem.resourceSource ?? 'public-preview',
            },
          }).catch((_e: Error) => {
            hilog.warn(DOMAIN, TAG, 'Navigate to detail failed');
          });
        },
      })
        .padding({ left: WpSpacing.md, right: WpSpacing.md })
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  errorView(): void {
    Column() {
      WpStateView({
        kind: WpStateKind.Error,
        title: '加载失败',
        message: this.loadError,
        actionLabel: this.isNetworkLibraryError() ? '打开网络加速' : '重试',
        onAction: () => {
          if (this.isNetworkLibraryError()) {
            this.openNetworkSettings();
          } else if (!this.hasSession && !this.needsLogin) {
            this.retryAccess();
          } else {
            this.loadError = '';
            this.refreshData();
          }
        },
      })
        .width('100%')
        .layoutWeight(1)

      if (this.isNetworkLibraryError()) {
        Row() {
          WpButton({
            label: '重试',
            kind: WpButtonKind.Primary,
            buttonHeight: 44,
            onPress: () => {
              this.loadError = '';
              this.refreshData();
            },
          })
        }
        .width(180)
        .margin({ bottom: 48 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  private isNetworkLibraryError(): boolean {
    return this.loadError.indexOf('网络加速') >= 0 ||
      this.loadError.indexOf('Steam 社区响应超时') >= 0 ||
      this.loadError.indexOf('无法访问') >= 0;
  }

  private openNetworkSettings(): void {
    router.replaceUrl({ url: 'pages/Index', params: { initialTab: 3 } }).catch((_error: Error) => {
      hilog.warn(DOMAIN, TAG, 'Navigate to network settings failed');
    });
  }

  @Builder
  emptyView(): void {
    WpStateView({
      kind: WpStateKind.Empty,
      title: '暂无订阅',
      message: this.hasSession
        ? '订阅列表为空。在 Steam Workshop 订阅 Wallpaper Engine 壁纸后，回来即可刷新查看。'
        : '登录 Steam 后可同步订阅列表',
      actionLabel: this.hasSession ? '前往发现' : '前往登录',
      onAction: () => {
        if (this.hasSession) {
          // 空态的首要下一步是发现可订阅内容；返回主壳时不保留无内容页面。
          router.replaceUrl({ url: 'pages/Index', params: { initialTab: 0 } }).catch((_error: Error) => {
            hilog.warn(DOMAIN, TAG, 'Navigate to discover from subscriptions failed');
          });
        } else {
          this.showLoginSheet = true;
        }
      },
    })
      .width('100%')
      .layoutWeight(1)
  }

  @Builder
  loginPrompt(): void {
    WpStateView({
      kind: WpStateKind.LoginRequired,
      title: this.loginTitle,
      message: this.loginMessage,
      actionLabel: '前往登录',
      onAction: () => {
        this.showLoginSheet = true;
      },
    })
      .width('100%')
      .layoutWeight(1)
  }

  @Builder
  steamLoginPanel(): void {
    SteamLoginSheet({
      onLoginSuccess: (user: SteamUserInfo) => {
        if (!this.isActive) {
          return;
        }
        this.accessSequence += 1;
        this.resetWindow();
        this.items = [];
        this.visibleItemCount = 0;
        this.steamId = user.steamId;
        this.needsLogin = false;
        this.hasSession = true;
        this.loginTitle = '需要登录 Steam';
        this.loginMessage = '登录 Steam 后即可在此查看订阅内容。';
        this.isLoading = true;
        this.showLoginSheet = false;
        this.refreshData();
      },
      onLoginCancel: () => {
        this.showLoginSheet = false;
      },
    })
  }

  private async checkAccess(accessSequence: number): Promise<void> {
    let user: SteamUserInfo | null = null;
    try {
      user = await getLoginState();
    } catch (_error) {
      if (!this.isActive || accessSequence !== this.accessSequence) {
        return;
      }
      this.needsLogin = false;
      this.hasSession = false;
      this.loadProgressText = '';
      this.loadError = '无法读取 Steam 登录状态，请重试';
      this.isLoading = false;
      return;
    }
    if (!this.isActive || accessSequence !== this.accessSequence) {
      return;
    }
    if (user === null) {
      this.needsLogin = true;
      this.hasSession = false;
      this.isLoading = false;
      return;
    }
    this.steamId = user.steamId;
    this.needsLogin = false;
    // 已验签的本地身份是账号卡和页面入口的持久状态；WebView 会在
    // 实际加载 Workshop 时自行确认 Cookie 是否仍有效。
    this.hasSession = true;
    this.refreshData();
  }

  private retryAccess(): void {
    if (!this.isActive) {
      return;
    }
    const accessSequence: number = this.accessSequence + 1;
    this.accessSequence = accessSequence;
    this.needsLogin = false;
    this.hasSession = false;
    this.loadError = '';
    this.loadProgressText = '';
    this.isLoading = true;
    this.checkAccess(accessSequence);
  }

  private refreshData(): void {
    if (!this.isActive) {
      return;
    }
    this.loadSequence += 1;
    this.backgroundPaused = false;
    this.loadError = '';
    this.isShowingCachedItems = false;
    this.loadProgressText = '';
    this.clearBridgeLoadTimeout();
    this.clearResolveLoadTimeout();
    if (this.bridgeRef !== null) {
      this.bridgeRef.cancelLoad();
    }
    if (!this.hasSession) {
      this.isLoading = false;
      return;
    }
    this.isLoading = true;
    this.renderedSequence = -1;
    if (this.appInBackground) {
      // 后台期间完成 checkAccess 时挂起桥接启动，待回到前台由 onAppBackgroundChange 恢复，避免无限加载。
      this.backgroundPaused = true;
      return;
    }
    if (this.bridgeRef === null) {
      // WebView 尚未回传实例时先保持加载态，onReady() 会继续这次请求。
      this.armBridgeLoadTimeout(this.loadSequence);
      return;
    }
    this.startBridgeLoad(this.bridgeRef);
  }

  private async onSubscriptionsExtracted(ids: string[], ownerId: string, continuation: SteamLibraryCursor | null): Promise<void> {
    // 超时或离开页面后到达的旧回调不能重新打开加载态。
    if (!this.isActive || !this.isLoading) {
      return;
    }
    if (ownerId !== this.steamId) { return; }
    const requestSequence: number = this.loadSequence;
    this.clearBridgeLoadTimeout();
    this.isShowingCachedItems = false;
    const cursor: SteamLibraryCursor = this.requestedCursor;
    const later: boolean = cursor.page > 1 || cursor.after.length > 0;
    if (ids.length === 0 && later) {
      if (this.laterWindow && cursor.page === this.displayedCursor.page && cursor.after === this.displayedCursor.after) {
        // 正在展示的后续组已被清空。重新读取开头来更新快照。
        this.resetWindow();
        this.items = [];
        this.visibleItemCount = 0;
        this.refreshData();
        return;
      }
      this.continuation = null;
      this.requestedCursor = this.displayedCursor;
      this.loadProgressText = '';
      this.isLoading = false;
      return;
    }
    if (ids.length === 0) {
      this.resetWindow();
      // 页面已成功完成提取且明确没有订阅时，空列表是当前账号的真实状态；
      // 不能再回退到旧缓存，否则用户取消订阅后仍会看到过期卡片。
      this.clearResolveLoadTimeout();
      this.items = [];
      this.visibleItemCount = 0;
      this.renderedSequence = -1;
      this.loadProgressText = '';
      this.loadError = '';
      this.isLoading = false;
      try {
        saveSteamLibraryCacheSync(ownerId, 'subscriptions', [], []);
      } catch (_error) {
        // 空状态展示不依赖缓存写入成功。
      }
      return;
    }
    const currentSteamId: string = ownerId;
    let cachedItems: WallpaperItem[] = [];
    try {
      const cached: SteamLibraryCacheResult | null =
        await readSteamLibraryCache(currentSteamId, 'subscriptions');
      if (cached !== null) {
        cachedItems = cached.items.filter((item: WallpaperItem): boolean =>
          ids.indexOf(item.workshopId) >= 0);
      }
    } catch (_error) {
      // 旧元数据缓存读取失败不阻断本次在线同步。
    }
    if (!this.isActive || requestSequence !== this.loadSequence || !this.isLoading || ownerId !== this.steamId) {
      return;
    }
    try {
      // 保留仍然属于当前 ID 集合的旧卡片；详情刷新失败时可直接回退展示。
      if (!later) { saveSteamLibraryCacheSync(currentSteamId, 'subscriptions', ids, cachedItems); }
    } catch (_error) {
      // 缓存失败不阻断本次在线列表展示。
    }
    this.armResolveLoadTimeout(requestSequence);
    resolveLibraryItems(ids, (batch: WallpaperItem[], completedCount: number, totalCount: number) => {
      if (later) {
        if (this.isActive && requestSequence === this.loadSequence && this.isLoading) {
          this.armResolveLoadTimeout(requestSequence);
          this.loadProgressText = `正在读取下一组 · ${completedCount}/${totalCount}`;
        }
        return;
      }
      this.appendResolvedBatch(requestSequence, batch, totalCount, '正在同步');
    }, (): boolean => {
      return !this.isActive || requestSequence !== this.loadSequence;
    }, cachedItems)
      .then((mapped: WallpaperItem[]) => {
        if (requestSequence !== this.loadSequence || !this.isLoading || ownerId !== this.steamId) {
          return;
        }
        this.clearResolveLoadTimeout();
        this.continuation = continuation;
        this.displayedCursor = cursor;
        this.laterWindow = later;
        this.items = mapped;
        this.visibleItemCount = mapped.length;
        try {
          if (!later) { saveSteamLibraryCacheSync(ownerId, 'subscriptions', ids, mapped); }
        } catch (_error) {
          // 元数据缓存失败不阻断本次在线列表展示。
        }
        this.loadError = '';
        this.loadProgressText = '';
        this.isLoading = false;
        hilog.info(DOMAIN, TAG, `Loaded ${mapped.length} subscriptions`);
      })
      .catch(() => {
        if (requestSequence !== this.loadSequence || !this.isLoading) {
          return;
        }
        this.clearResolveLoadTimeout();
        this.loadProgressText = '';
        this.loadError = '订阅详情加载失败，请稍后重试';
        this.isLoading = false;
      });
  }

  private onLibraryProgress(pageNumber: number, collectedCount: number): void {
    if (!this.isActive || !this.isLoading) {
      return;
    }
    this.loadProgressText = `正在读取订阅 · 第 ${pageNumber} 页 · 已找到 ${collectedCount} 项`;
    // 有进展就重新计时：只有长时间无进展才视为 Steam 社区无响应。
    if (!this.appInBackground && this.bridgeRef !== null && this.bridgeRef.isBusy) {
      this.armBridgeLoadTimeout(this.loadSequence);
    }
  }

  private appendResolvedBatch(
    requestSequence: number,
    batch: WallpaperItem[],
    totalCount: number,
    progressLabel: string,
  ): void {
    if (!this.isActive || requestSequence !== this.loadSequence || !this.isLoading) {
      return;
    }
    if (this.renderedSequence !== requestSequence) {
      this.renderedSequence = requestSequence;
      this.items = [];
      this.visibleItemCount = 0;
    }
    this.items = this.items.concat(batch);
    this.visibleItemCount = this.items.length;
    this.loadProgressText = `${progressLabel} · 已加载 ${this.items.length}/${totalCount} 项`;
  }

  private startBridgeLoad(bridge: SteamLibraryBridge): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.clearBridgeLoadTimeout();
    this.clearResolveLoadTimeout();
    const requestSequence: number = this.loadSequence;
    this.armBridgeLoadTimeout(requestSequence);
    try {
      bridge.loadSubscriptions(this.steamId, this.requestedCursor);
    } catch (_error) {
      this.handleBridgeError('Steam 社区暂时无法访问');
    }
  }

  private onLibraryBridgeResumed(): void {
    if (!this.isActive || this.appInBackground || !this.isLoading ||
      this.bridgeRef === null || !this.bridgeRef.isBusy) {
      return;
    }
    this.armBridgeLoadTimeout(this.loadSequence);
  }

  private handleBridgeError(message: string): void {
    if (!this.isActive) {
      return;
    }
    this.clearBridgeLoadTimeout();
    this.clearResolveLoadTimeout();
    if (isSteamSessionExpiredMessage(message)) {
      this.expireSession();
      return;
    }
    this.loadCachedSubscriptions(this.loadSequence, message.length > 0 ? message : 'Steam 社区暂时无法访问', true);
  }

  /** WebView 已确认会话失效时，仅当前用户库页回到重新授权态，不清理全局会话。 */
  private expireSession(): void {
    this.resetWindow();
    const accessSequence: number = this.accessSequence + 1;
    this.accessSequence = accessSequence;
    this.loadSequence += 1;
    this.backgroundPaused = false;
    this.isLoading = true;
    this.items = [];
    this.visibleItemCount = 0;
    this.renderedSequence = -1;
    this.loadError = '';
    this.loadProgressText = '';
    if (!this.isActive || accessSequence !== this.accessSequence) {
      return;
    }
    this.steamId = '';
    this.hasSession = false;
    this.needsLogin = true;
    this.loginTitle = '需要重新授权 Steam';
    this.loginMessage = 'Steam 社区没有返回当前会话，请重新授权后查看订阅；收藏和购买页登录状态不会因此被清除。';
    this.isLoading = false;
  }

  private loadCachedSubscriptions(
    requestSequence: number,
    fallbackMessage: string,
    showErrorWhenEmpty: boolean,
  ): void {
    if (!this.isActive) {
      return;
    }
    if (this.requestedCursor.page > 1 || this.requestedCursor.after.length > 0) {
      this.loadProgressText = '';
      this.loadError = fallbackMessage;
      this.isLoading = false;
      return;
    }
    if (this.steamId.length === 0) {
      this.loadError = showErrorWhenEmpty ? fallbackMessage : '';
      this.isLoading = false;
      return;
    }
    readSteamLibraryCache(this.steamId, 'subscriptions')
      .then((cached) => {
        if (requestSequence !== this.loadSequence || !this.isLoading) {
          return;
        }
        if (cached === null || cached.ids.length === 0) {
          this.loadProgressText = '';
          this.isShowingCachedItems = false;
          this.loadError = showErrorWhenEmpty ? fallbackMessage : '';
          this.isLoading = false;
          return;
        }
        if (cached.items.length > 0) {
          this.items = cached.items;
          this.visibleItemCount = cached.items.length;
          this.renderedSequence = -1;
          this.loadProgressText = '';
          this.isShowingCachedItems = true;
          this.loadError = '';
          this.isLoading = false;
          return;
        }
        this.armResolveLoadTimeout(requestSequence);
        resolveLibraryItems(cached.ids, (batch: WallpaperItem[], completedCount: number, totalCount: number) => {
          this.appendResolvedBatch(requestSequence, batch, totalCount, '正在恢复缓存');
        }, (): boolean => {
          return !this.isActive || requestSequence !== this.loadSequence;
        })
          .then((mapped: WallpaperItem[]) => {
            if (requestSequence !== this.loadSequence || !this.isLoading) {
              return;
            }
            this.clearResolveLoadTimeout();
            this.items = mapped;
            this.visibleItemCount = mapped.length;
            try {
              saveSteamLibraryCacheSync(this.steamId, 'subscriptions', cached.ids, mapped);
            } catch (_error) {
              // 元数据缓存失败不阻断缓存列表展示。
            }
            this.loadProgressText = '';
            this.isShowingCachedItems = true;
            this.loadError = '';
            this.isLoading = false;
          })
          .catch(() => {
            if (requestSequence !== this.loadSequence || !this.isLoading) {
              return;
            }
            this.clearResolveLoadTimeout();
            this.loadProgressText = '';
            this.loadError = fallbackMessage;
            this.isLoading = false;
          });
      })
      .catch(() => {
        if (requestSequence !== this.loadSequence || !this.isLoading) {
          return;
        }
        this.loadError = fallbackMessage;
        this.isLoading = false;
      });
  }

  private armBridgeLoadTimeout(requestSequence: number): void {
    this.clearBridgeLoadTimeout();
    this.bridgeLoadTimer = setTimeout((): void => {
      this.bridgeLoadTimer = -1;
      if (requestSequence !== this.loadSequence || !this.isLoading) {
        return;
      }
      if (this.appInBackground) {
        this.backgroundPaused = true;
        return;
      }
      if (this.bridgeRef !== null) {
        this.bridgeRef.cancelLoad();
      }
      this.loadCachedSubscriptions(requestSequence, 'Steam 社区响应超时，请检查网络加速后重试', true);
    }, BRIDGE_LOAD_TIMEOUT_MS);
  }

  private armResolveLoadTimeout(requestSequence: number): void {
    this.clearResolveLoadTimeout();
    this.resolveLoadTimer = setTimeout((): void => {
      this.resolveLoadTimer = -1;
      if (requestSequence !== this.loadSequence || !this.isLoading) {
        return;
      }
      if (this.appInBackground) {
        this.backgroundPaused = true;
        return;
      }
      this.loadError = '订阅详情加载超时，请稍后重试';
      this.isLoading = false;
    }, RESOLVE_LOAD_TIMEOUT_MS);
  }

  private clearBridgeLoadTimeout(): void {
    if (this.bridgeLoadTimer !== -1) {
      clearTimeout(this.bridgeLoadTimer);
      this.bridgeLoadTimer = -1;
    }
  }

  private clearResolveLoadTimeout(): void {
    if (this.resolveLoadTimer !== -1) {
      clearTimeout(this.resolveLoadTimer);
      this.resolveLoadTimer = -1;
    }
  }
}
