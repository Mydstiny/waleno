/** RecentWallpapersPage.ets — 最近浏览的 Workshop 壁纸。 */
import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Palette, paletteFor } from '../common/Theme';
import { WpFont, WpSpacing, WpStateKind, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { WallpaperItem } from '../model/WallpaperItem';
import { WallpaperGrid } from '../components/WallpaperGrid';
import { WpStateView } from '../components/WpStateView';
import { WpTopBar } from '../components/WpTopBar';
import { WpImmersiveScaffold } from '../components/WpImmersiveScaffold';
import { ActionSheet } from '../components/ActionSheet';
import { queryRecentWorkshopViews, clearRecentWorkshopViews } from '../services/WorkshopHistoryService';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x0012;
const TAG = 'RecentWallpapersPage';

@Entry
@Component
struct RecentWallpapersPage {
  @State private mist: MistModifier = new MistModifier();
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @State items: WallpaperItem[] = [];
  @State visibleItemCount: number = 0;
  @State clearError: string = '';
  @State showClearSheet: boolean = false;
  @StorageLink('workshopHistoryVersion') @Watch('onHistoryVersionChange') workshopHistoryVersion: number = 0;
  @StorageProp('accentColor') @Watch('onThemeStorageChange') accentColor: string = '#007DFF';
  @StorageProp('currentTheme') @Watch('onThemeStorageChange') currentTheme: string = 'light';
  @StorageProp('haloColor') @Watch('onThemeStorageChange') haloColor: string = '#FFFFFF';
  @StorageProp('wallpaperColor') @Watch('onThemeStorageChange') wallpaperColor: string = '#1A1A2E';
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @State themeRefreshVersion: number = 0;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;

  private onThemeStorageChange(): void {
    this.themeRefreshVersion += 1;
  }

  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor, this.haloColor);
  }

  aboutToAppear(): void {
    this.isActive = true;
    this.backgroundPaused = this.appInBackground;
    this.clearError = '';
    this.showClearSheet = false;
    if (!this.appInBackground) {
      this.loadItems();
    }
  }

  /** 后台冻结历史页交互，前台重新读取本地历史。 */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      // 清空确认框保持打开，回到前台后继续显示。
      this.backgroundPaused = true;
      return;
    }
    if (!this.backgroundPaused) {
      return;
    }
    this.backgroundPaused = false;
    this.loadItems();
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.backgroundPaused = false;
    this.showClearSheet = false;
  }

  private onHistoryVersionChange(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.clearError = '';
    this.loadItems();
  }

  build() {
    Stack() {
      WpImmersiveScaffold() {
      Column() {
      WpTopBar({
        title: '最近浏览',
        showBack: true,
        backLabel: '返回',
        onBack: () => router.back(),
      })

      if (this.items.length === 0) {
        WpStateView({
          kind: WpStateKind.Empty,
          title: '暂无浏览记录',
          message: '打开 Workshop 壁纸详情后，会自动记录在这里。',
          actionLabel: '去发现',
          onAction: () => {
            // 空态离开历史页后直接回到发现主壳，避免无内容页面堆积在返回栈。
            router.replaceUrl({ url: 'pages/Index', params: { initialTab: 0 } }).catch((_error: Error) => {
              hilog.warn(DOMAIN, TAG, 'Navigate to discover failed');
            });
          },
        })
          .width('100%')
          .layoutWeight(1)
      } else {
        Column() {
          Row() {
            Text(this.tr(`最近 ${this.items.length} 项`))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().text3)
            Blank()
            Row() {
              Text(this.tr('清空'))
                .fontSize(WpFont.caption)
                .fontColor(this.pal().danger)
            }
            .height(44)
            .padding({ left: WpSpacing.sm, right: WpSpacing.sm })
            .justifyContent(FlexAlign.Center)
            .accessibilityText(this.tr('清空最近浏览记录'))
            .onClick(() => {
              this.showClearSheet = true;
            })
          }
          .width('100%')
          .padding({ left: WpSpacing.md, right: WpSpacing.md, bottom: WpSpacing.sm })

          if (this.clearError.length > 0) {
            Text(this.tr(this.clearError))
              .fontSize(WpFont.caption)
              .fontColor(this.pal().danger)
              .width('100%')
              .padding({ left: WpSpacing.md, right: WpSpacing.md, bottom: WpSpacing.sm })
          }

          WallpaperGrid({
            items: this.items,
            visibleItemCount: this.visibleItemCount,
            onCardClick: (item: WallpaperItem) => {
              router.pushUrl({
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
              }).catch((_error: Error) => {
                hilog.warn(DOMAIN, TAG, 'Navigate to detail failed');
              });
            },
          })
            .padding({ left: WpSpacing.md, right: WpSpacing.md })
        }
        .width('100%')
        .layoutWeight(1)
      }
      }
      }

      // 将 bindSheet 挂载在常驻根节点，避免清空列表卸载条件分支时破坏弹窗关闭生命周期（CODEWALK #27）。
      Column()
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showClearSheet, this.clearConfirmSheet(), {
          height: SheetSize.FIT_CONTENT,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: Color.Transparent,
          blurStyle: BlurStyle.NONE,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.35)',
          onDisappear: () => {
            this.showClearSheet = false;
          },
        })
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

  private loadItems(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.items = queryRecentWorkshopViews();
    this.visibleItemCount = this.items.length;
  }

  @Builder
  private clearConfirmSheet(): void {
    ActionSheet({
      title: '清空最近浏览？',
      message: '这会移除所有最近浏览记录，但不会删除本地壁纸或 Steam 内容。',
      confirmLabel: '清空记录',
      cancelLabel: '保留记录',
      confirmDanger: true,
      onConfirm: () => {
        this.showClearSheet = false;
        const cleared: boolean = clearRecentWorkshopViews();
        if (cleared) {
          this.clearError = '';
          this.items = [];
          this.visibleItemCount = 0;
        } else {
          this.clearError = '清空失败，请稍后重试';
        }
      },
      onCancel: () => {
        this.showClearSheet = false;
      },
    })
  }
}
