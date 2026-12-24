/**
 * ProfilePage.ets — account and Steam library entry points.
 */
import { MistStage } from '../common/MistTransition';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { wpAccent, wpColor, WpFont, WpRadius, WpSpacing, wpSheetType, wpSheetWidth } from '../common/DesignTokens';
import { WpPage } from '../components/WpPage';
import {
  clearLoginState,
  getLoginState,
  refreshLoginProfile,
  SteamBadgeInfo,
  SteamUserInfo,
} from '../services/SteamAuthService';
import { SteamLoginSheet } from '../components/SteamLoginSheet';
import { ActionSheet } from '../components/ActionSheet';
import { translateAppText } from '../common/AppI18n';

const DOMAIN = 0x000B;
const TAG = 'ProfilePage';

interface ProfileMenuItem {
  icon: Resource;
  title: string;
  desc: string;
  badge: string;
  routeUrl: string;
  requiresLogin: boolean;
}

@Component
export struct ProfilePage {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @StorageLink('steamAuthVersion') @Watch('onSteamAuthVersionChange') steamAuthVersion: number = 0;
  @State isLoggedIn: boolean = false;
  @State userName: string = '';
  @State userAvatar: string = '';
  @State userProfileLevel: number = 0;
  @State userBadgeCount: number = 0;
  @State userBadges: SteamBadgeInfo[] = [];
  @State userAvatarFrame: string = '';
  @State userSteamId: string = '';
  @State showLoginSheet: boolean = false;
  @State showLogoutSheet: boolean = false;
  @State logoutInProgress: boolean = false;
  /** 页面离开后，迟到的登录/公开资料 Promise 不得回写已离场的账号卡。 */
  private isActive: boolean = false;
  private authCheckSequence: number = 0;

  private menuItems: ProfileMenuItem[] = [
    {
      icon: $r('sys.symbol.list_bullet'),
      title: '我的订阅',
      desc: '查看已订阅的 Workshop 壁纸',
      badge: '需登录',
      routeUrl: 'pages/SubscriptionsPage',
      requiresLogin: true,
    },
    {
      icon: $r('sys.symbol.star_fill'),
      title: '我的收藏',
      desc: '收藏夹中的壁纸',
      badge: '需登录',
      routeUrl: 'pages/FavoritesPage',
      requiresLogin: true,
    },
    {
      icon: $r('sys.symbol.doc_plaintext'),
      title: '最近浏览',
      desc: '浏览历史记录',
      badge: '',
      routeUrl: 'pages/RecentWallpapersPage',
      requiresLogin: false,
    },
    {
      icon: $r('sys.symbol.cloud_fill'),
      title: '已购买',
      desc: '已购买的壁纸内容',
      badge: '',
      routeUrl: 'pages/PurchasedPage',
      requiresLogin: true,
    },
  ];

  aboutToAppear(): void {
    this.isActive = true;
    this.checkLoginState();
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.authCheckSequence += 1;
    this.showLoginSheet = false;
    this.showLogoutSheet = false;
  }

  private onSteamAuthVersionChange(): void {
    if (!this.isActive) {
      return;
    }
    this.checkLoginState();
  }

  build() {
    Column() {
      WpPage({ padded: true, reserveBottom: true }) {
        Scroll() {
          Column() {
            this.header();
            this.accountHeader();
            this.menuSection();
            this.privacyNote();
          }
          .width('100%')
          .padding({ top: WpSpacing.md, bottom: WpSpacing.xxl })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  header(): void {
    Column() {
      Text(this.tr('我的'))
        .fontSize(WpFont.title)
        .fontWeight(FontWeight.Bold)
        .fontColor(wpColor().text)
      Text(this.tr('管理 Steam 账号与个人壁纸'))
        .fontSize(WpFont.caption)
        .fontColor(wpColor().text3)
        .margin({ top: 2 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: WpSpacing.md })
  }

  @Builder
  accountHeader(): void {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        if (this.isLoggedIn && this.userAvatar.length > 0) {
          Image(this.userAvatar)
            .width(72)
            .height(72)
            .borderRadius(36)
            .objectFit(ImageFit.Cover)
            .alt('Steam 头像')
        } else {
          SymbolGlyph($r('sys.symbol.person_fill'))
            .fontSize(34)
            .fontColor([wpColor().text2])
        }
        if (this.isLoggedIn && this.userAvatarFrame.length > 0) {
          Image(this.userAvatarFrame)
            .width(84)
            .height(84)
            .objectFit(ImageFit.Contain)
            .alt('Steam 头像挂件')
        }
      }
      .width(88)
      .height(88)
      .backgroundColor(wpColor().surface)
      .accessibilityGroup(true)
      .accessibilityText(this.tr(this.isLoggedIn ? `${this.userName} 的 Steam 头像` : '未登录 Steam 账号'))

      Text(this.tr(this.isLoggedIn ? this.userName : '未登录'))
        .fontSize(WpFont.title)
        .fontWeight(FontWeight.Bold)
        .fontColor(wpColor().text)
        .margin({ top: WpSpacing.md })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.tr(this.isLoggedIn ? 'Steam 账号已连接' : '登录 Steam 后同步订阅和收藏'))
        .fontSize(WpFont.caption)
        .fontColor(wpColor().text3)
        .margin({ top: WpSpacing.xs })

      if (this.isLoggedIn && (this.userProfileLevel > 0 || this.userBadgeCount > 0)) {
        Text(this.tr(this.profileSummary()))
          .fontSize(WpFont.caption)
          .fontColor(wpColor().text3)
          .margin({ top: WpSpacing.xs })
      }

      if (this.isLoggedIn && this.userBadges.length > 0) {
        Row() {
          ForEach(this.userBadges, (badge: SteamBadgeInfo) => {
            Column() {
              Image(badge.imageUrl)
                .width(32)
                .height(32)
                .objectFit(ImageFit.Contain)
                .accessibilityText(this.tr(badge.title))
              Text(this.tr(badge.title))
                .fontSize(10)
                .fontColor(wpColor().text3)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width(54)
                .textAlign(TextAlign.Center)
                .margin({ top: 3 })
            }
            .width(58)
            .accessibilityGroup(true)
            .accessibilityText(this.tr(badge.title))
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ top: WpSpacing.md })
      }

      if (this.isLoggedIn && this.userSteamId.length > 0) {
        Text(this.tr('Steam ID ' + this.userSteamId))
          .fontSize(WpFont.caption)
          .fontColor(wpColor().text3)
          .margin({ top: WpSpacing.xs })
      }

      if (this.isLoggedIn) {
        Button(this.tr(this.logoutInProgress ? '退出中…' : '退出登录'))
          .fontSize(WpFont.body)
          .fontColor(wpColor().danger)
          .backgroundColor(wpColor().surface)
          .border({ width: 0.5, color: wpColor().cardBorder, style: BorderStyle.Solid })
          .borderRadius(WpRadius.md)
          .height(44)
          .width('64%')
          .enabled(!this.logoutInProgress)
          .margin({ top: WpSpacing.lg })
          .bindSheet($$this.showLogoutSheet, this.logoutConfirmSheet(), {
            height: SheetSize.FIT_CONTENT,
            preferType: wpSheetType(),
            width: wpSheetWidth(),
            dragBar: false,
            backgroundColor: Color.Transparent,
            blurStyle: BlurStyle.NONE,
            showClose: false,
            maskColor: 'rgba(0,0,0,0.35)',
            onDisappear: () => {
              this.showLogoutSheet = false;
            },
          })
          .onClick(() => {
            this.showLogoutSheet = true;
          })
      } else {
        Button() {
          Row() {
            SymbolGlyph($r('sys.symbol.key_fill'))
              .fontSize(18)
              .fontColor([wpColor().onPrimary])
            Text(this.tr('登录 Steam 账号'))
              .fontSize(WpFont.bodyLarge)
              .fontWeight(FontWeight.Medium)
              .fontColor(wpColor().onPrimary)
              .margin({ left: WpSpacing.sm })
          }
          .justifyContent(FlexAlign.Center)
        }
          .height(48)
          .backgroundColor(wpAccent())
          .borderRadius(WpRadius.md)
          .width('76%')
          .margin({ top: WpSpacing.lg })
          .bindSheet($$this.showLoginSheet, this.steamLoginPanel(), {
            height: 600,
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
          .onClick(() => {
            this.showLoginSheet = true;
            hilog.info(DOMAIN, TAG, 'Steam login flow opened');
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({
      left: WpSpacing.lg,
      right: WpSpacing.lg,
      top: WpSpacing.xl,
      bottom: WpSpacing.xl,
    })
    .backgroundColor(wpColor().card)
    .borderRadius(WpRadius.lg)
    .border({ width: 0.5, color: wpColor().cardBorder, style: BorderStyle.Solid })
  }

  @Builder
  menuSection(): void {
    Column() {
      ForEach(this.menuItems, (item: ProfileMenuItem, index: number) => {
        this.menuRow(item, index === this.menuItems.length - 1);
      })
    }
    .width('100%')
    .margin({ top: WpSpacing.lg })
    .backgroundColor(wpColor().card)
    .borderRadius(WpRadius.lg)
    .border({ width: 0.5, color: wpColor().cardBorder, style: BorderStyle.Solid })
  }

  @Builder
  menuRow(item: ProfileMenuItem, isLast: boolean): void {
    Column() {
      Row() {
        Row() {
          SymbolGlyph(item.icon)
            .fontSize(21)
            .fontColor([wpColor().text])
        }
        .width(36)
        .height(36)
        .borderRadius(WpRadius.md)
        .backgroundColor(wpColor().surface)
        .justifyContent(FlexAlign.Center)

        Column() {
          Row() {
            Text(this.tr(item.title))
              .fontSize(WpFont.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(wpColor().text)
              .layoutWeight(1)

            if (item.requiresLogin || item.badge.length > 0) {
              Text(this.tr(item.requiresLogin ? (this.isLoggedIn ? '已连接' : '需登录') : item.badge))
                .fontSize(10)
                .fontColor(wpAccent())
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .backgroundColor(wpColor().surface)
                .borderRadius(WpRadius.xs)
            }
          }
          .width('100%')

          Text(this.tr(item.desc))
            .fontSize(WpFont.caption)
            .fontColor(wpColor().text3)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: WpSpacing.md })

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .fontColor([wpColor().text3])
      }
      .width('100%')
      .height(64)
      .padding({ left: WpSpacing.md, right: WpSpacing.md })

      if (!isLast) {
        Row()
          .height(0.5)
          .width('100%')
          .margin({ left: 64 })
          .backgroundColor(wpColor().divider)
      }
    }
    .width('100%')
    .opacity((this.isLoggedIn || !item.requiresLogin) ? 1 : 0.72)
    .onClick(() => {
      if (item.requiresLogin && !this.isLoggedIn) {
        this.showLoginSheet = true;
        hilog.info(DOMAIN, TAG, 'Login required for profile route');
        return;
      }
      MistStage.push({ url: item.routeUrl }).catch((_error: Error) => {
        hilog.warn(DOMAIN, TAG, 'Open profile route failed');
      });
    })
  }

  @Builder
  privacyNote(): void {
    Row() {
      SymbolGlyph($r('sys.symbol.lock_shield_fill'))
        .fontSize(15)
        .fontColor([wpColor().text3])
      Text(this.tr('Steam 会话仅在本地 WebView 使用，密码、Cookie 和 Token 不会上传到后端'))
        .fontSize(WpFont.caption)
        .fontColor(wpColor().text3)
        .margin({ left: WpSpacing.xs })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .margin({ top: WpSpacing.xl })
  }

  @Builder
  steamLoginPanel(): void {
    SteamLoginSheet({
      onLoginSuccess: (user: SteamUserInfo) => {
        if (!this.isActive) {
          return;
        }
        this.authCheckSequence++;
        this.isLoggedIn = true;
        this.userName = user.displayName.length > 0 ? user.displayName : 'Steam 用户';
        this.userAvatar = user.avatarUrl;
        this.userProfileLevel = user.profileLevel;
        this.userBadgeCount = user.badgeCount;
        this.userBadges = user.badges;
        this.userAvatarFrame = user.avatarFrameUrl;
        this.userSteamId = user.steamId;
        this.showLoginSheet = false;
      },
      onLoginCancel: () => {
        this.showLoginSheet = false;
      },
    })
  }

  @Builder
  logoutConfirmSheet(): void {
    ActionSheet({
      title: '退出登录',
      message: '退出后需要重新登录才能访问订阅和收藏',
      confirmLabel: '退出',
      confirmDanger: true,
      cancelLabel: '取消',
      onConfirm: () => {
        this.handleLogout();
        this.showLogoutSheet = false;
      },
      onCancel: () => {
        this.showLogoutSheet = false;
      },
    })
  }

  private async checkLoginState(): Promise<void> {
    if (!this.isActive) {
      return;
    }
    const checkSequence: number = this.authCheckSequence + 1;
    this.authCheckSequence = checkSequence;
    let user: SteamUserInfo | null;
    try {
      user = await getLoginState();
    } catch (_error) {
      if (this.isActive && checkSequence === this.authCheckSequence) {
        this.isLoggedIn = false;
        this.userName = '';
        this.userAvatar = '';
        this.userProfileLevel = 0;
        this.userBadgeCount = 0;
        this.userBadges = [];
        this.userAvatarFrame = '';
        this.userSteamId = '';
      }
      return;
    }
    if (!this.isActive || checkSequence !== this.authCheckSequence) {
      return;
    }
    if (user === null) {
      this.isLoggedIn = false;
      this.userName = '';
      this.userAvatar = '';
      this.userProfileLevel = 0;
      this.userBadgeCount = 0;
      this.userBadges = [];
      this.userAvatarFrame = '';
      this.userSteamId = '';
      return;
    }
    this.isLoggedIn = true;
    this.userName = user.displayName.length > 0 ? user.displayName : 'Steam 用户';
    this.userAvatar = user.avatarUrl;
    this.userProfileLevel = user.profileLevel;
    this.userBadgeCount = user.badgeCount;
    this.userBadges = user.badges;
    this.userAvatarFrame = user.avatarFrameUrl;
    this.userSteamId = user.steamId;
    const checkedSteamId: string = user.steamId;
    refreshLoginProfile().then((refreshed: SteamUserInfo | null): void => {
      if (!this.isActive || checkSequence !== this.authCheckSequence || refreshed === null ||
        refreshed.steamId !== checkedSteamId || !this.isLoggedIn || this.userSteamId !== checkedSteamId) {
        return;
      }
      this.userName = refreshed.displayName.length > 0 ? refreshed.displayName : 'Steam 用户';
      this.userAvatar = refreshed.avatarUrl;
      this.userProfileLevel = refreshed.profileLevel;
      this.userBadgeCount = refreshed.badgeCount;
      this.userBadges = refreshed.badges;
      this.userAvatarFrame = refreshed.avatarFrameUrl;
    }).catch((_error: Error): void => {
      // 保留本地已验证身份；公开资料失败不影响账号状态。
    });
  }

  private async handleLogout(): Promise<void> {
    if (this.logoutInProgress) {
      return;
    }
    this.logoutInProgress = true;
    this.authCheckSequence++;
    try {
      await clearLoginState();
    } finally {
      this.isLoggedIn = false;
      this.userName = '';
      this.userAvatar = '';
      this.userProfileLevel = 0;
      this.userBadgeCount = 0;
      this.userBadges = [];
      this.userAvatarFrame = '';
      this.userSteamId = '';
      this.logoutInProgress = false;
    }
  }

  private profileSummary(): string {
    const parts: string[] = [];
    if (this.userProfileLevel > 0) {
      parts.push(`Steam 等级 ${this.userProfileLevel}`);
    }
    if (this.userBadgeCount > 0) {
      parts.push(`${this.userBadgeCount} 枚公开徽章`);
    }
    return parts.join(' · ');
  }
}
