import { mistVeilLayer } from '../components/MistVeil';
import { MIST_IN_MS, MIST_OUT_MS, MIST_TAB_IN_MS, MIST_TAB_OUT_MS, mistInCurve, MistModifier, mistOutCurve, MistRoute } from '../common/MistTransition';
import { LiquidMotion } from '../common/LiquidMotion';
import { browseCacheEnabled, clearWorkshopBrowseCache, setBrowseCacheEnabled } from '../services/WorkshopBrowseCache';
/**
 * Index.ets — 主页面 (移植自 RemoteDesktop HostListPage v9)
 *
 * HdsTabs 沉浸光感悬浮底栏 + 官方 SymbolGlyph 图标 + 完整主题系统。
 */
import { journeySheetHeight, journeySheetWidth, SetupJourney } from '../components/journey/SetupJourney';
import { isBackendConfigured, OPEN_SOURCE_URL } from '../model/BackendDeploy';
import { wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { ComponentContent, curves, LengthMetrics, promptAction } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { readWorkshopEndpointPreference } from '../services/WorkshopEndpointPreferences';
import { common, ConfigurationConstant, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import {
  DividerMode,
  HdsNavigation,
  HdsNavigationTitleMode,
  HdsTabs,
  HdsTabsAttribute,
  HdsTabsController,
  hdsMaterial,
  ScrollEffectType,
} from '@kit.UIDesignKit';
import {
  AppMotion, AppTheme, getAccentColor,
  hexToRgba, defaultHalo, haloPrefKey,
  Palette, paletteFor, COLOR_PRESETS, applyTheme as applyAppTheme,
  applyFollowSystem as applyAppFollowSystem,
} from '../common/Theme';
import { SearchPage } from './SearchPage';
import { MyWallpapersPage } from './MyWallpapersPage';
import { WallpaperReceiveSheet } from '../components/WallpaperReceiveSheet';
import { hasPendingWallpaperShare, discardWallpaperShare } from '../services/WallpaperShareInbox';
import { ProxySubscriptionAddSheet, ProxySubscriptionManageSheet } from '../components/ProxySubscriptionSheet';
import { ProxyNodeSheet } from '../components/ProxyNodeSheet';
import { ColorPickerSheet } from '../components/ColorPickerSheet';
import { SteamLoginSheet } from '../components/SteamLoginSheet';
import { FeedbackSettingsSheet } from '../components/FeedbackSettingsSheet';
import { ActionSheet } from '../components/ActionSheet';
import { webview } from '@kit.ArkWeb';
import { CARD_IMAGE_STYLE_BLUR, CARD_IMAGE_STYLE_COVER } from '../components/WallpaperCard';
import {
  GUIDE_CATEGORY_ALL, GuideCategoryOption, GuideLesson, guideCategoryOption, guideCategoryOptions, guideLessonsFor,
  guideLessonsMatching
} from '../services/GuideContentRegistry';
import { APP_RELEASE_VERSION, ReleaseNote, ReleaseNotePage, releaseNoteFor } from '../services/ReleaseNotesRegistry';
import { appIntroProxyPages, appIntroUsagePages } from '../services/AppIntroRegistry';
import { AppIntroShowcase } from '../components/guide/AppIntroShowcase';
import { AppStoreRatingOutcome, openAppStoreRating, ratingOutcomeMessage } from '../services/AppStoreRatingService';
import { DeviceSupportList } from '../components/guide/DeviceSupportList';
import { ReleaseShowcase } from '../components/guide/ReleaseShowcase';
import { SettingsSearchField } from '../components/SettingsSearchField';
import { WpSegmented } from '../components/WpSegmented';
import { LiquidSurface } from '../components/liquid/GlassSurface';
import { liquidSwitch } from '../components/liquid/LiquidSwitch';
import { APP_LANGUAGE_EN, translateAppText } from '../common/AppI18n';
import { settingsSheetWidth, settingsTutorialSheetHeight, settingsTutorialSheetWidth } from '../model/SettingsSheetLayout';
import { guideSymbol } from '../components/guide/GuideStyle';
import { MotionCapabilityPanel, MotionCapabilityTest, motionCapabilityDetail, motionCapabilityHeadline }
  from '../components/MotionCapabilityPanel';
import { MotionCapabilitySnapshot, markMotionOnboardingShown, markPlaybackProbeOffered, motionCapabilitySnapshot,
  pendingMotionOnboarding, pendingPlaybackProbe,
  runAutoMotionDetection, setMotionCapabilityForced } from '../services/MotionCapabilityService';
import { MotionOnboardingKind, motionCapabilityBasisText } from '../model/MotionCapability';
import { StartupStep, nextStartupStepIndex, startupSteps } from '../model/StartupGuidePlan';
import { markReleaseNotesSeen, startupLastSeenRelease }
  from '../services/StartupGuideService';
import { ProxyErrorCode, ProxyNodePublic, ProxyRuntimeSnapshot, ProxyRuntimeStatus } from '../model/ProxyModels';
import { proxyConfigStore } from '../services/proxy/ProxyConfigStore';
import { proxyRuntimeService } from '../services/proxy/ProxyRuntimeService';
import { proxyLifecycleService } from '../services/proxy/ProxyLifecycleService';
import { ProxySubscriptionImportResult, proxySubscriptionService } from '../services/proxy/ProxySubscriptionService';
import {
  getLoginState,
  clearLoginState,
  refreshLoginProfile,
  SteamBadgeInfo,
  SteamProfileCount,
  SteamProfileExtras,
  SteamRecentGame,
  SteamUserInfo,
  emptySteamProfileExtras,
} from '../services/SteamAuthService';
import {
  LOCAL_WALLPAPER_CACHE_LIMIT_BYTES, queryAllWallpapers,
} from '../services/LocalWallpaperStore';
import { readSteamLibraryCache, SteamLibraryCacheResult } from '../services/SteamLibraryCache';
import { LocalWallpaper } from '../model/LocalWallpaper';
import { WallpaperResourceSource } from '../model/WallpaperItem';
import {
  queryCachedWorkshopPackages,
  WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES,
  WorkshopPackageRecord,
} from '../services/WorkshopDownloadService';

const TAG = 'Index';
const PREFS_NAME = 'WallpaperEnginePrefs';
const SETTINGS_SHEET_NONE = 0;
const SETTINGS_SHEET_ACCENT = 1;
const SETTINGS_SHEET_HALO = 2;
const SETTINGS_SHEET_API = 3;
const SETTINGS_SHEET_ABOUT = 4;
const SETTINGS_SHEET_STEAM_SOURCE = 5;
const SETTINGS_SHEET_PROXY = 6;
const SETTINGS_SHEET_PROXY_SUB_ADD = 7;
const SETTINGS_SHEET_PROXY_SUB_MANAGE = 8;
const SETTINGS_SHEET_PROXY_NODE = 9;
const SETTINGS_SHEET_STEAM_ACCOUNT = 10;
const SETTINGS_SHEET_GUIDE_CENTER = 11;
const SETTINGS_SHEET_CHANGELOG = 12;
const SETTINGS_SHEET_INTRO = 16;
const SETTINGS_SHEET_PROXY_TUTORIAL = 17;
const SETTINGS_SHEET_BACKGROUND = 14;
const SETTINGS_SHEET_FEEDBACK = 18;
/** 首次启动引导：完整介绍后接设备能力检测。 */
const SETTINGS_SHEET_ONBOARDING = 21;
const SETTINGS_SHEET_MOTION_TEST = 23;
/** 手机：动态壁纸能力入口点开的详情弹窗。 */
const SETTINGS_SHEET_MOTION_CAPABILITY = 24;
/** 设置里重新探测：与引导相同的本机能力探测页。 */
const SETTINGS_SHEET_MOTION_PROBE = 25;
// 设置页各分组卡片的标识；每张卡片独立折叠，默认全部收起。
const SETTINGS_SECTION_PERSONALIZATION = 'personalization';
const SETTINGS_SECTION_SOURCE = 'source';
const SETTINGS_SECTION_PROXY = 'proxy';
const SETTINGS_SECTION_STORAGE = 'storage';
const SETTINGS_SECTION_TUTORIAL = 'tutorial';
const SETTINGS_SECTION_ABOUT = 'about';
const SETTINGS_SECTION_FEEDBACK = 'feedback';
const SETTINGS_SECTION_MOTION = 'motion';
/** 设置页 HDS 标题栏高度（与发现页一致：56 标题行 + 8 间距）；列表首项留出同样高度。 */
const SETTINGS_HEADER_INSET = 64;
/** 标题栏底部的搜索栏高度（44 胶囊 + 下边距），与「设置」标题一起悬浮。 */
const SETTINGS_SEARCH_BAR_HEIGHT = 58;
const RECEIVE_ROUTE_RECHECKS = 8;
const RECEIVE_ROUTE_RECHECK_DELAY_MS = 120;

// HDS 标题栏直接调用 bottomBuilder.builder 时没有 UI 上下文（结构体方法或全局构建函数都会 TypeError 闪退），
// 所以搜索栏预先包成 ComponentContent 传 builderComponent；搜索胶囊自己经 AppStorage 读写查询词。
/** 手机搜索栏：放在标题栏底部，与标题同宽。 */
@Builder
function settingsSearchBar() {
  Row() {
    SettingsSearchField()
  }
  .width('100%')
  .height(SETTINGS_SEARCH_BAR_HEIGHT)
  .padding({ left: 20, right: 20, bottom: 14 })
}

/** 宽屏搜索栏：只占左侧导航栏宽度，与下方导航卡片对齐。 */
@Builder
function settingsWideSearchBar() {
  Row() {
    Column() {
      SettingsSearchField()
    }
    .width('35%')
    .constraintSize({ minWidth: 240 })
    .padding({ left: 28, right: 18 })
  }
  .width('100%')
  .height(SETTINGS_SEARCH_BAR_HEIGHT)
  .padding({ bottom: 14 })
}

/** 设置页分组（参照 RemoteDesktop 全新视觉）：一个分组标题下排列多个可折叠分区。 */
interface SettingsGroupLayout {
  title: string;
  sections: string[];
}

interface WideSettingsEntry {
  section: string;
  title: string;
  icon: Resource;
}

/** 渲染顺序与 settingsList() 一致。 */
const SETTINGS_GROUPS: SettingsGroupLayout[] = [
  { title: '通用', sections: [SETTINGS_SECTION_PERSONALIZATION, SETTINGS_SECTION_SOURCE] },
  { title: '网络与存储', sections: [SETTINGS_SECTION_PROXY, SETTINGS_SECTION_STORAGE] },
  { title: '帮助与关于', sections: [SETTINGS_SECTION_TUTORIAL, SETTINGS_SECTION_FEEDBACK,
    SETTINGS_SECTION_ABOUT] },
  { title: '动态壁纸', sections: [SETTINGS_SECTION_MOTION] },
];

/** 「帮助与关于」在 SETTINGS_GROUPS 中的位置：其下方只剩动态壁纸。 */
const SETTINGS_TAIL_GROUP = 2;
/** Pad/电脑左栏分区顺序（反馈是动作行，不在其中）；默认选中第一个匹配项。 */
const SETTINGS_WIDE_SECTIONS: string[] = [SETTINGS_SECTION_PERSONALIZATION, SETTINGS_SECTION_SOURCE,
  SETTINGS_SECTION_PROXY, SETTINGS_SECTION_STORAGE, SETTINGS_SECTION_TUTORIAL, SETTINGS_SECTION_ABOUT,
  SETTINGS_SECTION_MOTION];
/** 可折叠分区在 settingsBodyHeights 中的位置。 */
const SETTINGS_BODY_SECTIONS: string[] = [SETTINGS_SECTION_PERSONALIZATION, SETTINGS_SECTION_SOURCE,
  SETTINGS_SECTION_PROXY, SETTINGS_SECTION_STORAGE, SETTINGS_SECTION_TUTORIAL, SETTINGS_SECTION_ABOUT];
const THEME_MODE_LIGHT = 'light';
const THEME_MODE_DARK = 'dark';
const THEME_MODE_SYSTEM = 'system';
const THEME_MODES: string[] = [THEME_MODE_LIGHT, THEME_MODE_DARK, THEME_MODE_SYSTEM];
/** 语言分段滑块每段宽度与高度（vp）。 */
const LANGUAGE_SEGMENT_WIDTH = 126;
const CARD_IMAGE_SEGMENT_WIDTH = 118;
const LANGUAGE_SLIDE_DELAY_MS = 200;
const SETTINGS_ACCORDION_ANIMATION_MS = AppMotion.accordion;
const DEV_OPTIONS_TAP_COUNT = 7;
const ENV_COLOR_MODE_LIGHT = 0;
const ENV_COLOR_MODE_DARK = 1;
const TAB_DISCOVER = 0;
const TAB_DOWNLOADS = 1;
const TAB_SETTINGS = 2;
/** 上次停留的主 Tab；应用被系统回收后重新启动时据此回到原来的页面。 */
const LAST_MAIN_TAB_KEY: string = 'lastMainTab';

@Entry
@Component
struct Index {
  @State private mist: MistModifier = new MistModifier();
  /** 三个标签页共用一层雾：隐藏的标签页不渲染，不会额外耗电。 */
  @State private tabMist: MistModifier = new MistModifier();
  @State private tabMistBusy: boolean = false;
  private tabMistReady: boolean = false;
  private tabMistTimer: number = -1;
  /** 内容区刚收到按下；swipeOrigin 为真表示这次切换来自内容区横滑。 */
  private contentPressed: boolean = false;
  private swipeOrigin: boolean = false;
  private mistRoute: MistRoute = new MistRoute();
  @StorageLink('accentColor') accentColor: string = '#007DFF';
  @StorageLink('currentTheme') @Watch('onThemeChange') theme: string = 'light';
  /** 界面语言 zh / en（见 common/AppI18n.ets）；读取它的界面在切换时自动刷新。 */
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageLink('haloColor') haloColor: string = '#FFFFFF';
  /** 启动/回前台时由生命周期服务自动恢复加速，设置页需跟随运行态刷新。 */
  @StorageProp('proxyEnabled') @Watch('onProxyEnabledStorageChange') proxyEnabledStorage: boolean = false;
  /** 本地库上限由下载页调整，设置页存储分组同步显示。 */
  @StorageProp('localWallpaperLimitBytes') localWallpaperLimitBytes: number = LOCAL_WALLPAPER_CACHE_LIMIT_BYTES;
  @StorageLink('wallpaperColor') interfaceBackgroundColor: string = '#1A1A2E';
  @StorageLink('followSystem') followSystem: boolean = true;
  @StorageLink('apiBaseUrl') configuredBackend: string = 'http://10.0.2.2:8000';
  @StorageLink('steamCommunityBaseUrl') configuredWorkshopSource: string = 'https://steamcommunity.com';
  @StorageLink('contentEveryoneOnly') contentEveryoneOnly: boolean = true;
  @StorageLink('cardImageStyle') cardImageStyle: string = CARD_IMAGE_STYLE_BLUR;
  @StorageLink('ambientLightEffectEnabled') ambientLightEffectEnabled: boolean = false;
  /** Steam 账号面板沉浸底图开关：开启时底图为 Steam 资料背景（动态视频截取铺满），默认关闭。 */
  @StorageLink('steamImmersiveBackground') steamImmersiveBackground: boolean = false;
  @StorageLink('proxyDataVersion') @Watch('onProxyDataVersionChange') proxyDataVersion: number = 0;
  @StorageLink('steamAuthVersion') @Watch('onSteamAuthVersionChange') steamAuthVersion: number = 0;
  @StorageLink('localWallpaperDataVersion') @Watch('onAccountStatsVersionChange') localWallpaperDataVersion: number = 0;
  @StorageLink('workshopPackageCacheVersion') @Watch('onAccountStatsVersionChange') workshopPackageCacheVersion: number = 0;
  @StorageProp('appInBackground') @Watch('onAppBackgroundChange') appInBackground: boolean = false;
  @StorageProp('motionCapabilityRevision') @Watch('onMotionCapabilityChange') motionCapabilityRevision: number = 0;
  @State motionCapability: MotionCapabilitySnapshot = motionCapabilitySnapshot();
  /** 强制开关的显示值；打开时先进入风险确认，确认后才保存。 */
  @State motionForceToggle: boolean = false;
  @State motionForceConfirming: boolean = false;
  /** 启动引导的步骤（介绍/新功能/能力检测）与当前位置；同一弹窗内依次推进。 */
  @State onboardingSteps: StartupStep[] = [];
  /** 正在拉起应用市场评分。 */
  @State ratingOpening: boolean = false;
  @State onboardingIndex: number = 0;
  private onboardingOnScreen: boolean = false;
  private onboardingKindToRecord: MotionOnboardingKind = 'none';
  private onboardingProbeToRecord: boolean = false;
  private onboardingTimer: number = -1;
  @StorageProp('topRectHeight') topRectHeight: number = 0;
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm';
  /** 子页面请求切换主 Tab（如下载页空状态“去发现页”）；处理后复位为 -1。 */
  @StorageLink('requestedMainTab') @Watch('onRequestedMainTab') requestedMainTab: number = -1;
  @State curTab: number = TAB_DISCOVER;
  @State mainPageVisible: boolean = false;
  @StorageLink('wallpaperShareRequest') @Watch('onWallpaperShareRequest') shareRequest: number = 0;
  @State showReceiveSheet: boolean = false;
  @State receiveSheetRevision: number = 0;
  @State receiveBusy: boolean = false;
  private receiveDismissing: boolean = false;
  private closingReceiveRevision: number = 0;
  private receiveDismissTimer: number = -1;
  private receiveOpenTimer: number = -1;

  onPageShow(): void {
    this.mainPageVisible = true;
    this.onRequestedMainTab();
    this.resumeRootModals();
  }
  onPageHide(): void { this.mainPageVisible = false; }
  onBackPress(): boolean {
    if (this.steamLogoutConfirming) { this.steamLogoutConfirming = false; return true; }
    if (this.showSettingsPanel) { this.closeSettingsSheet();return true; }
    if (this.curTab === TAB_DOWNLOADS && AppStorage.get<boolean>('wallpaperSelectionActive') === true) {
      AppStorage.setOrCreate<number>('wallpaperSelectionCancelVersion',
        (AppStorage.get<number>('wallpaperSelectionCancelVersion') ?? 0) + 1);
      return true;
    }
    return false;
  }
  @State showSettingsPanel: boolean = false;
  @State settingsSheetMode: number = SETTINGS_SHEET_NONE;
  @State apiBaseUrlDraft: string = '';
  @State private showSetupGuide: boolean = false;
  @State private guideFlow: string = 'backend';
  @State steamCommunityBaseUrlDraft: string = '';
  @State proxyEnabled: boolean = false;
  @State proxyNodeName: string = '未选择';
  @State proxyNodeType: string = '';
  @State proxyNodeDelayText: string = '未测速';
  @State proxyNodeSubscriptionName: string = '';
  @State proxyStatusText: string = '未启用';
  @State proxyErrorText: string = '';
  @State proxyRuntimeEndpoint: string = '127.0.0.1:7897';
  @State proxySubscriptionCount: number = 0;
  @State proxyChanging: boolean = false;
  @State proxyTransitionLabel: string = '';
  @State steamLoginStatus: string = '未登录';
  @State steamDisplayName: string = 'Steam 账号';
  @State steamAvatarUrl: string = '';
  @State steamProfileLevel: number = 0;
  @State steamBadgeCount: number = 0;
  @State steamBadges: SteamBadgeInfo[] = [];
  @State @Watch('onSteamAvatarFrameChange') steamAvatarFrameUrl: string = '';
  /** 公开资料扩展：在线状态、计数、最近游玩、背景、账号状态等。 */
  @State steamExtras: SteamProfileExtras = emptySteamProfileExtras();
  @State steamBackgroundFailed: boolean = false;
  @State steamBackgroundVideoFailed: boolean = false;
  /** 头像挂件 APNG 动图专用的 WebView 控制器（ArkUI Image 只显示首帧）。 */
  private steamFrameWebController: webview.WebviewController = new webview.WebviewController();
  /** Steam 个人资料动态背景视频控制器，退后台时主动暂停省电。 */
  private steamBgVideoController: VideoController = new VideoController();
  @State steamId: string = '';
  @State steamStateError: string = '';
  @State steamProfileRefreshing: boolean = false;
  @State steamLoggingOut: boolean = false;
  /** 退出 Steam 账号的二次确认层；只在账号面板内部显示，关闭面板时复位。 */
  @State steamLogoutConfirming: boolean = false;
  @State steamAvatarLoadFailed: boolean = false;
  @State steamAvatarFrameLoadFailed: boolean = false;
  @State steamBadgeImageFailures: string[] = [];
  @State steamAccountCardPressed: boolean = false;
  @State settingsValidationError: string = '';
  @State pendingSettingsSheetMode: number = SETTINGS_SHEET_NONE;
  @State pendingSteamLibraryRoute: string = '';
  @State showSteamLoginSheet: boolean = false;
  /** 当前展开的设置分区：同一时间只展开一个（参照 RemoteDesktop），空串表示全部收起。 */
  @State expandedSettingsSection: string = '';
  /** Pad 设置详情切换的入场状态；分区切换时先轻微右移淡入，避免内容瞬间替换。 */
  /** 打开下方分区时，上方展开的分区立即收起（不播动画），被点的标题卡留在手指下。 */
  @State settingsInstantCollapseSection: string = '';
  /** 各分区内容的实测高度（vp）：展开动画以实际高度为目标，收起和展开节奏对称、不裁切。 */
  @State settingsBodyHeights: number[] = [0, 0, 0, 0, 0, 0];
  /**
   * 列表底部为末尾分区预留的额外空间（vp）。末尾分区展开时列表已滚到底，标题卡无法一次滚到标题栏下方；
   * 先立即补出内容高度的空间，滚动与展开即可同步完成，收起时再随动画收回。
   */
  @State settingsTailRoom: number = 0;
  @State settingsTailRoomGrowing: boolean = false;
  /** 搜索胶囊在 HDS 标题栏里，经 AppStorage 与之共享查询词。 */
  @StorageLink('settingsSearchQuery') @Watch('onSettingsSearchQueryChange') settingsSearchQuery: string = '';
  @State guideCenterCategory: string = GUIDE_CATEGORY_ALL;
  @State guideCenterQuery: string = '';
  @State expandedGuideLessonId: string = '';
  @State localWallpaperCount: number = 0;
  @State localWallpaperBytes: number = 0;
  @State localWallpaperQuotaBytes: number = 0;
  @State workshopPackageCount: number = 0;
  @State workshopPackageBytes: number = 0;
  @State steamSubscriptionCount: string = '—';
  @State steamFavoriteCount: string = '—';
  @State settingsViewportWidth: number = 360;
  @State settingsViewportHeight: number = 640;
  @State devOptionsEnabled: boolean = false;
  @State private offlineCards: boolean = true;
  @State private cacheHint: string = '';
  @State versionTapCount: number = 0;

  private tabsCtrl: HdsTabsController = new HdsTabsController();
  private settingsListScroller: ListScroller = new ListScroller();
  private settingsWideNavScroller: Scroller = new Scroller();
  /** 标题栏底部的搜索栏内容（见 settingsSearchBar 说明），页面出现时创建、消失时释放。 */
  private settingsSearchContent: ComponentContent<Object> | undefined = undefined;
  private settingsWideSearchContent: ComponentContent<Object> | undefined = undefined;
  private settingsWideDetailScroller: Scroller = new Scroller();
  @State haloPresets: string[] = [];
  private readonly settingsSheetDismissGuardMs: number = 320;
  private lastSettingsSheetDismissAt: number = 0;
  private initialTabTimer: number = -1;
  /** 冷启动恢复或路由要求的目标 Tab；切换前进入后台时保留，回到前台后再切换。 */
  private pendingStartTab: number = -1;
  private settingsSectionScrollTimer: number = -1;
  private settingsSectionSettleTimer: number = -1;
  /** 每次点击标题卡递增；延迟滚动发现已有新的点击时放弃。 */
  private settingsScrollGeneration: number = 0;
  private settingsSheetOpenTimer: number = -1;
  private steamLoginOpenTimer: number = -1;
  private pendingSteamRouteTimer: number = -1;
  private steamStateSequence: number = 0;
  private accountStatsSequence: number = 0;
  private proxySettingsSequence: number = 0;
  private isActive: boolean = false;
  private backgroundPaused: boolean = false;
  /** 外观分段滑块位置与单段宽度；位置先动画，再应用主题，避免整页重绘打断滑动。 */
  @State themeSegmentIndex: number = 2;
  /** 语言分段位置：0 为中文，1 为英文；滑块先动画到位，文字随后切换。 */
  @State languageSegmentIndex: number = 0;
  private languageApplyTimer: number = -1;
  private themeApplyTimer: number = -1;
  /** 浅色/深色模式各自的光晕颜色，切换模式时互不覆盖。 */
  private haloLight: string = defaultHalo(false);
  private haloDark: string = defaultHalo(true);
  private readonly haloPresetsLight: string[] = [
    '#FFFFFF', '#F0F0F0', '#F0F5FA', '#FFF8F0', '#F5F0F8',
    '#FF99BB', '#FFB366', '#99DDAA', '#66CCDD', '#D4A0E0',
    '#A0D4C8', '#F0C8A0', '#C8C0E0', '#A0C8E8', '#E0C0C0',
    '#C8D8C0', '#9CAF88', '#C4A4A4', '#A8C8E8', '#B0D8C8'
  ];
  private readonly haloPresetsDark: string[] = [
    '#1A1A2E', '#16213E', '#0F3460', '#2C003E', '#1B0030',
    '#1A0A2E', '#002233', '#1B1B2F', '#2D1B4E', '#0D1B2A',
    '#1B2838', '#2C1333', '#0F1B2D', '#1E0A2E', '#0A1628',
    '#1E2A38', '#231B2E', '#162032', '#1C0F2E', '#0F1E33'
  ];
  private readonly interfaceBackgroundChoices: string[] = [
    '#FFFFFF', '#F0F0F0', '#F0F5FA', '#FFF8F0', '#F5F0F8',
    '#1A1A2E', '#16213E', '#0F3460', '#2D1B4E', '#0D1B2A',
    '#9CAF88', '#C4A4A4', '#A8C8E8', '#B0D8C8', '#6699CC',
  ];

  aboutToAppear(): void {
    this.settingsSearchContent = new ComponentContent<Object>(this.getUIContext(), wrapBuilder(settingsSearchBar));
    this.settingsWideSearchContent = new ComponentContent<Object>(this.getUIContext(), wrapBuilder(settingsWideSearchBar));
    this.isActive = true;
    this.backgroundPaused = this.appInBackground;
    this.steamLoggingOut = false;
    this.initDefaults();
    this.loadPreferences();
    this.offlineCards = browseCacheEnabled();
    if (!this.appInBackground) {
      this.loadProxySettings();
      this.refreshSteamAccountState();
      this.loadAccountStats();
    }
    this.restoreLastMainTab();
    this.applyInitialTabFromRoute();
    this.onWallpaperShareRequest();
    this.onMotionCapabilityChange();
    this.resumeRootModals();
  }

  /**
   * 切到后台时不改动任何弹窗：设置面板、Steam 登录页与待打开的弹窗/路由都保持原样，
   * 回到前台后界面与离开时一致。账号/代理/统计的异步回调仍在后台作废，前台统一重新读取。
   */
  private onAppBackgroundChange(): void {
    if (!this.isActive) {
      return;
    }
    if (this.appInBackground) {
      if (!this.backgroundPaused) {
        this.backgroundPaused = true;
        this.steamStateSequence += 1;
        this.accountStatsSequence += 1;
        this.proxySettingsSequence += 1;
        this.clearInitialTabTimer();
        this.clearSettingsSectionScrollTimer();
        if (this.onboardingTimer !== -1) {
          clearTimeout(this.onboardingTimer);
          this.onboardingTimer = -1;
        }
        if (this.receiveOpenTimer !== -1) {
          clearTimeout(this.receiveOpenTimer);
          this.receiveOpenTimer = -1;
        }
        try {
          this.steamBgVideoController.pause();
        } catch (_error) {
          // 未挂载动态背景视频时忽略。
        }
        this.steamAccountCardPressed = false;
      }
      return;
    }
    if (!this.backgroundPaused) {
      return;
    }
    this.backgroundPaused = false;
    if (this.pendingStartTab >= 0) {
      this.scheduleStartTab(this.pendingStartTab);
    }
    if (this.showSettingsPanel && this.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT &&
      this.steamImmersiveBackground && this.steamExtras.backgroundVideoUrl.length > 0 &&
      !this.steamBackgroundVideoFailed) {
      try {
        this.steamBgVideoController.start();
      } catch (_error) {
        // 视频尚未就绪时由 autoPlay 接管。
      }
    }
    this.loadProxySettings();
    this.refreshSteamAccountState();
    this.loadAccountStats();
    this.resumeRootModals();
  }

  aboutToDisappear(): void {
    this.settingsSearchContent?.dispose();
    this.settingsWideSearchContent?.dispose();
    this.settingsSearchContent = undefined;
    this.settingsWideSearchContent = undefined;
    if (this.themeApplyTimer !== -1) {
      clearTimeout(this.themeApplyTimer);
      this.themeApplyTimer = -1;
    }
    if (this.languageApplyTimer !== -1) {
      clearTimeout(this.languageApplyTimer);
      this.languageApplyTimer = -1;
    }
    if (this.receiveDismissTimer !== -1) {
      clearTimeout(this.receiveDismissTimer);
      this.receiveDismissTimer = -1;
    }
    if (this.receiveOpenTimer !== -1) {
      clearTimeout(this.receiveOpenTimer);
      this.receiveOpenTimer = -1;
    }
    try {
      this.steamBgVideoController.stop();
    } catch (_error) {
      // 未挂载视频时忽略。
    }
    this.isActive = false;
    this.backgroundPaused = false;
    this.steamAccountCardPressed = false;
    if (this.onboardingTimer !== -1) {
      clearTimeout(this.onboardingTimer);
      this.onboardingTimer = -1;
    }
    this.steamStateSequence += 1;
    this.proxySettingsSequence += 1;
    this.clearInitialTabTimer();
    this.clearSettingsSectionScrollTimer();
    this.clearSettingsSheetOpenTimer();
    this.clearSteamLoginOpenTimer();
    this.clearPendingSteamRouteTimer();
  }

  private onProxyDataVersionChange(): void {
    if (this.isActive && !this.appInBackground) {
      this.loadProxySettings();
    }
  }

  private onSteamAuthVersionChange(): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    this.refreshSteamAccountState();
    this.loadAccountStats();
  }

  private onAccountStatsVersionChange(): void {
    if (this.isActive && !this.appInBackground) {
      this.loadAccountStats();
    }
  }

  /** 处理二级页面“去发现/去设置”等回到主壳的目标 Tab。 */
  private applyInitialTabFromRoute(): void {
    try {
      const params: Record<string, Object> | null = router.getParams() as Record<string, Object> | null;
      if (params === null || params['initialTab'] === undefined) {
        return;
      }
      const raw = params['initialTab'];
      const requested = typeof raw === 'number' ? raw : Number(raw as string);
      if (!Number.isFinite(requested) || requested < TAB_DISCOVER || requested > TAB_SETTINGS) {
        return;
      }
      this.scheduleStartTab(Math.floor(requested));
    } catch (_error) {
      // 直接从桌面启动时没有路由参数，保持首页。
    }
  }

  /** 冷启动（进程被系统回收或用户划走后重新打开）时回到上次停留的主 Tab；路由参数仍然优先。 */
  private restoreLastMainTab(): void {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const raw: preferences.ValueType = prefs.getSync(LAST_MAIN_TAB_KEY, '');
      // 兼容数字或字符串写法；空值、非整数或越界值一律回到发现页。
      const saved: number = typeof raw === 'number' ? raw
        : (typeof raw === 'string' && raw.length > 0 ? Number(raw) : Number.NaN);
      if (!Number.isInteger(saved) || saved <= TAB_DISCOVER || saved > TAB_SETTINGS) {
        return;
      }
      this.scheduleStartTab(saved);
    } catch (_error) {
      // 偏好不可读时保持默认的发现页。
    }
  }

  /** 点按标签：当前页散成雾，雾最浓时换页，新页再凝聚清晰。横滑由手指带动，不拦截。 */
  private admitTabChange(from: number, to: number): boolean {
    // 一次点按系统会连续询问两次；散雾期间一律拒绝，只放行到点后由这里发起的切换。
    if (this.tabMistBusy) { return this.tabMistReady; }
    if (this.swipeOrigin || from === to || LiquidMotion.reduced()) { return true; }
    this.tabMistBusy = true;
    this.getUIContext().animateTo({ duration: MIST_TAB_OUT_MS, curve: Curve.FastOutLinearIn }, (): void => { this.tabMist.amount = 1; });
    clearTimeout(this.tabMistTimer);
    this.tabMistTimer = setTimeout((): void => {
      this.tabMistReady = true;
      this.tabsCtrl.changeIndex(to);
      // 刚显示的标签页要先按最浓的雾画出一帧，再开始凝聚，否则雾会在换页时突然消失。
      this.tabMistTimer = setTimeout((): void => {
        this.getUIContext().animateTo({ duration: MIST_TAB_IN_MS, curve: mistInCurve() }, (): void => { this.tabMist.amount = 0; });
        this.tabMistTimer = setTimeout((): void => { this.tabMistBusy = false; this.tabMistReady = false; }, MIST_TAB_IN_MS);
      }, 32);
    }, MIST_TAB_OUT_MS);
    return false;
  }

  /**
   * 启动时切换主 Tab：先更新底栏高亮，下一轮事件循环再切换 Tabs。
   * 计时器触发时若已在后台则保留目标，回到前台由 onAppBackgroundChange 重新安排，避免底栏高亮与内容不一致。
   */
  private scheduleStartTab(tab: number): void {
    this.pendingStartTab = tab;
    this.curTab = tab;
    this.clearInitialTabTimer();
    this.initialTabTimer = setTimeout((): void => {
      this.initialTabTimer = -1;
      if (!this.isActive || this.appInBackground) {
        return;
      }
      this.pendingStartTab = -1;
      this.tabsCtrl.changeIndex(tab);
    }, 0);
  }

  private pal(): Palette { return paletteFor(this.theme, this.accentColor, this.haloColor); }

  /** 界面文字：英文模式返回译文。读取 appLanguage，切换语言时相关界面会重新构建。 */
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private bp(): string { return this.currentBreakpoint; }

  private haloMaskColor(): string {
    // 深色模式不再在底栏下方叠光晕/压暗渐变（深色光晕默认色偏紫，显得脏），保持完全透明。
    if (this.theme !== 'light') {
      return '#00000000';
    }
    if (this.ambientLightEffectEnabled) {
      return this.haloColor;
    }
    return this.theme !== 'light' ? this.pal().tabGradientMaskDark : this.pal().tabGradientMask;
  }

  private initDefaults(): void {
    const setIfAbsent = (k: string, v: string | boolean | number): void => {
      if (AppStorage.get(k) === undefined) { AppStorage.setOrCreate(k, v); }
    };
    const initialTheme: string = this.resolveSystemThemeFromStorage();
    setIfAbsent('accentColor', '#007DFF');
    setIfAbsent('currentTheme', initialTheme);
    setIfAbsent('haloColor', '#FFFFFF');
    setIfAbsent('wallpaperColor', initialTheme === 'dark' ? '#1A1A2E' : '#FFFFFF');
    setIfAbsent('apiBaseUrl', 'http://10.0.2.2:8000');
    setIfAbsent('steamCommunityBaseUrl', 'https://steamcommunity.com');
    setIfAbsent('contentEveryoneOnly', true);
    setIfAbsent('cardImageStyle', CARD_IMAGE_STYLE_BLUR);
    setIfAbsent('ambientLightEffectEnabled', false);
    // Steam 账号面板的沉浸底图默认关闭；关闭时底图为应用底色，内容仍沉浸、无截断。
    setIfAbsent('steamImmersiveBackground', false);
    setIfAbsent('proxyDataVersion', 0);
    this.haloPresets = this.theme === 'light' ? this.haloPresetsLight : this.haloPresetsDark;
  }

  private loadPreferences(): void {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const saved: string = prefs.getSync('currentTheme', '') as string;
      const savedAccent: string = prefs.getSync('accentColor', '') as string;
      const savedHaloLight: string = prefs.getSync(haloPrefKey(false), '') as string;
      const savedHaloDark: string = prefs.getSync(haloPrefKey(true), '') as string;
      const savedBackground: string = prefs.getSync('wallpaperColor', '') as string;
      const savedFollow: boolean = prefs.getSync('followSystem', true) as boolean;
      const savedContentEveryoneOnly: boolean = prefs.getSync('contentEveryoneOnly', true) as boolean;
      const savedCardImageStyle: string = prefs.getSync('cardImageStyle', CARD_IMAGE_STYLE_BLUR) as string;
      const savedAmbientLight: boolean = prefs.getSync('ambientLightEffectEnabled', false) as boolean;
      const savedSteamImmersive: boolean = prefs.getSync('steamImmersiveBackground', false) as boolean;
      const savedApiBaseUrl: string = readWorkshopEndpointPreference(prefs, 'apiBaseUrl', '');
      const savedSteamBaseUrl: string = readWorkshopEndpointPreference(prefs, 'steamCommunityBaseUrl', '');
      const savedDevOptions: boolean = prefs.getSync('developerOptionsEnabled', false) as boolean;
      if (savedAccent.length > 0) { AppStorage.setOrCreate('accentColor', savedAccent); }
      if (savedHaloLight.length > 0) { this.haloLight = savedHaloLight; }
      if (savedHaloDark.length > 0) { this.haloDark = savedHaloDark; }
      if (savedBackground.length > 0) { AppStorage.setOrCreate('wallpaperColor', savedBackground); }
      if (savedApiBaseUrl.length > 0) { AppStorage.setOrCreate('apiBaseUrl', savedApiBaseUrl); }
      if (savedSteamBaseUrl.length > 0) { AppStorage.setOrCreate('steamCommunityBaseUrl', savedSteamBaseUrl); }
      AppStorage.setOrCreate('followSystem', savedFollow);
      AppStorage.setOrCreate('contentEveryoneOnly', savedContentEveryoneOnly);
      AppStorage.setOrCreate('cardImageStyle',
        savedCardImageStyle === CARD_IMAGE_STYLE_COVER ? CARD_IMAGE_STYLE_COVER : CARD_IMAGE_STYLE_BLUR);
      AppStorage.setOrCreate('ambientLightEffectEnabled', savedAmbientLight);
      AppStorage.setOrCreate('steamImmersiveBackground', savedSteamImmersive);
      const savedLanguage: string = prefs.getSync('appLanguage', 'zh') as string;
      AppStorage.setOrCreate('appLanguage', savedLanguage === APP_LANGUAGE_EN ? APP_LANGUAGE_EN : 'zh');
      this.languageSegmentIndex = savedLanguage === APP_LANGUAGE_EN ? 1 : 0;
      this.devOptionsEnabled = savedDevOptions;
      this.followSystem = savedFollow;
      if (savedFollow) {
        this.syncFollowSystemFromStorage();
      } else if (saved === 'dark' || saved === 'light') {
        AppStorage.setOrCreate('currentTheme', saved);
      }
      this.syncHaloForTheme();
      this.themeSegmentIndex = this.themeModeIndex();
    } catch (_e) { /* first launch */ }
  }

  private resolveSystemThemeFromStorage(): string {
    const sysMode: number | undefined = AppStorage.get<number>('systemColorMode');
    if (sysMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      return 'dark';
    }
    if (sysMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      return 'light';
    }
    const envMode: number | undefined = AppStorage.get<number>('colorMode');
    if (envMode === ENV_COLOR_MODE_DARK) {
      return 'dark';
    }
    if (envMode === ENV_COLOR_MODE_LIGHT) {
      return 'light';
    }
    return 'light';
  }

  private syncFollowSystemFromStorage(): void {
    const systemTheme: string = this.resolveSystemThemeFromStorage();
    AppStorage.setOrCreate('currentTheme', systemTheme);
    const currentBg: string = AppStorage.get<string>('wallpaperColor') ?? '';
    if (currentBg === '' || currentBg === '#1A1A2E' || currentBg === '#FFFFFF') {
      AppStorage.setOrCreate('wallpaperColor', systemTheme === 'dark' ? '#1A1A2E' : '#FFFFFF');
    }
  }

  private async refreshSteamAccountState(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const requestSequence: number = this.steamStateSequence + 1;
    this.steamStateSequence = requestSequence;
    let user: SteamUserInfo | null = null;
    try {
      user = await getLoginState();
    } catch (_error) {
      if (!this.isActive || requestSequence !== this.steamStateSequence) {
        return;
      }
      // 读取失败不等于已退出；保留当前已显示的本地身份，并给出明确的
      // 可恢复入口，避免把存储/进程异常误导成“未登录”。
      this.steamStateError = '无法读取 Steam 登录状态，请重试';
      this.loadAccountStats();
      return;
    }
    if (!this.isActive || requestSequence !== this.steamStateSequence) {
      return;
    }
    if (user === null) {
      this.steamStateError = '';
      this.steamLoginStatus = '未登录';
      this.steamDisplayName = 'Steam 账号';
      this.steamAvatarUrl = '';
      this.steamProfileLevel = 0;
      this.steamBadgeCount = 0;
      this.steamBadges = [];
      this.steamAvatarFrameUrl = '';
      this.steamExtras = emptySteamProfileExtras();
      this.steamId = '';
      this.resetSteamAssetFailures();
      this.loadAccountStats();
      return;
    }
    this.steamStateError = '';
    this.resetSteamAssetFailures();
    this.steamLoginStatus = '已登录';
    this.steamDisplayName = user.displayName.length > 0 ? user.displayName : 'Steam 用户';
    this.steamAvatarUrl = user.avatarUrl;
    this.steamProfileLevel = user.profileLevel;
    this.steamBadgeCount = user.badgeCount;
    this.steamBadges = user.badges;
    this.steamAvatarFrameUrl = user.avatarFrameUrl;
    this.steamExtras = user.extras ?? emptySteamProfileExtras();
    this.steamId = user.steamId;
    this.loadAccountStats();
    const checkedSteamId: string = user.steamId;
    // 先从本地恢复身份，再按刷新间隔补读公开资料，避免网络波动把账号判为未登录。
    refreshLoginProfile().then((refreshed: SteamUserInfo | null): void => {
        if (!this.isActive || requestSequence !== this.steamStateSequence ||
          refreshed === null || refreshed.steamId !== checkedSteamId ||
          this.steamLoginStatus !== '已登录' || this.steamId !== checkedSteamId) {
          return;
        }
        this.steamDisplayName = refreshed.displayName.length > 0 ? refreshed.displayName : 'Steam 用户';
        this.steamAvatarUrl = refreshed.avatarUrl;
        this.steamProfileLevel = refreshed.profileLevel;
        this.steamBadgeCount = refreshed.badgeCount;
        this.steamBadges = refreshed.badges;
        this.steamAvatarFrameUrl = refreshed.avatarFrameUrl;
        this.steamExtras = refreshed.extras ?? this.steamExtras;
        // 只记录是否存在动态背景视频和海报帧，不记录地址。
        hilog.info(0x0000, 'SteamProfile', `extras video=${this.steamExtras.backgroundVideoUrl.length > 0} poster=${this.steamExtras.backgroundUrl.length > 0}`);
        this.resetSteamAssetFailures();
      }).catch((_error: Error): void => {
        // 保留本地已验证身份；公开资料失败不影响账号状态。
      });
  }

  /** 账号页只显示本地可证明的数量；没有 Steam 缓存时用破折号，避免伪造为零。 */
  private async loadAccountStats(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const statsSequence: number = this.accountStatsSequence + 1;
    this.accountStatsSequence = statsSequence;
    const steamId: string = this.steamId;
    try {
      const localItems: LocalWallpaper[] = await queryAllWallpapers();
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.localWallpaperCount = localItems.length;
        this.localWallpaperBytes = localItems.reduce((total: number, item: LocalWallpaper): number =>
          total + Math.max(0, item.fileSizeBytes), 0);
        this.localWallpaperQuotaBytes = localItems.reduce((total: number, item: LocalWallpaper): number =>
          total + (item.resourceSource === WallpaperResourceSource.LOCAL_IMPORT ? 0 : Math.max(0, item.fileSizeBytes)), 0);
      }
    } catch (_error) {
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.localWallpaperCount = 0;
        this.localWallpaperBytes = 0;
        this.localWallpaperQuotaBytes = 0;
      }
    }
    try {
      const packageItems: WorkshopPackageRecord[] = await queryCachedWorkshopPackages();
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.workshopPackageCount = packageItems.length;
        this.workshopPackageBytes = packageItems.reduce((total: number, item: WorkshopPackageRecord): number =>
          total + Math.max(0, item.bytes), 0);
      }
    } catch (_error) {
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.workshopPackageCount = 0;
        this.workshopPackageBytes = 0;
      }
    }
    if (steamId.length === 0) {
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.steamSubscriptionCount = '—';
        this.steamFavoriteCount = '—';
      }
      return;
    }
    try {
      const cached = await Promise.all([
        readSteamLibraryCache(steamId, 'subscriptions'),
        readSteamLibraryCache(steamId, 'favorites'),
      ]);
      if (!this.isActive || statsSequence !== this.accountStatsSequence) {
        return;
      }
      this.steamSubscriptionCount = this.cachedLibraryCount(cached[0]);
      this.steamFavoriteCount = this.cachedLibraryCount(cached[1]);
    } catch (_error) {
      if (this.isActive && statsSequence === this.accountStatsSequence) {
        this.steamSubscriptionCount = '—';
        this.steamFavoriteCount = '—';
      }
    }
  }

  private cachedLibraryCount(cache: SteamLibraryCacheResult | null): string {
    if (cache === null) {
      return '—';
    }
    return `${Math.max(cache.ids.length, cache.items.length)}`;
  }

  private persistPref(key: string, value: string | boolean): void {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      prefs.putSync(key, value);
      prefs.flushSync();
    } catch (_e) { /* */ }
  }

  private async loadProxySettings(): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const requestSequence: number = this.proxySettingsSequence + 1;
    this.proxySettingsSequence = requestSequence;
    try {
      const snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService.loadSnapshot();
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      this.applyProxySnapshot(snapshot);
      const subs = await proxySubscriptionService.getSubscriptions();
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      this.proxySubscriptionCount = subs.length;
      await this.loadCurrentProxyNodeSummary(requestSequence);
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      const userIntent = await proxyLifecycleService.getUserEnabledIntent();
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      AppStorage.setOrCreate<boolean>('proxyUserEnabledIntent', userIntent);
    } catch (_e) {
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      this.applyProxySnapshot({
        status: ProxyRuntimeStatus.Failed,
        listenHost: '127.0.0.1',
        listenPort: 7897,
        selectedNodeName: '',
        lastErrorCode: ProxyErrorCode.StateReadFailed,
        lastErrorMessage: '代理状态无法读取，请稍后重试',
      } as ProxyRuntimeSnapshot);
      this.proxySubscriptionCount = 0;
      this.clearCurrentProxyNodeSummary();
    }
  }

  private async loadCurrentProxyNodeSummary(requestSequence: number = -1): Promise<void> {
    try {
      const nodes: ProxyNodePublic[] = await proxyConfigStore.getNodes();
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      const selectedNode = nodes.find((node: ProxyNodePublic): boolean => node.selected);
      if (!selectedNode) {
        this.clearCurrentProxyNodeSummary();
        return;
      }
      this.proxyNodeName = selectedNode.name.length > 0 ? selectedNode.name : this.proxyNodeName;
      this.proxyNodeType = selectedNode.type.toUpperCase();
      this.proxyNodeDelayText = this.formatProxyNodeDelay(selectedNode.delayMs);
      this.proxyNodeSubscriptionName = String(selectedNode.subscriptionName ?? '');
    } catch (_e) {
      if (this.isCurrentProxySettings(requestSequence)) {
        this.clearCurrentProxyNodeSummary();
      }
    }
  }

  private isCurrentProxySettings(sequence: number): boolean {
    return this.isActive && !this.appInBackground &&
      (sequence < 0 || sequence === this.proxySettingsSequence);
  }

  private clearCurrentProxyNodeSummary(): void {
    this.proxyNodeName = '未选择';
    this.proxyNodeType = '';
    this.proxyNodeDelayText = '未测速';
    this.proxyNodeSubscriptionName = '';
  }

  private applyProxySnapshot(snapshot: ProxyRuntimeSnapshot): void {
    this.proxyEnabled = snapshot.status === ProxyRuntimeStatus.Running;
    this.proxyNodeName = snapshot.selectedNodeName.length > 0 ? snapshot.selectedNodeName : '未选择';
    if (snapshot.status === ProxyRuntimeStatus.Running) {
      this.proxyStatusText = snapshot.lastErrorMessage.length > 0 ? '节点需检查' : '加速已开启';
    } else if (snapshot.status === ProxyRuntimeStatus.Failed) {
      this.proxyStatusText = snapshot.lastErrorCode === ProxyErrorCode.StateReadFailed ? '状态读取失败' : '启动失败';
    } else if (snapshot.status === ProxyRuntimeStatus.Starting) {
      this.proxyStatusText = '启动中';
    } else if (snapshot.status === ProxyRuntimeStatus.Stopping) {
      this.proxyStatusText = '关闭中';
    } else {
      this.proxyStatusText = '加速已关闭';
    }
    this.proxyErrorText = snapshot.lastErrorMessage;
    this.proxyRuntimeEndpoint = `${snapshot.listenHost}:${snapshot.listenPort}`;
  }

  private proxyRuntimeDetailText(): string {
    if (this.proxyErrorText.length > 0) {
      return this.proxyErrorText;
    }
    if (this.proxyEnabled) {
      return this.proxyNodeName === '未选择' ? '本应用流量经代理' : `${this.proxyNodeName} · ${this.proxyNodeDelayText}`;
    }
    if (this.proxySubscriptionCount <= 0) {
      return '未配置订阅';
    }
    if (this.proxyNodeName === '未选择') {
      return '请选择节点';
    }
    return `就绪 · ${this.proxyNodeName}`;
  }

  private proxyToggleHintText(): string {
    if (this.proxyTransitionLabel.length > 0) {
      return this.proxyTransitionLabel;
    }
    if (this.proxyErrorText.length > 0) {
      return '查看上方状态';
    }
    if (this.proxyEnabled) {
      return '运行中 · 点击关闭';
    }
    if (this.proxySubscriptionCount <= 0) {
      return '先添加订阅';
    }
    if (this.proxyNodeName === '未选择') {
      return '先选择节点';
    }
    return '仅本应用生效';
  }

  private proxyStatusAnimatedStyle(): string {
    if (this.proxyErrorText.length > 0) {
      return hexToRgba(this.pal().danger, this.theme === 'light' ? 0.10 : 0.16);
    }
    if (this.proxyEnabled) {
      return hexToRgba(this.pal().success, this.theme === 'light' ? 0.10 : 0.16);
    }
    return 'rgba(0,0,0,0)';
  }

  private proxyStatusTransitionScale(): number {
    if (this.proxyErrorText.length > 0) {
      return 1.006;
    }
    if (this.proxyEnabled) {
      return 1.012;
    }
    return 1.0;
  }

  private currentProxyNodeMetaText(): string {
    if (this.proxyNodeName === '未选择') {
      return this.proxySubscriptionCount > 0 ? '请从节点列表选择一条线路' : '添加订阅后可选择节点';
    }
    const type = this.proxyNodeType.length > 0 ? this.proxyNodeType : '节点';
    const sub = this.proxyNodeSubscriptionName.length > 0 ? ` · ${this.proxyNodeSubscriptionName}` : '';
    return `${type} · ${this.proxyNodeDelayText}${sub}`;
  }

  private formatProxyNodeDelay(delay: number): string {
    if (delay === undefined || delay < 0) {
      return delay === -3 ? 'DNS 失败' : (delay === -2 ? '超时' : '异常');
    }
    if (delay === 0) {
      return '待测';
    }
    return `${delay}ms`;
  }

  private proxyStatusColor(): string {
    if (this.proxyErrorText.length > 0) {
      return this.pal().danger;
    }
    if (this.proxyEnabled) {
      return this.pal().success;
    }
    return this.pal().text3;
  }

  private applyManualTheme(isDark: boolean): void {
    this.followSystem = false;
    applyAppTheme(isDark);
  }

  private applyFollowSystem(): void {
    this.followSystem = true;
    applyAppFollowSystem(true);
    this.syncFollowSystemFromStorage();
  }

  private setAccent(hex: string): void {
    AppStorage.setOrCreate('accentColor', hex);
    this.persistPref('accentColor', hex);
  }

  private cycleAccent(): void {
    const cur: string = getAccentColor();
    let next: number = 0;
    for (let i: number = 0; i < COLOR_PRESETS.length; i++) {
      if (COLOR_PRESETS[i].hex === cur && i + 1 < COLOR_PRESETS.length) { next = i + 1; break; }
    }
    AppStorage.setOrCreate('accentColor', COLOR_PRESETS[next].hex);
    this.persistPref('accentColor', COLOR_PRESETS[next].hex);
  }

  private cycleHalo(): void {
    const presets: string[] = this.theme === 'dark' ? this.haloPresetsDark : this.haloPresetsLight;
    const index: number = presets.indexOf(this.haloColor);
    this.setHalo(presets[(index + 1) % presets.length]);
  }

  private openSettingsSheet(mode: number): void {
    this.clearSettingsSheetOpenTimer();
    if (this.showSettingsPanel) {
      if (this.settingsSheetMode === mode) {
        return;
      }
      this.reopenSettingsSheet(mode);
      return;
    }

    const nowMs: number = Date.now();
    const elapsedMs: number = nowMs - this.lastSettingsSheetDismissAt;
    if (!this.showSettingsPanel && this.lastSettingsSheetDismissAt > 0 &&
      elapsedMs >= 0 && elapsedMs < this.settingsSheetDismissGuardMs) {
      this.scheduleSettingsSheetOpen(mode, this.settingsSheetDismissGuardMs - elapsedMs);
      return;
    }

    this.pendingSettingsSheetMode = SETTINGS_SHEET_NONE;
    this.applySettingsSheetMode(mode);
    this.showSettingsPanel = true;
  }

  private reopenSettingsSheet(mode: number): void {
    this.pendingSettingsSheetMode = mode;
    this.lastSettingsSheetDismissAt = Date.now();
    this.showSettingsPanel = false;
    this.scheduleSettingsSheetOpen(mode, this.settingsSheetDismissGuardMs);
  }

  private scheduleSettingsSheetOpen(mode: number, delayMs: number): void {
    this.pendingSettingsSheetMode = mode;
    this.settingsSheetOpenTimer = setTimeout((): void => {
      const pendingMode: number = this.pendingSettingsSheetMode;
      this.settingsSheetOpenTimer = -1;
      this.pendingSettingsSheetMode = SETTINGS_SHEET_NONE;
      if (pendingMode === SETTINGS_SHEET_ONBOARDING &&
          (!this.rootModalIdle() || hasPendingWallpaperShare())) {
        this.resumeRootModals();
        return;
      }
      if (pendingMode !== SETTINGS_SHEET_NONE) {
        this.applySettingsSheetMode(pendingMode);
        this.showSettingsPanel = true;
      }
    }, delayMs);
  }

  private applySettingsSheetMode(mode: number): void {
    this.settingsSheetMode = mode;
    this.settingsValidationError = '';
    if (mode === SETTINGS_SHEET_API) {
      this.apiBaseUrlDraft = AppStorage.get<string>('apiBaseUrl') ?? 'http://10.0.2.2:8000';
    } else if (mode === SETTINGS_SHEET_STEAM_SOURCE) {
      this.steamCommunityBaseUrlDraft =
        AppStorage.get<string>('steamCommunityBaseUrl') ?? 'https://steamcommunity.com';
    }
  }

  private async openFeedbackEmail(): Promise<void> {
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const subject: string = encodeURIComponent(this.tr('Waleno 用户反馈'));
    const body: string = encodeURIComponent(this.tr(`版本：${APP_RELEASE_VERSION}\n请描述遇到的问题或建议：`));
    const uri: string = `mailto:lijiong1219@petalmail.com?subject=${subject}&body=${body}`;
    const attempts: Want[] = [
      { action: 'ohos.want.action.sendToData', uri: uri },
      { action: 'ohos.want.action.viewData', uri: uri, entities: ['entity.system.browsable'] },
    ];
    for (let i = 0; i < attempts.length; i++) {
      try {
        await context.startAbility(attempts[i]);
        return;
      } catch (_error) {
        // 某些系统版本只注册 viewData，继续尝试下一种邮件启动方式。
      }
    }
    promptAction.showToast({ message: this.tr('未找到可用的邮件应用'), duration: 2200 });
  }

  /**
   * 切换界面语言并保存；英文只覆盖已翻译的界面。
   * 滑块先做动画，语言写入延后到滑块基本到位，避免整页重绘打断滑动。
   */
  private setAppLanguage(language: string): void {
    const next: string = language === APP_LANGUAGE_EN ? APP_LANGUAGE_EN : 'zh';
    const index: number = next === APP_LANGUAGE_EN ? 1 : 0;
    if (this.languageApplyTimer !== -1) {
      clearTimeout(this.languageApplyTimer);
      this.languageApplyTimer = -1;
    }
    this.languageSegmentIndex = index;
    if (this.appLanguage === next) {
      return;
    }
    this.languageApplyTimer = setTimeout((): void => {
      this.languageApplyTimer = -1;
      if (!this.isActive) {
        return;
      }
      AppStorage.setOrCreate('appLanguage', next);
      this.persistPref('appLanguage', next);
    }, LANGUAGE_SLIDE_DELAY_MS);
  }

  private closeSettingsSheet(): void {
    if (!this.showSettingsPanel && this.settingsSheetOpenTimer !== -1) {
      this.clearSettingsSheetOpenTimer();
      this.pendingSettingsSheetMode = SETTINGS_SHEET_NONE;
    }
    this.lastSettingsSheetDismissAt = Date.now();
    this.showSettingsPanel = false;
  }

  private handleSettingsSheetDisappear(): void {
    this.onboardingOnScreen = false;
    this.lastSettingsSheetDismissAt = Date.now();
    this.steamLogoutConfirming = false;
    if (this.showSettingsPanel || this.pendingSettingsSheetMode !== SETTINGS_SHEET_NONE ||
      this.settingsSheetOpenTimer !== -1) {
      return;
    }
    this.settingsSheetMode = SETTINGS_SHEET_NONE;
    this.resumeRootModals();
  }

  private clearSettingsSheetOpenTimer(): void {
    if (this.settingsSheetOpenTimer !== -1) {
      clearTimeout(this.settingsSheetOpenTimer);
      this.settingsSheetOpenTimer = -1;
    }
  }

  private clearInitialTabTimer(): void {
    if (this.initialTabTimer !== -1) {
      clearTimeout(this.initialTabTimer);
      this.initialTabTimer = -1;
    }
  }

  private clearSettingsSectionScrollTimer(): void {
    if (this.settingsSectionScrollTimer !== -1) {
      clearTimeout(this.settingsSectionScrollTimer);
      this.settingsSectionScrollTimer = -1;
    }
    if (this.settingsSectionSettleTimer !== -1) {
      clearTimeout(this.settingsSectionSettleTimer);
      this.settingsSectionSettleTimer = -1;
    }
  }

  /**
   * 点击标题卡（参照 RemoteDesktop 的 onSettingsSectionHeaderClick）：同一时间只展开一个分区。
   * 打开位于已展开分区下方的分区时，上方分区若随动画收起会把整页往上拉；改为立即收起，
   * 并把被点的标题卡留在原位，随后与内容展开同步滚到标题栏下方。
   */
  private toggleSettingsSection(section: string): void {
    this.settingsScrollGeneration++;
    const opening: boolean = !this.settingsSectionExpanded(section);
    const previous: string = this.expandedSettingsSection;
    const headerIndex: number = this.settingsSectionListIndex(section);
    const previousIndex: number = previous.length > 0 ? this.settingsSectionListIndex(previous) : -1;
    const anchorY: number = opening && headerIndex >= 0 && previousIndex >= 0 && previousIndex < headerIndex
      ? this.settingsListItemTop(headerIndex) : Number.NaN;
    this.updateSettingsTailRoom(opening ? section : '');
    if (Number.isNaN(anchorY)) {
      this.settingsInstantCollapseSection = '';
      animateTo({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn }, (): void => {
        this.expandedSettingsSection = opening ? section : '';
      });
    } else {
      this.settingsInstantCollapseSection = previous;
      this.expandedSettingsSection = section;
      try {
        this.settingsListScroller.scrollToIndex(headerIndex, false, ScrollAlign.START,
          { extraOffset: LengthMetrics.vp(-anchorY) });
      } catch (_error) {
        // 列表尚未完成布局；分区照常展开。
      }
    }
    if (opening) {
      // 先随展开同步滚动；动画结束后再校正一次（列表末尾可能暂时挡住标题卡），已到位时不会再移动。
      // 等底部空间与新高度完成一次布局（约两帧）再开始滚动。
      this.scrollSettingsSectionIntoView(section, Number.isNaN(anchorY) ? 32 : 48, false);
      this.scrollSettingsSectionIntoView(section, SETTINGS_ACCORDION_ANIMATION_MS + 40, true);
    }
  }

  /**
   * 「帮助与关于」分组的分区展开、且下方「动态壁纸」被搜索隐藏时补出底部空间，
   * 保证标题卡能滚到标题栏下方；下方仍有内容时高度足够，不需要。
   */
  private updateSettingsTailRoom(openSection: string): void {
    const tail: string[] = SETTINGS_GROUPS[SETTINGS_TAIL_GROUP].sections;
    const below: boolean = SETTINGS_GROUPS.slice(SETTINGS_TAIL_GROUP + 1)
      .some((group: SettingsGroupLayout): boolean =>
        group.sections.some((section: string): boolean => this.settingsSectionMatches(section)));
    const room: number = openSection.length > 0 && tail.indexOf(openSection) >= 0 && !below
      ? this.settingsSectionTargetHeight(openSection) : 0;
    // 增长时立即生效（滚动目标马上可达），收回时随手风琴动画平滑缩短。
    this.settingsTailRoomGrowing = room >= this.settingsTailRoom;
    this.settingsTailRoom = room;
  }

  /** 列表项当前相对列表顶部的位置（vp）；不可见或尚未布局时返回 NaN。 */
  private settingsListItemTop(index: number): number {
    try {
      const rect: RectResult = this.settingsListScroller.getItemRect(index);
      return rect.height > 0 ? rect.y : Number.NaN;
    } catch (_error) {
      return Number.NaN;
    }
  }

  /** 把展开分区的标题卡滚到标题栏下方（参照 RemoteDesktop 的 scrollSettingsSectionIntoView）。 */
  private scrollSettingsSectionIntoView(section: string, delayMs: number, settle: boolean): void {
    const generation: number = this.settingsScrollGeneration;
    const timer: number = setTimeout((): void => {
      if (settle) {
        this.settingsSectionSettleTimer = -1;
      } else {
        this.settingsSectionScrollTimer = -1;
      }
      if (generation !== this.settingsScrollGeneration || !this.isActive || this.appInBackground ||
        !this.settingsSectionExpanded(section)) {
        return;
      }
      const index: number = this.settingsSectionListIndex(section);
      if (index < 0) {
        return;
      }
      try {
        this.settingsListScroller.scrollToIndex(index, true, ScrollAlign.START,
          { extraOffset: LengthMetrics.vp(-(this.topRectHeight + SETTINGS_HEADER_INSET + SETTINGS_SEARCH_BAR_HEIGHT + 8)) });
      } catch (_error) {
        // 分区正在重新布局时控制器可能尚未绑定；用户仍可手动滚动列表。
      }
    }, delayMs);
    if (settle) {
      if (this.settingsSectionSettleTimer !== -1) {
        clearTimeout(this.settingsSectionSettleTimer);
      }
      this.settingsSectionSettleTimer = timer;
    } else {
      if (this.settingsSectionScrollTimer !== -1) {
        clearTimeout(this.settingsSectionScrollTimer);
      }
      this.settingsSectionScrollTimer = timer;
    }
  }

  /**
   * 搜索词变化：当前展开的分区不再匹配时，改为展开第一个匹配的可折叠分区，
   * 用户输入「深色」「节点」后直接看到对应选项，不必再点标题卡。清空搜索时保持当前展开状态。
   */
  private onSettingsSearchQueryChange(): void {
    if (this.settingsSearchQuery.trim().length === 0) {
      return;
    }
    if (this.expandedSettingsSection.length > 0 && this.settingsSectionMatches(this.expandedSettingsSection)) {
      return;
    }
    const sections: string[] = this.bp() === 'sm' ? SETTINGS_BODY_SECTIONS : SETTINGS_WIDE_SECTIONS;
    const first: string = sections.find((section: string): boolean => this.settingsSectionMatches(section)) ?? '';
    this.settingsScrollGeneration++;
    this.settingsInstantCollapseSection = '';
    this.updateSettingsTailRoom(first);
    animateTo({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn }, (): void => {
      this.expandedSettingsSection = first;
    });
  }

  /** 分组里至少有一个分区匹配搜索时才显示分组标题。 */
  private settingsGroupVisible(group: number): boolean {
    return SETTINGS_GROUPS[group].sections.some((section: string): boolean => this.settingsSectionMatches(section));
  }

  /**
   * 分区标题卡在列表中的索引：0 标题栏与搜索栏占位、1 账号（搜索时隐藏）；
   * 之后每个可见分组为 1 个标题，每个可折叠分区为标题卡 + 内容 2 项，反馈入口 1 项。
   */
  private settingsSectionListIndex(section: string): number {
    let index: number = this.settingsSearchQuery.trim().length === 0 ? 2 : 1;
    for (let g: number = 0; g < SETTINGS_GROUPS.length; g++) {
      if (!this.settingsGroupVisible(g)) {
        continue;
      }
      index += 1;
      const sections: string[] = SETTINGS_GROUPS[g].sections;
      for (let s: number = 0; s < sections.length; s++) {
        const current: string = sections[s];
        if (!this.settingsSectionMatches(current)) {
          continue;
        }
        if (current === section) {
          return index;
        }
        index += current === SETTINGS_SECTION_FEEDBACK ||
          current === SETTINGS_SECTION_MOTION ? 1 : 2;
      }
    }
    return -1;
  }

  private settingsSectionExpanded(section: string): boolean {
    return this.expandedSettingsSection === section;
  }

  /** 上方分区被“立即收起”时不播动画，其余收起/展开使用统一的手风琴节奏。 */
  private settingsBodyAnimation(section: string): AnimateParam {
    return {
      duration: this.settingsInstantCollapseSection === section ? 0 : SETTINGS_ACCORDION_ANIMATION_MS,
      curve: Curve.FastOutSlowIn,
    };
  }

  /** 尚未测得实际高度时的展开上限（vp），只在首次展开的第一帧使用。 */
  private settingsSectionExpandedMaxHeight(section: string): number {
    if (section === SETTINGS_SECTION_PERSONALIZATION) {
      return 400;
    }
    if (section === SETTINGS_SECTION_SOURCE) {
      return 252;
    }
    if (section === SETTINGS_SECTION_PROXY) {
      return 460;
    }
    if (section === SETTINGS_SECTION_STORAGE) {
      return 440;
    }
    if (section === SETTINGS_SECTION_TUTORIAL) {
      return 330;
    }
    if (section === SETTINGS_SECTION_ABOUT) {
      return this.devOptionsEnabled ? 322 : 262;
    }
    return 0;
  }

  /** 内容区目标高度：收起为 0，展开为实测高度（未测得时用上限）。 */
  private settingsSectionBodyHeight(section: string): number {
    return this.settingsSectionExpanded(section) ? this.settingsSectionTargetHeight(section) : 0;
  }

  /** 分区展开后的目标高度：实测值优先，未测得时用上限。 */
  private settingsSectionTargetHeight(section: string): number {
    const slot: number = SETTINGS_BODY_SECTIONS.indexOf(section);
    const measured: number = slot >= 0 ? this.settingsBodyHeights[slot] : 0;
    return measured > 0 ? measured : this.settingsSectionExpandedMaxHeight(section);
  }

  /** 内容放在不可滚动的 Scroll 里，测得的是不受外层高度限制的自然高度。 */
  private recordSettingsBodyHeight(section: string, height: number): void {
    const slot: number = SETTINGS_BODY_SECTIONS.indexOf(section);
    if (slot < 0 || !Number.isFinite(height) || height <= 0) {
      return;
    }
    const next: number = Math.ceil(height);
    if (Math.abs(this.settingsBodyHeights[slot] - next) >= 1) {
      this.settingsBodyHeights[slot] = next;
    }
  }

  /** 标题卡的摘要：读取当前偏好与状态，收起时也能看到关键设置。 */
  /** 分区两行摘要；英文与中文的词序不同，分别组织。 */
  private settingsSectionSubtitle(section: string): string {
    const english: boolean = this.appLanguage === APP_LANGUAGE_EN;
    if (section === SETTINGS_SECTION_PERSONALIZATION) {
      const mode: string = this.followSystem ? this.tr('跟随系统') : (this.theme === 'dark' ? this.tr('深色') : this.tr('浅色'));
      const ambientOn: boolean = this.ambientLightEffectEnabled;
      const coverCard: boolean = this.cardImageStyle === CARD_IMAGE_STYLE_COVER;
      if (english) {
        return `${mode} · ${ambientOn ? 'Ambient light on' : 'Ambient light off'} · ${coverCard ? 'Card fill' : 'Card fit'}`;
      }
      return `${mode} · 环境光${ambientOn ? '开' : '关'} · 卡片${coverCard ? '铺满' : '完整'}`;
    }
    if (section === SETTINGS_SECTION_SOURCE) {
      const host: string = this.configuredWorkshopSource
        .replace(/^https?:\/\//, '');
      return `${this.tr(this.contentEveryoneOnly ? '仅大众级' : '含高分级')} · ${host}`;
    }
    if (section === SETTINGS_SECTION_PROXY) {
      return this.proxyEnabled ? `${this.tr('已开启')} · ${this.proxyNodeName}` : this.proxyRuntimeDetailText();
    }
    if (section === SETTINGS_SECTION_STORAGE) {
      return `${this.tr('本地')} ${this.formatStorageBytes(this.localWallpaperBytes)} · ${this.tr('原始包')} ${this.formatStorageBytes(this.workshopPackageBytes)}`;
    }
    if (section === SETTINGS_SECTION_TUTORIAL) {
      return this.tr('快速认识、网络加速教程、操作引导与更新日志');
    }
    if (section === SETTINGS_SECTION_FEEDBACK) {
      return this.tr('邮箱反馈或加入 QQ 群');
    }
    if (section === SETTINGS_SECTION_ABOUT) {
      return `${this.tr('版本')} ${APP_RELEASE_VERSION} · ${this.tr('评分')} · ${this.tr('壁纸系统能力')}`;
    }
    if (section === SETTINGS_SECTION_MOTION) { return this.tr(motionCapabilityHeadline(this.motionCapability.access)); }
    return '';
  }

  /** 关于分组里的开发者选项提示。 */
  private devTapHint(remaining: number): string {
    return this.appLanguage === APP_LANGUAGE_EN
      ? `Tap ${remaining} more times to turn on developer options`
      : `再点 ${remaining} 次开启开发者选项`;
  }

  /** 存储分组底部的说明：上限与空间不足时的清理方式。 */
  private storageLimitNote(): string {
    const local: string = this.formatStorageBytes(this.localWallpaperLimitBytes);
    const original: string = this.formatStorageBytes(WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES);
    if (this.appLanguage === APP_LANGUAGE_EN) {
      return `Local cache limit ${local} (imports use device storage) · Original limit ${original}. Each cache clears its oldest items when space runs low.`;
    }
    return `本地库缓存上限 ${local}（用户导入按设备空间保存），原始包上限 ${original}；空间不足时分别清理旧缓存。`;
  }

  /** 只有网络加速的摘要会随连接状态变色，其余分组保持次要文字色。 */
  private settingsSectionSubtitleColor(section: string): string {
    if (section === SETTINGS_SECTION_PROXY && this.proxyEnabled) {
      return this.accentColor;
    }
    return this.pal().text2;
  }

  /** 每个分组的搜索关键词（标题与摘要之外的常用词）。 */
  private settingsSectionKeywords(section: string): string {
    if (section === SETTINGS_SECTION_PERSONALIZATION) {
      return '个性化 外观 主题 深色 浅色 跟随系统 卡片 环境光 背景 Steam 沉浸 颜色 动效 动画 预览 motion animation preview personalization appearance theme dark light follow system card ambient background steam immersive color language';
    }
    if (section === SETTINGS_SECTION_SOURCE) {
      return '内容 来源 Workshop 访问源 后端地址 自托管 大众级 分级 镜像 过滤 content source workshop mirror backend server everyone mature filter';
    }
    if (section === SETTINGS_SECTION_PROXY) {
      return '网络加速 加速 节点 订阅 测速 DNS 代理 network acceleration proxy node subscription speed test dns';
    }
    if (section === SETTINGS_SECTION_STORAGE) {
      return '存储 本地库 原始包 缓存 占用 扩容 删除 storage local library original package cache usage expand delete';
    }
    if (section === SETTINGS_SECTION_TUTORIAL) {
      return '教程 快速认识 网络加速教程 操作引导 更新日志 版本 新功能 搜索 tutorials quick start acceleration guide step-by-step changelog version new features search';
    }
    if (section === SETTINGS_SECTION_FEEDBACK) {
      return '反馈 邮箱 邮件 QQ 群 群聊 二维码 联系 建议 问题 feedback email mail qq group qr code contact suggestion issue';
    }
    if (section === SETTINGS_SECTION_ABOUT) {
      return '关于 版本 评分 应用市场 好评 评价 壁纸系统能力 后端地址 探测 about version rate rating review app store appgallery wallpaper capabilities backend address check';
    }
    if (section === SETTINGS_SECTION_MOTION) {
      return '动态壁纸 能力 检测 重新检测 实测 强制 兼容 帧率 实况 motion wallpaper capability detect test force compatibility frame rate';
    }
    return '';
  }

  /** 搜索为空时全部显示；否则只显示关键词或标题包含查询词的分组。 */
  private settingsSectionMatches(section: string): boolean {
    const query: string = this.settingsSearchQuery.trim().toLowerCase();
    if (query.length === 0) {
      return true;
    }
    return this.settingsSectionKeywords(section).toLowerCase().indexOf(query) >= 0;
  }

  /** 当前版本的更新条目（来自 ReleaseNotesRegistry）。 */
  private currentReleaseItems(): ReleaseNotePage[] {
    const note: ReleaseNote | undefined = releaseNoteFor(APP_RELEASE_VERSION);
    return note !== undefined ? note.items : [];
  }

  private currentReleaseHeadline(): string {
    const note: ReleaseNote | undefined = releaseNoteFor(APP_RELEASE_VERSION);
    return note !== undefined ? note.headline : '';
  }

  // ==================== 教程 ====================
  /** 教程分组：四个入口各自打开自己的内容（更新日志、快速认识、网络加速教程、操作引导中心）。 */
  @Builder tutorialSettingsContent(): void {
    Column() {
      this.settingsActionRow($r('sys.symbol.arrow_clockwise'), '本版本更新日志',
        `${APP_RELEASE_VERSION} · 查看全部 ${this.currentReleaseItems().length} 项更新`,
        (): void => this.openSettingsSheet(SETTINGS_SHEET_CHANGELOG),
        `${APP_RELEASE_VERSION} · View all ${this.currentReleaseItems().length} updates`)
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.play_circle_fill'), '快速认识应用',
        `用 ${appIntroUsagePages().length} 页了解发现、本地库、设置壁纸与个性化`,
        (): void => this.openSettingsSheet(SETTINGS_SHEET_INTRO),
        `${appIntroUsagePages().length} pages: discover, local library, wallpaper setup and personalization`)
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.bolt_fill'), '网络加速教程',
        `用 ${appIntroProxyPages().length} 页了解订阅、测速、开启加速与排查`,
        (): void => this.openSettingsSheet(SETTINGS_SHEET_PROXY_TUTORIAL),
        `${appIntroProxyPages().length} pages: subscriptions, speed tests, turning on acceleration and troubleshooting`)
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.checkmark_circle_fill'), '一步步配置网络加速',
        '检查连接、添加订阅、选节点，直到看见预览图',
        (): void => { this.guideFlow = 'network'; this.showSetupGuide = true; },
        'Check access, add a subscription and choose a node until previews load')
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.cloud_fill'), '部署自己的后端',
        isBackendConfigured(this.configuredBackend) ? '已连接，可重新配置' : '让 AI 帮你部署，用来下载壁纸原件',
        (): void => { this.guideFlow = 'backend'; this.showSetupGuide = true; },
        isBackendConfigured(this.configuredBackend) ? 'Connected. Tap to set up again' : 'Let AI deploy it for you, to download original wallpapers')
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.doc_plaintext'), '操作引导中心',
        '按功能查看入口和步骤，支持搜索与分类',
        (): void => this.openGuideCenter(GUIDE_CATEGORY_ALL),
        'Find entry points and steps by feature. Search and filter by category.')
    }
    .width('100%')
  }

  /** 外观模式分段：浅色 / 深色 / 跟随系统。 */
  private themeModeSelected(mode: string): boolean {
    if (mode === THEME_MODE_SYSTEM) {
      return this.followSystem;
    }
    return !this.followSystem && (mode === THEME_MODE_DARK) === (this.theme === 'dark');
  }

  private themeModeIndex(): number {
    if (this.followSystem) {
      return 2;
    }
    return this.theme === 'dark' ? 1 : 0;
  }

  private selectThemeMode(mode: string): void {
    const target: number = mode === THEME_MODE_SYSTEM ? 2 : (mode === THEME_MODE_DARK ? 1 : 0);
    if (this.themeApplyTimer !== -1) {
      clearTimeout(this.themeApplyTimer);
      this.themeApplyTimer = -1;
    }
    this.themeSegmentIndex = target;
    if (this.themeModeSelected(mode)) {
      return;
    }
    // 主题切换会重绘整页，等滑块基本到位后再应用。
    this.themeApplyTimer = setTimeout((): void => {
      this.themeApplyTimer = -1;
      if (!this.isActive) {
        return;
      }
      if (mode === THEME_MODE_SYSTEM) {
        this.applyFollowSystem();
      } else {
        this.applyManualTheme(mode === THEME_MODE_DARK);
      }
      this.themeSegmentIndex = this.themeModeIndex();
    }, 220);
  }

  private clearSteamLoginOpenTimer(): void {
    if (this.steamLoginOpenTimer !== -1) {
      clearTimeout(this.steamLoginOpenTimer);
      this.steamLoginOpenTimer = -1;
    }
  }

  private clearPendingSteamRouteTimer(): void {
    if (this.pendingSteamRouteTimer !== -1) {
      clearTimeout(this.pendingSteamRouteTimer);
      this.pendingSteamRouteTimer = -1;
    }
  }

  private openProxySubscriptionAddSheet(): void {
    this.openSettingsSheet(SETTINGS_SHEET_PROXY_SUB_ADD);
  }

  private openProxySubscriptionManageSheet(): void {
    this.openSettingsSheet(SETTINGS_SHEET_PROXY_SUB_MANAGE);
  }

  private openSteamAccountEntry(): void {
    this.clearPendingSteamRouteTimer();
    this.pendingSteamLibraryRoute = '';
    if (this.steamStateError.length > 0) {
      this.refreshSteamAccountState();
      this.openSettingsSheet(SETTINGS_SHEET_STEAM_ACCOUNT);
      return;
    }
    if (this.steamLoginStatus === '已登录') {
      // 打开账户弹窗时补读可变的公开资料；服务层按时间窗口节流，
      // 网络失败仍保留本地已验证身份和旧资料。
      this.refreshSteamAccountState();
      this.openSettingsSheet(SETTINGS_SHEET_STEAM_ACCOUNT);
      return;
    }
    this.openSteamLoginSheetFromSettings();
  }

  private openSteamLoginSheetFromSettings(): void {
    this.closeSettingsSheet();
    this.clearSteamLoginOpenTimer();
    this.steamLoginOpenTimer = setTimeout((): void => {
      this.steamLoginOpenTimer = -1;
      this.showSteamLoginSheet = true;
    }, 360);
  }

  /** 手动刷新 Steam 公开资料；失败时保留本地已验签账号和旧资料。 */
  private async refreshSteamProfileManually(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.steamLoginStatus !== '已登录' || this.steamProfileRefreshing) {
      return;
    }
    const checkedSteamId: string = this.steamId;
    this.steamProfileRefreshing = true;
    try {
      const refreshed: SteamUserInfo | null = await refreshLoginProfile(true);
      if (!this.isActive || refreshed === null || refreshed.steamId !== checkedSteamId ||
        this.steamLoginStatus !== '已登录' || this.steamId !== checkedSteamId) {
        return;
      }
      this.steamDisplayName = refreshed.displayName.length > 0 ? refreshed.displayName : 'Steam 用户';
      this.steamAvatarUrl = refreshed.avatarUrl;
      this.steamProfileLevel = refreshed.profileLevel;
      this.steamBadgeCount = refreshed.badgeCount;
      this.steamBadges = refreshed.badges;
      this.steamAvatarFrameUrl = refreshed.avatarFrameUrl;
      this.steamExtras = refreshed.extras ?? this.steamExtras;
      this.resetSteamAssetFailures();
    } catch (_error) {
      // 公开资料失败不影响已验签登录状态，也不清空旧资料。
    } finally {
      if (this.isActive) {
        this.steamProfileRefreshing = false;
      }
    }
  }

  /** 只修改当前模式的光晕，另一模式保留自己的选择。 */
  private setHalo(hex: string): void {
    const isDark: boolean = this.theme === 'dark';
    if (isDark) {
      this.haloDark = hex;
    } else {
      this.haloLight = hex;
    }
    AppStorage.setOrCreate('haloColor', hex);
    this.persistPref(haloPrefKey(isDark), hex);
  }

  private syncHaloForTheme(): void {
    const isDark: boolean = (AppStorage.get<string>('currentTheme') ?? this.theme) === 'dark';
    AppStorage.setOrCreate('haloColor', isDark ? this.haloDark : this.haloLight);
  }

  private setInterfaceBackground(hex: string): void {
    AppStorage.setOrCreate('wallpaperColor', hex);
    this.persistPref('wallpaperColor', hex);
  }

  private saveAmbientLightEffectEnabled(on: boolean): void {
    this.ambientLightEffectEnabled = on;
    AppStorage.setOrCreate('ambientLightEffectEnabled', on);
    this.persistPref('ambientLightEffectEnabled', on);
  }

  private saveSteamImmersiveBackground(on: boolean): void {
    this.steamImmersiveBackground = on;
    AppStorage.setOrCreate('steamImmersiveBackground', on);
    this.persistPref('steamImmersiveBackground', on);
  }

  private onThemeChange(): void {
    this.haloPresets = this.theme === 'light' ? this.haloPresetsLight : this.haloPresetsDark;
    this.syncHaloForTheme();
    if (this.themeApplyTimer === -1) {
      this.themeSegmentIndex = this.themeModeIndex();
    }
  }

  private saveApiBaseUrl(): void {
    const url: string = this.apiBaseUrlDraft.trim();
    const validationError: string = this.validateHttpUrl(url, '后端地址');
    if (validationError.length > 0) {
      this.settingsValidationError = validationError;
      return;
    }
    this.settingsValidationError = '';
    this.configuredBackend = url;
    this.persistPref('apiBaseUrl', url);
    this.closeSettingsSheet();
  }

  private handleVersionTap(): void {
    if (this.devOptionsEnabled) {
      return;
    }
    const nextCount: number = this.versionTapCount + 1;
    this.versionTapCount = nextCount;
    if (nextCount >= DEV_OPTIONS_TAP_COUNT) {
      this.devOptionsEnabled = true;
      this.persistPref('developerOptionsEnabled', true);
    }
  }

  private async saveSteamCommunityBaseUrl(): Promise<void> {
    const url: string = this.steamCommunityBaseUrlDraft.trim();
    const validationError: string = this.validateHttpUrl(url, 'Workshop 访问源');
    if (validationError.length > 0) {
      this.settingsValidationError = validationError;
      return;
    }
    this.settingsValidationError = '';
    this.configuredWorkshopSource = url;
    this.persistPref('steamCommunityBaseUrl', url);
    this.closeSettingsSheet();
    const runtimeSnapshot: ProxyRuntimeSnapshot = proxyRuntimeService.getSnapshot();
    if (this.proxyEnabled || runtimeSnapshot.status === ProxyRuntimeStatus.Running) {
      await this.refreshProxyAfterSteamSourceChange();
    }
  }

  /**
   * 校验可由用户配置的 HTTP(S) 基地址。
   * 这里不接受凭证、空白或没有主机名的值，避免后续请求在服务层静默失败。
   */
  private validateHttpUrl(value: string, label: string): string {
    if (value.length === 0) {
      return `${label}不能为空`;
    }
    if (/\s/.test(value)) {
      return `${label}不能包含空格`;
    }
    if (/[?#]/.test(value)) {
      return `${label}只接受根地址或路径，请移除查询参数和片段`;
    }
    const schemeSeparator: number = value.indexOf('://');
    if (schemeSeparator <= 0) {
      return `${label}必须以 http:// 或 https:// 开头`;
    }
    const scheme: string = value.substring(0, schemeSeparator).toLowerCase();
    if (scheme !== 'http' && scheme !== 'https') {
      return `${label}只支持 http:// 或 https://`;
    }
    const authorityStart: number = schemeSeparator + 3;
    const pathStart: number = value.indexOf('/', authorityStart);
    const authority: string = value.substring(authorityStart, pathStart < 0 ? value.length : pathStart);
    if (authority.length === 0 || authority.indexOf('@') >= 0) {
      return `${label}必须包含有效主机名，且不能包含账号信息`;
    }
    if (authority[0] === '[') {
      const closingBracket: number = authority.indexOf(']');
      if (closingBracket <= 1 || (closingBracket + 1 < authority.length && authority[closingBracket + 1] !== ':')) {
        return `${label}的主机名格式无效`;
      }
    } else if (!/^[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(authority)) {
      return `${label}的主机名格式无效`;
    }
    return '';
  }

  @Builder
  private setupGuide() {
    SetupJourney({ flow: this.guideFlow, onClose: (_done: boolean): void => { this.showSetupGuide = false; } })
  }

  build() {
    Stack() {
      Column().width(0).height(0)
        .bindSheet($$this.showSetupGuide, this.setupGuide(), {
          height: journeySheetHeight(this.bp(), this.settingsViewportHeight), width: journeySheetWidth(this.bp(), this.settingsViewportWidth),
          preferType: this.bp() === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
          dragBar: this.bp() === 'sm', showClose: false, backgroundColor: this.pal().bg,
        })
      Column()
        .width('100%')
        .height('100%')
        .hitTestBehavior(this.showSettingsPanel ? HitTestMode.Default : HitTestMode.None)
        .bindSheet($$this.showSettingsPanel, this.settingsSheet(), {
          height: this.settingsSheetMode === SETTINGS_SHEET_FEEDBACK
            ? SheetSize.MEDIUM
            : this.settingsSheetIsTutorialWide()
            ? settingsTutorialSheetHeight(this.settingsViewportHeight)
            : (this.settingsSheetIsTall() ? SheetSize.LARGE : SheetSize.FIT_CONTENT),
          preferType: this.bp() === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
          width: this.settingsSheetIsTutorialWide()
            ? settingsTutorialSheetWidth(this.bp(), this.settingsViewportWidth)
            : settingsSheetWidth(this.bp(), this.settingsViewportWidth),
          dragBar: false,
          // Steam 账号面板自己绘制整张沉浸底图，容器不再铺纯色底，避免白色截断块。
          backgroundColor: this.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT ? Color.Transparent : this.pal().bg,
          blurStyle: this.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT ? BlurStyle.NONE : BlurStyle.Regular,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.35)',
          onAppear: (): void => {
            this.onboardingOnScreen = this.settingsSheetMode === SETTINGS_SHEET_ONBOARDING;
            this.recordVisibleOnboardingStep();
          },
          onDisappear: (): void => { this.handleSettingsSheetDisappear(); },
        })

      Column()
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showSteamLoginSheet, this.steamLoginPanel(), {
          height: SheetSize.LARGE,
          preferType: wpSheetType(),
          width: wpSheetWidth(),
          dragBar: false,
          backgroundColor: Color.Transparent,
          blurStyle: BlurStyle.NONE,
          showClose: false,
          maskColor: 'rgba(0,0,0,0.45)',
          onDisappear: (): void => {
            this.showSteamLoginSheet = false;
            this.refreshSteamAccountState();
            this.resumeRootModals();
          },
        })

      Column() {
        HdsTabs({ controller: this.tabsCtrl }) {
          TabContent() { Column() { SearchPage() }.width('100%').height('100%').overlay(mistVeilLayer({ amount: this.tabMist.amount }))
              .attributeModifier(this.tabMist)
              .onTouch((event: TouchEvent): void => { if (event.type === TouchType.Down) { this.contentPressed = true; } }) }.tabBar(this.tabSearchIcon)
          TabContent() {
            Column() { MyWallpapersPage({ tabVisible: this.curTab === TAB_DOWNLOADS && this.mainPageVisible }) }
              .width('100%').height('100%').overlay(mistVeilLayer({ amount: this.tabMist.amount }))
              .attributeModifier(this.tabMist)
              .onTouch((event: TouchEvent): void => { if (event.type === TouchType.Down) { this.contentPressed = true; } })
          }.tabBar(this.tabDownloadsIcon)
          TabContent() { Column() { this.settingsTab() }.width('100%').height('100%').overlay(mistVeilLayer({ amount: this.tabMist.amount }))
              .attributeModifier(this.tabMist)
              .onTouch((event: TouchEvent): void => { if (event.type === TouchType.Down) { this.contentPressed = true; } }) }.tabBar(this.tabSettingsIcon)
        }
        .barOverlap(true)
        .barPosition(BarPosition.End).vertical(false).barHeight(64)
        .barFloatingStyle({
          barWidth: { smallWidth: 344, mediumWidth: 400, largeWidth: 460 },
          barBottomMargin: this.bp() === 'lg' ? 24 : (this.bp() === 'md' ? 20 : 24),
          barSideMargin: 8,
          gradientMask: { maskColor: this.haloMaskColor(), maskHeight: 92 },
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.IMMERSIVE,
            materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
          },
          adaptToHandedness: true,
        })
        .divider({ mode: DividerMode.NONE })
        // 点按标签时先散成雾再切换，内容本身不滑动；手指横滑仍用跟手的平移。
        .animationDuration(this.tabMistBusy ? 0 : 300)
        .onTouch((event: TouchEvent): void => {
          // 子节点先收到：内容区记下按下后，这里据此判断手指落在内容还是标签栏。
          if (event.type === TouchType.Down) { this.swipeOrigin = this.contentPressed; this.contentPressed = false; }
        })
        .onContentWillChange((from: number, to: number): boolean => this.admitTabChange(from, to))
        .onChange((i: number) => {
          this.curTab = i;
          // 用户或程序已切换到某个 Tab，之前未完成的启动切换作废。
          this.pendingStartTab = -1;
          this.persistPref(LAST_MAIN_TAB_KEY, String(i));
          // 设置页承接 Steam 账号入口。切回设置时重新读取偏好，保证刚完成
          // 登录或退出后账户卡立即同步。
          if (i === TAB_SETTINGS) {
            this.refreshSteamAccountState();
          }
        })
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.pal().bg)
      }
      .width('100%')
      .height('100%')

      Column().width('100%').height('100%').hitTestBehavior(HitTestMode.None)
        .bindSheet($$this.showReceiveSheet, this.wallpaperReceivePanel(), {
          height: SheetSize.FIT_CONTENT,
          preferType: this.bp() === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
          width: this.bp() === 'sm' ? undefined : 520,
          dragBar: false, showClose: false, blurStyle: BlurStyle.NONE,
          backgroundColor: this.pal().floatBg,
          maskColor: this.theme === 'dark' ? 'rgba(0,0,0,0.60)' : 'rgba(0,0,0,0.30)',
          onWillDismiss: (action: DismissSheetAction): void => {
            if (!this.receiveBusy) {
              this.receiveDismissing = true;this.closingReceiveRevision = this.receiveSheetRevision;
              this.armReceiveDismissFallback();
              action.dismiss();
            }
          },
          onDisappear: (): void => { this.onReceiveSheetDisappear(); },
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
    .onAreaChange((_before: Area, next: Area): void => {
      this.settingsViewportWidth = Number(next.width);this.settingsViewportHeight = Number(next.height);
    })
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

  // ==================== Tab 图标 (官方 SymbolGlyph) ====================
  @Builder
  private wallpaperReceivePanel(): void {
    WallpaperReceiveSheet({ requestRevision: this.receiveSheetRevision, visible: this.showReceiveSheet && this.mainPageVisible,
      onClose: (): void => { this.closeReceiveSheet(); },
      onBusyChange: (busy: boolean): void => { this.receiveBusy = busy; } })
  }

  private armReceiveDismissFallback(): void {
    if (this.receiveDismissTimer >= 0) { clearTimeout(this.receiveDismissTimer); this.receiveDismissTimer = -1; }
    this.receiveDismissTimer = setTimeout((): void => {
      this.receiveDismissTimer = -1;
      if (this.receiveDismissing) {
        this.onReceiveSheetDisappear();
      }
    }, 400);
  }

  private rootModalIdle(): boolean {
    return this.mainPageVisible && this.canOpenRootModal();
  }

  private canOpenRootModal(): boolean {
    return this.isActive && !this.appInBackground && !this.showReceiveSheet && !this.receiveDismissing &&
      !this.showSettingsPanel && !this.showSteamLoginSheet &&
      this.settingsSheetOpenTimer === -1 && this.steamLoginOpenTimer === -1;
  }

  private resumeRootModals(): void {
    this.recordVisibleOnboardingStep();
    if (hasPendingWallpaperShare()) { this.onWallpaperShareRequest(); }
    else { this.scheduleMotionOnboarding(); }
  }

  private onWallpaperShareRequest(): void {
    if (this.receiveOpenTimer !== -1 || !this.canOpenRootModal() || !hasPendingWallpaperShare()) { return; }
    if (this.onboardingTimer !== -1) { clearTimeout(this.onboardingTimer); this.onboardingTimer = -1; }
    this.scheduleReceiveSheetOpen(340, RECEIVE_ROUTE_RECHECKS);
  }

  private scheduleReceiveSheetOpen(delayMs: number, routeRechecks: number): void {
    this.receiveOpenTimer = setTimeout((): void => {
      this.receiveOpenTimer = -1;
      if (!this.canOpenRootModal() || !hasPendingWallpaperShare()) { return; }
      let rootOnTop: boolean = false;
      try {
        // 外部分享触发的返回可能漏掉 onPageShow；用当前窗口的栈顶确认根页。
        const page = this.getUIContext().getRouter().getState();
        rootOnTop = page.index === 1 && page.name === 'Index';
      } catch (_error) {
        // UI 路由正在切换，保留待接收请求。
      }
      if (!rootOnTop) {
        if (routeRechecks > 0) { this.scheduleReceiveSheetOpen(RECEIVE_ROUTE_RECHECK_DELAY_MS, routeRechecks - 1); }
        return;
      }
      this.mainPageVisible = true;
      this.scheduleStartTab(TAB_DOWNLOADS);
      this.receiveSheetRevision = this.shareRequest;
      this.showReceiveSheet = true;
    }, delayMs);
  }

  private closeReceiveSheet(): void {
    if (this.receiveBusy) { return; }
    this.receiveDismissing = true;this.closingReceiveRevision = this.receiveSheetRevision;this.showReceiveSheet = false;
    if (this.receiveDismissTimer >= 0) { clearTimeout(this.receiveDismissTimer); this.receiveDismissTimer = -1; }
    if (this.receiveDismissTimer === -1) {
      // 兜底定时器：防止未触发 onDisappear 导致 receiveDismissing 永久锁死。
      this.receiveDismissTimer = setTimeout((): void => {
        this.receiveDismissTimer = -1;
        if (this.receiveDismissing) {
          this.onReceiveSheetDisappear();
        }
      }, 400);
    }
  }

  private onReceiveSheetDisappear(): void {
    if (this.receiveDismissTimer >= 0) { clearTimeout(this.receiveDismissTimer); this.receiveDismissTimer = -1; }
    this.showReceiveSheet = false;this.receiveBusy = false;
    if (this.closingReceiveRevision > 0) { discardWallpaperShare(this.closingReceiveRevision); }
    this.receiveDismissing = false;this.closingReceiveRevision = 0;
    this.resumeRootModals();
  }

  @Builder tabSearchIcon(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(24).fontColor([this.curTab === TAB_DISCOVER ? this.pal().accentText : this.pal().text3])
      Text(this.tr('发现'))
        .fontSize(11)
        .fontWeight(this.curTab === TAB_DISCOVER ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.curTab === TAB_DISCOVER ? this.pal().accentText : this.pal().text3)
        .margin({ top: 2 })
    }
      .alignItems(HorizontalAlign.Center)
      .accessibilityGroup(true)
      .accessibilityText(this.tr(this.curTab === TAB_DISCOVER ? this.tr('发现') + this.tr('，当前页') : this.tr('发现')))
  }
  @Builder tabDownloadsIcon(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.arrow_down_to_line'))
        .fontSize(24).fontColor([this.curTab === TAB_DOWNLOADS ? this.pal().accentText : this.pal().text3])
      Text(this.tr('下载'))
        .fontSize(11)
        .fontWeight(this.curTab === TAB_DOWNLOADS ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.curTab === TAB_DOWNLOADS ? this.pal().accentText : this.pal().text3)
        .margin({ top: 2 })
    }
      .alignItems(HorizontalAlign.Center)
      .accessibilityGroup(true)
      .accessibilityText(this.tr(this.curTab === TAB_DOWNLOADS ? this.tr('下载') + this.tr('，当前页') : this.tr('下载')))
  }
  @Builder tabSettingsIcon(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.gearshape_fill'))
        .fontSize(24).fontColor([this.curTab === TAB_SETTINGS ? this.pal().accentText : this.pal().text3])
      Text(this.tr('设置'))
        .fontSize(11)
        .fontWeight(this.curTab === TAB_SETTINGS ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.curTab === TAB_SETTINGS ? this.pal().accentText : this.pal().text3)
        .margin({ top: 2 })
    }
      .alignItems(HorizontalAlign.Center)
      .accessibilityGroup(true)
      .accessibilityText(this.tr(this.curTab === TAB_SETTINGS ? this.tr('设置') + this.tr('，当前页') : this.tr('设置')))
  }

  // ==================== 设置 Tab ====================
  @Builder settingsTab(): void {
    // 与发现页一致：HDS 标题栏固定显示“设置”，搜索胶囊放在标题栏底部一起悬浮；
    // 列表在标题栏下方滚动，由系统沉浸渐变模糊和光感材质处理顶栏，不再自绘纯色头部（会出现截断色带）。
    Column() {
      if (this.bp() !== 'sm') {
        HdsNavigation() {
          this.settingsWideLayout()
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
            title: { mainTitle: '', mainTitleAccessibilityText: this.tr('设置') },
            stackBuilder: this.settingsHeaderTitle,
            bottomBuilder: { builder: settingsWideSearchBar, builderComponent: this.settingsWideSearchContent, height: SETTINGS_SEARCH_BAR_HEIGHT },
          },
          avoidLayoutSafeArea: true,
        })
        .titleMode(HdsNavigationTitleMode.MINI)
        .hideBackButton(true)
        .mode(NavigationMode.Stack)
        .bindToScrollable([this.settingsWideNavScroller, this.settingsWideDetailScroller])
        .systemBarStyle({ statusBarContentColor: this.statusBarContentColor() },
          { statusBarContentColor: this.statusBarContentColor() })
        .width('100%')
        .height('100%')
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
      } else {
        HdsNavigation() {
          this.settingsList()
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
            title: { mainTitle: '', mainTitleAccessibilityText: this.tr('设置') },
            stackBuilder: this.settingsHeaderTitle,
            bottomBuilder: { builder: settingsSearchBar, builderComponent: this.settingsSearchContent, height: SETTINGS_SEARCH_BAR_HEIGHT },
          },
          // 标题栏材质铺进状态栏，标题行自行避让状态栏；顶部不再出现一条纯底色截断。
          avoidLayoutSafeArea: true,
        })
        .titleMode(HdsNavigationTitleMode.MINI)
        .hideBackButton(true)
        .mode(NavigationMode.Stack)
        .bindToScrollable([this.settingsListScroller])
        // 标题栏覆盖状态栏后由 HDS 管理状态栏颜色：始终按深浅色使用可读的文字色。
        .systemBarStyle({ statusBarContentColor: this.statusBarContentColor() },
          { statusBarContentColor: this.statusBarContentColor() })
        .width('100%')
        .height('100%')
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }

  /** 宽屏标题栏（标题 + 搜索栏）下方的留白：两栏内容从这里开始，滚动时从标题栏下经过。 */
  private settingsWideTopInset(): number {
    return this.topRectHeight + SETTINGS_HEADER_INSET + SETTINGS_SEARCH_BAR_HEIGHT;
  }

  /** Pad/桌面宽度的设置布局：左侧导航，右侧当前分区；具体编辑仍使用原有弹窗。 */
  @Builder
  private settingsWideLayout(): void {
    Column() {
      Row() {
        Column() {
          Scroll(this.settingsWideNavScroller) {
            Column({ space: 10 }) {
              Column() {
                this.settingsWideAccountCard()
              }
              .settingsAccountCard()
              this.settingsWideGroup('通用', [
                { section: SETTINGS_SECTION_PERSONALIZATION, title: '个性化', icon: $r('sys.symbol.paintpalette_fill') },
                { section: SETTINGS_SECTION_SOURCE, title: '内容与来源', icon: $r('sys.symbol.cloud_fill') },
              ])
              this.settingsWideGroup('网络与存储', [
                { section: SETTINGS_SECTION_PROXY, title: '网络加速', icon: $r('sys.symbol.bolt_fill') },
                { section: SETTINGS_SECTION_STORAGE, title: '存储', icon: $r('sys.symbol.folder_fill') },
              ])
              this.settingsWideGroup('帮助与关于', [
                { section: SETTINGS_SECTION_TUTORIAL, title: '教程', icon: $r('sys.symbol.play_circle_fill') },
                { section: SETTINGS_SECTION_ABOUT, title: '关于', icon: $r('sys.symbol.info_circle_fill') },
              ])
              if (this.settingsSectionMatches(SETTINGS_SECTION_FEEDBACK)) {
                this.settingsWideAction('反馈', '邮箱反馈或加入 QQ 群', $r('sys.symbol.envelope_fill'),
                  (): void => this.openSettingsSheet(SETTINGS_SHEET_FEEDBACK))
              }
              this.settingsWideGroup('动态壁纸', [
                { section: SETTINGS_SECTION_MOTION, title: '动态壁纸能力', icon: $r('sys.symbol.checkmark_shield_fill') },
              ])
            }
            .width('100%')
            .padding({ top: this.settingsWideTopInset(), bottom: AppTheme.layout.bottomSafe + 120 })
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
        .width('35%')
        .constraintSize({ minWidth: 240 })
        .height('100%')
        // 底部安全区放在 Scroll 内容内部，避免把左栏的可视区域提前截短。
        .padding({ left: 28, right: 18 })
        .backgroundColor(this.pal().bg)

        // 分隔线从标题栏下方开始，不穿过悬浮的标题与搜索栏。
        Column()
          .width(1)
          .height('100%')
          .margin({ top: this.settingsWideTopInset() })
          .backgroundColor(this.pal().divider)

        Column() {
          if (this.wideActiveSettingsSection().length === 0) {
            Column() {
              this.settingsWideWelcome()
            }
            .width('100%')
            .layoutWeight(1)
            .padding({ top: this.settingsWideTopInset() })
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
              .animation({ duration: 360, curve: Curve.FastOutSlowIn }))
          } else {
            Scroll(this.settingsWideDetailScroller) {
              // 新旧详情叠放：旧详情淡出期间不占纵向位置，新详情从顶部原位滑入，不再上下跳动。
              Stack({ alignContent: Alignment.Top }) {
                ForEach([this.wideActiveSettingsSection()], (section: string): void => {
                  // 切换分区时详情淡入并从右侧滑入，旧详情淡出。
                  Column() {
                    this.settingsWideDetail(section)
                  }
                  .width('100%')
                  .transition(TransitionEffect.asymmetric(
                    TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 24 }))
                      .animation({ duration: 300, curve: curves.springMotion(0.4, 0.9) }),
                    TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.Sharp })))
                }, (section: string): string => `wide_settings_${section}`)
              }
              .width('100%')
              .padding({ top: this.settingsWideTopInset() })
            }
            .width('100%')
            .layoutWeight(1)
            // 内容较短的分区也从顶部开始，不随滚动容器默认居中。
            .align(Alignment.Top)
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
          }
        }
        .layoutWeight(1)
        .height('100%')
        // 详情滚动区保留完整高度；settingsWideDetail 自身提供底部安全占位。
        .padding({ left: 28, right: 28 })
        .backgroundColor(this.pal().bg)
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().bg)
  }

  @Builder
  private settingsWideGroup(title: string, entries: WideSettingsEntry[]): void {
    if (entries.some((entry: WideSettingsEntry): boolean => this.settingsSectionMatches(entry.section))) {
      Column({ space: 6 }) {
        Text(this.tr(title))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text2)
          .padding({ left: 8, top: 6, bottom: 2 })
        Column() {
          ForEach(entries, (entry: WideSettingsEntry): void => {
            if (this.settingsSectionMatches(entry.section)) {
              this.settingsWideNavRow(entry.section, entry.title, entry.icon)
            }
          }, (entry: WideSettingsEntry): string => entry.section)
        }
        .settingsGroupCard()
      }
      .width('100%')
    }
  }

  @Builder
  private settingsWideNavRow(section: string, title: string, icon: Resource): void {
    Row({ space: 10 }) {
      Column() {
        SymbolGlyph(icon).fontSize(19).fontColor([
          this.wideActiveSettingsSection() === section ? this.pal().accentText : this.pal().text2,
        ])
      }
      .width(32).height(32).justifyContent(FlexAlign.Center)
      Text(this.tr(title)).fontSize(15)
        .fontWeight(this.wideActiveSettingsSection() === section ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.pal().text)
        .maxLines(1)
        .flexShrink(0)
      // 副标题占剩余宽度并省略，避免长副标题把标题挤成竖排（如「教程」）。
      Text(this.tr(this.settingsSectionSubtitle(section)))
        .fontSize(11).fontColor(this.pal().text3)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1).textAlign(TextAlign.End)
    }
    .width('100%')
    .height(58)
    .padding({ left: 12, right: 12 })
    .borderRadius(14)
    .backgroundColor(this.wideActiveSettingsSection() === section ? hexToRgba(this.accentColor, 0.12) : Color.Transparent)
    .stateStyles({ normal: this.settingsPressReleased, pressed: this.settingsPressDimmed })
    .animation({ duration: AppMotion.press, curve: Curve.FastOutSlowIn })
    .accessibilityText(this.tr(`${title}，${this.settingsSectionSubtitle(section)}${this.wideActiveSettingsSection() === section ? '，已选中' : ''}`))
    .onClick((): void => {
      this.selectWideSettingsSection(section)
    })
  }

  /** Pad 左栏导航：详情的切换过渡由 ForEach 的 transition 统一处理；切换后详情回到顶部。 */
  private selectWideSettingsSection(section: string): void {
    if (section.length === 0 || this.wideActiveSettingsSection() === section) {
      return;
    }
    this.settingsInstantCollapseSection = '';
    this.expandedSettingsSection = section;
    try {
      this.settingsWideDetailScroller.scrollTo({ xOffset: 0, yOffset: 0 });
    } catch (_error) {
      // 详情滚动区尚未绑定时无需复位。
    }
  }

  /**
   * 宽屏当前显示的分区：已选分区仍匹配时用它，否则取左栏第一个匹配项。
   * 进入设置时右侧直接显示「个性化」，不再出现空白提示页；搜索把当前分区过滤掉时也自动换到匹配项。
   */
  private wideActiveSettingsSection(): string {
    if (this.expandedSettingsSection.length > 0 && SETTINGS_WIDE_SECTIONS.indexOf(this.expandedSettingsSection) >= 0 &&
      this.settingsSectionMatches(this.expandedSettingsSection)) {
      return this.expandedSettingsSection;
    }
    return SETTINGS_WIDE_SECTIONS.find((section: string): boolean => this.settingsSectionMatches(section)) ?? '';
  }

  @Builder
  private settingsWideAction(title: string, detail: string, icon: Resource, action: () => void): void {
    Row({ space: 10 }) {
      this.settingsIconTile(icon)
      Column() {
        Text(this.tr(title)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        Text(this.tr(detail)).fontSize(11).fontColor(this.pal().text3).margin({ top: 2 })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(17).fontColor([this.pal().text3])
    }
    .width('100%').height(58).padding({ left: 12, right: 12 })
    .settingsGroupCard()
    .stateStyles({ normal: this.settingsPressReleased, pressed: this.settingsPressDimmed })
    .animation({ duration: AppMotion.press, curve: Curve.FastOutSlowIn })
    .accessibilityText(this.tr(`${title}，${detail}`))
    .onClick(action)
  }

  @Builder
  private settingsWideWelcome(): void {
    Column({ space: 16 }) {
      // 只在搜索没有任何匹配时出现（平时右侧总有选中的分区）。
      SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(42).fontColor([this.pal().text3])
      Text(this.tr('没有找到相关设置')).fontSize(22).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
      Text(this.tr('换个说法试试，例如「深色」「节点」「缓存」'))
        .fontSize(14).fontColor(this.pal().text2).textAlign(TextAlign.Center).width('80%')
    }
    .width('100%').height('100%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
  }

  @Builder
  private settingsWideDetail(section: string): void {
    Column({ space: 14 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.tr(this.settingsWideTitle(section))).fontSize(26).fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
          Text(this.tr(this.settingsSectionSubtitle(section))).fontSize(13).fontColor(this.pal().text2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')
      Column() {
        if (section === SETTINGS_SECTION_PERSONALIZATION) {
          this.appearanceSettingsContent()
        } else if (section === SETTINGS_SECTION_SOURCE) {
          this.sourceSettingsContent()
        } else if (section === SETTINGS_SECTION_PROXY) {
          this.proxySettingsContent()
        } else if (section === SETTINGS_SECTION_STORAGE) {
          this.storageSettingsContent()
        } else if (section === SETTINGS_SECTION_TUTORIAL) {
          this.tutorialSettingsContent()
        } else if (section === SETTINGS_SECTION_MOTION) {
          this.motionCapabilitySettingsContent()
        } else if (section === SETTINGS_SECTION_ABOUT) {
          this.aboutSettingsContent()
        }
      }
      .settingsBodyCard()
    }
    .width('100%').padding({ top: 24, bottom: AppTheme.layout.bottomSafe + 120 })
  }

  private settingsWideTitle(section: string): string {
    if (section === SETTINGS_SECTION_PERSONALIZATION) return '个性化';
    if (section === SETTINGS_SECTION_SOURCE) return '内容与来源';
    if (section === SETTINGS_SECTION_PROXY) return '网络加速';
    if (section === SETTINGS_SECTION_STORAGE) return '存储';
    if (section === SETTINGS_SECTION_TUTORIAL) return '教程';
    if (section === SETTINGS_SECTION_MOTION) return '动态壁纸能力';
    return '关于';
  }

  /** 与页面背景同色但完全透明，用作状态栏遮罩渐变终点，避免渐变带出灰边。 */
  private onProxyEnabledStorageChange(): void {
    if (!this.isActive || this.appInBackground || this.proxyChanging) {
      return;
    }
    if (this.proxyEnabledStorage !== this.proxyEnabled) {
      this.loadProxySettings();
    }
  }

  private onRequestedMainTab(): void {
    if (this.requestedMainTab < 0) {
      return;
    }
    const target: number = this.requestedMainTab;
    this.requestedMainTab = -1;
    if (!Number.isInteger(target) || target > TAB_SETTINGS) {
      return;
    }
    this.scheduleStartTab(target);
  }

  private statusScrimClearColor(): string {
    return hexToRgba(this.pal().bg, 0);
  }

  @Builder settingsList(): void {
    List({ scroller: this.settingsListScroller }) {
      // 标题栏占位：「设置」与搜索胶囊都在 HDS 标题栏里悬浮，列表从它们的渐变模糊下经过。
      ListItem() { Column().height(this.topRectHeight + SETTINGS_HEADER_INSET + SETTINGS_SEARCH_BAR_HEIGHT) }

      if (this.settingsSearchQuery.trim().length === 0) {
        // 账号：Steam 账号卡片。
        ListItem() {
          Column() {
            this.steamAccountCard()
          }
          .settingsAccountCard()
        }.width('100%').padding({ left: 20, right: 20 }).margin({ bottom: 20 })
      }

      // 分组与分区顺序必须与 SETTINGS_GROUPS 一致（settingsSectionListIndex 依赖它计算滚动位置）。
      if (this.settingsGroupVisible(0)) {
        this.settingsGroupTitle('通用')
      }
      this.settingsCollapsibleGroup(SETTINGS_SECTION_PERSONALIZATION, $r('sys.symbol.paintpalette_fill'), '个性化')
      this.settingsCollapsibleGroup(SETTINGS_SECTION_SOURCE, $r('sys.symbol.cloud_fill'), '内容与来源')

      if (this.settingsGroupVisible(1)) {
        this.settingsGroupTitle('网络与存储')
      }
      this.settingsCollapsibleGroup(SETTINGS_SECTION_PROXY, $r('sys.symbol.bolt_fill'), '网络加速')
      this.settingsCollapsibleGroup(SETTINGS_SECTION_STORAGE, $r('sys.symbol.folder_fill'), '存储')

      if (this.settingsGroupVisible(2)) {
        this.settingsGroupTitle('帮助与关于')
      }
      this.settingsCollapsibleGroup(SETTINGS_SECTION_TUTORIAL, $r('sys.symbol.play_circle_fill'), '教程')
      if (this.settingsSectionMatches(SETTINGS_SECTION_FEEDBACK)) {
        ListItem() {
          Column() {
            this.settingsActionRow($r('sys.symbol.envelope_fill'), '反馈',
              '邮箱反馈或加入 QQ 群',
              (): void => this.openSettingsSheet(SETTINGS_SHEET_FEEDBACK))
          }
          .settingsGroupCard()
        }.width('100%').padding({ left: 20, right: 20 }).margin({ bottom: 10 })
      }
      this.settingsCollapsibleGroup(SETTINGS_SECTION_ABOUT, $r('sys.symbol.info_circle_fill'), '关于')
      if (this.settingsGroupVisible(3)) { this.settingsGroupTitle('动态壁纸') }
      if (this.settingsSectionMatches(SETTINGS_SECTION_MOTION)) {
        ListItem() {
          this.motionCapabilitySettingsContent()
        }.width('100%').padding({ left: 20, right: 20 }).margin({ bottom: 10 })
      }

      if (this.settingsSearchQuery.trim().length > 0 && !this.settingsGroupVisible(0) &&
        !this.settingsGroupVisible(1) && !this.settingsGroupVisible(2) && !this.settingsGroupVisible(3)) {
        ListItem() {
          Column({ space: 6 }) {
            Text(this.tr('没有找到相关设置')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
            Text(this.tr('换个说法试试，例如「深色」「节点」「缓存」')).fontSize(13).fontColor(this.pal().text2)
          }.width('100%').padding({ top: 32, bottom: 32 })
        }.width('100%').padding({ left: 20, right: 20 })
      }

      // 悬浮底栏占位 (仿 RemoteDesktop)，末尾分区展开时临时加高。
      ListItem() {
        Column()
          .height(140 + this.settingsTailRoom)
          .animation({
            duration: this.settingsTailRoomGrowing ? 0 : SETTINGS_ACCORDION_ANIMATION_MS,
            curve: Curve.FastOutSlowIn,
          })
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  /** 分组卡片：圆角 20、细描边与轻阴影（引导中心等弹窗内的卡片也使用）。 */
  @Styles settingsGroupCard() {
    .width('100%')
    .borderRadius(20)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .shadow({ radius: 12, color: 'rgba(0,0,0,0.035)', offsetY: 3 })
    .clip(true)
  }

  /** 按压反馈：松手状态（缩放与透明度复位）。 */
  @Styles settingsPressReleased() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  /** 按压反馈：标题卡按下时缩小 2%。 */
  @Styles settingsPressShrunk() {
    .scale({ x: 0.98, y: 0.98 })
  }

  /** 按压反馈：左栏导航等无独立底色的行按下时变淡。 */
  @Styles settingsPressDimmed() {
    .opacity(0.62)
  }

  /** 卡片内设置行：松手为透明底，按下为表面色。 */
  @Styles settingsRowReleased() {
    .backgroundColor(Color.Transparent)
  }

  @Styles settingsRowPressed() {
    .backgroundColor(this.pal().surface)
  }

  /** 账号卡片：与 RemoteDesktop 的账号卡一致，圆角 22、稍重的阴影。 */
  @Styles settingsAccountCard() {
    .width('100%')
    .borderRadius(22)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .shadow({ radius: 16, color: 'rgba(0,0,0,0.04)', offsetY: 4 })
    .clip(true)
  }

  /** 展开后的内容卡：圆角 24，与 RemoteDesktop 的分区内容卡一致。 */
  @Styles settingsBodyCard() {
    .width('100%')
    .borderRadius(24)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .shadow({ radius: 16, color: 'rgba(0,0,0,0.04)', offsetY: 4 })
    .clip(true)
  }

  /** 分组标题（参照 RemoteDesktop 的 settingsGroupTitle）：13 号中等字重，次要文字色。 */
  @Builder settingsGroupTitle(title: string): void {
    ListItem() {
      Text(this.tr(title))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().text2)
        .width('100%')
        .padding({ left: 28, right: 28, top: 10, bottom: 8 })
        .accessibilityLevel('yes')
    }.width('100%')
  }

  /** 设置行图标（参照 RemoteDesktop 全新视觉）：无底色的单色符号，占 32 宽度，与标题左缘对齐。 */
  @Builder settingsIconTile(icon: Resource): void {
    Column() {
      SymbolGlyph(icon)
        .fontSize(20)
        .fontColor([this.pal().text2])
    }
    .width(32)
    .height(32)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 卡片内分隔线：左右对称缩进 16（参照 RemoteDesktop 的 cardDivider）。 */
  @Builder settingsInsetDivider(): void {
    Row() {
      Blank().width(16)
      Column().layoutWeight(1).height(0.5).backgroundColor(this.pal().divider)
      Blank().width(16)
    }.width('100%')
  }

  /** 可折叠分区：标题卡与内容卡各占一个列表项（参照 RemoteDesktop 的手风琴），搜索不匹配时整体隐藏。 */
  @Builder settingsCollapsibleGroup(section: string, icon: Resource, title: string): void {
    if (this.settingsSectionMatches(section)) {
      ListItem() {
        this.settingsAccordionHeader(section, icon, title)
      }.width('100%').padding({ left: 20, right: 20 }).margin({ bottom: 10 })

      ListItem() {
        this.settingsAccordionBody(section, title)
      }.width('100%')
    }
  }

  /** Wide settings keeps the account card implementation shared without duplicating the phone list entry. */
  @Builder
  private settingsWideAccountCard(): void {
    this.steamAccountCard()
  }

  /**
   * 标题卡（参照 RemoteDesktop 的 settingsAccordionHeader）：展开时 34 圆角底块淡入，
   * 图标由正文色交叉淡入为主题色；标题 16 号中等字重，摘要 12 号两行，箭头旋转 90 度。
   */
  @Builder settingsAccordionHeader(section: string, icon: Resource, title: string): void {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(34)
          .height(34)
          .borderRadius(10)
          .backgroundColor(this.pal().surface)
          .opacity(this.settingsSectionExpanded(section) ? 1 : 0)
          .scale({ x: this.settingsSectionExpanded(section) ? 1 : 0.92, y: this.settingsSectionExpanded(section) ? 1 : 0.92 })
          .animation({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn })
        SymbolGlyph(icon)
          .fontSize(21)
          .fontColor([this.pal().text])
          .opacity(this.settingsSectionExpanded(section) ? 0 : 1)
          .scale({ x: this.settingsSectionExpanded(section) ? 0.92 : 1, y: this.settingsSectionExpanded(section) ? 0.92 : 1 })
          .animation({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn })
        SymbolGlyph(icon)
          .fontSize(21)
          .fontColor([this.accentColor])
          .opacity(this.settingsSectionExpanded(section) ? 1 : 0)
          .scale({ x: this.settingsSectionExpanded(section) ? 1 : 0.92, y: this.settingsSectionExpanded(section) ? 1 : 0.92 })
          .animation({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn })
      }
      .width(34)
      .height(34)
      .margin({ right: 12 })

      Column() {
        Text(this.tr(title))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Text(this.tr(this.settingsSectionSubtitle(section)))
          .fontSize(12)
          .fontColor(this.settingsSectionSubtitleColor(section))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(18)
        .fontColor([this.pal().text3])
        .rotate({ angle: this.settingsSectionExpanded(section) ? 90 : 0 })
        .animation({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn })
    }
    .width('100%')
    .constraintSize({ minHeight: 64 })
    .padding({ left: 16, right: 18, top: 10, bottom: 10 })
    .borderRadius(20)
    .backgroundColor(this.pal().card)
    .shadow({ radius: 12, color: 'rgba(0,0,0,0.035)', offsetY: 3 })
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    // 按下时轻微缩小，松手回弹（与 RemoteDesktop 标题卡一致的触感）。
    .stateStyles({ normal: this.settingsPressReleased, pressed: this.settingsPressShrunk })
    .animation({ duration: AppMotion.press, curve: Curve.FastOutSlowIn })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`${title}，${this.settingsSectionSubtitle(section)}${this.settingsSectionExpanded(section) ? '，已展开' : '，已折叠'}`))
    .onClick(() => this.toggleSettingsSection(section))
  }

  /**
   * 内容卡（参照 RemoteDesktop）：上方 13 号小标题，下方圆角 24 的卡片。
   * 内容放在不可滚动的 Scroll 里测量自然高度，外层高度在 0 与实测高度之间动画，
   * 同时淡入、轻微下移与纵向缩放；收起时高度为 0 且完全透明。
   */
  @Builder settingsAccordionBody(section: string, title: string): void {
    Scroll() {
      Column() {
        Text(this.tr(title))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text3)
          .width('100%')
          .padding({ left: 8, bottom: 8 })
        Column() {
          if (section === SETTINGS_SECTION_PERSONALIZATION) {
            this.appearanceSettingsContent()
          } else if (section === SETTINGS_SECTION_SOURCE) {
            this.sourceSettingsContent()
          } else if (section === SETTINGS_SECTION_PROXY) {
            this.proxySettingsContent()
          } else if (section === SETTINGS_SECTION_STORAGE) {
            this.storageSettingsContent()
          } else if (section === SETTINGS_SECTION_TUTORIAL) {
            this.tutorialSettingsContent()
          } else if (section === SETTINGS_SECTION_ABOUT) {
            this.aboutSettingsContent()
          }
        }
        .settingsBodyCard()
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 20 })
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        this.recordSettingsBodyHeight(section, Number(newArea.height));
      })
    }
    .width('100%')
    .height(this.settingsSectionBodyHeight(section))
    .scrollable(ScrollDirection.Vertical)
    .enableScrollInteraction(false)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .align(Alignment.Top)
    .opacity(this.settingsSectionExpanded(section) ? 1 : 0)
    .scale({ x: 1, y: this.settingsSectionExpanded(section) ? 1 : 0.98 })
    .translate({ y: this.settingsSectionExpanded(section) ? 0 : -8 })
    .clip(true)
    .animation(this.settingsBodyAnimation(section))
  }

  /** 设置行（参照 RemoteDesktop 全新视觉的 cardActionRow）：单色图标、标题、两行说明与箭头，最小高度 62。 */
  @Builder settingsActionRow(icon: Resource, title: string, detail: string, action: () => void,
    detailEn: string = '') {
    Row() {
      this.settingsIconTile(icon)
      Column() {
        Text(this.tr(title))
          .fontSize(AppTheme.fontSize.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Text(this.tr(this.appLanguage === APP_LANGUAGE_EN && detailEn.length > 0 ? detailEn : detail))
          .fontSize(12)
          .fontColor(this.pal().text2)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 4 })
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(16)
        .fontColor([this.pal().text3])
        .margin({ right: 14 })
    }
    .width('100%')
    .constraintSize({ minHeight: 62 })
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    // 卡片内的行：按下时铺一层表面色，松手淡出。
    .stateStyles({ normal: this.settingsRowReleased, pressed: this.settingsRowPressed })
    .animation({ duration: AppMotion.press, curve: Curve.FastOutSlowIn })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(`${title}，${detail}`))
    .onClick(action)
  }

  /** 状态栏文字色：与 EntryAbility.updateStatusBar 一致。 */
  private statusBarContentColor(): string {
    return this.theme === 'dark' ? '#E6E6E6' : '#1C1C1C';
  }

  @Builder appearanceSettingsContent(): void {
    Column() {
      Row() {
        this.settingsIconTile($r('sys.symbol.doc_plaintext'))
        Text(this.tr('Language / 语言')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          .layoutWeight(1).margin({ left: 12 })
        Row() {
          WpSegmented({
            labels: ['中文', 'English'],
            selected: this.languageSegmentIndex,
            surface: LiquidSurface.APP,
            onSelect: (index: number): void => { this.setAppLanguage(index === 1 ? APP_LANGUAGE_EN : 'zh'); },
          })
        }.width(LANGUAGE_SEGMENT_WIDTH)
      }.width('100%').height(62).padding({ left: 16, right: 16 })
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.moon_fill'))
        Text(this.tr('外观')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).margin({ left: 12, right: 12 })
        Row() {
          WpSegmented({
            // 英文的“跟随系统”放不进三等分，用短词；朗读仍是完整名称。
            labels: ['浅色', '深色', this.appLanguage === APP_LANGUAGE_EN ? 'System' : '跟随系统'],
            spokenLabels: ['外观模式浅色', '外观模式深色', '外观模式跟随系统'],
            selected: this.themeSegmentIndex,
            surface: LiquidSurface.APP,
            onSelect: (index: number): void => { this.selectThemeMode(THEME_MODES[index]); },
          })
        }.layoutWeight(1)
      }.width('100%').height(64).padding({ left: 16, right: 16 })
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.paintpalette_fill'))
        Text(this.tr('主题色')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 12 })
        Column()
          .width(24)
          .height(24)
          .borderRadius(12)
          .backgroundColor(this.accentColor)
          .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
          .margin({ right: 4 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').height(56).padding({ left: 16, right: 16 })
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`主题色，当前颜色 ${this.accentColor}，点击选择`))
      .onClick(() => this.openSettingsSheet(SETTINGS_SHEET_ACCENT))
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.lightbulb_fill'))
        Column() {
          Text(this.tr('环境光调节光效')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr('底栏随环境光变化氛围')).fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 12 })
        Toggle({ type: ToggleType.Switch, isOn: this.ambientLightEffectEnabled })
          .contentModifier(liquidSwitch(this.accentColor))
          .selectedColor(this.accentColor)
          .onChange((on: boolean) => this.saveAmbientLightEffectEnabled(on))
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 12, top: 8, bottom: 8 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`环境光调节光效，${this.ambientLightEffectEnabled ? '已开启' : '已关闭'}`))
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.gamecontroller_fill'))
        Column() {
          Text(this.tr('Steam 背景沉浸')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr('账号面板用 Steam 资料背景（动态截取）作底图')).fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 12 })
        Toggle({ type: ToggleType.Switch, isOn: this.steamImmersiveBackground })
          .contentModifier(liquidSwitch(this.accentColor))
          .selectedColor(this.accentColor)
          .onChange((on: boolean) => this.saveSteamImmersiveBackground(on))
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 12, top: 8, bottom: 8 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`Steam 背景沉浸，${this.steamImmersiveBackground ? '已开启' : '已关闭'}`))
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.picture_fill'))
        Column() {
          Text(this.tr('卡片图片')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr(this.cardImageStyle === CARD_IMAGE_STYLE_COVER ? this.tr('铺满卡片，可能裁掉边缘') : this.tr('完整画面，空白处模糊填充')))
            .fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
        Row() {
          WpSegmented({
            labels: ['完整', '铺满'],
            spokenLabels: ['卡片图片完整画面加模糊填充', '卡片图片铺满裁切'],
            selected: this.cardImageStyle === CARD_IMAGE_STYLE_COVER ? 1 : 0,
            surface: LiquidSurface.APP,
            onSelect: (index: number): void => { this.setCardImageStyle(index === 1 ? CARD_IMAGE_STYLE_COVER : CARD_IMAGE_STYLE_BLUR); },
          })
        }.width(CARD_IMAGE_SEGMENT_WIDTH).margin({ left: 6 })
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
    }
    .width('100%')
  }

  @Builder sourceSettingsContent(): void {
    Column() {
      Row() {
        this.settingsIconTile($r('sys.symbol.checkmark_shield_fill'))
        Column() {
          Text(this.tr('仅显示大众级内容')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr('过滤公开 Workshop 中的高分级内容')).fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
        Toggle({ type: ToggleType.Switch, isOn: this.contentEveryoneOnly })
          .contentModifier(liquidSwitch(this.accentColor))
          .selectedColor(this.accentColor)
          .onChange((on: boolean) => {
            this.contentEveryoneOnly = on;
            this.persistPref('contentEveryoneOnly', on);
          })
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 12, top: 8, bottom: 8 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`仅显示大众级内容，${this.contentEveryoneOnly ? '已开启' : '已关闭'}`))
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.cloud_fill'))
        Column() {
          Text(this.tr('Workshop 访问源')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.configuredWorkshopSource).fontSize(12).fontColor(this.pal().text2)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12, right: 8 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`Workshop 访问源，当前为 ${this.configuredWorkshopSource}，点击修改`))
      .onClick(() => this.openSettingsSheet(SETTINGS_SHEET_STEAM_SOURCE))
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.gearshape_fill'))
        Column() {
          Text(this.tr('自托管 Workshop 服务')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.configuredBackend === 'http://10.0.2.2:8000'
            ? this.tr('可选，用于浏览兜底及获取已获授权的原件') : this.configuredBackend)
            .fontSize(12).fontColor(this.pal().text2).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 12, right: 8 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .accessibilityGroup(true)
        .onClick(() => this.openSettingsSheet(SETTINGS_SHEET_API))
    }
    .width('100%')
  }

  @Builder proxySettingsContent(): void {
    Column() {
      Column() {
        this.proxyConnectionInlineStatusCard()
        Row() {
          SymbolGlyph($r('sys.symbol.lock_fill'))
            .fontSize(11)
            .fontColor([this.pal().text3])
            .margin({ right: 4 })
          Text(this.tr('仅加速本应用的全部请求，不改变系统或其他应用的网络'))
            .fontSize(11)
            .fontColor(this.pal().text3)
            .accessibilityText(this.tr('网络加速仅作用于本应用的全部请求，不改变系统或其他应用的网络'))
        }
        .width('100%')
        .padding({ left: 4, top: 8 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 12 })

      this.settingsInsetDivider()
      this.narrowCurrentProxyNodeCard()
      this.settingsInsetDivider()
      this.proxySubscriptionActionGrid()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ bottom: 4 })
  }

  @Builder storageSettingsContent(): void {
    Column() {
      Row() {
        this.settingsIconTile($r('sys.symbol.folder_fill'))
        Column() {
          Text(this.tr('本地库占用')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr(`${this.localWallpaperCount} ${this.tr('个项目')} · ${this.formatStorageBytes(this.localWallpaperBytes)}`))
            .fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
        Text(this.tr(`${this.storageUsagePercent()}%`))
          .fontSize(12)
          .fontColor(this.localWallpaperQuotaBytes > this.localWallpaperLimitBytes ? this.pal().danger : this.pal().accentText)
      }
      .width('100%')
      .height(58)
      .padding({ left: 16, right: 16 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`本地库占用，${this.localWallpaperCount} 个项目，${this.formatStorageBytes(this.localWallpaperBytes)}，${this.storageUsagePercent()}%`))

      // 进度条放进带内边距的外层，避免 width('100%') 叠加 margin 后溢出卡片。
      Row() {
        Row() {
          Row()
            .width(`${this.localWallpaperQuotaBytes > 0 ? Math.max(2, this.storageUsagePercent()) : 0}%`)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.localWallpaperQuotaBytes > this.localWallpaperLimitBytes ? this.pal().danger : this.accentColor)
        }
        .layoutWeight(1)
        .height(4)
        .borderRadius(2)
        .backgroundColor(this.pal().surface)
      }
      .width('100%')
      .padding({ left: 60, right: 16, bottom: 12 })

      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.archivebox_fill'))
        Column() {
          Text(this.tr('原始包缓存')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr(`${this.workshopPackageCount} ${this.tr('个')} · ${this.formatStorageBytes(this.workshopPackageBytes)}`))
            .fontSize(12).fontColor(this.pal().text2).margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
        Text(this.tr(`${this.workshopPackageUsagePercent()}%`))
          .fontSize(12)
          .fontColor(this.workshopPackageBytes > WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES ? this.pal().danger : this.pal().accentText)
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 16 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`原始包缓存，${this.workshopPackageCount} 个，${this.formatStorageBytes(this.workshopPackageBytes)}，${this.workshopPackageUsagePercent()}%`))

      // 进度条放进带内边距的外层，避免 width('100%') 叠加 margin 后溢出卡片。
      Row() {
        Row() {
          Row()
            .width(`${this.workshopPackageBytes > 0 ? Math.max(2, this.workshopPackageUsagePercent()) : 0}%`)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.workshopPackageBytes > WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES ? this.pal().danger : this.accentColor)
        }
        .layoutWeight(1)
        .height(4)
        .borderRadius(2)
        .backgroundColor(this.pal().surface)
      }
      .width('100%')
      .padding({ left: 60, right: 16, bottom: 12 })

      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.arrow_down_to_line'))
        Text(this.tr('打开下载页管理本地壁纸和原始包')).fontSize(15).fontColor(this.pal().text).layoutWeight(1).margin({ left: 12 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }
      .width('100%')
      .height(56)
      .padding({ left: 16, right: 16 })
      .accessibilityText(this.tr('打开下载页管理本地壁纸和原始包'))
      .onClick(() => {
        this.closeSettingsSheet();
        this.tabsCtrl.changeIndex(TAB_DOWNLOADS);
      })

      Row({ space: 8 }) {
        Button(this.tr(this.offlineCards ? '关闭并清除快照' : '启用离线快照')).height(44)
          .onClick((): void => {
            const enabled: boolean = !this.offlineCards;
            if (setBrowseCacheEnabled(enabled)) {
              this.offlineCards = enabled;
              this.cacheHint = enabled ? '已开启发现页离线快照' : '已关闭并清除发现页快照';
            } else { this.cacheHint = '无法更新快照设置'; }
          })
        Button(this.tr('清除快照')).height(44).enabled(this.offlineCards)
          .onClick((): void => { this.cacheHint = clearWorkshopBrowseCache() ? '已清除发现页快照' : '无法更新快照设置'; })
      }.width('100%').padding({ left: 16, right: 16, bottom: 8 })
      Text(this.tr(this.cacheHint || '发现页快照仅保留公开卡片，最多 24 小时。'))
        .fontSize(12).fontColor(this.pal().text2).width('100%').padding({ left: 16, right: 16, bottom: 8 })
      Text(this.tr(this.storageLimitNote()))
        .fontSize(11)
        .fontColor(this.pal().text3)
        .width('100%')
        .padding({ left: 60, right: 16, bottom: 12 })
    }
    .width('100%')
    .padding({ bottom: 4 })
  }

  private storageUsagePercent(): number {
    if (this.localWallpaperQuotaBytes <= 0 || this.localWallpaperLimitBytes <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, Math.round(
      this.localWallpaperQuotaBytes / this.localWallpaperLimitBytes * 100,
    )));
  }

  private workshopPackageUsagePercent(): number {
    if (this.workshopPackageBytes <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, Math.round(
      this.workshopPackageBytes / WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES * 100,
    )));
  }

  private formatStorageBytes(bytes: number): string {
    const safeBytes: number = Math.max(0, bytes);
    if (safeBytes < 1024) {
      return `${safeBytes} B`;
    }
    if (safeBytes < 1024 * 1024) {
      return `${Math.round(safeBytes / 1024)} KB`;
    }
    if (safeBytes < 1024 * 1024 * 1024) {
      return `${(safeBytes / (1024 * 1024)).toFixed(1)} MB`;
    }
    return `${(safeBytes / (1024 * 1024 * 1024)).toFixed(1)} GB`;
  }

  /** 去应用市场评分：拉起期间禁止重复点按，结果用轻提示告知。 */
  private async openAppRating(): Promise<void> {
    if (this.ratingOpening) { return; }
    this.ratingOpening = true;
    try {
      const outcome: AppStoreRatingOutcome = await openAppStoreRating(getContext(this) as common.UIAbilityContext);
      const message: string = ratingOutcomeMessage(outcome);
      if (message.length > 0) { promptAction.showToast({ message: this.tr(message), duration: 2200 }); }
    } finally {
      this.ratingOpening = false;
    }
  }

  @Builder aboutSettingsContent(): void {
    Column() {
      Row() {
        this.settingsIconTile($r('sys.symbol.info_circle_fill'))
        Text(this.tr('版本')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 12 })
        Text(APP_RELEASE_VERSION).fontSize(12).fontColor(this.pal().text3).margin({ right: 6 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').height(58).padding({ left: 16, right: 16 })
        .accessibilityGroup(true)
        .accessibilityText(this.tr('版本') + ' ' + APP_RELEASE_VERSION)
      .onClick(() => this.handleVersionTap())
      if (!this.devOptionsEnabled && this.versionTapCount >= 3) {
        Text(this.tr(this.devTapHint(DEV_OPTIONS_TAP_COUNT - this.versionTapCount)))
          .fontSize(11)
          .fontColor(this.pal().text3)
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ bottom: 8 })
      }
      this.settingsInsetDivider()
      // 去应用市场评分：优先应用内评分弹窗，不可用时打开应用市场详情页。
      Row() {
        this.settingsIconTile($r('sys.symbol.star_fill'))
        Column({ space: 2 }) {
          Text(this.tr('去应用市场评分')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr('喜欢的话，给我们一个好评')).fontSize(12).fontColor(this.pal().text2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })
        if (this.ratingOpening) {
          LoadingProgress().width(18).height(18).color(this.pal().text3).margin({ right: 6 })
        }
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').height(62).padding({ left: 16, right: 16 })
        .id('settings_rate_app')
        .stateStyles({ normal: this.settingsRowReleased, pressed: this.settingsRowPressed })
        .animation({ duration: AppMotion.press, curve: Curve.FastOutSlowIn })
        .accessibilityGroup(true)
        .accessibilityText(this.tr('去应用市场评分'))
        .onClick(() => { this.openAppRating(); })
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.doc_plaintext'), '开源地址', 'github.com/Mydstiny/waleno',
        (): void => {
          (getContext(this) as common.UIAbilityContext).openLink(OPEN_SOURCE_URL).catch((): void => {
            hilog.warn(0x0000, TAG, 'Open source link failed');
          });
        }, 'github.com/Mydstiny/waleno')
      this.settingsInsetDivider()
      Row() {
        this.settingsIconTile($r('sys.symbol.checkmark_shield_fill'))
        Text(this.tr('壁纸系统能力')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 12 })
        Text(this.tr('探测')).fontSize(12).fontColor(this.pal().text3).margin({ right: 6 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }.width('100%').height(58).padding({ left: 16, right: 16 })
        .accessibilityGroup(true)
        .accessibilityText(this.tr('壁纸系统能力，探测，点击打开'))
      .onClick(() => {
        this.closeSettingsSheet();
        router.pushUrl({ url: 'pages/WallpaperProbePage' }).catch((_error: Error) => {
          hilog.warn(0x0000, TAG, 'Open wallpaper capability page failed');
        });
      })
      if (this.devOptionsEnabled) {
        this.settingsInsetDivider()
        Row() {
          this.settingsIconTile($r('sys.symbol.gearshape_fill'))
          Text(this.tr('后端地址')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 12 })
          Text(this.configuredBackend).fontSize(12).fontColor(this.pal().text3)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width(100).textAlign(TextAlign.End).margin({ right: 6 })
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
        }.width('100%').height(58).padding({ left: 16, right: 16 })
          .accessibilityGroup(true)
          .accessibilityText(this.tr(`后端地址，当前为 ${this.configuredBackend}，点击修改`))
          .onClick(() => this.openSettingsSheet(SETTINGS_SHEET_API))

      }
    }
    .width('100%')
    .padding({ bottom: 4 })
  }

  @Builder standaloneDivider(): void {
    Divider()
      .strokeWidth(0.5)
      .color(this.pal().cardBorder)
      .margin({ left: 16, right: 16 })
  }

  /** HDS 标题栏里的“设置”：与发现页、下载页标题同字号同位置；@LocalBuilder 保证 this 指向本页。 */
  @LocalBuilder
  settingsHeaderTitle(): void {
    Row() {
      Text(this.tr('设置'))
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .maxLines(1)
        .accessibilityLevel('no')
    }
    .width('100%')
    .height(56)
    .alignItems(VerticalAlign.Center)
    .padding({ left: AppTheme.spacing.lg, right: AppTheme.spacing.md })
  }

  @Builder divider(): void {
    Row() {
      Blank().width(16); Column().layoutWeight(1).height(0.5).backgroundColor(this.pal().divider); Blank().width(16)
    }.width('100%')
  }

  // ==================== 设置面板 (bindSheet) ====================
  @Builder settingsSheet(): void {
    if (this.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT) {
      this.steamAccountImmersiveSheet();
    } else {
      this.standardSettingsSheet();
    }
  }

  @Builder standardSettingsSheet(): void {
    if (this.settingsSheetIsTall()) {
      // 整屏面板：标题固定在顶部，正文占满剩余高度，底部按钮不会被裁切。
      Column() {
        this.settingsSheetHeader()
        Column() {
          this.settingsSheetBody()
        }
        .layoutWeight(1)
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.pal().bg)
      .borderRadius({ topLeft: 28, topRight: 28 })
    } else {
      Column() {
        this.settingsSheetHeader()
        this.settingsSheetBody()
        Blank().height(40)
      }
      .width('100%')
      .backgroundColor(this.pal().bg)
      .borderRadius({ topLeft: 28, topRight: 28 })
    }
  }

  @Builder settingsSheetHeader(): void {
    Row() {
      Text(this.tr(this.settingsSheetTitle()))
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .layoutWeight(1)
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontColor([this.pal().text2])
      }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .accessibilityText(this.tr('关闭设置面板'))
        .onClick(() => this.closeSettingsSheet())
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 22, bottom: 16 })
  }

  @Builder settingsSheetBody(): void {
    if (this.settingsSheetMode === SETTINGS_SHEET_ACCENT) {
      this.accentSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_HALO) {
      this.haloSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_API) {
      this.apiSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_STEAM_SOURCE) {
      this.steamSourceSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_BACKGROUND) {
      this.backgroundSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_ABOUT) {
      this.aboutSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_PROXY) {
      this.proxySheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_SUB_ADD) {
      this.proxySubAddSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_SUB_MANAGE) {
      this.proxySubManageSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_NODE) {
      this.proxyNodeSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_GUIDE_CENTER) {
      this.guideCenterSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_INTRO) {
      this.appIntroSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_TUTORIAL) {
      this.proxyTutorialSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_CHANGELOG) {
      this.changelogSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_ONBOARDING) {
      this.onboardingSheetContent()
    } else if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_CAPABILITY) {
      Column({ space: 14 }) {
        this.motionCapabilityDetail()
        Column({ space: 10 }) {
          Text(this.tr('各设备开放情况')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.pal().text2)
            .width('100%')
          DeviceSupportList({ compact: true })
        }.width('100%').padding(16).settingsGroupCard()
      }.width('100%').padding({ left: 20, right: 20 })
    } else if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_TEST) {
      MotionCapabilityTest({ onDone: (): void => { this.closeSettingsSheet(); } })
    } else if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_PROBE) {
      MotionCapabilityPanel({ autoDetect: true, primaryLabel: '完成', onDone: (): void => { this.closeSettingsSheet(); } })
    } else if (this.settingsSheetMode === SETTINGS_SHEET_FEEDBACK) {
      FeedbackSettingsSheet({ onOpenMail: (): void => { void this.openFeedbackEmail(); } })
    } else {
      this.quickSheetContent()
    }
  }

  private settingsSheetTitle(): string {
    if (this.settingsSheetMode === SETTINGS_SHEET_ACCENT) {
      return '主题色';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_HALO) {
      return '光晕颜色';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_API) {
      return '后端地址';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_STEAM_SOURCE) {
      return 'Workshop 访问源';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_BACKGROUND) {
      return '界面背景';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_ABOUT) {
      return '关于';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_PROXY) {
      return '网络加速';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_SUB_ADD) {
      return '添加订阅';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_SUB_MANAGE) {
      return '管理订阅';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_NODE) {
      return '选择节点';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_GUIDE_CENTER) {
      return '操作引导中心';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_CHANGELOG) {
      return '更新说明';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_INTRO) {
      return '快速认识应用';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_PROXY_TUTORIAL) {
      return '网络加速教程';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_ONBOARDING) {
      const step: StartupStep = this.currentOnboardingStep();
      if (step === 'release') { return '更新说明'; }
      if (step === 'capability') { return '本机能力探测'; }
      return '欢迎使用 Waleno';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_CAPABILITY) {
      return '动态壁纸能力';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_TEST) {
      return '动态壁纸实测';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_MOTION_PROBE) {
      return '本机能力探测';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT) {
      return 'Steam 账号';
    }
    if (this.settingsSheetMode === SETTINGS_SHEET_FEEDBACK) {
      return '反馈';
    }
    return '快速操作';
  }

  @Builder steamAccountCard(): void {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        if (this.steamAvatarUrl.length > 0 && !this.steamAvatarLoadFailed) {
          // Steam 头像原图是方形，需要 clip 才能裁成圆形。
          Image(this.steamAvatarUrl)
            .width(40)
            .height(40)
            .borderRadius(20)
            .clip(true)
            .objectFit(ImageFit.Cover)
            .alt('Steam 头像')
            .onError((): void => {
              this.steamAvatarLoadFailed = true;
            })
        } else {
          Column() {
            SymbolGlyph($r('sys.symbol.gamecontroller_fill'))
              .fontSize(26)
              .fontColor([this.steamLoginStatus === '已登录' ? this.accentColor : this.pal().text2])
          }
            .width(40)
            .height(40)
            .borderRadius(20)
            .backgroundColor(this.pal().surface)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
        }
        // 设置页卡片只显示圆形头像：方形挂件叠在 40vp 小头像上会让头像看起来是方的。
      }
      .width(40)
      .height(40)

      Column() {
        Text(this.steamLoginStatus === '已登录' ? this.steamDisplayName : this.tr(this.steamDisplayName))
          .fontSize(19)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.tr(this.steamStateError.length > 0
          ? this.steamStateError
          : this.steamLoginStatus === '已登录'
            ? this.steamProfileSummary()
            : '未登录 · 登录后显示 Steam 名称和头像'))
          .fontSize(11)
          .fontColor(this.pal().text3)
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12, right: 8 })

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(20)
        .fontColor([this.pal().text3])
    }
    .width('100%')
    .height(75)
    .padding({ left: 24, right: 24 })
    .alignItems(VerticalAlign.Center)
    .scale({
      x: this.steamAccountCardPressed ? 0.985 : 1,
      y: this.steamAccountCardPressed ? 0.985 : 1,
    })
    .animation({ duration: AppMotion.press, curve: Curve.Friction })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(this.steamStateError.length > 0
      ? `Steam 账号，${this.steamStateError}，点击重试`
      : this.steamLoginStatus === '已登录'
        ? `Steam 账号，${this.steamDisplayName}，${this.steamProfileSummary()}，点击查看账号内容`
        : 'Steam 账号，未登录，点击登录'))
    .onClick(() => this.openSteamAccountEntry())
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.steamAccountCardPressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.steamAccountCardPressed = false;
      }
    })
  }

  /** 计数优先使用公开资料页返回的本地化计数；没有时回退到徽章数。 */
  private steamProfileCounts(): SteamProfileCount[] {
    const counts: SteamProfileCount[] = this.steamExtras.counts.slice();
    // 按 游戏 → 好友 → 徽章 → 其他 排序，最常用的数字放在前面。
    const order: string[] = ['游戏', '好友', '徽章', '评测', '截图', '创意工坊物品', '组'];
    counts.sort((a: SteamProfileCount, b: SteamProfileCount): number => {
      const ia: number = order.indexOf(a.label) < 0 ? 99 : order.indexOf(a.label);
      const ib: number = order.indexOf(b.label) < 0 ? 99 : order.indexOf(b.label);
      return ia - ib;
    });
    return counts;
  }

  private steamBadgeTotal(): string {
    const fromCounts: SteamProfileCount | undefined = this.steamExtras.counts.find(
      (item: SteamProfileCount): boolean => item.label === '徽章');
    return fromCounts !== undefined ? fromCounts.value : `${this.steamBadgeCount}`;
  }

  private steamStatusLabel(): string {
    if (this.steamExtras.inGameName.length > 0) {
      return `正在玩 ${this.steamExtras.inGameName}`;
    }
    if (this.steamExtras.statusText.length > 0) {
      return this.steamExtras.statusText;
    }
    if (this.steamExtras.onlineState === 'online') {
      return '当前在线';
    }
    return this.steamExtras.onlineState === 'offline' ? '当前离线' : 'Steam 已连接';
  }

  private steamOnlineColor(): string {
    if (this.steamExtras.inGameName.length > 0 || this.steamExtras.onlineState === 'in-game') {
      return '#90BA3C';
    }
    if (this.steamExtras.onlineState === 'online') {
      return '#57CBDE';
    }
    return 'rgba(255,255,255,0.5)';
  }

  /** 与 Steam 等级配色接近：每 10 级换色。 */
  private steamLevelColor(): string {
    const colors: string[] = ['#9B9B9B', '#C02942', '#D95B43', '#FECC23', '#467A3C', '#4E8DDA', '#7652C9',
      '#C252C9', '#542437', '#997C52'];
    return colors[Math.floor(this.steamProfileLevel / 10) % colors.length];
  }

  private steamHeroMetaText(): string {
    const parts: string[] = [];
    if (this.steamExtras.memberSince.length > 0) {
      parts.push(`加入于 ${this.steamExtras.memberSince}`);
    }
    if (this.steamExtras.location.length > 0) {
      parts.push(this.steamExtras.location);
    }
    parts.push(`ID ${this.steamId}`);
    return parts.join(' · ');
  }

  private steamProfileSummary(): string {
    const parts: string[] = ['Steam 已连接'];
    if (this.steamProfileLevel > 0) {
      parts.push(`Lv.${this.steamProfileLevel}`);
    }
    if (this.steamBadgeCount > 0) {
      parts.push(`${this.steamBadgeCount} 枚徽章`);
    }
    parts.push('订阅与收藏入口');
    return parts.join(' · ');
  }

  private resetSteamAssetFailures(): void {
    this.steamBackgroundFailed = false;
    this.steamBackgroundVideoFailed = false;
    this.steamAvatarLoadFailed = false;
    this.steamAvatarFrameLoadFailed = false;
    this.steamBadgeImageFailures = [];
  }

  private steamBadgeImageFailed(imageUrl: string): boolean {
    return imageUrl.length > 0 && this.steamBadgeImageFailures.indexOf(imageUrl) >= 0;
  }

  private markSteamBadgeImageFailed(imageUrl: string): void {
    if (!this.isActive || imageUrl.length === 0 || this.steamBadgeImageFailed(imageUrl)) {
      return;
    }
    this.steamBadgeImageFailures = this.steamBadgeImageFailures.concat([imageUrl]);
  }

  @Builder quickSheetContent(): void {
    Column() {
      Row() {
        SymbolGlyph($r('sys.symbol.moon_fill')).fontSize(20).fontColor([this.pal().text])
        Text(this.tr('深色模式')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 8 })
        Toggle({ type: ToggleType.Switch, isOn: this.theme === 'dark' })
          .contentModifier(liquidSwitch(this.accentColor))
          .selectedColor(this.accentColor)
          .enabled(!this.followSystem)
          .onChange((on: boolean) => {
            if (!this.followSystem) {
              this.applyManualTheme(on);
            }
        })
          .scale({ x: 0.92, y: 0.92 })
      }.width('100%').height(60).padding({ left: 20, right: 20 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`深色模式，${this.theme === 'dark' ? '已开启' : '已关闭'}${this.followSystem ? '，跟随系统已开启' : ''}`))
      Row() {
        SymbolGlyph($r('sys.symbol.gearshape_fill')).fontSize(20).fontColor([this.pal().text])
        Text(this.tr('完整设置')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text).layoutWeight(1).margin({ left: 8 })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(20).fontColor([this.pal().text3])
      }.width('100%').height(60).padding({ left: 20, right: 20 })
        .accessibilityGroup(true)
        .accessibilityText(this.tr('完整设置，点击打开设置页'))
      .onClick(() => { this.closeSettingsSheet(); this.tabsCtrl.changeIndex(TAB_SETTINGS); })
    }
    .borderRadius(22).backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .padding({ top: 8, bottom: 8 }).margin({ left: 20, right: 20 })
  }

  @Builder accentSheetContent(): void {
    ColorPickerSheet({
      showTitle: false,
      onColorChange: (hex: string) => {
        this.setAccent(hex);
      }
    })
  }

  @Builder haloSheetContent(): void {
    Column() {
      Row() {
        Blank()
        Column()
          .width(36)
          .height(36)
          .borderRadius(12)
          .backgroundColor(this.haloColor)
          .border({ width: 2, color: this.pal().cardBorder, style: BorderStyle.Solid })
      }
      .width('100%')
      .padding({ left: 24, right: 24 })
      .margin({ bottom: 14 })

      Grid() {
        ForEach(this.haloPresets, (hex: string) => {
          GridItem() {
            Column()
              .width(48)
              .height(48)
              .borderRadius(14)
              .backgroundColor(hex)
              .border({
                width: this.haloColor === hex ? 3 : 0.5,
                color: this.haloColor === hex ? this.pal().text : this.pal().cardBorder,
                style: BorderStyle.Solid,
              })
              .accessibilityGroup(true)
              .accessibilityText(this.tr(`光晕颜色 ${hex}${this.haloColor === hex ? '，已选中' : '，点击选择'}`))
              .onClick(() => this.setHalo(hex))
          }
        })
      }
      .columnsTemplate('1fr 1fr 1fr 1fr')
      .rowsGap(14)
      .columnsGap(8)
      .height(300)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  @Builder backgroundSheetContent(): void {
    Column() {
      Text(this.tr('界面背景只影响卡片与底栏光感的自适应判断，不会修改已下载壁纸内容。'))
        .fontSize(13)
        .fontColor(this.pal().text3)
        .width('100%')
        .padding({ left: 24, right: 24 })
        .margin({ bottom: 16 })

    Grid() {
      ForEach(this.interfaceBackgroundChoices, (hex: string) => {
        GridItem() {
          Column()
            .width(52)
            .height(52)
            .borderRadius(16)
            .backgroundColor(hex)
            .border({
              width: this.interfaceBackgroundColor === hex ? 3 : 0.5,
              color: this.interfaceBackgroundColor === hex ? this.accentColor : this.pal().cardBorder,
              style: BorderStyle.Solid,
            })
            .accessibilityGroup(true)
            .accessibilityText(this.tr(`界面背景 ${hex}${this.interfaceBackgroundColor === hex ? '，已选中' : '，点击选择'}`))
            .onClick(() => this.setInterfaceBackground(hex))
        }
      })
    }
    .columnsTemplate('1fr 1fr 1fr 1fr')
    .rowsGap(14)
    .columnsGap(8)
    .height(220)
    .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  @Builder apiSheetContent(): void {
    Column() {
      Text(this.tr('填写 FastAPI 后端地址，例如 http://10.0.2.2:8000'))
        .fontSize(13)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ bottom: 12 })
      TextInput({ text: this.apiBaseUrlDraft, placeholder: this.tr('http://10.0.2.2:8000') })
        .height(48)
        .fontSize(15)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(this.pal().surface)
        .borderRadius(12)
        .padding({ left: 14, right: 14 })
        .onChange((value: string) => {
          this.apiBaseUrlDraft = value;
          this.settingsValidationError = '';
        })
      if (this.settingsValidationError.length > 0) {
        Text(this.tr(this.settingsValidationError))
          .fontSize(12)
          .fontColor(this.pal().danger)
          .width('100%')
          .margin({ top: 8 })
      }
      Button(this.tr('保存'))
        .height(46)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().onPrimary)
        .backgroundColor(this.accentColor)
        .borderRadius(12)
        .width('100%')
        .margin({ top: 16 })
        .accessibilityText(this.tr('保存后端地址'))
        .onClick(() => this.saveApiBaseUrl())
    }
    .width('100%')
    .padding({ left: 24, right: 24 })
  }

  @Builder steamSourceSheetContent(): void {
    Column() {
      Text(this.tr('默认使用 Steam 官方域名。国内无法直连时，可填入你信任的镜像或自建反代地址。'))
        .fontSize(13)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ bottom: 12 })
      TextInput({ text: this.steamCommunityBaseUrlDraft, placeholder: this.tr('https://steamcommunity.com') })
        .height(48)
        .fontSize(15)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(this.pal().surface)
        .borderRadius(12)
        .padding({ left: 14, right: 14 })
        .onChange((value: string) => {
          this.steamCommunityBaseUrlDraft = value;
          this.settingsValidationError = '';
        })
      if (this.settingsValidationError.length > 0) {
        Text(this.tr(this.settingsValidationError))
          .fontSize(12)
          .fontColor(this.pal().danger)
          .width('100%')
          .margin({ top: 8 })
      }
      Text(this.tr('应用会拼接 /workshop/browse/ 读取公开页面，不保存镜像站账号或 Cookie。'))
        .fontSize(12)
        .fontColor(this.pal().text3)
        .width('100%')
        .margin({ top: 10 })
      Button(this.tr('保存'))
        .height(46)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().onPrimary)
        .backgroundColor(this.accentColor)
        .borderRadius(12)
        .width('100%')
        .margin({ top: 16 })
        .accessibilityText(this.tr('保存 Workshop 访问源'))
        .onClick(() => this.saveSteamCommunityBaseUrl())
    }
    .width('100%')
    .padding({ left: 24, right: 24 })
  }

  @Builder aboutSheetContent(): void {
    Column() {
      SymbolGlyph($r('sys.symbol.info_circle_fill'))
        .fontSize(36)
        .fontColor([this.accentColor])
        .margin({ bottom: 12 })
      Text(this.tr('Waleno 鸿蒙客户端'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
      Text(`${this.tr('版本 ')}${APP_RELEASE_VERSION}`)
        .fontSize(13)
        .fontColor(this.pal().text3)
        .margin({ top: 6 })
      Text(this.tr('当前阶段重点是浏览、登录用户库和本地预览验证。公开 Workshop 浏览默认由客户端访问 Steam Community；后端只作为可选兜底。'))
        .fontSize(13)
        .fontColor(this.pal().text2)
        .textAlign(TextAlign.Center)
        .margin({ top: 18 })
        .padding({ left: 20, right: 20 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }


  @Builder proxyConnectionStatusCard(): void {
    this.proxyConnectionInlineStatusCard()
  }

  /** 加速主卡：状态图标、状态文字与开关合在一张卡里，开启时整卡带主题色光晕。 */
  @Builder proxyConnectionInlineStatusCard(): void {
    Row() {
      Stack() {
        Column()
          .width(46)
          .height(46)
          .borderRadius(23)
          .backgroundColor(this.proxyEnabled ? hexToRgba(this.accentColor, 0.22) : this.pal().surface)
        SymbolGlyph(this.proxyEnabled ? $r('sys.symbol.bolt_fill') : $r('sys.symbol.lock_shield_fill'))
          .fontSize(22)
          .fontColor([this.proxyErrorText.length > 0 ? this.pal().danger
            : (this.proxyEnabled ? this.accentColor : this.pal().text3)])
      }
      .width(46)
      .height(46)

      Column() {
        Text(this.tr(this.proxyChanging ? (this.proxyTransitionLabel.length > 0 ? this.proxyTransitionLabel : '正在切换…') : this.proxyStatusText))
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
        Text(this.tr(this.proxyRuntimeDetailText()))
          .fontSize(12)
          .fontColor(this.proxyErrorText.length > 0 ? this.pal().danger
            : (this.proxyEnabled ? this.pal().accentText : this.pal().text3))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12, right: 8 })

      Toggle({ type: ToggleType.Switch, isOn: this.proxyEnabled })
        .contentModifier(liquidSwitch(this.accentColor))
        .selectedColor(this.accentColor)
        .enabled(!this.proxyChanging && (this.proxyEnabled ||
          (this.proxySubscriptionCount > 0 && this.proxyNodeName !== '未选择')))
        .onChange((on: boolean) => this.onProxyToggleChange(on))
        .accessibilityText(this.tr(`启用加速，${this.proxyEnabled ? '已开启' : '已关闭'}，${this.proxyToggleHintText()}`))
    }
    .width('100%')
    .padding({ left: 14, right: 10, top: 14, bottom: 14 })
    .borderRadius(20)
    .linearGradient({
      direction: GradientDirection.Right,
      colors: this.proxyEnabled
        ? [[hexToRgba(this.accentColor, this.theme === 'light' ? 0.14 : 0.22), 0], [hexToRgba(this.accentColor, 0.04), 1]]
        : [[this.proxyStatusAnimatedStyle(), 0], [this.proxyStatusAnimatedStyle(), 1]],
    })
    .border({ width: 1, color: this.proxyEnabled ? hexToRgba(this.accentColor, 0.35) : this.pal().cardBorder, style: BorderStyle.Solid })
    .scale({ x: this.proxyStatusTransitionScale(), y: this.proxyStatusTransitionScale() })
    .animation({ duration: AppMotion.status, curve: Curve.Friction })
    .accessibilityGroup(false)
  }

  @Builder proxySubscriptionActionGrid(): void {
    Row() {
      this.proxySubscriptionActionCard(
        '添加订阅',
        'URL 导入配置',
        $r('sys.symbol.plus_circle_fill'),
        () => this.openProxySubscriptionAddSheet(),
      )
      Blank().width(10)
      this.proxySubscriptionManageCard()
    }
    .width('100%')
    .height(124)
    .padding({ left: 16, right: 16, top: 10, bottom: 8 })
  }

  /** 管理订阅入口独立构建：直接在内部读取 this.proxySubscriptionCount，避免 @Builder 按值传参导致数量不刷新。 */
  @Builder proxySubscriptionManageCard(): void {
    Column() {
      Row() {
        SymbolGlyph($r('sys.symbol.arrow_down_to_line'))
          .fontSize(20)
          .width(24)
          .height(24)
          .fontColor([this.pal().accentText])
        Blank()
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .width(24)
          .height(24)
          .fontColor([this.pal().text3])
      }
      .width('100%')
      .height(28)
      .alignItems(VerticalAlign.Center)
      Text(this.tr('管理订阅'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().text)
        .width('100%')
        .margin({ top: 7 })
      Text(this.tr(`${this.proxySubscriptionCount} 个配置`))
        .fontSize(11)
        .fontColor(this.pal().text3)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 3 })
    }
    .height(106)
    .layoutWeight(1)
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .borderRadius(22)
    .accessibilityText(this.tr(`管理订阅，${this.proxySubscriptionCount} 个配置`))
    .onClick(() => this.openProxySubscriptionManageSheet())
  }

  @Builder proxySubscriptionActionCard(title: string, subtitle: string, icon: Resource, action: () => void): void {
    Column() {
      Row() {
        SymbolGlyph(icon)
          .fontSize(20)
          .width(24)
          .height(24)
          .fontColor([this.accentColor])
        Blank()
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .width(24)
          .height(24)
          .fontColor([this.pal().text3])
      }
      .width('100%')
      .height(28)
      .alignItems(VerticalAlign.Center)
      Text(this.tr(title))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().text)
        .width('100%')
        .margin({ top: 7 })
      Text(this.tr(subtitle))
        .fontSize(11)
        .fontColor(this.pal().text3)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 3 })
    }
    .height(106)
    .layoutWeight(1)
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .borderRadius(22)
    .accessibilityText(this.tr(`${title}，${subtitle}`))
    .onClick(() => action())
  }

  @Builder compactCurrentProxyNodeCard(): void {
    this.narrowCurrentProxyNodeCard()
  }

  @Builder narrowCurrentProxyNodeCard(): void {
    Row() {
      Column() {
        Text(this.tr(`当前节点 · ${this.currentProxyNodeMetaText()}`))
          .fontSize(10)
          .fontColor(this.pal().text3)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.proxyNodeName === '未选择' ? this.tr('未选择') : this.proxyNodeName)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(28)
          .height(28)
          .borderRadius(14)
          .backgroundColor(this.proxyNodeName === '未选择' ? 'rgba(0,0,0,0)' : this.accentColor)
          .border({
            width: 2,
            color: this.proxyNodeName === '未选择' ? this.pal().cardBorder : this.accentColor,
            style: BorderStyle.Solid,
          })
        if (this.proxyNodeName !== '未选择') {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(16)
            .fontColor([this.pal().onPrimary])
        } else {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([this.pal().text3])
        }
      }
      .width(32)
      .height(32)
      .margin({ left: 10 })
    }
    .width('86%')
    .height(56)
    .padding({ left: 12, right: 12 })
    .margin({ top: 8, bottom: 8 })
    .backgroundColor(this.proxyNodeName === '未选择' ? this.pal().surface : 'rgba(0,0,0,0)')
    .border({ width: 1, color: this.proxyNodeName === '未选择' ? this.pal().cardBorder : this.accentColor, style: BorderStyle.Solid })
    .borderRadius(18)
    .accessibilityGroup(true)
    .accessibilityText(this.tr(this.proxyNodeName === '未选择'
      ? '当前节点，未选择，点击选择代理节点'
      : `当前节点，${this.currentProxyNodeMetaText()}，${this.proxyNodeName}，点击更换代理节点`))
    .onClick(() => this.openSettingsSheet(SETTINGS_SHEET_PROXY_NODE))
  }

  @Builder currentProxyNodeCard(): void {
    this.compactCurrentProxyNodeCard()
  }

  // ==================== 代理加速面板 ====================

  @Builder proxySheetContent(): void {
    Column() {
      // 状态指示
      Row() {
        SymbolGlyph(this.proxyEnabled ? $r('sys.symbol.checkmark_shield_fill') : $r('sys.symbol.lock_shield_fill'))
          .fontSize(28)
          .fontColor([this.proxyEnabled ? this.pal().success : this.pal().text3])
        Column() {
          Text(this.tr(this.proxyStatusText))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
          Text(this.proxyEnabled ? `${this.tr('节点')}: ${this.proxyNodeName}` : this.tr('订阅节点由用户自备'))
            .fontSize(12)
            .fontColor(this.pal().text3)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .padding({ left: 12 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 16, bottom: 20 })

      if (this.proxyErrorText.length > 0) {
        Text(this.tr(this.proxyErrorText))
          .fontSize(12)
          .fontColor(this.pal().danger)
          .width('100%')
          .padding({ left: 24, right: 24, bottom: 12 })
      }

      // 订阅按钮
      Row() {
        Button() {
          Row() {
              SymbolGlyph($r('sys.symbol.plus_circle_fill'))
                .fontSize(18)
                .fontColor([this.pal().onPrimary])
              Text(this.tr('添加订阅'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.pal().onPrimary)
                .margin({ left: 8 })
          }
          .justifyContent(FlexAlign.Center)
        }
        .height(48)
        .backgroundColor(this.accentColor)
        .borderRadius(12)
        .layoutWeight(1)
        .accessibilityText(this.tr('添加代理订阅'))
        .onClick(() => {
          this.openProxySubscriptionAddSheet();
        })
      }
      .width('100%')
      .padding({ left: 24, right: 24, bottom: 12 })

      // 选择节点按钮
      Row() {
        Button() {
          Row() {
            SymbolGlyph($r('sys.symbol.list_bullet'))
              .fontSize(18)
              .fontColor([this.pal().text2])
            Text(this.tr('选择节点'))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.pal().text2)
              .margin({ left: 8 })
          }
          .justifyContent(FlexAlign.Center)
        }
        .height(48)
        .backgroundColor(this.pal().card)
        .border({ width: 1, color: this.pal().cardBorder, style: BorderStyle.Solid })
        .borderRadius(12)
        .layoutWeight(1)
        .accessibilityText(this.tr('选择代理节点'))
        .onClick(() => {
          this.openSettingsSheet(SETTINGS_SHEET_PROXY_NODE);
        })
      }
      .width('100%')
      .padding({ left: 24, right: 24 })

      Blank().height(24)
    }
    .width('100%')
  }

  private async onProxyToggleChange(enabled: boolean): Promise<void> {
    if (!this.isActive || this.appInBackground || this.proxyChanging) {
      return;
    }
    // Toggle 的 isOn 被程序更新（如启动时自动恢复加速后刷新状态）也会回调 onChange；
    // 与实际运行态一致时忽略，避免把刚启动好的内核再重启一遍、打断正在加载的页面。
    const running: boolean = proxyRuntimeService.getSnapshot().status === ProxyRuntimeStatus.Running &&
      AppStorage.get<boolean>('proxyEnabled') === true;
    if (enabled === running) {
      return;
    }
    const requestSequence: number = this.proxySettingsSequence + 1;
    this.proxySettingsSequence = requestSequence;
    this.proxyChanging = true;
    this.proxyTransitionLabel = enabled ? '正在启动…' : '正在关闭…';
    try {
      let snapshot: ProxyRuntimeSnapshot;
      if (enabled) {
        await proxyLifecycleService.setUserEnabledIntent(true);
        snapshot = await proxyRuntimeService.startSelectedNode();
        // startSelectedNode() 对“未配置节点/配置无效”等可预期失败会返回
        // Failed 快照而不是抛异常；这时也必须撤销自动恢复意图，避免每次回前台重复失败。
        if (snapshot.status === ProxyRuntimeStatus.Failed) {
          await proxyLifecycleService.setUserEnabledIntent(false);
        }
      } else {
        await proxyLifecycleService.setUserEnabledIntent(false);
        snapshot = await proxyRuntimeService.stop();
      }
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      this.applyProxySnapshot(snapshot);
      await this.loadCurrentProxyNodeSummary(requestSequence);
    } catch (_e) {
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      // 启动失败不保留自动恢复意图，避免每次回到前台都重复触发失败。
      try {
        await proxyLifecycleService.setUserEnabledIntent(false);
      } catch (_intentError) {
        // 运行态错误仍需回传给页面，偏好写入失败不覆盖真实错误。
      }
      try {
        const snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService.loadSnapshot();
        if (!this.isCurrentProxySettings(requestSequence)) {
          return;
        }
        this.applyProxySnapshot(snapshot);
        await this.loadCurrentProxyNodeSummary(requestSequence);
      } catch (_snapshotError) {
        this.proxyErrorText = '代理状态无法读取，请稍后重试';
      }
    } finally {
      this.proxyTransitionLabel = '';
      this.proxyChanging = false;
    }
  }

  /** Workshop 访问源变化时重建 ArkWeb 白名单和本地代理运行态。 */
  private async refreshProxyAfterSteamSourceChange(): Promise<void> {
    if (!this.isActive || this.appInBackground || this.proxyChanging) {
      return;
    }
    const requestSequence: number = this.proxySettingsSequence + 1;
    this.proxySettingsSequence = requestSequence;
    this.proxyChanging = true;
    this.proxyTransitionLabel = '正在同步访问源…';
    try {
      const snapshot: ProxyRuntimeSnapshot = await proxyRuntimeService.restartSelectedNode();
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      this.applyProxySnapshot(snapshot);
      if (snapshot.status === ProxyRuntimeStatus.Failed) {
        try {
          await proxyLifecycleService.setUserEnabledIntent(false);
        } catch (_intentError) {
          // 运行态错误优先展示给用户，自动恢复意图写入失败不覆盖真实原因。
        }
        this.proxyErrorText = snapshot.lastErrorMessage.length > 0
          ? `访问源已保存；${snapshot.lastErrorMessage}`
          : '访问源已保存，但加速重启失败，请检查节点';
      } else {
        this.proxyErrorText = '';
        await this.loadCurrentProxyNodeSummary(requestSequence);
      }
    } catch (_error) {
      if (this.isCurrentProxySettings(requestSequence)) {
        this.proxyEnabled = false;
        this.proxyStatusText = '启动失败';
        this.proxyErrorText = '访问源已保存，但加速重启失败，请检查节点';
        try {
          await proxyLifecycleService.setUserEnabledIntent(false);
        } catch (_intentError) {
          // 失败态已经展示，偏好写入失败不覆盖页面状态。
        }
      }
    } finally {
      if (requestSequence === this.proxySettingsSequence) {
        this.proxyTransitionLabel = '';
        this.proxyChanging = false;
      }
    }
  }

  private async handleProxySubscriptionImported(result: ProxySubscriptionImportResult): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    if (!result.ok) {
      this.proxyErrorText = result.message;
      hilog.warn(0x0000, 'Proxy', `proxy subscription import failed: ${result.code}`);
      // 失败也重新读取：订阅数量、节点和状态以存储为准，避免卡片显示过期的“0 个配置”。
      await this.loadProxySettings();
      return;
    }
    this.proxyErrorText = '';
    await this.loadProxySettings();
    hilog.info(0x0000, 'Proxy', 'proxy subscription imported');
  }

  private async handleProxyNodeSelected(node: ProxyNodePublic): Promise<void> {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    const requestSequence: number = this.proxySettingsSequence + 1;
    this.proxySettingsSequence = requestSequence;
    this.proxyNodeName = node.name;
    this.proxyNodeType = node.type.toUpperCase();
    this.proxyNodeDelayText = this.formatProxyNodeDelay(node.delayMs);
    this.proxyNodeSubscriptionName = String(node.subscriptionName ?? '');
    try {
      await proxyConfigStore.setSelectedNodeId(node.id);
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      const runtimeSnapshot: ProxyRuntimeSnapshot = await proxySubscriptionService.applySelectedNode(
        node.runtimeName ?? node.name,
      );
      if (!this.isCurrentProxySettings(requestSequence)) {
        return;
      }
      if (runtimeSnapshot.status === ProxyRuntimeStatus.Failed) {
        await proxyLifecycleService.setUserEnabledIntent(false);
      }
      this.applyProxySnapshot(runtimeSnapshot);
      hilog.info(0x0000, 'Proxy', 'proxy node selected');
    } catch (_error) {
      if (this.isCurrentProxySettings(requestSequence)) {
        this.proxyErrorText = '节点切换失败，请稍后重试';
        this.proxyStatusText = '启动失败';
        this.proxyEnabled = false;
      }
      hilog.warn(0x0000, 'Proxy', 'proxy node selection failed');
    }
  }
  // ==================== 订阅编辑内容 ====================
  @Builder proxySubAddSheetContent(): void {
    ProxySubscriptionAddSheet({
      onImported: (result: ProxySubscriptionImportResult) => {
        this.handleProxySubscriptionImported(result);
      },
    })
  }

  @Builder proxySubManageSheetContent(): void {
    ProxySubscriptionManageSheet({
      onChanged: () => {
        this.loadProxySettings();
      },
    })
  }

  // ==================== 节点选择内容 ====================
  @Builder proxyNodeSheetContent(): void {
    ProxyNodeSheet({
      showTitle: false,
      selectedNodeName: this.proxyNodeName === '未选择' ? '' : this.proxyNodeName,
      // 面板按内容高度：扣除标题、筛选、状态行后给列表留出可用高度，Pad/PC 居中弹窗也不裁切。
      listMaxHeight: Math.max(180, Math.min(430, this.settingsViewportHeight * 0.85 - 300)),
      onSelect: (node: ProxyNodePublic) => {
        this.handleProxyNodeSelected(node);
      },
    })
  }

  // ==================== Steam 账号 ====================
  private setCardImageStyle(style: string): void {
    this.cardImageStyle = style;
    this.persistPref('cardImageStyle', style);
  }

  /**
   * 资料背景层：有个人资料背景图时铺图，否则用与头卡一致的渐变。
   * blurRadius 大于 0 时模糊，用于账号面板的沉浸底图，让头卡里的清晰图仍是主角。
   */
  @Builder
  steamBackdropImage(blurRadius: number): void {
    if (this.steamLoginStatus === '已登录' && this.steamExtras.backgroundUrl.length > 0 && !this.steamBackgroundFailed) {
      Image(this.steamExtras.backgroundUrl)
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .blur(blurRadius)
        .onError((): void => {
          this.steamBackgroundFailed = true;
        })
    } else {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 135,
          colors: [[hexToRgba(this.accentColor, 0.55), 0], ['#1B2838', 0.75], ['#171A21', 1]],
        })
    }
  }

  /**
   * Steam 账号面板的沉浸布局：资料底图铺满整张弹窗，顶部与底部是同一张图，没有白色截断块；
   * 标题与关闭按钮浮在图上，内容在同一底图上滚动，底部留出安全区。
   */
  /**
   * 账号面板底图（截取铺满）。开关开启：用 Steam 资料背景，动态背景优先循环播放视频，否则用静态图或渐变；
   * 开关关闭：用应用底色。两种情况下内容都是沉浸布局，没有白色截断块。
   */
  @Builder
  steamSheetBackdrop(): void {
    if (this.steamImmersiveBackground) {
      // 底层始终是静态背景（海报帧或渐变），视频加载失败时仍有背景；动态视频循环播放在其上。
      Stack() {
        this.steamBackdropImage(0)
        if (this.steamLoginStatus === '已登录' && this.steamExtras.backgroundVideoUrl.length > 0 &&
          !this.steamBackgroundVideoFailed) {
          Video({ src: this.steamExtras.backgroundVideoUrl, previewUri: this.steamExtras.backgroundUrl,
            controller: this.steamBgVideoController })
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .autoPlay(true)
            .loop(true)
            .muted(true)
            .controls(false)
            .onError((): void => {
              this.steamBackgroundVideoFailed = true;
            })
        }
      }
      .width('100%')
      .height('100%')
    } else {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.pal().bg)
    }
  }

  /**
   * 头像挂件（APNG 动图）：WebView 载入一个只含挂件图片的透明 HTML 页，基础地址指向 Steam CDN，
   * 由 WebView 原生播放动画。页面不包含脚本，也不拼接任何账号文本。
   */
  @Builder
  steamAvatarFrameAnimated(): void {
    Web({ src: 'about:blank', controller: this.steamFrameWebController })
      .width(78)
      .height(78)
      .backgroundColor(Color.Transparent)
      .javaScriptAccess(false)
      .domStorageAccess(false)
      .fileAccess(false)
      .databaseAccess(false)
      .hitTestBehavior(HitTestMode.None)
      .onPageEnd((event) => {
        // 只在初始空白页加载完成后载入挂件页，避免初始导航覆盖刚载入的内容。
        if (event.url.indexOf('about:blank') === 0) {
          this.loadSteamAvatarFrameHtml();
        }
      })
      .accessibilityText(this.tr('Steam 头像挂件'))
  }

  /** 挂件地址变化时重新载入挂件页面。 */
  private onSteamAvatarFrameChange(): void {
    this.loadSteamAvatarFrameHtml();
  }

  private escapeHtmlAttr(value: string): string {
    return value
      .replace(/&/g, '&amp;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;');
  }

  private loadSteamAvatarFrameHtml(): void {
    const frameUrl: string = this.steamAvatarFrameUrl;
    const allowedCdnPattern: RegExp = /^https:\/\/[a-z0-9.-]+\.(steamstatic\.com|akamaihd\.net)\/[^\s"'<>]+$/;
    if (!allowedCdnPattern.test(frameUrl)) {
      return;
    }
    const safeUrl: string = this.escapeHtmlAttr(frameUrl);
    const html: string = '<!doctype html><html><head><meta charset="utf-8"><style>' +
      'html,body{margin:0;background:transparent!important;overflow:hidden}' +
      'img{display:block;width:100%;height:100%;object-fit:contain}' +
      '</style></head><body><img src="' + safeUrl + '"></body></html>';
    try {
      this.steamFrameWebController.loadData(html, 'text/html', 'UTF-8', 'https://shared.fastly.steamstatic.com/');
    } catch (_error) {
      // 控制器尚未挂载时，会在 onControllerAttached 中重新载入。
    }
  }

  @Builder
  steamAccountImmersiveSheet(): void {
    Stack({ alignContent: Alignment.Top }) {
      this.steamSheetBackdrop()
      // 开启 Steam 背景时压暗顶部与底部，保证浮动标题和底部内容在任何资料背景上都可读。
      if (this.steamImmersiveBackground) {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [['rgba(0,0,0,0.45)', 0], ['rgba(0,0,0,0.2)', 0.35], ['rgba(0,0,0,0.78)', 1]],
          })
      }

      // 内容从弹窗顶部开始滚动，标题浮在内容之上：滚动内容从标题下方穿过，没有硬切边界。
      Scroll() {
        Column() {
          this.steamAccountSheetContent()
        }
        .width('100%')
        // 顶部留出标题栏的高度，静止时第一张卡片仍在标题下方；底部留出安全区。
        .padding({ top: 84, bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)

      // 顶部压暗渐变：滚动内容从标题下方穿过时逐渐变暗，白色标题在白色卡片上仍清晰可读，边界也不再生硬。
      Column()
        .width('100%')
        .height(132)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: this.steamImmersiveBackground
            ? [['rgba(0,0,0,0.6)', 0], ['rgba(0,0,0,0)', 1]]
            : [[hexToRgba(this.pal().bg, 0.95), 0], [hexToRgba(this.pal().bg, 0), 1]],
        })
        .hitTestBehavior(HitTestMode.Transparent)

      // 标题栏是透明覆盖层：不占布局高度，点击穿透到滚动内容，只有叉号可点。
      Row() {
        Text(this.tr('Steam 账号'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.steamImmersiveBackground ? '#FFFFFF' : this.pal().text)
          .layoutWeight(1)
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(18)
            .fontColor([this.steamImmersiveBackground ? '#FFFFFF' : this.pal().text])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .accessibilityText(this.tr('关闭 Steam 账号面板'))
        .onClick(() => this.closeSettingsSheet())
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 22, bottom: 16 })
      .hitTestBehavior(HitTestMode.Transparent)

      if (this.steamLogoutConfirming) {
        this.steamLogoutConfirmOverlay()
      }
    }
    .width('100%')
    .clip(true)
    .borderRadius({ topLeft: 24, topRight: 24 })
  }

  /** 退出 Steam 账号的确认层：遮罩 + 底部操作面板，与个人页的退出确认样式一致；点遮罩即取消。 */
  @Builder
  steamLogoutConfirmOverlay(): void {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(0,0,0,0.45)')
        .onClick((): void => {
          this.steamLogoutConfirming = false;
        })

      Column() {
        ActionSheet({
          title: '退出 Steam 账号',
          message: '退出后需要重新登录才能访问订阅、收藏和购买记录。',
          confirmLabel: '退出',
          confirmDanger: true,
          cancelLabel: '取消',
          onConfirm: (): void => {
            this.steamLogoutConfirming = false;
            this.logoutSteamAccount();
          },
          onCancel: (): void => {
            this.steamLogoutConfirming = false;
          },
        })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.End)
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
  }

  @Builder steamAccountSheetContent(): void {
    Column() {
      Column() {
        this.steamProfileHero()

        if (this.steamStateError.length > 0) {
          Button(this.tr('重新读取状态'))
            .type(ButtonType.Capsule)
            .fontSize(15)
            .fontColor(this.pal().onPrimary)
            .height(48)
            .width('100%')
            .backgroundColor(this.accentColor)
            .margin({ top: 14 })
            .accessibilityText(this.tr('重新读取 Steam 登录状态'))
            .onClick(() => this.refreshSteamAccountState())
        } else if (this.steamLoginStatus === '未登录') {
          Button() {
            Row() {
              SymbolGlyph($r('sys.symbol.key_fill'))
                .fontSize(18)
                .fontColor([this.pal().onPrimary])
              Text(this.tr('登录 Steam'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.pal().onPrimary)
                .margin({ left: 8 })
            }
            .justifyContent(FlexAlign.Center)
          }
          .type(ButtonType.Capsule)
          .height(48)
          .width('100%')
          .backgroundColor(this.accentColor)
          .margin({ top: 14 })
          .accessibilityText(this.tr('登录 Steam'))
          .onClick(() => this.openSteamLoginSheetFromSettings())
        }

        if (this.steamLoginStatus === '已登录' && this.steamStateError.length === 0) {
          if (this.steamProfileCounts().length > 0) {
            this.steamStatsGrid()
          }
          if (this.steamExtras.recentGames.length > 0) {
            this.steamRecentGamesCard()
          }
          if (this.steamBadgeCount > 0 || this.steamBadges.length > 0) {
            this.steamBadgeSummary();
          }
          this.steamAccountStatusRow()
          if (this.steamExtras.summary.length > 0) {
            Text(this.tr(this.steamExtras.summary))
              .fontSize(13)
              .lineHeight(20)
              .fontColor(this.pal().text2)
              .width('100%')
              .padding(14)
              .borderRadius(18)
              .backgroundColor(this.pal().card)
              .margin({ top: 12 })
              .maxLines(6)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }

        Text(this.tr('Steam 内容'))
          .fontSize(13)
          .fontColor(this.pal().text2)
          .width('100%')
          .padding({ left: 6 })
          .margin({ top: 20, bottom: 8 })
        Column() {
          this.steamLibraryEntry(
            $r('sys.symbol.list_bullet'),
            '我的订阅',
            '查看已订阅的 Workshop 壁纸',
            true,
            false,
            'pages/SubscriptionsPage',
          )
          this.steamLibraryEntry(
            $r('sys.symbol.star_fill'),
            '我的收藏',
            '查看收藏夹中的壁纸',
            true,
            false,
            'pages/FavoritesPage',
          )
          this.steamLibraryEntry(
            $r('sys.symbol.doc_plaintext'),
            '最近浏览',
            '打开最近查看过的 Workshop 内容',
            false,
            false,
            'pages/RecentWallpapersPage',
          )
          this.steamLibraryEntry(
            $r('sys.symbol.cloud_fill'),
            '已购买',
            '查看已购买的壁纸内容',
            true,
            true,
            'pages/PurchasedPage',
          )
        }
        .width('100%')
        .backgroundColor(this.pal().card)
        .borderRadius(20)
        .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
        .clip(true)

        if (this.steamLoginStatus === '已登录' && this.steamStateError.length === 0) {
          Button(this.tr(this.steamLoggingOut ? '正在退出…' : '退出登录'))
            .type(ButtonType.Capsule)
            .fontSize(15)
            .fontColor(this.pal().danger)
            .height(48)
            .width('100%')
            .backgroundColor(hexToRgba(this.pal().danger, 0.10))
            .margin({ top: 20 })
            .enabled(!this.steamLoggingOut)
            .accessibilityText(this.tr(this.steamLoggingOut ? '正在退出 Steam 账号' : '退出 Steam 账号'))
            .onClick(() => {
              // 先进入二次确认；真正清除本地身份在确认层的“退出”里执行。
              this.steamLogoutConfirming = true;
            })
        }

        Text(this.tr('资料来自 Steam 公开个人资料；会话仅供本机用户库使用，密码、Cookie 和 Token 不会上传到后端。'))
          .fontSize(11)
          .lineHeight(16)
          .fontColor(this.pal().text3)
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 12 })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })

      Blank().height(32)
    }
    .width('100%')
  }

  /** 资料头卡：个人资料背景 + 头像挂件 + 昵称、在线状态、等级与注册时间。 */
  @Builder
  steamProfileHero(): void {
    Stack({ alignContent: Alignment.BottomStart }) {
      this.steamBackdropImage(0)
      // 底部压暗，保证白字在任何背景上可读。
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['rgba(0,0,0,0.05)', 0], ['rgba(0,0,0,0.35)', 0.45], ['rgba(0,0,0,0.78)', 1]],
        })

      Column() {
        Row() {
          Stack({ alignContent: Alignment.Center }) {
            if (this.steamAvatarUrl.length > 0 && !this.steamAvatarLoadFailed) {
              Image(this.steamAvatarUrl)
                .width(64)
                .height(64)
                // 有挂件时按 Steam 样式用圆角方形，挂件才能对齐；无挂件时为圆形。
                .borderRadius(this.steamAvatarFrameUrl.length > 0 && !this.steamAvatarFrameLoadFailed ? 8 : 32)
                .clip(true)
                .objectFit(ImageFit.Cover)
                .alt('Steam 头像')
                .onError((): void => {
                  this.steamAvatarLoadFailed = true;
                })
            } else {
              Column() {
                SymbolGlyph($r('sys.symbol.gamecontroller_fill'))
                  .fontSize(32)
                  .fontColor(['rgba(255,255,255,0.9)'])
              }
              .width(64)
              .height(64)
              .borderRadius(32)
              .backgroundColor('rgba(255,255,255,0.16)')
              .justifyContent(FlexAlign.Center)
            }
            if (this.steamAvatarFrameUrl.length > 0 && !this.steamAvatarFrameLoadFailed) {
              // 挂件是 APNG 动图，ArkUI Image 只能显示首帧，这里交给 WebView 原生播放动画。
              this.steamAvatarFrameAnimated()
            }
          }
          .width(78)
          .height(78)

          Column() {
            Text(this.steamStateError.length > 0
              ? this.tr('状态读取失败')
              : this.steamLoginStatus === '已登录' ? this.steamDisplayName : this.tr('未登录 Steam'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.steamLoginStatus === '已登录' && this.steamStateError.length === 0) {
              Row() {
                Column()
                  .width(8)
                  .height(8)
                  .borderRadius(4)
                  .backgroundColor(this.steamOnlineColor())
                Text(this.tr(this.steamStatusLabel()))
                  .fontSize(12)
                  .fontColor('rgba(255,255,255,0.88)')
                  .margin({ left: 6 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .margin({ top: 6 })
            } else {
              Text(this.tr(this.steamStateError.length > 0 ? this.steamStateError : '登录后显示头像、等级、游戏与徽章'))
                .fontSize(12)
                .fontColor('rgba(255,255,255,0.78)')
                .margin({ top: 6 })
                .maxLines(2)
            }
            if (this.steamLoginStatus === '已登录' && this.steamProfileCounts().length === 0 &&
              (this.steamProfileLevel > 0 || this.steamBadgeCount > 0)) {
              Text(this.tr(this.steamProfileSummary()))
                .fontSize(11)
                .fontColor('rgba(255,255,255,0.7)')
                .margin({ top: 4 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 12 })

          if (this.steamProfileLevel > 0) {
            // Steam 风格等级圆环。
            Column() {
              Text(this.tr(`${this.steamProfileLevel}`))
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
            }
            .width(40)
            .height(40)
            .borderRadius(20)
            .justifyContent(FlexAlign.Center)
            .border({ width: 2.5, color: this.steamLevelColor(), style: BorderStyle.Solid })
            .backgroundColor('rgba(0,0,0,0.25)')
            .accessibilityText(this.tr(`Steam 等级 ${this.steamProfileLevel}`))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.steamLoginStatus === '已登录' && this.steamId.length > 0) {
          Text(this.tr(this.steamHeroMetaText()))
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.66)')
            .margin({ top: 10 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 16 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(this.steamStateError.length > 0
        ? `Steam 头像与账号信息，${this.steamStateError}`
        : this.steamLoginStatus === '已登录'
          ? `Steam 头像，${this.steamDisplayName}，${this.steamProfileSummary()}`
          : 'Steam 头像，未登录'))

      if (this.steamLoginStatus === '已登录') {
        // 右上角刷新：玻璃圆按钮。
        Column() {
          if (this.steamProfileRefreshing) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color('#FFFFFF')
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(17)
              .fontColor(['#FFFFFF'])
          }
        }
        .width(38)
        .height(38)
        .borderRadius(19)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.30)')
        .backdropBlur(16)
        .position({ x: '100%', y: 0 })
        .translate({ x: -50, y: 12 })
        .responseRegion({ x: -3, y: -3, width: 44, height: 44 })
        .accessibilityText(this.tr(this.steamProfileRefreshing ? '公开资料更新中' : '刷新 Steam 公开资料'))
        .onClick(() => this.refreshSteamProfileManually())
      }
    }
    .width('100%')
    .height(this.steamLoginStatus === '已登录' ? 196 : 150)
    .borderRadius(24)
    .clip(true)
  }

  /** 公开资料计数：游戏、好友、徽章、评测等，最多两行四列。 */
  @Builder
  steamStatsGrid(): void {
    Row() {
      ForEach(this.steamProfileCounts().slice(0, 4), (item: SteamProfileCount, index: number) => {
        Column() {
          Text(this.tr(item.value))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
          Text(this.tr(item.label))
            .fontSize(11)
            .fontColor(this.pal().text3)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        .accessibilityGroup(true)
        .accessibilityText(this.tr(`${item.label} ${item.value}`))
      }, (item: SteamProfileCount) => item.label)
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .borderRadius(20)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ top: 12 })
  }

  @Builder
  steamRecentGamesCard(): void {
    Column() {
      Row() {
        Text(this.tr('最近游玩'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Blank()
        if (this.steamExtras.recentPlaytime.length > 0) {
          Text(this.tr(this.steamExtras.recentPlaytime))
            .fontSize(11)
            .fontColor(this.pal().accentText)
        }
      }
      .width('100%')
      .margin({ bottom: 10 })

      ForEach(this.steamExtras.recentGames, (game: SteamRecentGame, index: number) => {
        Row() {
          if (game.capsuleUrl.length > 0) {
            Image(game.capsuleUrl)
              .width(104)
              .height(39)
              .borderRadius(8)
              .objectFit(ImageFit.Cover)
              .backgroundColor(this.pal().surface)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.gamecontroller_fill'))
                .fontSize(18)
                .fontColor([this.pal().text3])
            }
            .width(104)
            .height(39)
            .borderRadius(8)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(this.pal().surface)
          }
          Column() {
            Text(game.name)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.pal().text)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.tr([game.totalText, game.lastText].filter((part: string): boolean => part.length > 0).join(' · ')))
              .fontSize(11)
              .fontColor(this.pal().text3)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 12 })
        }
        .width('100%')
        .margin({ top: index === 0 ? 0 : 10 })
        .accessibilityGroup(true)
        .accessibilityText(`${game.name}${this.appLanguage === APP_LANGUAGE_EN ? ', ' : '，'}${this.tr(game.totalText)}${game.lastText.length > 0 ? (this.appLanguage === APP_LANGUAGE_EN ? ', ' : '，') + this.tr(game.lastText) : ''}`)
      }, (game: SteamRecentGame) => game.name)
    }
    .width('100%')
    .padding(14)
    .borderRadius(20)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ top: 12 })
  }

  private steamStatusChipOk(kind: string): boolean {
    if (kind === 'vac') { return !this.steamExtras.vacBanned; }
    if (kind === 'trade') { return !this.steamExtras.tradeBanned; }
    return !this.steamExtras.limitedAccount;
  }

  private steamStatusChipLabel(kind: string): string {
    if (kind === 'vac') { return this.steamExtras.vacBanned ? '有 VAC 记录' : '无 VAC 封禁'; }
    if (kind === 'trade') { return this.steamExtras.tradeBanned ? '交易受限' : '交易正常'; }
    return this.steamExtras.limitedAccount ? '受限账户' : '完整账户';
  }

  /** 账号状态：VAC、交易与受限账户；正常时显示绿色对勾，异常时红色提示。 */
  @Builder
  steamAccountStatusRow(): void {
    Row() {
      this.steamStatusChip('vac')
      this.steamStatusChip('trade')
      this.steamStatusChip('limited')
    }
    .width('100%')
    .margin({ top: 12 })
  }

  /** 按状态键内部读取 this.steamExtras，确保异步刷新公开资料后状态徽章立即更新。 */
  @Builder
  steamStatusChip(kind: string): void {
    Row() {
      SymbolGlyph(this.steamStatusChipOk(kind) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.exclamationmark_circle_fill'))
        .fontSize(13)
        .fontColor([this.steamStatusChipOk(kind) ? this.pal().success : this.pal().danger])
      Text(this.tr(this.steamStatusChipLabel(kind)))
        .fontSize(11)
        .fontColor(this.steamStatusChipOk(kind) ? this.pal().text2 : this.pal().danger)
        .margin({ left: 4 })
    }
    .layoutWeight(1)
    .height(32)
    .justifyContent(FlexAlign.Center)
    .borderRadius(16)
    .backgroundColor(this.steamStatusChipOk(kind) ? this.pal().card : hexToRgba(this.pal().danger, 0.10))
    .margin({ left: 3, right: 3 })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(this.steamStatusChipLabel(kind)))
  }

  @Builder
  steamBadgeSummary(): void {
    Column() {
      Row() {
        Text(this.tr('徽章'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Blank()
        Text(this.tr(`${this.steamBadgeTotal()} 枚`))
          .fontSize(11)
          .fontColor(this.pal().accentText)
      }
      .width('100%')
      .margin({ bottom: 8 })

      if (this.steamBadges.length > 0) {
        Scroll() {
          Row() {
            ForEach(this.steamBadges, (badge: SteamBadgeInfo) => {
              Column() {
                if (!this.steamBadgeImageFailed(badge.imageUrl)) {
                  Image(badge.imageUrl)
                    .width(48)
                    .height(48)
                    .objectFit(ImageFit.Contain)
                    .accessibilityText(badge.title)
                    .onError((): void => {
                      this.markSteamBadgeImageFailed(badge.imageUrl);
                    })
                } else {
                  SymbolGlyph($r('sys.symbol.star_fill'))
                    .fontSize(28)
                    .fontColor([this.pal().text3])
                    .width(36)
                    .height(36)
                    .accessibilityText(this.appLanguage === APP_LANGUAGE_EN
                      ? `${badge.title}, icon unavailable`
                      : `${badge.title}，图标暂不可用`)
                }
                Text(badge.title)
                  .fontSize(10)
                  .fontColor(this.pal().text3)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(64)
                  .textAlign(TextAlign.Center)
                  .margin({ top: 3 })
              }
              .width(72)
              .accessibilityGroup(true)
              .accessibilityText(badge.title)
            }, (badge: SteamBadgeInfo) => badge.imageUrl)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(72)
      } else {
        Text(this.tr('Steam 已返回徽章数量，但暂未提供徽章图标'))
          .fontSize(11)
          .fontColor(this.pal().text3)
          .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.pal().card)
    .borderRadius(20)
    .border({ width: 0.5, color: this.pal().cardBorder, style: BorderStyle.Solid })
    .margin({ top: 12 })
  }

  @Builder steamLibraryEntry(
    icon: Resource,
    title: string,
    desc: string,
    requiresLogin: boolean,
    isLast: boolean,
    routeUrl: string,
  ): void {
    Column() {
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width(34)
            .height(34)
            .borderRadius(11)
            .backgroundColor(this.pal().surface)
          SymbolGlyph(icon)
            .fontSize(19)
            .fontColor([this.pal().text])
        }
        .width(34)
        .height(34)
        Column() {
          Text(this.tr(title))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
          Text(this.tr(desc))
            .fontSize(11)
            .fontColor(this.pal().text3)
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })
        if (requiresLogin && this.steamLoginStatus !== '已登录') {
          Text(this.tr('需登录'))
            .fontSize(10)
            .fontColor(this.pal().accentText)
            .margin({ right: 6 })
        }
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .fontColor([this.pal().text3])
      }
      .width('100%')
      .height(58)
      .padding({ left: 12, right: 12 })
      .accessibilityText(this.tr(`${title}，${desc}，${requiresLogin
        ? (this.steamLoginStatus === '已登录' ? '已登录，可打开' : '需要登录 Steam')
        : '无需登录'}，点击打开`))
      if (!isLast) {
        this.divider()
      }
    }
    .width('100%')
    .onClick(() => this.openSteamLibraryEntry(routeUrl, requiresLogin))
  }

  private openSteamLibraryEntry(routeUrl: string, requiresLogin: boolean): void {
    if (!this.isActive || this.appInBackground) {
      return;
    }
    if (requiresLogin && this.steamStateError.length > 0) {
      this.refreshSteamAccountState();
      return;
    }
    if (requiresLogin && this.steamLoginStatus !== '已登录') {
      this.clearPendingSteamRouteTimer();
      this.pendingSteamLibraryRoute = this.isSteamLibraryRoute(routeUrl) ? routeUrl : '';
      this.openSteamLoginSheetFromSettings();
      return;
    }
    this.pendingSteamLibraryRoute = '';
    this.closeSettingsSheet();
    router.pushUrl({ url: routeUrl }).catch((_error: Error) => {
      hilog.warn(0x0000, TAG, 'Open Steam library route failed');
    });
  }

  private async logoutSteamAccount(): Promise<void> {
    if (!this.isActive || this.steamLoggingOut) {
      return;
    }
    this.steamLoggingOut = true;
    this.steamStateSequence += 1;
    this.clearPendingSteamRouteTimer();
    this.pendingSteamLibraryRoute = '';
    try {
      await clearLoginState();
      if (!this.isActive) {
        return;
      }
      await this.refreshSteamAccountState();
      if (this.isActive) {
        this.closeSettingsSheet();
      }
    } catch (_error) {
      if (this.isActive) {
        this.steamStateError = '退出登录失败，请重试';
      }
    } finally {
      if (this.isActive) {
        this.steamLoggingOut = false;
      }
    }
  }

  @Builder steamLoginPanel(): void {
    SteamLoginSheet({
      onLoginSuccess: (user: SteamUserInfo) => {
        this.clearPendingSteamRouteTimer();
        const pendingRoute: string = this.pendingSteamLibraryRoute;
        this.pendingSteamLibraryRoute = '';
        this.steamStateSequence += 1;
        this.steamStateError = '';
        this.steamLoginStatus = '已登录';
        this.steamDisplayName = user.displayName.length > 0 ? user.displayName : 'Steam 用户';
        this.steamAvatarUrl = user.avatarUrl;
        this.steamProfileLevel = user.profileLevel;
        this.steamBadgeCount = user.badgeCount;
        this.steamBadges = user.badges;
        this.steamAvatarFrameUrl = user.avatarFrameUrl;
        this.steamExtras = user.extras ?? emptySteamProfileExtras();
        this.resetSteamAssetFailures();
        this.steamId = user.steamId;
        this.showSteamLoginSheet = false;
        this.refreshSteamAccountState();
        if (pendingRoute.length > 0) {
          // 有待跳转的 Steam 列表路由时，不再打开账号面板后立刻关闭，等登录弹窗收起后直接跳转。
          this.pendingSteamRouteTimer = setTimeout((): void => {
            this.pendingSteamRouteTimer = -1;
            if (!this.isActive) {
              return;
            }
            this.closeSettingsSheet();
            router.pushUrl({ url: pendingRoute }).catch((_error: Error) => {
              hilog.warn(0x0000, TAG, 'Open pending Steam library route failed');
            });
          }, 360);
        } else {
          // 登录 sheet 关闭后再打开账号面板，避免两个 bindSheet 同帧叠压。
          this.pendingSteamRouteTimer = setTimeout((): void => {
            this.pendingSteamRouteTimer = -1;
            if (!this.isActive || this.showSteamLoginSheet) {
              return;
            }
            this.openSettingsSheet(SETTINGS_SHEET_STEAM_ACCOUNT);
          }, 360);
        }
      },
      onLoginCancel: () => {
        this.clearPendingSteamRouteTimer();
        this.pendingSteamLibraryRoute = '';
        this.showSteamLoginSheet = false;
      },
    })
  }

  private isSteamLibraryRoute(routeUrl: string): boolean {
    return routeUrl === 'pages/SubscriptionsPage' ||
      routeUrl === 'pages/FavoritesPage' ||
      routeUrl === 'pages/RecentWallpapersPage' ||
      routeUrl === 'pages/PurchasedPage';
  }

  // ==================== 操作引导中心 ====================
  /** 从教程入口打开指定分类；每次打开都清空搜索与展开状态。 */
  private openGuideCenter(category: string): void {
    this.guideCenterCategory = category;
    this.guideCenterQuery = '';
    this.expandedGuideLessonId = '';
    this.openSettingsSheet(SETTINGS_SHEET_GUIDE_CENTER);
  }

  /** Pad 上的教程类弹窗（引导中心、更新日志、快速认识、网络加速教程与启动引导的介绍/更新页）用更大的居中窗口，便于左右分栏。 */
  private settingsSheetIsTutorialWide(): boolean {
    return this.bp() !== 'sm' && (this.settingsSheetMode === SETTINGS_SHEET_GUIDE_CENTER ||
      this.settingsSheetMode === SETTINGS_SHEET_CHANGELOG || this.settingsSheetMode === SETTINGS_SHEET_INTRO ||
      this.settingsSheetMode === SETTINGS_SHEET_PROXY_TUTORIAL ||
      (this.settingsSheetMode === SETTINGS_SHEET_ONBOARDING &&
        (this.currentOnboardingStep() === 'intro' || this.currentOnboardingStep() === 'release')));
  }

  /** 操作引导中心与版本日志使用整屏高度，其余设置面板仍按内容高度。 */
  private settingsSheetIsTall(): boolean {
    return this.settingsSheetMode === SETTINGS_SHEET_GUIDE_CENTER || this.settingsSheetMode === SETTINGS_SHEET_CHANGELOG ||
      this.settingsSheetMode === SETTINGS_SHEET_INTRO ||
      this.settingsSheetMode === SETTINGS_SHEET_PROXY_TUTORIAL ||
      this.settingsSheetMode === SETTINGS_SHEET_FEEDBACK ||
      // 首次引导的介绍页（Swiper）需要整屏；切到能力检测页后与检测、实测弹窗一样按内容自适应。
      (this.settingsSheetMode === SETTINGS_SHEET_ONBOARDING && this.currentOnboardingStep() !== 'capability');
  }

  /** 搜索时跨所有分类匹配（传入翻译回调以支持英文搜索）；否则只列出当前分类。 */
  private guideCenterLessons(): GuideLesson[] {
    return this.guideCenterQuery.trim().length > 0
      ? guideLessonsMatching(this.guideCenterQuery, (text: string): string => this.tr(text))
      : guideLessonsFor(this.guideCenterCategory);
  }

  private guideLessonExpanded(lessonId: string): boolean {
    return this.expandedGuideLessonId === lessonId;
  }

  /** 步骤卡一次只展开一张，与设置页分组的手风琴节奏一致。 */
  private toggleGuideLesson(lessonId: string): void {
    animateTo({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn }, (): void => {
      this.expandedGuideLessonId = this.expandedGuideLessonId === lessonId ? '' : lessonId;
    });
  }

  @Builder guideCenterSheetContent(): void {
    if (this.bp() !== 'sm') {
      this.guideCenterWideSheetContent()
    } else {
      this.guideCenterSheetContentMobile()
    }
  }

  /** 当前是否处于搜索状态（搜索跨所有分类）。 */
  private guideCenterSearching(): boolean {
    return this.guideCenterQuery.trim().length > 0;
  }

  /** 切换分类：清空搜索与展开状态，内容带短暂淡入。 */
  private selectGuideCategory(category: string): void {
    animateTo({ duration: 220, curve: Curve.FastOutSlowIn }, (): void => {
      this.guideCenterCategory = category;
      this.guideCenterQuery = '';
      this.expandedGuideLessonId = '';
    });
  }

  /**
   * 分类图标：圆角方块，底色为分类主色的浅色调；选中的侧栏分类与标题图标为实心。
   * @Builder 按值传参，选中状态必须在内部读取 this 上的状态，切换分类时才会刷新。
   */
  @Builder
  private guideCategoryIcon(option: GuideCategoryOption, size: number, role: string): void {
    Column() {
      SymbolGlyph(guideSymbol(option.symbol))
        .fontSize(size * 0.5)
        .fontColor([this.guideCategoryIconFilled(option, role) ? Color.White : option.hue])
    }
    .width(size).height(size).borderRadius(size * 0.3)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.guideCategoryIconFilled(option, role) ? option.hue : hexToRgba(option.hue, 0.14))
    .animation({ duration: 220, curve: Curve.FastOutSlowIn })
  }

  /** 搜索框：放大镜 + 输入框 + 清除按钮，Pad 侧栏与手机共用一套样式。 */
  @Builder
  private guideSearchField(placeholder: string): void {
    Row() {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(16)
        .fontColor([this.pal().text3])
      TextInput({ placeholder: this.tr(placeholder), text: this.guideCenterQuery })
        .fontSize(14)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().text3)
        .backgroundColor(Color.Transparent)
        .padding({ left: 0, right: 0 })
        .layoutWeight(1)
        .margin({ left: 8 })
        .onChange((value: string): void => {
          this.guideCenterQuery = value;
          this.expandedGuideLessonId = '';
        })
      if (this.guideCenterSearching()) {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(16)
            .fontColor([this.pal().text3])
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .responseRegion({ x: -2, y: -2, width: 44, height: 44 })
        .accessibilityText(this.tr('清除搜索'))
        .onClick((): void => {
          this.guideCenterQuery = '';
          this.expandedGuideLessonId = '';
        })
      }
    }
    .width('100%')
    .height(42)
    .padding({ left: 14, right: this.guideCenterSearching() ? 4 : 12 })
    .borderRadius(21)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: this.pal().cardBorder })
  }

  /** Pad 引导中心：左侧分类导航（图标 + 数量），右侧当前分类的步骤卡片。 */
  @Builder
  private guideCenterWideSheetContent(): void {
    Row() {
      Column({ space: 14 }) {
        this.guideSearchField('搜索步骤')
        Scroll() {
          Column({ space: 4 }) {
            ForEach(guideCategoryOptions(), (option: GuideCategoryOption): void => {
              this.guideWideCategoryRow(option)
            }, (option: GuideCategoryOption): string => `wide_guide_category_${option.id}`)
          }
          .width('100%')
          .padding({ bottom: 16 })
        }
        .layoutWeight(1).width('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring).align(Alignment.Top)
      }
      .width(260).height('100%')
      .padding({ left: 20, right: 16, top: 4, bottom: 16 })

      Column()
        .width(0.5).height('100%')
        .backgroundColor(this.pal().divider)

      Column() {
        Row({ space: 14 }) {
          if (this.guideCenterSearching()) {
            Column() {
              SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(20).fontColor([this.accentColor])
            }
            .width(44).height(44).borderRadius(13).justifyContent(FlexAlign.Center)
            .backgroundColor(hexToRgba(this.accentColor, 0.14))
          } else {
            // 以分类 id 为键重建，保证切换分类后图标与颜色随之更新。
            ForEach([this.guideCenterCategory], (category: string): void => {
              this.guideCategoryIcon(guideCategoryOption(category), 44, 'header')
            }, (category: string): string => `guide_header_icon_${category}`)
          }
          Column({ space: 3 }) {
            Text(this.guideCenterSearching() ? this.tr('搜索结果') :
              this.tr(this.guideCenterCategory === GUIDE_CATEGORY_ALL ? '全部引导' :
                guideCategoryOption(this.guideCenterCategory).label))
              .fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
            Text(this.guideCenterSearching() ?
              this.tr(`“${this.guideCenterQuery.trim()}” 共 ${this.guideCenterLessons().length} 项`) :
              this.tr(`${this.guideCenterLessons().length} 项引导 · 点按卡片查看入口与步骤`))
              .fontSize(13).fontColor(this.pal().text2)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 24, right: 24, bottom: 16 })

        List() {
          if (this.guideCenterLessons().length === 0) {
            ListItem() {
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(32).fontColor([this.pal().text3])
                Text(this.tr('没有找到相关步骤，换个关键词试试'))
                  .fontSize(13).fontColor(this.pal().text3)
              }
              .width('100%').padding({ top: 48 })
            }
          } else {
            ForEach(this.guideCenterLessons(), (lesson: GuideLesson): void => {
              ListItem() { this.guideLessonCard(lesson) }
            }, (lesson: GuideLesson): string => `wide_guide_lesson_${lesson.id}`)
          }
          ListItem() { Column().height(32) }
        }
        .layoutWeight(1).width('100%').padding({ left: 24, right: 24 }).scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
      }
      .layoutWeight(1).height('100%')
      .padding({ top: 4 })
    }
    .width('100%').height('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  private guideWideCategoryRow(option: GuideCategoryOption): void {
    Row({ space: 12 }) {
      this.guideCategoryIcon(option, 34, 'row')
      Text(this.tr(option.label)).fontSize(15)
        .fontWeight(this.guideCategoryRowSelected(option) ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.pal().text)
        .layoutWeight(1)
      Text(`${guideLessonsFor(option.id).length}`)
        .fontSize(12)
        .fontColor(this.guideCategoryRowSelected(option) ? option.hue : this.pal().text3)
        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        .borderRadius(10)
        .backgroundColor(this.guideCategoryRowSelected(option) ? hexToRgba(option.hue, 0.14) : Color.Transparent)
    }
    .width('100%').height(50).padding({ left: 8, right: 10 })
    .borderRadius(16)
    .backgroundColor(this.guideCategoryRowSelected(option) ? hexToRgba(option.hue, 0.1) : Color.Transparent)
    .animation({ duration: 220, curve: Curve.FastOutSlowIn })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .accessibilityText(this.tr(`${option.label}分类，${guideLessonsFor(option.id).length} 项${this.guideCategoryRowSelected(option) ? '，已选中' : ''}`))
    .onClick((): void => this.selectGuideCategory(option.id))
  }

  private guideCategoryIconFilled(option: GuideCategoryOption, role: string): boolean {
    return role === 'header' || (role === 'row' && this.guideCategoryRowSelected(option));
  }

  /** 搜索时侧栏不高亮任何分类，避免误以为结果只来自该分类。 */
  private guideCategoryRowSelected(option: GuideCategoryOption): boolean {
    return !this.guideCenterSearching() && this.guideCenterCategory === option.id;
  }

  @Builder
  private guideCenterSheetContentMobile(): void {
    Column() {
      Text(this.tr('按功能找到入口和步骤，也可以直接搜索'))
        .fontSize(12)
        .fontColor(this.pal().text3)
        .width('100%')
        .padding({ left: 24, right: 24, top: 8, bottom: 14 })

      Column() {
        this.guideSearchField('搜索，如：订阅、节点、导入')
      }
      .width('100%')
      .padding({ left: 24, right: 24, bottom: 12 })

      Scroll() {
        Row() {
          ForEach(guideCategoryOptions(), (option: GuideCategoryOption): void => {
            this.guideCategoryChip(option)
          }, (option: GuideCategoryOption): string => option.id)
        }
        .padding({ left: 24, right: 24 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .margin({ bottom: 12 })

      // List 从顶部排列条目；Scroll 包 Column 时，条目少于视口会被居中，与分类切换后的预期不符。
      List() {
        if (this.guideCenterLessons().length === 0) {
          ListItem() {
            Text(this.tr('没有找到相关步骤，换个关键词试试'))
              .fontSize(13)
              .fontColor(this.pal().text3)
              .margin({ top: 32 })
          }
        } else {
          ForEach(this.guideCenterLessons(), (lesson: GuideLesson): void => {
            ListItem() {
              this.guideLessonCard(lesson)
            }
          }, (lesson: GuideLesson): string => lesson.id)
        }
        ListItem() {
          Column().height(40)
        }
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 24, right: 24 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
  }

  @Builder guideCategoryChip(option: GuideCategoryOption): void {
    Text(this.tr(option.label))
      .fontSize(13)
      .fontWeight(this.guideCategoryRowSelected(option) ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.guideCategoryRowSelected(option) ? this.pal().onPrimary : this.pal().text2)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .margin({ right: 8 })
      .borderRadius(16)
      .backgroundColor(this.guideCategoryRowSelected(option) ? this.accentColor : this.pal().surface)
      .accessibilityText(this.tr(`${option.label}分类${this.guideCategoryRowSelected(option) ? '，已选中' : ''}`))
      .onClick((): void => this.selectGuideCategory(option.id))
  }

  @Builder guideLessonCard(lesson: GuideLesson): void {
    Column() {
      Row() {
        this.guideCategoryIcon(guideCategoryOption(lesson.category), 38, 'lesson')
        Column() {
          Text(this.tr(lesson.title))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
          Text(this.tr(lesson.summary))
            .fontSize(12)
            .fontColor(this.pal().text3)
            .margin({ top: 3 })
            .maxLines(this.guideLessonExpanded(lesson.id) ? 3 : 1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(18)
          .fontColor([this.pal().text3])
          .margin({ left: 10 })
          .rotate({ angle: this.guideLessonExpanded(lesson.id) ? 90 : 0 })
          .animation({ duration: SETTINGS_ACCORDION_ANIMATION_MS, curve: Curve.FastOutSlowIn })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`${lesson.title}，${lesson.summary}${this.guideLessonExpanded(lesson.id) ? '，已展开' : '，已折叠'}`))
      .onClick((): void => this.toggleGuideLesson(lesson.id))

      if (this.guideLessonExpanded(lesson.id)) {
        Column() {
          this.settingsInsetDivider()
          if (lesson.path.length > 0) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.arrow_right'))
                .fontSize(12)
                .fontColor([guideCategoryOption(lesson.category).hue])
              Text(this.tr(`入口：${lesson.path}`))
                .fontSize(12)
                .fontColor(guideCategoryOption(lesson.category).hue)
            }
            .padding({ left: 10, right: 12, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor(hexToRgba(guideCategoryOption(lesson.category).hue, 0.12))
            .margin({ top: 12 })
          }
          ForEach(lesson.steps, (step: string, index: number): void => {
            Row() {
              Text(this.tr(`${index + 1}`))
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
                .textAlign(TextAlign.Center)
                .width(22)
                .height(22)
                .borderRadius(11)
                .backgroundColor(guideCategoryOption(lesson.category).hue)
              Text(this.tr(step))
                .fontSize(14)
                .lineHeight(21)
                .fontColor(this.pal().text)
                .layoutWeight(1)
                .margin({ left: 10 })
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .margin({ top: 12 })
          }, (step: string, index: number): string => lesson.id + ':' + index.toString())
          if (lesson.note.length > 0) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.info_circle_fill'))
                .fontSize(14)
                .fontColor([this.pal().text3])
                .margin({ top: 2 })
              Text(this.tr(lesson.note))
                .fontSize(12)
                .lineHeight(18)
                .fontColor(this.pal().text2)
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .padding(10)
            .borderRadius(12)
            .backgroundColor(this.pal().surface)
            .margin({ top: 14 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 16, right: 16, bottom: 16 })
      }
    }
    .width('100%')
    .margin({ bottom: 12 })
    .settingsGroupCard()
  }

  // ==================== 版本更新日志 ====================
  // ==================== 快速认识应用 / 网络加速教程 / 版本更新日志 ====================
  /** 快速认识应用：逐页介绍（参照 RemoteDesktop 的快速认识），最后一页完成后关闭。 */
  @Builder appIntroSheetContent(): void {
    AppIntroShowcase({
      pages: appIntroUsagePages(),
      wide: this.bp() !== 'sm',
      finishLabel: '开始使用',
      onFinish: (): void => { this.closeSettingsSheet(); },
      onSkip: (): void => { this.closeSettingsSheet(); },
    })
  }

  /** 网络加速教程：四步逐页说明，与操作引导中心里的网络加速分类互补。 */
  @Builder proxyTutorialSheetContent(): void {
    AppIntroShowcase({
      pages: appIntroProxyPages(),
      wide: this.bp() !== 'sm',
      finishLabel: '知道了',
      onFinish: (): void => { this.closeSettingsSheet(); },
      onSkip: (): void => { this.closeSettingsSheet(); },
    })
  }

  /** 版本更新日志：更新说明卡片（参照 RemoteDesk 的 ReleaseShowcase），点按条目展开详情。 */
  @Builder changelogSheetContent(): void {
    ReleaseShowcase({
      version: APP_RELEASE_VERSION,
      headline: this.currentReleaseHeadline(),
      items: this.currentReleaseItems(),
      primaryLabel: '好的',
      onPrimary: (): void => { this.closeSettingsSheet(); },
    })
  }

  // ==================== 动态壁纸设备能力 ====================
  private onMotionCapabilityChange(): void {
    this.motionCapability = motionCapabilitySnapshot();
    this.motionForceToggle = this.motionCapability.access.forced;
    if (this.motionCapability.access.supported) { this.motionForceConfirming = false; }
  }

  /**
   * 启动引导（参照 RemoteDesk）：新装为 快速认识 → 能力检测；升级为 新功能 → 能力检测（未检测时）。
   * 每一步显示即记录，中途关闭不会反复打扰。
   */
  private scheduleMotionOnboarding(): void {
    if (!this.rootModalIdle() || hasPendingWallpaperShare()) { return; }
    const kind: MotionOnboardingKind = pendingMotionOnboarding();
    const probeStale: boolean = kind === 'none' && pendingPlaybackProbe();
    const steps: StartupStep[] = startupSteps(kind, startupLastSeenRelease(), APP_RELEASE_VERSION,
      releaseNoteFor(APP_RELEASE_VERSION) !== undefined, probeStale);
    if (steps.length === 0) { return; }
    if (this.onboardingTimer !== -1) {
      clearTimeout(this.onboardingTimer);
      this.onboardingTimer = -1;
    }
    this.onboardingTimer = setTimeout((): void => {
      this.onboardingTimer = -1;
      if (!this.rootModalIdle() || hasPendingWallpaperShare()) { return; }
      const first: number = nextStartupStepIndex(steps, 0);
      if (first < 0) { return; }
      this.onboardingKindToRecord = kind;
      this.onboardingProbeToRecord = probeStale;
      this.onboardingSteps = steps;
      this.enterOnboardingStep(first);
      this.openSettingsSheet(SETTINGS_SHEET_ONBOARDING);
    }, 800);
  }

  private currentOnboardingStep(): StartupStep {
    return this.onboardingIndex >= 0 && this.onboardingIndex < this.onboardingSteps.length
      ? this.onboardingSteps[this.onboardingIndex] : 'intro';
  }

  private enterOnboardingStep(index: number): void {
    this.onboardingIndex = index;
  }

  private recordVisibleOnboardingStep(): void {
    if (!this.onboardingOnScreen || !this.isActive || !this.mainPageVisible || this.appInBackground) { return; }
    const step: StartupStep = this.currentOnboardingStep();
    const kind: MotionOnboardingKind = this.onboardingKindToRecord;
    this.onboardingKindToRecord = 'none';
    if (kind !== 'none') { markMotionOnboardingShown(); }
    if (kind === 'full-intro') {
      markReleaseNotesSeen(APP_RELEASE_VERSION);
      void runAutoMotionDetection(getContext(this));
    }
    if (step === 'capability' && this.onboardingProbeToRecord) {
      this.onboardingProbeToRecord = false;
      markPlaybackProbeOffered();
    }
    if (step === 'release') { markReleaseNotesSeen(APP_RELEASE_VERSION); }
  }

  /** 下一步；没有后续步骤时关闭引导。 */
  private advanceOnboarding(): void {
    const next: number = nextStartupStepIndex(this.onboardingSteps, this.onboardingIndex + 1);
    if (next < 0) {
      this.closeSettingsSheet();
      return;
    }
    this.enterOnboardingStep(next);
  }

  private onboardingHasNext(): boolean {
    return nextStartupStepIndex(this.onboardingSteps, this.onboardingIndex + 1) >= 0;
  }

  @Builder onboardingSheetContent(): void {
    if (this.currentOnboardingStep() === 'release') {
      ReleaseShowcase({
        version: APP_RELEASE_VERSION,
        headline: this.currentReleaseHeadline(),
        items: this.currentReleaseItems(),
        primaryLabel: this.onboardingHasNext() ? '下一步' : '好的',
        onPrimary: (): void => { this.advanceOnboarding(); },
      }).onAppear((): void => { this.recordVisibleOnboardingStep(); })
    } else if (this.currentOnboardingStep() === 'capability') {
      MotionCapabilityPanel({ autoDetect: true, primaryLabel: this.onboardingHasNext() ? '下一步' : '开始使用',
        onDone: (): void => { this.advanceOnboarding(); } })
    } else {
      AppIntroShowcase({
        pages: appIntroUsagePages(),
        wide: this.bp() !== 'sm',
        skipLabel: '跳过',
        finishLabel: '下一步',
        onFinish: (): void => { this.advanceOnboarding(); },
        onSkip: (): void => { this.advanceOnboarding(); },
      }).onAppear((): void => { this.recordVisibleOnboardingStep(); })
    }
  }

  private onMotionForceToggle(on: boolean): void {
    this.motionForceToggle = on;
    if (on && !this.motionCapability.access.forced) {
      this.motionForceConfirming = true;
      return;
    }
    this.motionForceConfirming = false;
    if (!on) { setMotionCapabilityForced(false); }
  }

  private confirmMotionForce(confirmed: boolean): void {
    this.motionForceConfirming = false;
    this.motionForceToggle = confirmed;
    if (confirmed) { setMotionCapabilityForced(true); }
  }

  /** 手机收为一行入口，点开弹窗；Pad 宽屏详情区平铺完整内容。 */
  @Builder private motionCapabilitySettingsContent(): void {
    if (this.bp() === 'sm') {
      Row({ space: 12 }) {
        SymbolGlyph(this.motionCapability.access.supported ? $r('sys.symbol.checkmark_shield_fill')
          : $r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(24).fontColor([this.motionCapability.access.supported ? '#00B8A9' : '#F08C00'])
          .accessibilityLevel('no')
        Column({ space: 4 }) {
          Text(this.tr('动态壁纸能力')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          Text(this.tr(motionCapabilityHeadline(this.motionCapability.access)))
            .fontSize(13).fontColor(this.motionCapability.access.osChanged ? this.pal().accentText : this.pal().text2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([this.pal().text3])
      }
      .width('100%').padding(16).settingsGroupCard()
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
      .accessibilityGroup(true)
      .onClick((): void => this.openSettingsSheet(SETTINGS_SHEET_MOTION_CAPABILITY))
    } else {
      this.motionCapabilityDetail()
    }
  }

  @Builder private motionCapabilityDetail(): void {
    Column() {
      Row({ space: 12 }) {
        SymbolGlyph(this.motionCapability.access.supported ? $r('sys.symbol.checkmark_shield_fill')
          : $r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(24).fontColor([this.motionCapability.access.supported ? '#00B8A9' : '#F08C00'])
          .accessibilityLevel('no')
        Column({ space: 5 }) {
          Text(this.tr(motionCapabilityHeadline(this.motionCapability.access)))
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
          if (this.motionCapability.record !== null) {
            Text(this.tr(motionCapabilityBasisText(this.motionCapability.record.basis)))
              .fontSize(12).lineHeight(18).fontColor(this.pal().text2)
          }
          Text(this.tr(motionCapabilityDetail(this.motionCapability.access)))
            .fontSize(12).lineHeight(18).fontColor(this.pal().text2)
          Text(this.tr('锁屏播放') + ' · ' + this.tr(this.motionCapability.observations.lockScreen === 'passed'
            ? (this.motionCapability.observations.lockRepeated ? '用户观察到重复' : '观察到运动') :
            this.motionCapability.observations.lockScreen === 'failed' ? '没动' : '待验证'))
            .fontSize(12).fontColor(this.pal().text2)
          Text(this.tr('桌面播放') + ' · ' + this.tr(this.motionCapability.observations.desktop === 'passed'
            ? (this.motionCapability.observations.homeRepeated ? '用户观察到重复' : '观察到运动') :
            this.motionCapability.observations.desktop === 'failed' ? '没动' : '待验证'))
            .fontSize(12).fontColor(this.pal().text2)
          if (this.motionCapability.access.osChanged) {
            Text(this.tr('系统已更新，建议重新检测')).fontSize(12).fontColor(this.pal().accentText)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%').padding(16).alignItems(VerticalAlign.Top).accessibilityGroup(true)
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.arrow_clockwise'), '重新检测',
        '更新应用内播放探测，保留本系统的分屏实测记录',
        (): void => this.openSettingsSheet(SETTINGS_SHEET_MOTION_PROBE),
        'Refresh in-app playback checks while keeping feedback for each screen')
      this.settingsInsetDivider()
      this.settingsActionRow($r('sys.symbol.picture_fill'), '实测',
        '保存测试壁纸，设为壁纸后确认是否在动', (): void => this.openSettingsSheet(SETTINGS_SHEET_MOTION_TEST),
        'Save a test wallpaper, apply it, then confirm whether it moves')
      if (!this.motionCapability.access.supported) {
        this.settingsInsetDivider()
        Row({ space: 12 }) {
          this.settingsIconTile($r('sys.symbol.exclamationmark_triangle_fill'))
          Column({ space: 5 }) {
            Text(this.tr('强制打开动态壁纸组件')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
            Text(this.tr('打开高帧率与长片段；系统可能退回静态壁纸。'))
              .fontSize(12).fontColor(this.pal().text2)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.motionForceToggle })
            .contentModifier(liquidSwitch(this.accentColor))
            .id('motion_force_toggle')
            .selectedColor(this.accentColor)
            .accessibilityText(this.tr('强制打开动态壁纸组件'))
            .onChange((on: boolean): void => { this.onMotionForceToggle(on); })
        }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 })
        if (this.motionForceConfirming) {
          Column({ space: 10 }) {
            Text(this.tr('这台设备未通过检测。强制打开后生成的长周期动态壁纸，系统很可能只显示静态封面；这不是本应用的故障。确定打开吗？'))
              .fontSize(13).lineHeight(19).fontColor(this.pal().text)
            Row({ space: 10 }) {
              Button(this.tr('取消')).layoutWeight(1).height(40).fontSize(14).fontColor(this.pal().text)
                .backgroundColor(this.pal().surface).onClick((): void => { this.confirmMotionForce(false); })
              Button(this.tr('仍要打开')).id('motion_force_confirm').layoutWeight(1).height(40).fontSize(14)
                .fontColor(Color.White).backgroundColor('#F08C00')
                .onClick((): void => { this.confirmMotionForce(true); })
            }.width('100%')
          }
          .width('100%').padding({ left: 16, right: 16, bottom: 14 })
        }
      }
    }
    .settingsGroupCard()
  }
}
