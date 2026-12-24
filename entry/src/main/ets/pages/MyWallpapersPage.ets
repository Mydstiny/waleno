import { AnimatedInfo, readAnimatedInfo } from '../services/FrameCaptureService';
/**
 * MyWallpapersPage.ets — local wallpaper library.
 */
import { router } from '@kit.ArkUI';
import { fileUri, picker, hash, fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppMotion, DARK, LIGHT, Palette, hexToRgba, paletteFor } from '../common/Theme';
import {
  WpButtonKind,
  WpFont,
  WpRadius,
  WpSpacing,
  WpStateKind,
  wpColor,
  wpPageHorizontalPadding, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { LocalWallpaper } from '../model/LocalWallpaper';
import { WallpaperResourceSource, WallpaperType, wallpaperResourceSourceLabel } from '../model/WallpaperItem';
import { ActionSheet } from '../components/ActionSheet';
import { ToastSheet } from '../components/ToastSheet';
import { WpButton } from '../components/WpButton';
import { WpIconButton } from '../components/WpIconButton';
import { WpPage } from '../components/WpPage';
import { HdsNavigation, HdsNavigationTitleMode, hdsMaterial, ScrollEffectType } from '@kit.UIDesignKit';
import { WpStateView } from '../components/WpStateView';
import {
  deleteWallpaper,
  classifyLocalWallpaperFile,
  importPickedWallpaper,
  LOCAL_WALLPAPER_CACHE_LIMIT_BYTES,
  LOCAL_WALLPAPER_LIMIT_OPTIONS_MB,
  formatLocalWallpaperLimit,
  getDeviceFreeBytes,
  saveLocalWallpaperLimit,
  queryAllWallpapers,
  toggleWallpaperCollection, supportsMediaRecovery, enableMediaRecovery, restoreMissingMedia,
  findLocalWallpaperById,
  isMpkgFileName,
  prepareWallpaperForPreview,
  touchWallpaper,
} from '../services/LocalWallpaperStore';
import {
  deleteCachedWorkshopPackage,
  cancelWorkshopPackage,
  extractWorkshopPackage,
  importPickedWorkshopPackage,
  queryCachedWorkshopPackages,
  clearCachedWorkshopPackages,
  queryActiveWorkshopDownloads,
  WorkshopPackageCancelResult,
  WorkshopPackageDownloadActivity,
  WorkshopPackageExtractResult,
  WorkshopPackageRecord,
  WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES,
} from '../services/WorkshopDownloadService';
import { translateAppText } from '../common/AppI18n';
import { isPlayableCompatStatus } from '../services/WallpaperProjectResolver';
import { VideoInfo, probeVideoInfo } from '../services/VideoThumbnailService';
import { WallpaperShareBridge } from '../services/WallpaperShareBridge';
import { SHARE_MAX_ITEMS, WALLPAPER_SHARE_EXTENSION, WALLPAPER_SHARE_UTD } from '../model/WallpaperShareManifest';

const DOMAIN = 0x0006;
const TAG = 'MyWallpapersPage';
/** 详情弹窗关闭动画后再弹出删除确认（ms）。 */
const DETAIL_DELETE_CONFIRM_DELAY_MS: number = 360;

enum LocalSortMode {
  Recent = 0,
  Name = 1,
  Size = 2,
}

/** 底部留白：让最后一行内容能完整滚到悬浮 Tab 栏上方。 */
const LIBRARY_BOTTOM_SPACER: number = 140;
/** HDS MINI 标题栏行高，与发现/设置页一致。 */
const HDS_MINI_TITLE_HEIGHT: number = 56;
const HEADER_BOTTOM_GAP: number = 8;
/** 底部渐隐高度：与悬浮 Tab 栏衔接。 */
const BOTTOM_FADE_HEIGHT: number = 96;

/** 本地库类型筛选：图片（静态）、动图（GIF/WebP）、视频、其他（Web/Scene/音频等）。 */
enum LocalTypeFilter {
  All = 0,
  Image = 1,
  Animated = 2,
  Video = 3,
  Other = 4,
  Pending = 5,
  Original = 7,
  Starred = 8,
  Later = 9,
}

/** 互动 / 场景壁纸的能力受限提醒（中文键，交给 AppI18n 翻译）。 */
const INTERACTIVE_SCENE_NOTICE: string = '这是互动/场景壁纸：当前只能预览作者提供的预览动画，触摸交互、实时渲染与作者设置暂不支持。文件已完整保存，可选择任意一帧设为静态壁纸。';
const INTERACTIVE_WEB_NOTICE: string = '这是网页互动壁纸：当前只能预览作者提供的预览动画，网页交互暂不支持。文件已完整保存，可选择任意一帧设为静态壁纸。';
const INTERACTIVE_VIDEO_NOTICE: string = '这是电脑端导出的场景视频：画面可以播放，但触摸交互与作者设置不可用。';

@Component
export struct MyWallpapersPage {
  @Prop @Watch('onShareVisibilityChange') tabVisible: boolean = false;
  @StorageProp('wallpaperSelectionCancelVersion') @Watch('onSelectionCancelRequest') selectionCancelVersion: number = 0;
  @State selectionMode: boolean = false;
  @State selectedIds: number[] = [];
  @State sharePreparing: boolean = false;
  @State knockReady: boolean = false;
  private shareBridge: WallpaperShareBridge | null = null;
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  @StorageProp('currentDeviceType') currentDeviceType: string = 'unknown';
  @State libraryWidth: number = 0;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('currentTheme') downloadTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('wallpaperShareRequest') @Watch('onReceiveRequest') receiveRequest: number = 0;
  @StorageLink('requestedPcWallpaperId') @Watch('onRequestedPcWallpaper') requestedPcWallpaperId: number = -1;
  private gridScroller: Scroller = new Scroller();
  @State emptyReveal: boolean = false;
  private emptyScroller: Scroller = new Scroller();
  private emptyRevealTimer: number = -1;
  private detailDeleteTimer: number = -1;
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  private pal(): Palette {
    return paletteFor(this.downloadTheme, this.accentColor);
  }

  @StorageLink('localWallpaperDataVersion') @Watch('onLocalWallpaperDataVersionChange') localWallpaperDataVersion: number = 0;
  @StorageLink('workshopDownloadActivityVersion') @Watch('onWorkshopDownloadActivityVersionChange') workshopDownloadActivityVersion: number = 0;
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State items: LocalWallpaper[] = [];
  @State packages: WorkshopPackageRecord[] = [];
  @State activeDownloads: WorkshopPackageDownloadActivity[] = [];
  @State isLoading: boolean = true;
  @State isPackageLoading: boolean = true;
  @State showDeleteSheet: boolean = false;
  /** 长按查看详情；分享或进入多选由弹窗内的操作明确触发。 */
  @State @Watch('onDetailVisibilityChange') showDetailSheet: boolean = false;
  @State detailItem: LocalWallpaper | null = null;
  @State detailVideoInfo: string = '';
  private detailSequence: number = 0;
  @State showPackageDeleteSheet: boolean = false;
  @State showClearPackageSheet: boolean = false;
  @State showNoticeSheet: boolean = false;
  @State noticeTitle: string = '提示';
  @State noticeMessage: string = '';
  @State loadError: string = '';
  @State deleteTarget: LocalWallpaper | null = null;
  /** 多选批量删除的壁纸 id；非空时删除确认弹窗按批量文案与流程处理。 */
  @State deleteIds: number[] = [];
  /** 详情弹窗里点了删除：等详情弹窗关闭后再弹出删除确认，避免两个弹窗同时切换。 */
  private pendingDetailDelete: boolean = false;
  @State packageDeleteTarget: WorkshopPackageRecord | null = null;
  @State isImporting: boolean = false;
  @State isRemoving: boolean = false;
  @State cancellingDownloadId: string = '';
  @State extractingPackageId: string = '';
  @State searchText: string = '';
  /** 用户可扩容的本地库上限（默认 512 MB），与 LocalWallpaperStore 共用同一个 AppStorage 键。 */
  @StorageProp('localWallpaperLimitBytes') limitBytes: number = LOCAL_WALLPAPER_CACHE_LIMIT_BYTES;
  @State showQuotaSheet: boolean = false;
  @State deviceFreeBytes: number = -1;
  @State sortMode: LocalSortMode = LocalSortMode.Recent;
  @State typeFilter: LocalTypeFilter = LocalTypeFilter.All;
  @State pressedLocalPath: string = '';
  @State preparingLocalId: number = 0;
  private previewPreparationSequence: number = 0;
  /** 按文件路径隔离缩略图失败态，避免一张损坏图片影响其它本地项目。 */
  @State failedPreviewPaths: string[] = [];
  private loadSequence: number = 0;
  @State private imageKinds: Record<string, string> = {};

  private async classifyImages(rows: LocalWallpaper[], sequence: number): Promise<void> {
    let kinds: Record<string, string> = {};
    let pending: number = 0;
    for (const item of rows) {
      if (!this.isActive || this.appInBackground || sequence !== this.loadSequence) { return; }
      if (item.wallpaperType !== WallpaperType.IMAGE) { continue; }
      const key: string = item.id.toString();
      if (/\.(jpe?g|bmp)$/i.test(item.filePath)) {
        kinds[key] = 'still';
      } else {
        try {
          const info: AnimatedInfo = await readAnimatedInfo(item.filePath);
          if (sequence !== this.loadSequence || !this.isActive) { return; }
          kinds[key] = info.frameCount === 1 ? 'still' : info.frameCount > 1 &&
            (info.delays.some((ms: number): boolean => ms > 0) ||
              /\.(gif|apng|webp|png)$/i.test(item.filePath)) ? 'motion' : 'unknown';
        } catch (_error) { kinds[key] = 'unknown'; }
      }
      if (++pending === 24) {
        this.imageKinds = kinds;
        const next: Record<string, string> = {};
        for (const id of Object.keys(kinds)) { next[id] = kinds[id]; }
        kinds = next;
        pending = 0;
      }
    }
    if (sequence === this.loadSequence && this.isActive) { this.imageKinds = kinds; }
  }
  private packageLoadSequence: number = 0;
  private operationSequence: number = 0;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** 系统文件选择器切出应用时保留导入操作。 */
  private filePickerOpen: boolean = false;

  aboutToAppear(): void {
    this.isActive = true;
    this.backgroundPaused = this.appInBackground;
    this.resetRouteState();
    this.shareBridge = new WallpaperShareBridge(getContext(this) as common.UIAbilityContext, {
      selectedIds: (): number[] => this.activeShareIds(),
      active: (): boolean => this.isActive && this.tabVisible && !this.appInBackground &&
        ((this.selectionMode && this.selectedIds.length <= SHARE_MAX_ITEMS) ||
          (this.showDetailSheet && this.detailItem !== null)),
      busy: (busy: boolean): void => { if (this.isActive) { this.sharePreparing = busy; } },
      ready: (ready: boolean): void => { if (this.isActive) { this.knockReady = ready; } },
      error: (message: string): void => { if (this.isActive && !this.appInBackground) { this.openNotice('分享失败', message); } },
    });
    if (!this.appInBackground) {
      this.loadItems();
      this.loadPackages();
      this.loadActiveDownloads();
      this.onRequestedPcWallpaper();
    }
  }

  /**
   * 切到后台只记录暂停状态：弹窗、进行中的导入/删除和当前列表都保持原样，
   * 回到前台后接着显示，不取消用户已经发起的操作。
   */
  private onAppBackgroundChange(): void {
    this.shareBridge?.refresh();
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      this.cancelPreviewPreparation();
      if (!this.backgroundPaused) {
        this.backgroundPaused = true;
        this.pressedLocalPath = '';
      }
      return;
    }
    if (!this.backgroundPaused) {
      return;
    }
    this.backgroundPaused = false;
    if (this.filePickerOpen) {
      return;
    }
    this.loadItems();
    this.loadPackages();
    this.loadActiveDownloads();
    this.onRequestedPcWallpaper();
  }

  private onRequestedPcWallpaper(): void {
    const id: number = this.requestedPcWallpaperId;
    if (!this.isActive || !this.tabVisible || this.appInBackground || id <= 0) { return; }
    const current = (): boolean => this.isActive && this.tabVisible && !this.appInBackground &&
      this.requestedPcWallpaperId === id;
    findLocalWallpaperById(id).then((item: LocalWallpaper | null): void => {
      if (!current()) { return; }
      this.requestedPcWallpaperId = -1;
      if (item === null) {
        this.openNotice('暂时无法预览', '这条收件对应的壁纸已移除或文件暂不可用');
        return;
      }
      this.cancelSelection();
      this.showDetailSheet = false;
      this.cancelPreviewPreparation();
      this.onCellClick(item);
    }).catch((): void => {
      if (current()) {
        this.requestedPcWallpaperId = -1;
        this.openNotice('暂时无法预览', '暂时无法读取壁纸索引，请稍后重试');
      }
    });
  }

  /** 下载页可能长期驻留在主壳 TabContent；重新进入时清除上一轮操作和筛选状态。 */
  private resetRouteState(): void {
    this.cancelPreviewPreparation();
    this.clearDetailDeleteTimer();
    this.clearEmptyRevealTimer();
    this.pendingDetailDelete = false;
    this.loadSequence += 1;
    this.packageLoadSequence += 1;
    this.operationSequence += 1;
    this.items = [];
    this.packages = [];
    this.activeDownloads = [];
    this.isLoading = true;
    this.isPackageLoading = true;
    this.showDeleteSheet = false;
    this.showPackageDeleteSheet = false;
    this.showClearPackageSheet = false;
    this.showNoticeSheet = false;
    this.showQuotaSheet = false;
    this.noticeTitle = '提示';
    this.noticeMessage = '';
    this.loadError = '';
    this.deleteTarget = null;
    this.packageDeleteTarget = null;
    this.isImporting = false;
    this.isRemoving = false;
    this.cancellingDownloadId = '';
    this.extractingPackageId = '';
    this.filePickerOpen = false;
    this.searchText = '';
    this.sortMode = LocalSortMode.Recent;
    this.typeFilter = LocalTypeFilter.All;
    this.pressedLocalPath = '';
    this.failedPreviewPaths = [];
    this.selectionMode = false;
    this.selectedIds = [];
    this.sharePreparing = false;
    this.knockReady = false;
    AppStorage.setOrCreate<boolean>('wallpaperSelectionActive', false);
  }

  private clearDetailDeleteTimer(): void {
    if (this.detailDeleteTimer !== -1) {
      clearTimeout(this.detailDeleteTimer);
      this.detailDeleteTimer = -1;
    }
  }

  private clearEmptyRevealTimer(): void {
    if (this.emptyRevealTimer !== -1) {
      clearTimeout(this.emptyRevealTimer);
      this.emptyRevealTimer = -1;
    }
  }

  private onShareVisibilityChange(): void {
    if (!this.tabVisible) {
      this.cancelPreviewPreparation();
      this.showDetailSheet = false;
      this.cancelSelection();
    } else {
      this.shareBridge?.refresh();
      this.onRequestedPcWallpaper();
    }
  }

  private activeShareIds(): number[] {
    if (this.showDetailSheet && this.detailItem !== null) { return [this.detailItem.id]; }
    return this.selectionMode ? this.selectedIds.slice() : [];
  }

  private onReceiveRequest(): void {
    this.showDetailSheet = false;this.cancelSelection();
  }

  private onDetailVisibilityChange(): void {
    if (!this.showDetailSheet) { this.detailSequence += 1; }
    this.shareBridge?.refresh();
  }

  private selectFromDetails(): void {
    const item: LocalWallpaper | null = this.detailItem;
    if (item === null || !this.isActive || this.appInBackground || this.sharePreparing || this.isImporting || this.isRemoving) { return; }
    const next: number[] = this.selectionMode ? this.selectedIds.slice() : [];
    if (next.indexOf(item.id) < 0) {
      if (next.length >= SHARE_MAX_ITEMS) { this.openNotice('选择数量已达上限', '一次最多分享20张壁纸，请分批选择。');return; }
      next.push(item.id);
    }
    this.showDetailSheet = false;this.selectionMode = true;this.selectedIds = next;
    AppStorage.setOrCreate<boolean>('wallpaperSelectionActive', true);
    this.shareBridge?.refresh();
  }

  private onSelectionCancelRequest(): void { this.cancelSelection(); }

  private cancelSelection(): void {
    this.selectionMode = false;this.selectedIds = [];
    AppStorage.setOrCreate<boolean>('wallpaperSelectionActive', false);
    this.shareBridge?.refresh();
  }

  private toggleSelection(item: LocalWallpaper): void {
    if (!this.isActive || this.appInBackground || this.isImporting || this.isRemoving || this.sharePreparing) { return; }
    const exists: boolean = this.selectedIds.indexOf(item.id) >= 0;
    if (!exists && this.selectedIds.length >= SHARE_MAX_ITEMS) {
      this.openNotice('选择数量已达上限', '一次最多分享20张壁纸，请分批选择。');return;
    }
    this.selectionMode = true;
    this.selectedIds = exists ? this.selectedIds.filter((id: number): boolean => id !== item.id) : [...this.selectedIds, item.id];
    AppStorage.setOrCreate<boolean>('wallpaperSelectionActive', true);
    this.shareBridge?.refresh();
  }

  private selectedSize(): string {
    let total: number = 0;
    for (const row of this.items) {
      if (this.selectedIds.indexOf(row.id) >= 0) { total += row.fileSizeBytes; }
    }
    return this.formatFileSize(total);
  }

  private selectVisible(): void {
    if (this.sharePreparing) { return; }
    const visible: LocalWallpaper[] = this.visibleItems();
    const next: number[] = this.selectedIds.slice();
    if (visible.every((item: LocalWallpaper): boolean => next.indexOf(item.id) >= 0)) {
      this.selectedIds = next.filter((id: number): boolean => !visible.some((item: LocalWallpaper): boolean => item.id === id));
    } else {
      for (let i: number = 0; i < visible.length; i++) { if (next.indexOf(visible[i].id) < 0) { next.push(visible[i].id); } }
      if (next.length > SHARE_MAX_ITEMS) { this.openNotice('选择数量已达上限', '一次最多分享20张壁纸，请分批选择。');return; }
      this.selectedIds = next;
    }
    this.shareBridge?.refresh();
  }

  private allVisibleSelected(): boolean {
    const visible: LocalWallpaper[] = this.visibleItems();
    return visible.length > 0 && visible.every((item: LocalWallpaper): boolean =>
      this.selectedIds.indexOf(item.id) >= 0);
  }

  private triggerSelectedShare(): void {
    if (this.selectedIds.length === 0 || this.sharePreparing) {
      return;
    }
    if (this.selectedIds.length > SHARE_MAX_ITEMS) {
      this.openNotice('选择数量已达上限', '一次最多分享20张壁纸，请分批选择。');
      return;
    }
    this.shareBridge?.showPanel();
  }

  private selectedDetails(): void {
    const item: LocalWallpaper | undefined = this.items.find((row: LocalWallpaper): boolean => row.id === this.selectedIds[0]);
    if (!this.sharePreparing && this.selectedIds.length === 1 && item !== undefined) { this.openDetails(item); }
  }

  private onLocalWallpaperDataVersionChange(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.loadItems();
    this.loadPackages();
    this.loadActiveDownloads();
  }

  private onWorkshopDownloadActivityVersionChange(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.loadActiveDownloads();
    this.loadPackages();
  }

  aboutToDisappear(): void {
    this.cancelPreviewPreparation();
    this.clearDetailDeleteTimer();
    this.clearEmptyRevealTimer();
    this.pendingDetailDelete = false;
    this.shareBridge?.dispose();this.shareBridge = null;
    this.showDetailSheet = false;this.detailItem = null;this.detailSequence += 1;
    this.selectionMode = false;this.selectedIds = [];
    AppStorage.setOrCreate<boolean>('wallpaperSelectionActive', false);
    this.isActive = false;
    this.backgroundPaused = false;
    this.loadSequence += 1;
    this.packageLoadSequence += 1;
    this.operationSequence += 1;
    this.isImporting = false;
    this.isRemoving = false;
    this.extractingPackageId = '';
    this.filePickerOpen = false;
    this.showDeleteSheet = false;
    this.showPackageDeleteSheet = false;
    this.showClearPackageSheet = false;
    this.showNoticeSheet = false;
    this.showQuotaSheet = false;
    this.pressedLocalPath = '';
  }

  build() {
    // 与发现/设置页一致：HDS 标题栏固定显示“下载”、搜索与导入，内容在其下滚动，
    // 由系统沉浸渐变模糊和光感材质处理顶栏，标题栏材质铺进状态栏。
    Column() {
      HdsNavigation() {
      WpPage({ padded: false, reserveBottom: false, reserveTop: false }) {
        Stack({ alignContent: Alignment.Top }) {
          this.sheetHosts()
          // 顶部主题色氛围光：让本地库页与主题色呼应，不拦截触摸。
          Column()
            .width('100%')
            .height(280)
            .linearGradient({
              direction: GradientDirection.Bottom,
              colors: [[hexToRgba(this.pal().primary, 0.14), 0], [hexToRgba(this.pal().primary, 0.04), 0.5], [hexToRgba(this.pal().bg, 0), 1]],
            })
            .hitTestBehavior(HitTestMode.None)

          if (this.isLoading) {
            Column() {
              Column().width('100%').height(this.headerInset())
              this.loadingView();
            }
            .width('100%')
            .height('100%')
          } else if (this.loadError.length > 0) {
            Column() {
              Column().width('100%').height(this.headerInset())
              this.errorView();
            }
            .width('100%')
            .height('100%')
          } else if (this.items.length === 0) {
            Scroll(this.emptyScroller) {
              Column() {
                Column().width('100%').height(this.headerInset())
                Column() {
                  if (this.activeDownloads.length > 0) {
                    this.activeDownloadSection();
                  }
                  if (!this.isPackageLoading && this.packages.length > 0) {
                    this.storageCard();
                    this.packageSection();
                  }
                  this.emptyView();
                }
                .width('100%')
                .alignItems(HorizontalAlign.Center)
                .padding({ left: wpPageHorizontalPadding(this.currentBreakpoint), right: wpPageHorizontalPadding(this.currentBreakpoint) })
                Column().height(LIBRARY_BOTTOM_SPACER)
              }
              .width('100%')
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
          } else {
            this.gridView();
          }

          this.storageSummary();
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
          title: { mainTitle: '', mainTitleAccessibilityText: this.tr('下载') },
          stackBuilder: this.downloadHeaderRow,
        },
        avoidLayoutSafeArea: true,
      })
      .titleMode(HdsNavigationTitleMode.MINI)
      .hideBackButton(true)
      .mode(NavigationMode.Stack)
      .bindToScrollable([this.gridScroller, this.emptyScroller])
      .systemBarStyle({ statusBarContentColor: this.statusBarContentColor() },
        { statusBarContentColor: this.statusBarContentColor() })
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    .backgroundColor(this.pal().bg)
  }

  /** 状态栏文字与正文同色，随深浅色主题切换。 */
  private statusBarContentColor(): string {
    return this.downloadTheme === 'dark' ? DARK.text : LIGHT.text;
  }

  /** 标题栏展开态总高度（含状态栏）：内容顶部留白。 */
  private headerInset(): number {
    return this.topRectHeight + HDS_MINI_TITLE_HEIGHT + HEADER_BOTTOM_GAP;
  }

  /** HDS 标题栏内的标题行；@LocalBuilder 保证作为参数传给 HdsNavigation 时 this 仍指向本页。 */
  @LocalBuilder
  downloadHeaderRow(): void {
    Row() {
      this.header(true)
    }
    .width('100%')
    .height(HDS_MINI_TITLE_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .padding({ left: wpPageHorizontalPadding(this.currentBreakpoint), right: wpPageHorizontalPadding(this.currentBreakpoint) })
  }

  /**
   * 页面级弹窗宿主：同一节点上的多个 bindSheet 只有最后一个生效（各卡片重复绑定同一状态也会冲突），
   * 因此每个弹窗绑定在独立的全尺寸空节点上。
   */
  @Builder
  sheetHosts(): void {
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showNoticeSheet, this.noticeSheet(), this.transparentSheetOptions((): void => {
        this.showNoticeSheet = false;
      }))
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showPackageDeleteSheet, this.packageDeleteConfirmSheet(), this.transparentSheetOptions((): void => {
        this.showPackageDeleteSheet = false;
      }))
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showClearPackageSheet, this.clearPackageConfirmSheet(), this.transparentSheetOptions((): void => {
        this.showClearPackageSheet = false;
      }))
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showDeleteSheet, this.deleteConfirmSheet(), this.transparentSheetOptions((): void => {
        this.showDeleteSheet = false;
        // 确认时批量删除已在点击当下复制了 id；取消或关闭时清掉，避免之后单张删除沿用批量文案。
        this.deleteIds = [];
      }))
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showDetailSheet, this.detailSheet(), {
        height: SheetSize.FIT_CONTENT,
        preferType: this.isPadLibrary() ? SheetType.CENTER : SheetType.BOTTOM,
        width: this.isPadLibrary() ? 560 : undefined,
        dragBar: false,
        backgroundColor: this.detailPalette().floatBg,
        blurStyle: BlurStyle.NONE,
        showClose: false,
        maskColor: this.downloadTheme === 'dark' ? 'rgba(0,0,0,0.60)' : 'rgba(0,0,0,0.30)',
        onDisappear: (): void => {
          this.showDetailSheet = false;
          this.openPendingDetailDelete();
        },
      })
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .bindSheet($$this.showQuotaSheet, this.quotaSheet(), {
        height: SheetSize.FIT_CONTENT,
        preferType: wpSheetType(),
        width: wpSheetWidth(),
        dragBar: false,
        backgroundColor: Color.Transparent,
        blurStyle: BlurStyle.NONE,
        showClose: false,
        maskColor: 'rgba(0,0,0,0.35)',
        onDisappear: (): void => {
          this.showQuotaSheet = false;
        },
      })
  }

  private transparentSheetOptions(onDisappear: () => void): SheetOptions {
    // 宽屏用居中卡片，避免提示和确认弹窗从屏幕一边铺到另一边。
    return {
      height: SheetSize.FIT_CONTENT,
      preferType: this.isPadLibrary() ? SheetType.CENTER : SheetType.BOTTOM,
      width: this.isPadLibrary() ? 480 : undefined,
      dragBar: false,
      backgroundColor: Color.Transparent,
      blurStyle: BlurStyle.NONE,
      showClose: false,
      maskColor: 'rgba(0,0,0,0.35)',
      onDisappear: onDisappear,
    };
  }

  /** inGrid 为 true 时由网格提供左右边距，避免页头在网格里重复缩进。 */
  @Builder
  header(inGrid: boolean): void {
    if (this.selectionMode) {
      this.selectionHeader()
    } else {
    // 与发现页一致：标题、搜索栏和导入按钮在同一行；没有壁纸时不显示搜索。
    Row() {
      Text(this.tr('下载'))
        .id('download_library_title').fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .accessibilityLevel('yes')

      if (this.isPadLibrary()) { Blank() }
      if (this.items.length > 0) {
        this.searchField()
      } else {
        Blank()
      }

      // 主题色“导入”按钮：本地文件、视频和 Workshop zip 的统一入口。
      Row() {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(18)
          .fontColor([this.pal().onPrimary])
        if (this.items.length === 0 || this.isPadLibrary()) {
          Text(this.tr(this.isImporting ? '导入中' : '导入'))
            .fontSize(WpFont.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().onPrimary)
            .margin({ left: 4 })
        }
      }
      .height(42)
      .constraintSize({ minWidth: 42 })
      .justifyContent(FlexAlign.Center)
      .padding({ left: this.items.length === 0 || this.isPadLibrary() ? 14 : 0, right: this.items.length === 0 || this.isPadLibrary() ? 16 : 0 })
      .id('download_library_import')
      .borderRadius(21)
      .backgroundColor(this.pal().primary)
      .opacity(!this.isImporting && !this.isRemoving ? 1 : 0.5)
      .enabled(!this.isImporting && !this.isRemoving)
      .responseRegion({ x: -1, y: -1, width: 44, height: 44 })
      .accessibilityText(this.tr('导入本地壁纸或 Workshop zip'))
      .onClick(() => {
        this.openFilePicker();
      })
    }
    .width('100%')
    .height(42)
    .alignItems(VerticalAlign.Center)
    .padding({
      left: inGrid ? 0 : wpPageHorizontalPadding(this.currentBreakpoint),
      right: inGrid ? 0 : wpPageHorizontalPadding(this.currentBreakpoint),
    })
    }
  }

  @Builder
  selectionHeader() {
    Row({ space: 6 }) {
      Column({ space: 1 }) {
        Text(`${this.tr('已选')} ${this.selectedIds.length} · ${this.selectedSize()}`).maxLines(1).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        Text(this.tr(this.sharePreparing ? '正在准备分享…' : (this.knockReady ? '碰一碰已就绪' : '可用系统分享')))
          .fontSize(12).fontColor(this.pal().text3).maxLines(1)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button(this.tr(this.allVisibleSelected() ? '取消全选' : '全选')).constraintSize({ minWidth: 44 }).height(44).fontSize(14).padding({ left: 8, right: 8 })
        .backgroundColor(this.pal().surfaceSolid).fontColor(this.pal().primary).enabled(!this.sharePreparing)
        .onClick((): void => { this.selectVisible(); })
      if (this.selectedIds.length === 1) {
        Button(this.tr('详情')).width(44).height(44).fontSize(14).padding(0)
          .backgroundColor(this.pal().surfaceSolid).fontColor(this.pal().primary).enabled(!this.sharePreparing)
          .onClick((): void => { this.selectedDetails(); })
      }
      Button(this.tr('删除')).id('wallpaperSelectionDelete').width(44).height(44).fontSize(14).padding(0)
        .backgroundColor(this.pal().surfaceSolid).fontColor(this.pal().danger)
        .enabled(!this.sharePreparing && !this.isRemoving && !this.isImporting && this.selectedIds.length > 0)
        .accessibilityText(this.tr(`删除已选的 ${this.selectedIds.length} 张壁纸`))
        .onClick((): void => { this.requestDeleteSelected(); })
      Button(this.tr('分享')).id('wallpaperShareAction').width(52).height(44).fontSize(14).padding(0)
        .backgroundColor(this.pal().primary).fontColor(this.pal().onPrimary).enabled(!this.sharePreparing && this.selectedIds.length > 0)
        .onClick((): void => { this.triggerSelectedShare(); })
      Button(this.tr('取消')).width(44).height(44).fontSize(14).padding(0)
        .backgroundColor(this.pal().surfaceSolid).fontColor(this.pal().text2)
        .onClick((): void => { this.cancelSelection(); })
    }.width('100%').height(48)
  }

  @Builder
  searchField(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(18)
        .fontColor([this.pal().text3])
        .margin({ left: 12, right: 2 })

      TextInput({ text: this.searchText, placeholder: this.tr('搜索文件名或标签') })
        .fontSize(WpFont.body)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(Color.Transparent)
        .border({ width: 0 })
        .layoutWeight(1)
        .height(44)
        .padding({ left: 4, right: 4 })
        .onChange((value: string): void => {
          this.searchText = value;
        })

      if (this.searchText.length > 0) {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(17)
            .fontColor([this.pal().text3])
        }
          .width(44)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .accessibilityText(this.tr('清除本地壁纸搜索'))
          .onClick((): void => {
            this.searchText = '';
          })
      }
    }
    .layoutWeight(this.isPadLibrary() ? 0 : 1)
    .width(this.isPadLibrary() ? 320 : 'auto')
    .id('download_library_search')
    .height(42)
    .margin({ left: WpSpacing.md, right: WpSpacing.sm })
    .backgroundColor(this.pal().searchBg)
    .border({ width: 0.5, color: this.pal().searchBorder, style: BorderStyle.Solid })
    .borderRadius(21)
  }

  /** 存储胶囊：比搜索栏略高，显示本地库用量并提供扩容入口。 */
  @Builder
  storageCapsule(): void {
    Row() {
      Column() {
        SymbolGlyph($r('sys.symbol.folder_fill'))
          .fontSize(20)
          .fontColor([this.pal().primary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(hexToRgba(this.pal().primary, 0.14))

      Column() {
        Row() {
          Text(this.tr(this.formatFileSize(this.quotaUsedBytes())))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.isStorageOverLimit() ? this.pal().danger : this.pal().text)
          Text(this.tr(` / ${formatLocalWallpaperLimit(this.limitBytes)}`))
            .fontSize(12)
            .fontColor(this.pal().text3)
          Blank()
          Text(this.tr((this.totalBytes() - this.quotaUsedBytes()) > 0
            ? `导入 ${this.formatFileSize(this.totalBytes() - this.quotaUsedBytes())} · ${this.items.length} 项`
            : `${this.items.length} 个项目`))
            .fontSize(11)
            .fontColor(this.pal().text3)
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        Row() {
          Row()
            .width(`${this.storageUsagePercent()}%`)
            .height(5)
            .borderRadius(2.5)
            .backgroundColor(this.isStorageOverLimit() ? this.pal().danger : this.pal().primary)
            .animation({ duration: 260, curve: Curve.FastOutSlowIn })
        }
        .width('100%')
        .height(5)
        .borderRadius(2.5)
        .backgroundColor(this.pal().surface)
        .margin({ top: 6 })
      }
      .layoutWeight(1)
      .margin({ left: 12, right: 12 })

      Text(this.tr('扩容'))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().onPrimary)
        .height(32)
        .padding({ left: 14, right: 14 })
        .borderRadius(16)
        .backgroundColor(this.pal().primary)
        .responseRegion({ x: -6, y: -6, width: '120%', height: 44 })
        .accessibilityText(this.tr(`调整本地库上限，当前 ${formatLocalWallpaperLimit(this.limitBytes)}`))
        .onClick(() => this.openQuotaSheet())
    }
    .width('100%')
    .height(60)
    .padding({ left: 10, right: 12 })
    .borderRadius(30)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .shadow({ radius: 14, color: hexToRgba(this.pal().primary, 0.08), offsetY: 3 })
    .margin({ bottom: WpSpacing.sm })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`本地库 ${this.formatFileSize(this.totalBytes())}，缓存已用 ${this.formatFileSize(this.quotaUsedBytes())}，缓存上限 ${formatLocalWallpaperLimit(this.limitBytes)}，点击扩容按钮调整`))
  }

  @Builder
  quotaSheet(): void {
    Column() {
      Text(this.tr('本地库空间上限'))
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .width('100%')
      Text(this.tr(this.deviceFreeBytes >= 0
        ? `缓存已用 ${this.formatFileSize(this.quotaUsedBytes())} · 设备剩余 ${this.formatFileSize(this.deviceFreeBytes)}`
        : `缓存已用 ${this.formatFileSize(this.quotaUsedBytes())}`))
        .fontSize(12)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ top: 4, bottom: WpSpacing.md })

      ForEach(LOCAL_WALLPAPER_LIMIT_OPTIONS_MB, (mb: number) => {
        this.quotaOption(mb * 1024 * 1024)
      }, (mb: number) => `${mb}`)

      Text(this.tr('缓存上限不影响分享接收和手动导入。这些壁纸占用设备空间，需手动删除。缓存不足时只会自动清理可回收的预览图。'))
        .fontSize(11)
        .lineHeight(16)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ top: WpSpacing.sm })
    }
    .width('100%')
    .padding({ left: WpSpacing.lg, right: WpSpacing.lg, top: WpSpacing.xl, bottom: WpSpacing.xl })
    .backgroundColor(this.pal().floatBg)
    .borderRadius({ topLeft: 28, topRight: 28 })
  }

  @Builder
  quotaOption(bytes: number): void {
    Row() {
      Column() {
        Text(this.tr(formatLocalWallpaperLimit(bytes)))
          .fontSize(16)
          .fontWeight(bytes === this.limitBytes ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.quotaOptionEnabled(bytes) ? this.pal().text : this.pal().text3)
        if (this.quotaOptionNote(bytes).length > 0) {
          Text(this.tr(this.quotaOptionNote(bytes)))
            .fontSize(11)
            .fontColor(this.pal().text3)
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (bytes === this.limitBytes) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(18)
          .fontColor([this.pal().primary])
      }
    }
    .width('100%')
    .height(54)
    .padding({ left: WpSpacing.md, right: WpSpacing.md })
    .borderRadius(16)
    .backgroundColor(bytes === this.limitBytes ? hexToRgba(this.pal().primary, 0.10) : this.pal().card)
    .margin({ bottom: 6 })
    .opacity(this.quotaOptionEnabled(bytes) ? 1 : 0.55)
    .accessibilityText(this.tr(`${formatLocalWallpaperLimit(bytes)}${bytes === this.limitBytes ? '，当前上限' : ''}${this.quotaOptionNote(bytes).length > 0 ? '，' + this.quotaOptionNote(bytes) : ''}`))
    .onClick(() => this.selectQuota(bytes))
  }

  /** 存储概览：本地库与原始包各自对照自己的上限，避免把两种配额画进同一条进度条。 */
  @Builder
  storageCard(): void {
    Column() {
      Row() {
        Text(this.tr(this.formatFileSize(this.quotaUsedBytes())))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.isStorageOverLimit() ? this.pal().danger : this.pal().text)
        Text(this.tr(` / ${formatLocalWallpaperLimit(this.limitBytes)}`))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
        Blank()
        Text(this.tr('本地库'))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)

      this.usageBar(this.storageUsagePercent(), this.isStorageOverLimit() ? this.pal().danger : this.pal().primary)

      if (this.packages.length > 0) {
        Row() {
          Text(this.tr('原始包缓存'))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().text2)
          Blank()
          Text(this.tr(`${this.formatFileSize(this.packageTotalBytes())} / ${this.formatFileSize(WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES)}`))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().text3)
        }
        .width('100%')
        .margin({ top: WpSpacing.md })
        this.usageBar(this.packageUsagePercent(), hexToRgba(this.pal().primary, 0.55))
      }

      Text(this.tr(this.isStorageOverLimit()
        ? '存储已超过上限，下一次导入将优先清理最久未访问的项目'
        : '空间不足时会优先清理最久未访问的项目'))
        .fontSize(11)
        .fontColor(this.isStorageOverLimit() ? this.pal().danger : this.pal().text3)
        .width('100%')
        .margin({ top: WpSpacing.sm })
    }
    .width('100%')
    .backgroundColor(this.pal().card)
    .borderRadius(WpRadius.xl)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ bottom: WpSpacing.md })
    .padding({ left: WpSpacing.lg, right: WpSpacing.lg, top: WpSpacing.md, bottom: WpSpacing.md })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`本地库 ${this.formatFileSize(this.totalBytes())}，缓存已用 ${this.formatFileSize(this.quotaUsedBytes())}，缓存上限 ${formatLocalWallpaperLimit(this.limitBytes)}` +
      (this.packages.length > 0 ? `；原始包缓存 ${this.formatFileSize(this.packageTotalBytes())}` : '')))
  }

  @Builder
  usageBar(percent: number, color: string): void {
    Row() {
      Row()
        .width(`${percent}%`)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
    }
    .width('100%')
    .height(6)
    .borderRadius(3)
    .backgroundColor(this.pal().surface)
    .margin({ top: WpSpacing.sm })
  }

  @Builder
  packageSection(): void {
    Column() {
      Row() {
        Column() {
          Text(this.tr('原始资源包'))
            .fontSize(WpFont.bodyLarge)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
          Text(this.tr(`${this.packages.length} 个 · ${this.formatFileSize(this.packageTotalBytes())}`))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().text3)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(this.tr('下载缓存'))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text2)
        WpButton({
          label: this.isRemoving ? '清理中…' : '清空',
          kind: WpButtonKind.Ghost,
          buttonHeight: 44,
          isEnabled: !this.isRemoving && !this.isImporting && this.extractingPackageId.length === 0,
          accessibilityLabel: '清空原始包缓存',
          onPress: () => {
            this.showClearPackageSheet = true;
          },
        })
      }
      .width('100%')

      Text(this.tr('原始 Workshop zip 保留在下载缓存；点击导入本地库后会解包并登记可预览的主文件。也可用顶部加号导入本地 zip。'))
        .fontSize(WpFont.caption)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ top: WpSpacing.xs, bottom: WpSpacing.sm })

      ForEach(this.packages, (item: WorkshopPackageRecord) => {
        Row() {
          Column() {
            Text(this.tr(item.titleHint.length > 0 ? item.titleHint : `Workshop 壁纸 ${item.workshopId}`))
              .fontSize(WpFont.body)
              .fontColor(this.pal().text)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.tr(this.extractingPackageId === item.workshopId
              ? `正在导入本地库… · ${this.formatFileSize(item.bytes)}`
              : `${item.fileName} · ${wallpaperResourceSourceLabel(item.resourceSource)} · ${this.formatFileSize(item.bytes)}`))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().text3)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          WpIconButton({
            symbol: $r('sys.symbol.arrow_down_to_line'),
            kind: WpButtonKind.Secondary,
            boxSize: 44,
            iconSize: 18,
            isEnabled: !this.isRemoving && !this.isImporting && this.extractingPackageId.length === 0,
            accessibilityLabel: `导入 Workshop 壁纸 ${item.workshopId} 到本地库`,
            onPress: () => {
              this.extractPackage(item);
            },
          })

          WpIconButton({
            symbol: $r('sys.symbol.xmark'),
            kind: WpButtonKind.Danger,
            boxSize: 44,
            iconSize: 18,
            isEnabled: !this.isRemoving && !this.isImporting && this.extractingPackageId.length === 0,
            accessibilityLabel: `删除 Workshop 壁纸 ${item.workshopId} 原始资源包`,
            onPress: () => {
              this.openPackageDelete(item);
            },
          })
        }
        .width('100%')
        .height(56)
        .padding({ left: WpSpacing.sm, right: WpSpacing.sm, top: 6, bottom: 6 })
        .backgroundColor(this.pal().card)
        .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
        .borderRadius(WpRadius.md)
        .margin({ bottom: WpSpacing.xs })
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`${item.titleHint.length > 0 ? item.titleHint : `Workshop 壁纸 ${item.workshopId}`}，${this.formatFileSize(item.bytes)}，原始资源包，${this.extractingPackageId === item.workshopId ? '正在导入本地库' : '可导入本地库或删除'}`))
      }, (item: WorkshopPackageRecord) => item.filePath)
    }
    .width('100%')
    .padding({ top: WpSpacing.md, bottom: WpSpacing.xs })
  }

  @Builder
  activeDownloadSection(): void {
    Column() {
      Row() {
        Text(this.tr('正在下载'))
          .fontSize(WpFont.bodyLarge)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Blank()
        Text(this.tr(`${this.activeDownloads.length} 项`))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
      }
      .width('100%')
      .margin({ bottom: WpSpacing.sm })

      ForEach(this.activeDownloads, (activity: WorkshopPackageDownloadActivity) => {
        Column() {
          Row() {
            Column() {
              Text(this.tr(activity.title.length > 0 ? activity.title : `Workshop 壁纸 ${activity.workshopId}`))
                .fontSize(WpFont.body)
                .fontColor(this.pal().text)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(this.tr(`Workshop 壁纸 ${activity.workshopId} · ${activity.phaseText}`))
                .fontSize(WpFont.caption)
                .fontColor(this.pal().text3)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text(this.tr(`${activity.progress}%`))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().primary)
            WpIconButton({
              symbol: $r('sys.symbol.xmark'),
              kind: WpButtonKind.Danger,
              boxSize: 44,
              iconSize: 16,
              isEnabled: this.cancellingDownloadId.length === 0 &&
                activity.phase !== 'saving' && activity.phase !== 'cancelling',
              accessibilityLabel: `取消 Workshop 壁纸 ${activity.workshopId} 下载`,
              onPress: () => {
                this.cancelActiveDownload(activity);
              },
            })
          }
          .width('100%')

          Row() {
            Row()
              .width(`${Math.max(0, Math.min(100, activity.progress))}%`)
              .height(4)
              .borderRadius(2)
              .backgroundColor(this.pal().primary)
          }
          .width('100%')
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.pal().surface)
          .margin({ top: WpSpacing.sm })
        }
        .width('100%')
        .padding({ left: WpSpacing.sm, right: WpSpacing.sm, top: 10, bottom: 10 })
        .backgroundColor(this.pal().card)
        .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
        .borderRadius(WpRadius.md)
        .margin({ bottom: WpSpacing.xs })
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`Workshop 壁纸 ${activity.workshopId}，${activity.phaseText}，${activity.progress}%`))
      }, (activity: WorkshopPackageDownloadActivity): string =>
        `${activity.workshopId}_${activity.phase}_${activity.progress}_${activity.phaseText}`)
    }
    .width('100%')
    .padding({ bottom: WpSpacing.sm })
  }

  @Builder
  libraryToolbar(): void {
    Flex({ direction: this.compactLibraryToolbar() ? FlexDirection.Row : FlexDirection.Column,
      alignItems: ItemAlign.Center }) {
      Scroll() {
        Row() {
          this.typeChip(LocalTypeFilter.All, '全部')
          this.typeChip(LocalTypeFilter.Starred, '本地收藏')
          this.typeChip(LocalTypeFilter.Later, '稍后整理')
          this.typeChip(LocalTypeFilter.Image, '图片')
          this.typeChip(LocalTypeFilter.Animated, '动图')
          this.typeChip(LocalTypeFilter.Video, '视频')
          this.typeChip(LocalTypeFilter.Original, '保留原包')
          this.typeChip(LocalTypeFilter.Pending, '待识别')
          this.typeChip(LocalTypeFilter.Other, '其他')
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width(this.compactLibraryToolbar() ? 'auto' : '100%')
      .height(44)
      .layoutWeight(this.compactLibraryToolbar() ? 1 : 0)
      // 筛选胶囊与下方排序行同样左对齐，宽屏时不随滚动容器居中。
      .align(Alignment.Start)
      .margin({ top: WpSpacing.xs })

      Row() {
        Text(this.tr('排序'))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
          .margin({ right: WpSpacing.sm })
        this.sortChip(LocalSortMode.Recent, '最近使用')
        this.sortChip(LocalSortMode.Name, '名称')
        this.sortChip(LocalSortMode.Size, '文件大小')
      }
      .width(this.compactLibraryToolbar() ? 'auto' : '100%')
      .height(44)
      .margin({ top: WpSpacing.xs })
    }
    .width('100%')
    .margin({ bottom: WpSpacing.xs })
  }

  /** 类型筛选胶囊：选中时深色实底，未选中为表面色，和排序胶囊区分层级。 */
  @Builder
  typeChip(filter: LocalTypeFilter, label: string): void {
    Text(this.tr(label))
      .fontSize(WpFont.body)
      .fontWeight(this.typeFilter === filter ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.typeFilter === filter ? this.pal().bg : this.pal().text2)
      .height(36)
      .padding({ left: 16, right: 16 })
      .borderRadius(18)
      .backgroundColor(this.typeFilter === filter ? this.pal().text : this.pal().surface)
      .margin({ right: WpSpacing.sm })
      .responseRegion({ x: 0, y: -4, width: '100%', height: 44 })
      .accessibilityText(this.tr(this.typeFilter === filter ? `${label}，已选中` : `只看${label}`))
      .onClick((): void => {
        this.typeFilter = filter;
      })
  }

  @Builder
  sortChip(mode: LocalSortMode, label: string): void {
    Text(this.tr(label))
      .fontSize(WpFont.caption)
      .fontColor(this.sortMode === mode ? this.pal().accentText : this.pal().text3)
      .fontWeight(this.sortMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .height(44)
      .padding({ left: WpSpacing.sm, right: WpSpacing.sm })
      .textAlign(TextAlign.Center)
      .backgroundColor(this.sortMode === mode ? hexToRgba(this.pal().primary, 0.14) : Color.Transparent)
      .borderRadius(WpRadius.full)
      .margin({ right: WpSpacing.xs })
      .accessibilityText(this.tr(this.sortMode === mode ? `${label}，已选中` : `按${label}排序`))
      .onClick((): void => {
        this.sortMode = mode;
      })
  }

  @Builder
  storageSummary(): void {
    // 与主壳 HdsTabs 的浮动渐变层衔接，避免网格末端突然切换为纯背景色。
    // 存储数字已移到顶部存储卡片，这里只保留底部渐隐，不拦截触摸。
    Column()
      .width('100%')
      .height(BOTTOM_FADE_HEIGHT)
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [
          [hexToRgba(wpColor().bg, 0), 0],
          [hexToRgba(this.pal().bg, 0.9), 1],
        ],
      })
      .position({ x: 0, y: '100%' })
      .translate({ y: -BOTTOM_FADE_HEIGHT })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  gridView(): void {
    // 页头、存储卡片、下载中、工具栏和原始包都作为跨整行的项目，与壁纸一起滚动。
    Grid(this.gridScroller) {
      GridItem() {
        Column().width('100%').height(this.headerInset() - WpSpacing.sm)
      }
      .columnStart(0)
      .columnEnd(this.libraryColumnCount() - 1)

      GridItem() {
        Column() {
          this.storageCapsule();
          if (this.activeDownloads.length > 0) {
            this.activeDownloadSection();
          }
          this.libraryToolbar();
        }
        .width('100%')
      }
      .columnStart(0)
      .columnEnd(this.libraryColumnCount() - 1)

      if (this.visibleItems().length === 0) {
        GridItem() {
          Column() {
            this.filteredEmptyView();
          }
          .width('100%')
          .height(320)
        }
        .columnStart(0)
        .columnEnd(this.libraryColumnCount() - 1)
      }

      ForEach(this.visibleItems(), (item: LocalWallpaper) => {
        GridItem() {
          this.wallpaperCell(item);
        }
        .width('100%')
      }, (item: LocalWallpaper): string =>
        `${item.id}_${item.filePath}_${item.previewPath}_${item.fileName}_${item.fileSizeBytes}_${item.compatStatus}`)

      if (!this.isPackageLoading && this.packages.length > 0) {
        GridItem() {
          this.packageSection();
        }
        .columnStart(0)
        .columnEnd(this.libraryColumnCount() - 1)
      }

      GridItem() {
        Column().width('100%').height(LIBRARY_BOTTOM_SPACER)
      }
      .columnStart(0)
      .columnEnd(this.libraryColumnCount() - 1)
    }
    .columnsTemplate(this.libraryColumns())
    .columnsGap(12)
    .rowsGap(12)
    .id('download_library_grid')
    .width('100%')
    .height('100%')
    .onAreaChange((_old: Area, next: Area): void => {
      const width: number = Number(next.width);
      if (width > 0 && Math.abs(width - this.libraryWidth) > 1) { this.libraryWidth = width; }
    })
    .padding({ left: wpPageHorizontalPadding(this.currentBreakpoint), right: wpPageHorizontalPadding(this.currentBreakpoint) })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  wallpaperCell(item: LocalWallpaper): void {
    // A fixed thumbnail and separate metadata keep mixed portrait/landscape media aligned.
    Column() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (item.previewPath.length > 0 && !this.isPreviewFailed(item.previewPath)) {
        // 包内预览图或视频封面：模糊铺底，前景完整显示。
        Image(this.toDisplayUri(item.previewPath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(24)
          .scale({ x: 1.2, y: 1.2 })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
        Image(this.toDisplayUri(item.previewPath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .alt(`${item.fileName} 预览图`)
          .onError((): void => {
            this.markPreviewFailed(item.previewPath);
          })
        if (item.wallpaperType === WallpaperType.VIDEO) {
          // 视频卡片中央放一个半透明播放钮，提示这是动态内容。
          Column() {
            SymbolGlyph($r('sys.symbol.play_fill'))
              .fontSize(16)
              .fontColor(['#FFFFFF'])
          }
          .width(38)
          .height(38)
          .borderRadius(19)
          .justifyContent(FlexAlign.Center)
          .backgroundColor('rgba(0,0,0,0.32)')
          .backdropBlur(12)
          .border({ width: 0.5, color: 'rgba(255,255,255,0.35)' })
          .position({ x: '50%', y: '42%' })
          .translate({ x: -19, y: -19 })
          .hitTestBehavior(HitTestMode.None)
        }
      } else if (item.filePath.length > 0 && this.isImagePreviewType(item.wallpaperType) &&
        !this.isPreviewFailed(item.filePath)) {
        // 模糊背景兜底：横图或方图在竖屏框里也不会露出空白。
        Image(this.toDisplayUri(item.filePath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(24)
          .scale({ x: 1.2, y: 1.2 })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
        Image(this.toDisplayUri(item.filePath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .alt(`${item.fileName} 预览图`)
          .onError((): void => {
            this.markPreviewFailed(item.filePath);
          })
      } else if (item.filePath.length > 0 && this.isImagePreviewType(item.wallpaperType) &&
        this.isPreviewFailed(item.filePath)) {
        this.failedImagePreview(item)
      } else if (item.wallpaperType === WallpaperType.VIDEO) {
        Column() {
          SymbolGlyph($r('sys.symbol.play_circle_fill'))
            .fontSize(34)
            .fontColor([this.pal().primary])
          Text(this.tr('视频壁纸'))
            .fontSize(WpFont.caption)
            .fontColor(this.pal().text2)
            .margin({ top: WpSpacing.xs })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[hexToRgba(this.pal().primary, 0.18), 0], [this.pal().surfaceSolid, 1]],
        })
      } else {
        Column() {
          Image($r('app.media.icon_image'))
            .width(32)
            .height(32)
            .fillColor(this.pal().text3)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.pal().surfaceSolid)
      }

      // 类型角标（左上）。
      Row() {
        Column()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.getTypeColor(item.wallpaperType))
        Text(this.tr(this.getTypeLabel(item)))
          .fontSize(11)
          .fontColor(this.pal().badgeText)
          .margin({ left: 4 })
      }
      .padding({ left: 6, right: 7, top: 3, bottom: 3 })
      .backgroundColor(this.pal().badgeBg)
      .borderRadius(WpRadius.full)
      .margin({ top: 6, left: 6 })
      .hitTestBehavior(HitTestMode.None)

      if (this.selectionMode) {
        Row() {
          Row() {
            if (this.selectedIds.indexOf(item.id) >= 0) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor(['#FFFFFF'])
            }
          }.width(25).height(25).borderRadius(13).justifyContent(FlexAlign.Center)
            .border({ width: 1.5, color: '#FFFFFF' })
            .backgroundColor(this.selectedIds.indexOf(item.id) >= 0 ? this.pal().primary : 'rgba(0,0,0,0.25)')
        }.width(44).height(44).justifyContent(FlexAlign.Center)
          .position({ x: '100%', y: 0 }).translate({ x: -44 }).hitTestBehavior(HitTestMode.None)
      } else {
      // 删除（右上）：选择模式下隐藏，避免与多选操作混淆。
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(15)
            .fontColor(['#FFFFFF'])
        }
        .width(26)
        .height(26)
        .borderRadius(13)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.42)')
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .position({ x: '100%', y: 0 })
      .translate({ x: -44 })
      .enabled(!this.isRemoving && !this.isImporting)
      .opacity(!this.isRemoving && !this.isImporting ? 1 : 0.45)
      .accessibilityText(this.tr(`删除本地壁纸 ${item.fileName}`))
      .onClick(() => {
        this.requestDeleteItem(item);
      })
      }
      if (this.preparingLocalId === item.id) {
        Row({ space: 6 }) {
          LoadingProgress().width(16).height(16).color(this.pal().primary)
          Text(this.tr('识别中')).fontSize(12).fontColor(this.pal().text)
        }.id(`local_wallpaper_${item.id}_preparing`).height(28).padding({ left: 10, right: 10 })
          .borderRadius(14).backgroundColor(this.pal().card)
          .position({ x: 10, y: '100%' }).translate({ y: -38 }).hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .aspectRatio(this.isPadLibrary() ? 16 / 10 : 3 / 4)
    .id(`local_wallpaper_${item.id}_preview`)
    .clip(true)

    Column({ space: 4 }) {
      Text(this.displayTitle(item))
        .id(`local_wallpaper_${item.id}_title`)
        .fontSize(14).lineHeight(20).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').height(40)
      Text(this.tr(`${this.formatFileSize(item.fileSizeBytes)} · ${wallpaperResourceSourceLabel(item.resourceSource)}`))
        .id(`local_wallpaper_${item.id}_metadata`)
        .fontSize(12).lineHeight(16).fontColor(this.pal().text2)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').height(16)
    }
    .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 12 })
    }
    .width('100%')
    .id(`local_wallpaper_${item.id}`)
    .clip(true)
    .borderRadius(WpRadius.lg)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .onClick(() => {
      this.onCellClick(item);
    })
    // 长按只打开信息；分享、多选由详情内按钮发起。
    .gesture(LongPressGesture({ duration: 450 }).onAction((): void => {
      this.openDetails(item);
    }))
    .onTouch((event: TouchEvent): void => {
      this.onLocalCellTouch(item, event);
    })
    .scale({
      x: this.pressedLocalPath === item.filePath ? 0.985 : 1,
      y: this.pressedLocalPath === item.filePath ? 0.985 : 1,
    })
    .animation({ duration: AppMotion.press, curve: Curve.Friction })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(item.fileName + '，' + this.getTypeLabel(item) +
      '，' + wallpaperResourceSourceLabel(item.resourceSource) +
      (this.isPreviewFailed(item.filePath) ? '，图片无法预览，点击打开' : '') +
      (this.selectionMode ? (this.selectedIds.includes(item.id) ? '，已选中，点击取消选择' : '，未选中，点击选择') :
        '，点击右上角删除按钮可删除，长按查看详情、分享或多选')))
  }

  private onLocalCellTouch(item: LocalWallpaper, event: TouchEvent): void {
      if (event.type === TouchType.Down) {
        this.pressedLocalPath = item.filePath;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.pressedLocalPath === item.filePath) {
          this.pressedLocalPath = '';
        }
      }
  }

  @Builder
  failedImagePreview(item: LocalWallpaper): void {
    Column() {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
        .fontSize(28)
        .fontColor([this.pal().text3])
      Text(this.tr('图片无法预览'))
        .fontSize(WpFont.caption)
        .fontColor(this.pal().text2)
        .margin({ top: WpSpacing.xs })
      Text(this.tr('点击查看或重新导入'))
        .fontSize(10)
        .fontColor(this.pal().text3)
        .margin({ top: 2 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.pal().surfaceSolid)
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`${item.fileName} 图片无法预览，点击查看或重新导入`))
  }

  @Builder
  loadingView(): void {
    Column() {
      LoadingProgress()
        .width(40)
        .height(40)
        .color(this.pal().primary)
      Text(this.tr('正在加载本地壁纸'))
        .fontSize(WpFont.caption)
        .fontColor(this.pal().text3)
        .margin({ top: WpSpacing.sm })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .translate({ y: -72 })
  }

  @Builder
  emptyView(): void {
    Column() {
    Column() {
      // 三张叠放的“壁纸”插画，颜色取主题色，替代单个文件夹图标。
      Stack() {
        Column()
          .width(78)
          .height(138)
          .borderRadius(16)
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [[hexToRgba(this.pal().primary, 0.30), 0], [hexToRgba(this.pal().primary, 0.10), 1]],
          })
          .rotate({ angle: -10 })
          .translate({ x: -46, y: 6 })
        Column()
          .width(78)
          .height(138)
          .borderRadius(16)
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [[hexToRgba(this.pal().primary, 0.30), 0], [hexToRgba(this.pal().primary, 0.10), 1]],
          })
          .rotate({ angle: 10 })
          .translate({ x: 46, y: 6 })
        Column()
          .width(82)
          .height(144)
          .borderRadius(16)
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [[this.pal().primary, 0], [hexToRgba(this.pal().primary, 0.55), 1]],
          })
          .shadow({ radius: 18, color: hexToRgba(this.pal().primary, 0.28), offsetY: 6 })
      }
      .width('100%')
      .height(168)
      .margin({ top: WpSpacing.md, bottom: WpSpacing.lg })

      Text(this.tr(this.packages.length > 0 ? '还没有可预览的壁纸' : '把喜欢的壁纸收进来'))
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .margin({ bottom: WpSpacing.xs })
      Text(this.tr(this.packages.length > 0
        ? '原始资源包已保存，但当前仅作为下载缓存；导入图片、GIF、WebP、视频、HTML、Scene 元数据或本地 Workshop zip 后即可预览'
        : '在发现页打开壁纸，点“保存预览到本地库”；或导入手机里的图片、视频和 Workshop zip'))
        .fontSize(WpFont.body)
        .fontColor(this.pal().text2)
        .textAlign(TextAlign.Center)
        .lineHeight(22)
        .width('86%')
        .margin({ bottom: WpSpacing.lg })

      Row() {
        WpButton({
          label: '去发现页',
          kind: WpButtonKind.Primary,
          buttonHeight: 44,
          onPress: () => {
            // 通知主壳切到发现 Tab（主壳监听 requestedMainTab）。
            AppStorage.setOrCreate<number>('requestedMainTab', 0);
          },
        })
          .layoutWeight(1)
        WpButton({
          label: '导入壁纸',
          kind: WpButtonKind.Secondary,
          buttonHeight: 44,
          isEnabled: !this.isImporting && !this.isRemoving,
          onPress: () => {
            this.openFilePicker();
          },
        })
          .layoutWeight(1)
          .margin({ left: WpSpacing.sm })
      }
      .width('86%')
    }
    .width('100%')
    .padding({ top: WpSpacing.lg, bottom: WpSpacing.xl })
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.pal().card)
    .borderRadius(WpRadius.xl)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .opacity(this.emptyReveal ? 1 : 0)
    .translate({ y: this.emptyReveal ? 0 : 18 })
    .animation({ duration: 420, curve: Curve.FastOutSlowIn })

    // 宽屏三步并排，手机竖排；进场时依次淡入上移。
    if (this.isPadLibrary()) {
      Row({ space: WpSpacing.sm }) {
        Column() { this.guideStep('1', '在发现页挑选', '搜索或按类型筛选 Workshop 壁纸') }
          .layoutWeight(1).opacity(this.emptyReveal ? 1 : 0).translate({ y: this.emptyReveal ? 0 : 14 })
          .animation({ duration: 380, delay: 90, curve: Curve.FastOutSlowIn })
        Column() { this.guideStep('2', '保存到本地库', '预览图会出现在这里，可随时删除') }
          .layoutWeight(1).opacity(this.emptyReveal ? 1 : 0).translate({ y: this.emptyReveal ? 0 : 14 })
          .animation({ duration: 380, delay: 160, curve: Curve.FastOutSlowIn })
        Column() { this.guideStep('3', '设为系统壁纸', '静态图片保存到图库后，可确认设为桌面或锁屏') }
          .layoutWeight(1).opacity(this.emptyReveal ? 1 : 0).translate({ y: this.emptyReveal ? 0 : 14 })
          .animation({ duration: 380, delay: 230, curve: Curve.FastOutSlowIn })
      }
      .width('100%')
      .margin({ top: WpSpacing.md })
    } else {
      Column() {
        this.guideStep('1', '在发现页挑选', '搜索或按类型筛选 Workshop 壁纸')
        this.guideStep('2', '保存到本地库', '预览图会出现在这里，可随时删除')
        this.guideStep('3', '设为系统壁纸', '静态图片保存到图库后，可确认设为桌面或锁屏')
      }
      .width('100%')
      .margin({ top: WpSpacing.md })
      .opacity(this.emptyReveal ? 1 : 0)
      .translate({ y: this.emptyReveal ? 0 : 14 })
      .animation({ duration: 380, delay: 90, curve: Curve.FastOutSlowIn })
    }
    }
    .width('100%')
    .constraintSize({ maxWidth: this.isPadLibrary() ? 880 : '100%' })
    .onAppear((): void => {
      // 空状态每次出现时播放一次进场动效。
      this.clearEmptyRevealTimer();
      this.emptyReveal = false;
      this.emptyRevealTimer = setTimeout((): void => {
        this.emptyRevealTimer = -1;
        if (this.isActive) {
          this.emptyReveal = true;
        }
      }, 30);
    })
  }

  @Builder
  guideStep(index: string, title: string, desc: string): void {
    Row() {
      Text(this.tr(index))
        .fontSize(WpFont.body)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().accentText)
        .textAlign(TextAlign.Center)
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor(hexToRgba(this.pal().primary, 0.14))
      Column() {
        Text(this.tr(title))
          .fontSize(WpFont.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Text(this.tr(desc))
          .fontSize(WpFont.caption)
          .fontColor(this.pal().text3)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: WpSpacing.md })
    }
    .width('100%')
    .padding({ left: WpSpacing.lg, right: WpSpacing.lg, top: WpSpacing.md, bottom: WpSpacing.md })
    .backgroundColor(this.pal().card)
    .borderRadius(WpRadius.lg)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ bottom: WpSpacing.sm })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`第 ${index} 步，${title}，${desc}`))
  }

  @Builder
  filteredEmptyView(): void {
    WpStateView({
      kind: WpStateKind.Empty,
      title: '没有匹配的壁纸',
      message: this.searchText.trim().length > 0
        ? `未找到包含“${this.searchText.trim()}”的本地项目`
        : '无匹配类型的本地项目',
      actionLabel: this.typeFilter !== LocalTypeFilter.All ? '清除筛选' : '清除搜索',
      onAction: (): void => {
        this.searchText = '';
        this.typeFilter = LocalTypeFilter.All;
      },
    })
      .width('100%')
      .layoutWeight(1)
  }

  @Builder
  errorView(): void {
    WpStateView({
      kind: WpStateKind.Error,
      title: '本地壁纸读取失败',
      message: this.loadError,
      actionLabel: '重试',
      onAction: () => {
        this.loadItems();
      },
    })
      .width('100%')
      .layoutWeight(1)
  }

  private loadItems(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const sequence: number = this.loadSequence + 1;
    this.loadSequence = sequence;
    // 已有列表时静默刷新，回到前台不把页面切成加载态。
    if (this.items.length === 0) {
      this.isLoading = true;
    }
    this.loadError = '';
    this.failedPreviewPaths = [];
    queryAllWallpapers()
      .then((result: LocalWallpaper[]) => {
        if (sequence !== this.loadSequence) {
          return;
        }
        this.items = result;
        this.imageKinds = {};
        this.classifyImages(result, sequence);
        if (this.detailItem !== null) {
          const refreshedDetail: LocalWallpaper | undefined =
            result.find((item: LocalWallpaper): boolean => item.id === this.detailItem?.id);
          if (refreshedDetail !== undefined) {
            this.detailItem = refreshedDetail;
          } else {
            this.showDetailSheet = false;
            this.detailItem = null;
          }
        }
        if (result.length === 0 && this.selectionMode) {
          this.cancelSelection();
        } else {
          const remaining: number[] = this.selectedIds.filter((id: number): boolean => result.some((item: LocalWallpaper): boolean => item.id === id));
          if (remaining.length !== this.selectedIds.length) { this.selectedIds = remaining;this.shareBridge?.refresh(); }
        }
        this.loadError = '';
        this.isLoading = false;
      })
      .catch(() => {
        if (sequence !== this.loadSequence) {
          return;
        }
        this.items = [];
        this.loadError = '本地索引无法打开，请重试或检查应用存储权限';
        this.isLoading = false;
      });
  }

  private loadPackages(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const sequence: number = this.packageLoadSequence + 1;
    this.packageLoadSequence = sequence;
    if (this.packages.length === 0) {
      this.isPackageLoading = true;
    }
    queryCachedWorkshopPackages()
      .then((records: WorkshopPackageRecord[]) => {
        if (!this.isActive || sequence !== this.packageLoadSequence) {
          return;
        }
        this.packages = records;
        this.isPackageLoading = false;
      })
      .catch(() => {
        if (this.isActive && sequence === this.packageLoadSequence) {
          this.packages = [];
          this.isPackageLoading = false;
        }
      });
  }

  private loadActiveDownloads(): void {
    this.activeDownloads = queryActiveWorkshopDownloads();
  }

  private async cancelActiveDownload(activity: WorkshopPackageDownloadActivity): Promise<void> {
    if (!this.isActive || this.cancellingDownloadId.length > 0 || activity.phase === 'saving') {
      return;
    }
    this.cancellingDownloadId = activity.workshopId;
    try {
      const result: WorkshopPackageCancelResult = await cancelWorkshopPackage(activity.workshopId);
      if (!this.isActive) {
        return;
      }
      if (result.ok) {
        this.openNotice('已提交取消', `Workshop 壁纸 ${activity.workshopId} 的原始资源正在停止；任务收敛后会从活动列表移除。`);
      } else {
        this.openNotice('取消下载', result.errorMessage);
      }
      this.loadActiveDownloads();
    } catch (_error) {
      if (this.isActive) {
        this.openNotice('取消下载失败', '下载状态暂时无法更新，请稍后重试');
      }
    } finally {
      if (this.isActive) {
        this.cancellingDownloadId = '';
      }
    }
  }

  private openFilePicker(): void {
    if (!this.isActive || this.appInBackground || this.isImporting || this.isRemoving) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.isImporting = true;
    this.filePickerOpen = true;
    try {
      const documentSelectOptions: picker.DocumentSelectOptions = {
        maxSelectNumber: 5,
        defaultFilePathUri: '',
        fileSuffixFilters: ['.jpg', '.jpeg', '.png', '.apng', '.gif', '.webp', '.avif', '.avis', '.heic', '.heif',
          '.heifs', '.bmp', '.tif', '.tiff', '.jxl', '.mng', '.mp4', '.mov', '.m4v', '.mkv', '.ts', '.webm', '.html', '.htm', '.json', '.zip', '.mpkg', '.pkg', WALLPAPER_SHARE_EXTENSION],
      };

      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(
        getContext(this) as common.UIAbilityContext
      );
      documentPicker.select(documentSelectOptions)
        .then((uris: string[]) => {
          this.filePickerOpen = false;
          if (!this.isCurrentOperation(operationSequence)) {
            return;
          }
          if (uris.length === 0) {
            this.isImporting = false;
            return;
          }
          this.importFiles(uris, operationSequence);
        })
        .catch(() => {
          this.filePickerOpen = false;
          // user cancelled
          if (this.isCurrentOperation(operationSequence)) {
            this.isImporting = false;
          }
        });
    } catch (_error) {
      this.filePickerOpen = false;
      if (this.isCurrentOperation(operationSequence)) {
        this.isImporting = false;
      }
      hilog.warn(DOMAIN, TAG, 'filePicker failed');
      this.openNotice('无法打开文件选择器', '请稍后重试');
    }
  }

  private async importFiles(uris: string[], operationSequence: number): Promise<void> {
    if (!this.isCurrentOperation(operationSequence)) {
      return;
    }
    try {
      const bundles: string[] = uris.filter((uri: string): boolean =>
        this.extractFileName(uri).toLowerCase().endsWith(WALLPAPER_SHARE_EXTENSION));
      if (bundles.length > 0) {
        if (uris.length !== 1) { this.openNotice('导入壁纸分享包', '壁纸分享包请一次打开一个。');return; }
        try {
          const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
          await context.startAbility({ bundleName: context.abilityInfo.bundleName, abilityName: 'WallpaperReceiveAbility',
            action: 'ohos.want.action.viewData', type: WALLPAPER_SHARE_UTD, uri: bundles[0] });
        } catch (_error) {
          hilog.warn(DOMAIN, TAG, 'Start receive ability failed');
          if (this.isCurrentOperation(operationSequence)) {
            this.openNotice('无法打开壁纸分享包', '启动接收页面失败，请稍后重试');
          }
        }
        return;
      }
      let importedCount: number = 0;
      let failedCount: number = 0;
      let storageMessage: string = '';
      for (let i: number = 0; i < uris.length; i++) {
        try {
          const uri: string = uris[i];
          const fileName: string = this.extractFileName(uri);
          if (fileName.toLowerCase().endsWith('.zip')) {
            const packageResult: WorkshopPackageExtractResult = await importPickedWorkshopPackage(uri, fileName);
            if (!packageResult.ok) {
              throw new Error(packageResult.errorMessage);
            }
          } else {
            const wpType: WallpaperType | null = classifyLocalWallpaperFile(fileName);
            if (wpType === null) {
              throw new Error('unsupported local wallpaper extension');
            }
            await importPickedWallpaper(uri, fileName, wpType);
          }
          if (!this.isCurrentOperation(operationSequence)) {
            return;
          }
          importedCount++;
        } catch (error) {
          if (!this.isCurrentOperation(operationSequence)) {
            return;
          }
          failedCount++;
          const message: string = (error as Error).message ?? '';
          if (message.startsWith('本地库空间不足') || message.startsWith('设备剩余空间不足') ||
              message.startsWith('文件大小超过本地缓存上限') || message.startsWith('本地 Workshop zip 解包内容超过')) {
            storageMessage = message;
          }
          hilog.warn(DOMAIN, TAG, 'Import local wallpaper failed');
        }
      }

      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      if (importedCount > 0) {
        const suffix: string = failedCount > 0 ? `，${failedCount} 个文件失败` : '';
        this.openNotice('导入完成', `已导入 ${importedCount} 个壁纸${suffix}`);
        this.loadItems();
      } else if (failedCount > 0) {
        this.openNotice('导入失败', storageMessage || '文件无法复制或解包，请重新选择图片、GIF、WebP、MP4、MOV、M4V、MKV、TS、WebM、HTML、.scene.json、.mpkg 或 Workshop zip 文件');
      }
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isImporting = false;
      }
    }
  }

  private onCellClick(item: LocalWallpaper): void {
    if (this.selectionMode) { this.toggleSelection(item);return; }
    if (!this.isActive || this.appInBackground || this.preparingLocalId > 0) {
      return;
    }
    if (item.compatStatus === 'missingLocalFile') {
      if (supportsMediaRecovery(item) && item.recoveryDigest) { this.openDetails(item); }
      else { this.openNotice('暂时无法预览', '本地文件暂不可用，已保留入库记录和关联原件'); }
      return;
    }
    // 图片可能内嵌实况视频；网页包首次打开要先解包。
    if (item.wallpaperType === WallpaperType.IMAGE || (item.wallpaperType === WallpaperType.WEB && isMpkgFileName(item.filePath))) {
      this.prepareCellAndOpen(item);
      return;
    }
    this.openPreparedCell(item);
  }

  private cancelPreviewPreparation(): void {
    this.previewPreparationSequence += 1;
    this.preparingLocalId = 0;
  }

  private async prepareCellAndOpen(item: LocalWallpaper): Promise<void> {
    const sequence: number = ++this.previewPreparationSequence;
    this.preparingLocalId = item.id;
    const current = (): boolean => this.isActive && !this.appInBackground && this.tabVisible &&
      !this.selectionMode && !this.showDetailSheet && this.previewPreparationSequence === sequence && this.preparingLocalId === item.id;
    try {
      const updated: LocalWallpaper = await prepareWallpaperForPreview(item.id, (): boolean => !current());
      if (!current()) { return; }
      this.preparingLocalId = 0;
      this.openPreparedCell(updated);
    } catch (_error) {
      if (current()) { this.openNotice('无法打开壁纸', (_error as Error).message || '请稍后重试'); }
    } finally {
      if (sequence === this.previewPreparationSequence) { this.preparingLocalId = 0; }
    }
  }

  private openPreparedCell(item: LocalWallpaper): void {
    touchWallpaper(item.id).catch(() => {
      // 最近访问时间只是排序提示，不影响预览。
    });
    // 需要场景运行时、整包转换或已判定不可用的记录不交给现有预览页（它们只能打开已验证的入口文件）。
    if (!this.canOpenWithExistingPreview(item)) {
      // 互动 / 场景 / Web 包：文件已保存在库中；有作者预览图时打开预览（可选帧设为壁纸），并提醒能力受限。
      if (item.previewPath.length > 0) {
        this.openLimitedPreview(item);
        return;
      }
      this.openNotice('暂时无法预览', this.compatStatusExplanation(item.compatStatus));
      return;
    }
    if (item.wallpaperType === WallpaperType.WEB) {
      router.pushUrl({
        url: 'pages/SandboxWebPage',
        params: {
          filePath: item.filePath,
          fileName: item.fileName,
          resourceSource: item.resourceSource,
        },
      }).catch(() => {
        this.openNotice('无法打开沙箱预览', '路由跳转失败，请稍后重试');
      });
      return;
    }
    if (item.wallpaperType === WallpaperType.SCENE) {
      router.pushUrl({
        url: 'pages/SceneStudioPage',
        params: {
          scenePath: item.filePath,
          title: item.fileName,
          resourceSource: item.resourceSource,
        },
      }).catch(() => {
        this.openNotice('无法打开 Scene 预览', '路由跳转失败，请稍后重试');
      });
      return;
    }
    router.pushUrl({
      url: 'pages/LocalWallpaperPreviewPage',
      params: {
        filePath: item.filePath,
        fileName: item.fileName,
        wallpaperType: item.wallpaperType,
        resourceSource: item.resourceSource,
        previewPath: item.previewPath,
        fileSizeBytes: item.fileSizeBytes,
        typeSource: item.typeSource,
        originalPhotoPath: item.typeSource === 'single-file-moving-photo' ? item.sourcePackagePath : '',
        limitedNotice: item.typeSource === 'mpkg-scene-video' ? INTERACTIVE_VIDEO_NOTICE : '',
      },
    }).catch(() => {
      this.openNotice('无法打开预览', '路由跳转失败，请稍后重试');
    });
  }

  private requestDeleteItem(item: LocalWallpaper): void {
    if (this.appInBackground || this.isImporting || this.isRemoving) {
      return;
    }
    // TabContent may retain the rendered card after aboutToDisappear; a direct
    // user action on that visible card reactivates the local-library operation fence.
    this.isActive = true;
    this.deleteIds = [];
    this.deleteTarget = item;
    this.showDeleteSheet = true;
  }

  /** 详情弹窗右上角删除：记下目标并关闭详情，详情消失后弹出删除确认。 */
  private requestDeleteFromDetails(): void {
    const item: LocalWallpaper | null = this.detailItem;
    if (item === null || this.appInBackground || this.isImporting || this.isRemoving || this.sharePreparing) {
      return;
    }
    this.isActive = true;
    this.deleteIds = [];
    this.deleteTarget = item;
    this.pendingDetailDelete = true;
    this.showDetailSheet = false;
    if (this.detailDeleteTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.detailDeleteTimer);
      this.detailDeleteTimer = -1;
    }
    // 真机上详情弹窗的 onDisappear 不一定回调：关闭动画结束后兜底打开删除确认，pending 标记保证只打开一次。
    this.detailDeleteTimer = setTimeout((): void => {
      this.openPendingDetailDelete();
    }, DETAIL_DELETE_CONFIRM_DELAY_MS);
  }

  /** 详情关闭后打开删除确认（onDisappear 与定时兜底谁先到谁执行，只执行一次）。 */
  private openPendingDetailDelete(): void {
    if (this.detailDeleteTimer !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(this.detailDeleteTimer);
      this.detailDeleteTimer = -1;
    }
    if (!this.pendingDetailDelete) {
      return;
    }
    this.pendingDetailDelete = false;
    if (this.deleteTarget !== null && this.isActive && this.tabVisible !== false &&
      !this.appInBackground && !this.isRemoving && !this.isImporting) {
      this.showDeleteSheet = true;
    }
  }

  /** 多选栏删除：对已选壁纸弹出批量删除确认。 */
  private requestDeleteSelected(): void {
    if (this.selectedIds.length === 0 || this.appInBackground || this.isImporting || this.isRemoving ||
      this.sharePreparing) {
      return;
    }
    this.isActive = true;
    this.deleteTarget = null;
    this.deleteIds = this.selectedIds.slice();
    this.showDeleteSheet = true;
  }

  /** 多选可跨筛选保留；删除前说明有多少张不在当前列表里，避免误删看不见的壁纸。 */
  private batchDeleteMessage(): string {
    const visible: Set<number> = new Set<number>(this.visibleItems().map((item: LocalWallpaper): number => item.id));
    const hidden: number = this.deleteIds.filter((id: number): boolean => !visible.has(id)).length;
    return hidden > 0
      ? `确定要删除选中的 ${this.deleteIds.length} 张壁纸吗？其中 ${hidden} 张不在当前筛选结果中。`
      : `确定要删除选中的 ${this.deleteIds.length} 张壁纸吗？`;
  }

  /** 批量删除：逐个删除，结束后刷新列表并退出多选；有失败时提示失败数量。 */
  private async deleteSelectedItems(): Promise<void> {
    const ids: number[] = this.deleteIds.slice();
    if (this.appInBackground || ids.length === 0 || this.isRemoving || this.isImporting) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.isRemoving = true;
    let failed: number = 0;
    try {
      for (let i: number = 0; i < ids.length; i++) {
        let ok: boolean = false;
        try {
          ok = await deleteWallpaper(ids[i]);
        } catch (_error) {
          ok = false;
        }
        if (!this.isCurrentOperation(operationSequence)) {
          return;
        }
        if (!ok) {
          failed += 1;
        }
      }
      this.deleteIds = [];
      this.cancelSelection();
      this.loadItems();
      if (failed > 0) {
        hilog.warn(DOMAIN, TAG, 'Batch delete left %{public}d local wallpapers', failed);
        this.openNotice('删除失败', `${failed} 张壁纸未能删除，请稍后重试`);
      }
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRemoving = false;
      }
    }
  }

  private async deleteCurrentItem(): Promise<void> {
    if (this.appInBackground || this.deleteTarget === null || this.isRemoving || this.isImporting) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.isRemoving = true;
    try {
      const ok: boolean = await deleteWallpaper(this.deleteTarget.id);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      if (ok) {
        this.loadItems();
      } else {
        this.openNotice('删除失败', '本地壁纸未能删除，请稍后重试');
      }
    } catch (_error) {
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.openNotice('删除失败', '本地壁纸未能删除，请稍后重试');
      hilog.warn(DOMAIN, TAG, 'Delete local wallpaper failed');
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRemoving = false;
      }
    }
  }

  private openPackageDelete(item: WorkshopPackageRecord): void {
    if (!this.isActive || this.isRemoving || this.isImporting) {
      return;
    }
    this.packageDeleteTarget = item;
    this.showPackageDeleteSheet = true;
  }

  private async deleteCurrentPackage(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.packageDeleteTarget === null || this.isRemoving || this.isImporting) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.isRemoving = true;
    const workshopId: string = this.packageDeleteTarget.workshopId;
    try {
      const ok: boolean = await deleteCachedWorkshopPackage(workshopId);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      if (ok) {
        this.loadPackages();
      } else {
        this.openNotice('删除失败', '原始资源包未能删除，请稍后重试');
      }
    } catch (_error) {
      if (this.isCurrentOperation(operationSequence)) {
        this.openNotice('删除失败', '原始资源包未能删除，请稍后重试');
      }
      hilog.warn(DOMAIN, TAG, 'Delete Workshop package failed');
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRemoving = false;
      }
    }
  }

  private async clearAllPackages(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.isRemoving || this.isImporting ||
      this.extractingPackageId.length > 0 || this.packages.length === 0) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.isRemoving = true;
    try {
      const deletedCount: number = await clearCachedWorkshopPackages();
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      this.loadPackages();
      this.openNotice(
        '原始包缓存已清理',
        deletedCount > 0 ? `已删除 ${deletedCount} 个原始 Workshop zip，不影响本地壁纸。` : '没有可清理的原始 Workshop zip。',
      );
    } catch (_error) {
      if (this.isCurrentOperation(operationSequence)) {
        this.openNotice('清理失败', '原始包缓存未能完全清理，请稍后重试');
      }
      hilog.warn(DOMAIN, TAG, 'Clear Workshop package cache failed');
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.isRemoving = false;
      }
    }
  }

  private async extractPackage(item: WorkshopPackageRecord): Promise<void> {
    if (!this.isActive || this.appInBackground || this.isRemoving || this.isImporting || this.extractingPackageId.length > 0) {
      return;
    }
    const operationSequence: number = this.operationSequence + 1;
    this.operationSequence = operationSequence;
    this.extractingPackageId = item.workshopId;
    try {
      const result: WorkshopPackageExtractResult = await extractWorkshopPackage(item);
      if (!this.isCurrentOperation(operationSequence)) {
        return;
      }
      if (result.ok) {
        this.loadItems();
        this.openNotice('已加入本地库', `${result.fileName} 已解包并可从下载页打开预览`);
      } else {
        this.openNotice('导入本地库失败', result.errorMessage);
      }
    } catch (_error) {
      if (this.isCurrentOperation(operationSequence)) {
        this.openNotice('导入本地库失败', '原始资源包无法解包，请稍后重试');
      }
      hilog.warn(DOMAIN, TAG, 'Extract Workshop package failed');
    } finally {
      if (this.isCurrentOperation(operationSequence)) {
        this.extractingPackageId = '';
      }
    }
  }

  /** 后台期间完成的操作照常写回结果；只有页面销毁或被新操作替换时才丢弃。 */
  private isCurrentOperation(sequence: number): boolean {
    return this.isActive && sequence === this.operationSequence;
  }

  /** 长按：打开详细信息弹窗；视频会异步补充分辨率、时长与音轨信息。 */
  @State private comparing: boolean = false;
  @State private collectionBusy: boolean = false;

  @State private recoveryHint: string = '';

  private async recoverMedia(): Promise<void> {
    const item: LocalWallpaper | null = this.detailItem;
    if (!item || this.collectionBusy || this.appInBackground || !supportsMediaRecovery(item)) { return; }
    const seq: number = this.detailSequence;
    const current = (): boolean => this.isActive && seq === this.detailSequence && this.showDetailSheet &&
      this.detailItem?.id === item.id;
    this.collectionBusy = true;
    this.recoveryHint = '';
    try {
      if (item.compatStatus === 'missingLocalFile') {
        const chooser: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this) as common.UIAbilityContext);
        this.filePickerOpen = true;
        const uris: string[] = await chooser.select({ maxSelectNumber: 1 });
        this.filePickerOpen = false;
        if (uris.length !== 1 || !current()) { return; }
        const ok: boolean = await restoreMissingMedia(item, uris[0], current);
        if (current()) { this.recoveryHint = ok ? '已找回原件' : '文件不匹配或记录已变化，未替换'; }
      } else {
        const ok: boolean = await enableMediaRecovery(item);
        if (current()) { this.recoveryHint = ok ? '已记录校验值，请自行保留原件。' : '请重新打开详情'; }
      }
      if (current()) { this.loadItems(); }
    } catch (_error) {
      if (current()) { this.recoveryHint = '操作未完成，已保留原记录'; }
    } finally {
      this.filePickerOpen = false;
      this.collectionBusy = false;
    }
  }

  private async toggleGroup(flag: number): Promise<void> {
    const item: LocalWallpaper | null = this.detailItem;
    if (this.collectionBusy || item === null) { return; }
    this.collectionBusy = true;
    try {
      await toggleWallpaperCollection(item, flag);
      if (this.isActive) { this.loadItems(); }
    } catch (_err) {
      if (this.isActive) { this.openNotice('无法更改分组', '请重新打开详情'); }
    } finally { this.collectionBusy = false; }
  }

  private compareSource(row: LocalWallpaper): string {
    if (row.sourcePackagePath.length > 0) { return row.sourcePackagePath; }
    if (row.wallpaperType !== WallpaperType.IMAGE && row.wallpaperType !== WallpaperType.VIDEO) { return ''; }
    if (row.filePath.includes('/local_package_') || row.filePath.includes('/workshop_')) { return ''; }
    return row.filePath;
  }

  private async findCopies(): Promise<void> {
    const row: LocalWallpaper | null = this.detailItem;
    if (!row || this.comparing) { return; }
    const source: string = this.compareSource(row);
    if (!source) { return; }
    const seq: number = this.detailSequence;
    const current = (): boolean => this.isActive && !this.appInBackground && this.showDetailSheet &&
      seq === this.detailSequence && row.id === this.detailItem?.id;
    this.comparing = true;
    try {
      const size: number = fileIo.statSync(source).size;
      const signature: string = await hash.hash(source, 'sha256');
      const matches: string[] = [];
      let skipped: number = 0;
      for (const other of this.items) {
        if (!current()) { return; }
        if (other.id === row.id) { continue; }
        const candidate: string = this.compareSource(other);
        if (!candidate) { continue; }
        try {
          if (fileIo.statSync(candidate).size !== size) { continue; }
          if (await hash.hash(candidate, 'sha256') === signature) { matches.push(other.fileName); }
        } catch (_error) { skipped++; }
      }
      if (current()) {
        this.openNotice('原件比对', (matches.length ? matches.slice(0, 10).join('\n') : this.tr('未发现相同原件')) +
          (matches.length > 10 ? '\n…' : '') + (skipped > 0 ? '\n' + this.tr('部分文件无法读取') : ''));
      }
    } catch (_error) {
      if (current()) { this.openNotice('原件比对', '部分文件无法读取'); }
    } finally { this.comparing = false; }
  }

  private openDetails(item: LocalWallpaper): void {
    if (!this.isActive || this.appInBackground || this.sharePreparing || this.isImporting || this.isRemoving) {
      return;
    }
    this.cancelPreviewPreparation();
    this.pressedLocalPath = '';
    this.recoveryHint = '';
    this.detailItem = item;
    this.detailVideoInfo = '';
    this.detailSequence += 1;
    this.showDetailSheet = true;
    this.shareBridge?.refresh();
    if (item.wallpaperType === WallpaperType.VIDEO) {
      const sequence: number = this.detailSequence;
      probeVideoInfo(item.filePath).then((info: VideoInfo): void => {
        if (sequence !== this.detailSequence || !this.isActive || !this.showDetailSheet || this.detailItem?.id !== item.id) {
          return;
        }
        const parts: string[] = [];
        if (info.width > 0 && info.height > 0) {
          parts.push(`${info.width}×${info.height}`);
        }
        if (info.durationMs > 0) {
          const total: number = Math.round(info.durationMs / 1000);
          parts.push(`${Math.floor(total / 60)}:${total % 60 < 10 ? '0' : ''}${total % 60}`);
        }
        parts.push(this.tr(info.hasAudio ? '有声音' : '无声音'));
        this.detailVideoInfo = parts.join(' · ');
      });
    }
  }

  /** 显式依赖可观察主题与强调色，弹窗与其内部控件同步更新。 */
  private detailPalette(): Palette {
    return paletteFor(this.downloadTheme, this.accentColor);
  }

  @Builder
  detailRow(label: string, value: string): void {
    Row({ space: 12 }) {
      Text(this.tr(label)).fontSize(14).fontColor(this.detailPalette().text2).width(76)
      Text(value).fontSize(14).fontColor(this.detailPalette().text).layoutWeight(1)
        .textAlign(TextAlign.End).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%').constraintSize({ minHeight: 42 }).padding({ top: 9, bottom: 9 })
  }

  @Builder
  detailSheet(): void {
    Column({ space: 16 }) {
      Row() {
        Text(this.tr('壁纸详情')).fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor(this.detailPalette().text).layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor([this.detailPalette().danger])
        }
        .id('wallpaper_detail_delete').width(44).height(44).margin({ right: 8 })
        .backgroundColor(this.detailPalette().surfaceSolid)
        .enabled(!this.sharePreparing && !this.isRemoving && !this.isImporting)
        .opacity(!this.sharePreparing && !this.isRemoving && !this.isImporting ? 1 : 0.45)
        .accessibilityText(this.tr('删除壁纸'))
        .onClick((): void => { this.requestDeleteFromDetails(); })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([this.detailPalette().text2])
        }
        .id('wallpaper_detail_close').width(44).height(44)
        .backgroundColor(this.detailPalette().surfaceSolid)
        .accessibilityText(this.tr('关闭详情'))
        .onClick((): void => { this.showDetailSheet = false; })
      }.width('100%')
      if (this.detailItem !== null) {
        Scroll() {
          Column({ space: 16 }) {
            Row({ space: 14 }) {
              Stack() {
                if (this.detailItem.previewPath.length > 0) {
                  Image(this.toDisplayUri(this.detailItem.previewPath)).width('100%').height('100%').objectFit(ImageFit.Cover)
                } else if (this.isImagePreviewType(this.detailItem.wallpaperType)) {
                  Image(this.toDisplayUri(this.detailItem.filePath)).width('100%').height('100%').objectFit(ImageFit.Cover)
                } else {
                  SymbolGlyph($r('sys.symbol.play_circle_fill')).fontSize(28).fontColor([this.detailPalette().accentText])
                }
              }
              .width(80).height(96).borderRadius(12).clip(true).backgroundColor(this.detailPalette().surfaceSolid)
              Column({ space: 8 }) {
                Text(this.displayTitle(this.detailItem)).id('wallpaper_detail_title')
                  .fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.detailPalette().text)
                  .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(this.tr(this.getTypeLabel(this.detailItem))).fontSize(12).fontColor(this.detailPalette().text2)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 }).borderRadius(WpRadius.full)
                  .backgroundColor(this.detailPalette().surfaceSolid)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            }.width('100%').alignItems(VerticalAlign.Center)
            Column() {
              Row({ space: 8 }) {
                Button(this.tr(((this.detailItem.collectionMask ?? 0) & 1) ? '移出收藏' : '本地收藏'))
                  .enabled(!this.collectionBusy).onClick((): void => { this.toggleGroup(1); })
                Button(this.tr(((this.detailItem.collectionMask ?? 0) & 2) ? '移出待整理' : '稍后整理'))
                  .enabled(!this.collectionBusy).onClick((): void => { this.toggleGroup(2); })
              }.padding({ top: 8, bottom: 8 })
              if (supportsMediaRecovery(this.detailItem)) {
                if (this.detailItem.compatStatus === 'missingLocalFile' && this.detailItem.recoveryDigest) {
                  Button(this.tr('选择原件找回')).enabled(!this.collectionBusy).onClick((): void => { this.recoverMedia(); })
                } else if (this.detailItem.compatStatus !== 'missingLocalFile' && !this.detailItem.recoveryDigest) {
                  Button(this.tr('记录原件校验值')).enabled(!this.collectionBusy).onClick((): void => { this.recoverMedia(); })
                }
                if (this.recoveryHint.length > 0) {
                  Text(this.tr(this.recoveryHint)).fontSize(13).fontColor(this.detailPalette().text2)
                }
              }
              if (this.compareSource(this.detailItem).length > 0) {
                Button(this.tr(this.comparing ? '正在比对原件…' : '查找相同原件')).enabled(!this.comparing)
                  .onClick((): void => { this.findCopies(); })
              }
              this.detailRow('格式', this.detailFormat(this.detailItem))
              if (this.detailVideoInfo.length > 0) { this.detailRow('画面', this.detailVideoInfo) }
              this.detailRow('大小', this.formatFileSize(this.detailItem.fileSizeBytes))
              this.detailRow('来源', this.tr(wallpaperResourceSourceLabel(this.detailItem.resourceSource)))
              this.detailRow('导入时间', this.formatDateTime(this.detailItem.importedAt))
              if (this.detailItem.lastAccessedAt > 0) { this.detailRow('最近打开', this.formatDateTime(this.detailItem.lastAccessedAt)) }
              this.detailRow('状态', this.tr(this.detailStatus(this.detailItem)))
              if (this.detailItem.sourcePackagePath.length > 0) {
                this.detailRow('原始包', this.tr(this.detailItem.typeSource === 'single-file-moving-photo'
                  ? '动态 JPG 原件已保留，用于分享和保存' : '已保留（用于将来的场景运行时）'))
              }
            }
            .width('100%').padding({ left: 14, right: 14 }).borderRadius(16)
            .backgroundColor(this.detailPalette().surfaceSolid)
          }.width('100%')
        }
        .id('wallpaper_detail_content').width('100%').constraintSize({ maxHeight: this.isPadLibrary() ? 420 : 360 })
        .scrollBar(BarState.Auto)
        Row({ space: 12 }) {
          Button(this.tr('多选'))
            .id('wallpaper_detail_select').layoutWeight(1).height(48).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor(this.detailPalette().text).backgroundColor(this.detailPalette().surfaceSolid)
            .border({ width: 1, color: this.detailPalette().floatBorder }).borderRadius(14)
            .enabled(!this.sharePreparing && !this.isRemoving && !this.isImporting)
            .onClick((): void => { this.selectFromDetails(); })
          Button(this.tr(this.sharePreparing ? '正在准备…' : '分享'))
            .id('wallpaperDetailShareAction').layoutWeight(1).height(48).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor(this.detailPalette().onPrimary).backgroundColor(this.detailPalette().primary).borderRadius(14)
            .enabled(!this.sharePreparing && !this.isRemoving && !this.isImporting)
            .onClick((): void => { this.shareBridge?.showPanel('wallpaperDetailShareAction'); })
        }.width('100%')
      }
    }
    .id('wallpaper_detail_sheet').width('100%').padding({ left: 20, right: 20, top: 16, bottom: 24 })
    .backgroundColor(this.detailPalette().floatBg).borderRadius(24)
    .border({ width: 1, color: this.detailPalette().floatBorder })
  }

  private detailFormat(item: LocalWallpaper): string {
    if (item.typeSource === 'single-file-moving-photo') { return 'JPG + MP4'; }
    const dot: number = item.filePath.lastIndexOf('.');
    const ext: string = dot >= 0 ? item.filePath.substring(dot + 1).toUpperCase() : '';
    return ext.length > 0 ? ext : this.tr('未知');
  }

  private detailStatus(item: LocalWallpaper): string {
    if (item.typeSource === 'mpkg-scene-video') {
      return '可播放（电脑端导出的场景视频，无交互）';
    }
    const status: string = item.compatStatus ?? '';
    if (status === 'ready' || status === 'uninspected' || status.length === 0) {
      return '可直接预览';
    }
    if (status === 'readyWithLimitations') {
      return '可预览（部分能力受限）';
    }
    return this.compatStatusExplanation(status);
  }

  private formatDateTime(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    const d: Date = new Date(ms);
    const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  @Builder
  deleteConfirmSheet(): void {
    ActionSheet({
      title: '删除壁纸',
      message: this.deleteIds.length > 0
        ? this.batchDeleteMessage()
        : (this.deleteTarget !== null ? `确定要删除 "${this.deleteTarget.fileName}" 吗？` : '确定要删除吗？'),
      confirmLabel: '删除',
      confirmDanger: true,
      cancelLabel: '取消',
      onConfirm: () => {
        if (this.deleteIds.length > 0) {
          this.deleteSelectedItems();
        } else {
          this.deleteCurrentItem();
        }
        this.showDeleteSheet = false;
      },
      onCancel: () => {
        this.showDeleteSheet = false;
      },
    })
  }

  @Builder
  packageDeleteConfirmSheet(): void {
    ActionSheet({
      title: '删除原始资源包？',
      message: this.packageDeleteTarget !== null
        ? `将删除 Workshop 壁纸 ${this.packageDeleteTarget.workshopId} 的本地 zip 缓存。`
        : '确定要删除这个原始资源包吗？',
      confirmLabel: '删除缓存',
      confirmDanger: true,
      cancelLabel: '保留',
      onConfirm: () => {
        this.deleteCurrentPackage();
        this.showPackageDeleteSheet = false;
      },
      onCancel: () => {
        this.showPackageDeleteSheet = false;
      },
    })
  }

  @Builder
  clearPackageConfirmSheet(): void {
    ActionSheet({
      title: '清空原始包缓存？',
      message: `将删除 ${this.packages.length} 个已完成的 Workshop zip，共 ${this.formatFileSize(this.packageTotalBytes())}；不会删除已导入的本地壁纸。`,
      confirmLabel: '清空缓存',
      confirmDanger: true,
      cancelLabel: '保留缓存',
      onConfirm: () => {
        this.clearAllPackages();
        this.showClearPackageSheet = false;
      },
      onCancel: () => {
        this.showClearPackageSheet = false;
      },
    })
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

  private openNotice(title: string, message: string): void {
    // 后台期间完成的操作也要留下结果提示，回到前台时直接可见。
    if (!this.isActive) {
      return;
    }
    this.noticeTitle = title;
    this.noticeMessage = message;
    this.showNoticeSheet = true;
  }

  private extractFileName(filePath: string): string {
    const idx: number = filePath.lastIndexOf('/');
    if (idx >= 0) {
      return filePath.substring(idx + 1);
    }
    return filePath;
  }

  /** Image 只接受应用沙箱 URI；数据库保留原始绝对路径供系统壁纸 API 使用。 */
  private toDisplayUri(filePath: string): string {
    if (filePath.indexOf('file://') === 0) {
      return filePath;
    }
    try {
      return fileUri.getUriFromPath(filePath);
    } catch (_error) {
      return filePath;
    }
  }

  private isImagePreviewType(wpType: WallpaperType): boolean {
    return wpType !== WallpaperType.VIDEO && wpType !== WallpaperType.WEB &&
      wpType !== WallpaperType.SCENE && wpType !== WallpaperType.UNKNOWN;
  }

  /** 能力受限的包：预览作者提供的预览动画，顶部提醒交互与实时渲染不可用。 */
  private openLimitedPreview(item: LocalWallpaper): void {
    router.pushUrl({
      url: 'pages/LocalWallpaperPreviewPage',
      params: {
        filePath: item.previewPath,
        fileName: item.fileName.replace(/\.mpkg$/i, ''),
        wallpaperType: WallpaperType.IMAGE,
        resourceSource: item.resourceSource,
        fileSizeBytes: item.fileSizeBytes,
        typeSource: item.typeSource,
        limitedNotice: item.wallpaperType === WallpaperType.WEB ? INTERACTIVE_WEB_NOTICE : INTERACTIVE_SCENE_NOTICE,
      },
    }).catch(() => {
      this.openNotice('无法打开预览', '路由跳转失败，请稍后重试');
    });
  }

  /**
   * 迁移尚未检查的旧记录（uninspected）沿用原有打开方式；其余只放行 ready / readyWithLimitations。
   * 类型未知的记录没有可验证入口，也不交给图片/视频预览页。
   */
  private canOpenWithExistingPreview(item: LocalWallpaper): boolean {
    if (item.wallpaperType === WallpaperType.UNKNOWN) {
      return false;
    }
    const status: string = item.compatStatus ?? '';
    // 旧版本登记的场景包与网页包现在可以打开：场景直接渲染，网页在打开前解包。
    if ((status === 'requiresRuntime' && item.wallpaperType === WallpaperType.SCENE) ||
      (status === 'requiresConversion' && item.wallpaperType === WallpaperType.WEB)) {
      return true;
    }
    return status.length === 0 || status === 'uninspected' || isPlayableCompatStatus(status);
  }

  /** 兼容状态的用户可读说明（中文键，交给 AppI18n 翻译）。 */
  private compatStatusExplanation(status: string): string {
    if (status === 'requiresRuntime') {
      return '这是 Scene 场景包，需要场景运行时才能播放，当前版本尚未提供。文件已保留在本地库中。';
    }
    if (status === 'requiresConversion') {
      return '这个包需要先解出网页资源才能预览，当前版本尚未支持。文件已保留在本地库中。';
    }
    if (status === 'missingAssets') {
      return '项目缺少入口或依赖资源，无法预览。';
    }
    if (status === 'ambiguousProject') {
      return '包内有多个可能的入口，无法确定要播放哪一个。';
    }
    if (status === 'corrupt') {
      return '文件已损坏或格式与扩展名不符。';
    }
    if (status === 'invalidManifest') {
      return '项目清单无效或缺少可用入口。';
    }
    if (status === 'unsupportedFeature' || status === 'unsupportedFormat') {
      return '这个项目使用了当前版本尚未支持的格式或功能。';
    }
    return '这个项目没有可验证的入口文件，无法预览。';
  }

  private isPreviewFailed(filePath: string): boolean {
    return filePath.length > 0 && this.failedPreviewPaths.indexOf(filePath) >= 0;
  }

  private markPreviewFailed(filePath: string): void {
    if (!this.isActive || filePath.length === 0 || this.isPreviewFailed(filePath)) {
      return;
    }
    this.failedPreviewPaths = this.failedPreviewPaths.concat([filePath]);
    hilog.warn(DOMAIN, TAG, 'Local image preview failed');
  }

  private formatFileSize(bytes: number): string {
    if (bytes >= 1073741824) {
      return (bytes / 1073741824).toFixed(1) + ' GB';
    }
    if (bytes >= 1048576) {
      return (bytes / 1048576).toFixed(1) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    return bytes.toString() + ' B';
  }

  private totalBytes(): number {
    let total: number = 0;
    for (let i: number = 0; i < this.items.length; i++) {
      total += Math.max(0, this.items[i].fileSizeBytes);
    }
    return total;
  }

  /** 计入本地库上限配额的字节数（用户导入不占用该上限）。 */
  private quotaUsedBytes(): number {
    let total: number = 0;
    for (let i: number = 0; i < this.items.length; i++) {
      if (this.items[i].resourceSource !== WallpaperResourceSource.LOCAL_IMPORT) {
        total += Math.max(0, this.items[i].fileSizeBytes);
      }
    }
    return total;
  }

  private packageTotalBytes(): number {
    let total: number = 0;
    for (let i: number = 0; i < this.packages.length; i++) {
      total += Math.max(0, this.packages[i].bytes);
    }
    return total;
  }

  private filteredRows: LocalWallpaper[] = [];
  private filteredSource: LocalWallpaper[] | null = null;
  private filteredKey: string = '';
  private filteredKinds: Record<string, string> | null = null;

  private visibleItems(): LocalWallpaper[] {
    const key: string = JSON.stringify([this.sortMode, this.typeFilter, this.searchText]);
    const kinds: Record<string, string> | null =
      (this.typeFilter === LocalTypeFilter.Image || this.typeFilter === LocalTypeFilter.Animated ||
        this.typeFilter === LocalTypeFilter.Pending) ? this.imageKinds : null;
    if (this.filteredSource === this.items && this.filteredKey === key && this.filteredKinds === kinds) {
      return this.filteredRows;
    }
    const query: string = this.searchText.trim().toLowerCase();
    const filtered: LocalWallpaper[] = [];
    for (let i = 0; i < this.items.length; i++) {
      const item: LocalWallpaper = this.items[i];
      if (!this.matchesTypeFilter(item)) {
        continue;
      }
      if (query.length === 0 || item.fileName.toLowerCase().indexOf(query) >= 0 ||
        item.tags.toLowerCase().indexOf(query) >= 0) {
        filtered.push(item);
      }
    }

    filtered.sort((left: LocalWallpaper, right: LocalWallpaper): number => {
      if (this.sortMode === LocalSortMode.Name) {
        const leftName: string = left.fileName.toLowerCase();
        const rightName: string = right.fileName.toLowerCase();
        if (leftName < rightName) {
          return -1;
        }
        if (leftName > rightName) {
          return 1;
        }
        return left.id - right.id;
      }
      if (this.sortMode === LocalSortMode.Size) {
        if (left.fileSizeBytes !== right.fileSizeBytes) {
          return right.fileSizeBytes - left.fileSizeBytes;
        }
        return right.lastAccessedAt - left.lastAccessedAt;
      }
      if (left.lastAccessedAt !== right.lastAccessedAt) {
        return right.lastAccessedAt - left.lastAccessedAt;
      }
      return right.importedAt - left.importedAt;
    });
    this.filteredRows = filtered;
    this.filteredKey = key;
    this.filteredSource = this.items;
    this.filteredKinds = kinds;
    return filtered;
  }

  private isAnimatedImage(item: LocalWallpaper): boolean {
    return item.wallpaperType === WallpaperType.IMAGE && this.imageKinds[item.id.toString()] === 'motion';
  }

  private matchesTypeFilter(item: LocalWallpaper): boolean {
    switch (this.typeFilter) {
      case LocalTypeFilter.Image:
        return item.wallpaperType === WallpaperType.IMAGE && this.imageKinds[item.id.toString()] === 'still';
      case LocalTypeFilter.Animated:
        return this.isAnimatedImage(item);
      case LocalTypeFilter.Video:
        return item.wallpaperType === WallpaperType.VIDEO;
      case LocalTypeFilter.Starred:
        return ((item.collectionMask ?? 0) & 1) !== 0;
      case LocalTypeFilter.Later:
        return ((item.collectionMask ?? 0) & 2) !== 0;
      case LocalTypeFilter.Pending:
        return item.wallpaperType === WallpaperType.IMAGE && this.imageKinds[item.id.toString()] !== 'still' &&
          !this.isAnimatedImage(item);
      case LocalTypeFilter.Original:
        return item.sourcePackagePath.length > 0 || item.filePath.toLowerCase().endsWith('.mpkg');
      case LocalTypeFilter.Other:
        return item.wallpaperType !== WallpaperType.IMAGE && item.wallpaperType !== WallpaperType.VIDEO;
      default:
        return true;
    }
  }

  /** Measure the actual window; keep phone density separate from tablet/desktop layouts. */
  private libraryColumnCount(): number {
    if (!this.isPadLibrary()) { return 2; }
    const fallback: number = this.currentBreakpoint === 'xl' ? 1440 : this.currentBreakpoint === 'lg' ? 1080 : 720;
    const width: number = (this.libraryWidth > 0 ? this.libraryWidth : fallback) -
      2 * wpPageHorizontalPadding(this.currentBreakpoint);
    return Math.max(2, Math.min(6, Math.round((width + 12) / 212)));
  }

  private libraryColumns(): string {
    return new Array<string>(this.libraryColumnCount()).fill('1fr').join(' ');
  }

  private isPadLibrary(): boolean {
    if (this.currentDeviceType === 'phone') { return false; }
    // A narrow tablet split window also needs the compact controls and flexible search field.
    return this.currentBreakpoint !== 'sm';
  }

  private compactLibraryToolbar(): boolean {
    return this.isPadLibrary() && (this.currentBreakpoint === 'lg' || this.currentBreakpoint === 'xl');
  }

  private headerSubtitle(): string {
    if (this.items.length === 0 && this.packages.length === 0) {
      return '还没有壁纸';
    }
    const parts: string[] = [];
    if (this.items.length > 0) {
      parts.push(`${this.items.length} 个本地项目`);
    }
    if (this.packages.length > 0) {
      parts.push(`${this.packages.length} 个原始包`);
    }
    return parts.join(' · ');
  }

  private packageUsagePercent(): number {
    const ratio: number = this.packageTotalBytes() / WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES;
    return Math.max(0, Math.min(100, Math.round(ratio * 100)));
  }

  private storageUsagePercent(): number {
    const used: number = this.quotaUsedBytes();
    const ratio: number = used / this.limitBytes;
    // 有内容时至少显示一小段，避免几百 KB 的占用看起来像空条。
    const minimum: number = used > 0 ? 2 : 0;
    return Math.max(minimum, Math.min(100, Math.round(ratio * 100)));
  }

  private openQuotaSheet(): void {
    this.deviceFreeBytes = getDeviceFreeBytes(getContext(this));
    this.showQuotaSheet = true;
  }

  /** 低于已用缓存空间或超过手机可用空间（含已用部分）的档位不可选。 */
  private quotaOptionEnabled(bytes: number): boolean {
    const used: number = this.quotaUsedBytes();
    if (bytes < used) {
      return false;
    }
    if (this.deviceFreeBytes >= 0 && bytes > this.deviceFreeBytes + used) {
      return false;
    }
    return true;
  }

  private quotaOptionNote(bytes: number): string {
    const used: number = this.quotaUsedBytes();
    if (bytes === LOCAL_WALLPAPER_CACHE_LIMIT_BYTES) {
      return bytes < used ? '默认 · 低于已用空间' : '默认';
    }
    if (bytes < used) {
      return '低于已用空间';
    }
    if (this.deviceFreeBytes >= 0 && bytes > this.deviceFreeBytes + used) {
      return '设备剩余空间不足';
    }
    return '';
  }

  private selectQuota(bytes: number): void {
    if (!this.quotaOptionEnabled(bytes)) {
      return;
    }
    saveLocalWallpaperLimit(getContext(this), bytes);
    this.showQuotaSheet = false;
  }

  private isStorageOverLimit(): boolean {
    return this.quotaUsedBytes() > this.limitBytes;
  }

  /** 卡片标题：去掉扩展名（清单标题或原文件名）。 */
  private displayTitle(item: LocalWallpaper): string {
    const name: string = item.fileName.trim();
    const stripped: string = name.replace(/\.(mp4|mov|m4v|mkv|ts|webm|jpg|jpeg|png|apng|gif|webp|avif|avis|heic|heif|heifs?|bmp|tif|tiff|jxl|mng|html|htm|json|mpkg|pkg)$/i, '');
    return stripped.length > 0 ? stripped : name;
  }

  private getTypeLabel(item: LocalWallpaper): string {
    if (item.typeSource === 'single-file-moving-photo') { return '实况照片'; }
    if (item.typeSource === 'mpkg-scene-video') {
      return '场景 · 视频';
    }
    const normalizedFileName: string = item.fileName.trim().toLowerCase();
    if (item.wallpaperType === WallpaperType.IMAGE) {
      if (normalizedFileName.endsWith('.gif')) {
        return 'GIF 首帧';
      }
      if (normalizedFileName.endsWith('.webp')) {
        return 'WebP 首帧';
      }
      if (normalizedFileName.endsWith('.apng') || normalizedFileName.endsWith('.avif') ||
        normalizedFileName.endsWith('.avis') || normalizedFileName.endsWith('.heic') ||
        normalizedFileName.endsWith('.heif') || normalizedFileName.endsWith('.heifs') ||
        normalizedFileName.endsWith('.jxl') || normalizedFileName.endsWith('.mng')) {
        return '动图/序列 · 首帧';
      }
      return '图片';
    }
    switch (item.wallpaperType) {
      case WallpaperType.VIDEO:
        return '视频';
      case WallpaperType.WEB:
        return 'Web';
      case WallpaperType.SCENE:
        return '场景';
      case WallpaperType.AUDIO:
        return '音频';
      case WallpaperType.UNKNOWN:
        return '类型未知';
      default:
        return '图片';
    }
  }

  private getTypeColor(wpType: WallpaperType): string {
    switch (wpType) {
      case WallpaperType.VIDEO:
        return wpColor().typeVideo;
      case WallpaperType.WEB:
        return wpColor().typeWeb;
      case WallpaperType.SCENE:
        return wpColor().typeScene;
      case WallpaperType.AUDIO:
        return wpColor().typeAudio;
      default:
        return this.pal().primary;
    }
  }
}
