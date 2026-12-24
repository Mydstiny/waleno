import { curves } from '@kit.ArkUI';
import { AppTheme, Palette, paletteFor } from '../../common/Theme';
import { AppIntroPage } from '../../services/AppIntroRegistry';
import { guideSymbol, mixHex, tint } from './GuideStyle';
import { translateAppText } from '../../common/AppI18n';

/** 切页时主色、光晕与背景的过渡时长。 */
const HUE_TRANSITION_MS: number = 480;
/** 主视觉悬浮呼吸的半周期。 */
const FLOAT_PERIOD_MS: number = 2600;
/** Pad 分栏左右滑动翻页的触发距离。 */
const SWIPE_PAGE_DISTANCE: number = 48;

/**
 * 逐页介绍（快速认识应用、网络加速教程、首次引导）：
 * - 背景顶部铺一层当前页主色的渐隐光晕，切页时颜色平滑过渡；
 * - 主视觉为三层叠放的玻璃卡片，前景卡片带渐变与图标，整体缓慢悬浮；
 * - 要点在页面切入时逐条浮现；底部为圆形「上一步」与渐变主按钮，并显示页码。
 * Pad 使用左右分区：左侧主色舞台（页码 + 可点按的分段进度 + 主视觉），右侧标题、说明和要点垂直居中，
 * 切页时右侧内容带弹簧过渡；整块区域支持左右滑动翻页。
 */
@Component
export struct AppIntroShowcase {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accent: string = '#007DFF';
  @Prop pages: AppIntroPage[] = [];
  /** 为空时顶部显示进度条；有值时显示标题（用于弹窗）。 */
  @Prop heading: string = '';
  @Prop skipLabel: string = '';
  @Prop finishLabel: string = '完成';
  /** Pad 使用左右分区：左侧展示当前教程视觉，右侧展示说明和步骤。 */
  @Prop wide: boolean = false;
  onFinish: () => void = (): void => {};
  onSkip: () => void = (): void => {};
  @State index: number = 0;
  /** 首帧之后再打开入场与悬浮动画，避免弹窗展开时一起抖动。 */
  @State entered: boolean = false;
  @State floating: boolean = false;
  private controller: SwiperController = new SwiperController();
  private enterTimer: number = -1;
  private floatTimer: number = -1;

  aboutToAppear(): void {
    this.clearTimers();
    this.enterTimer = setTimeout((): void => {
      this.enterTimer = -1;
      this.entered = true;
    }, 40);
    this.floatTimer = setTimeout((): void => {
      this.floatTimer = -1;
      this.floating = true;
    }, 600);
  }

  aboutToDisappear(): void {
    this.clearTimers();
  }

  private clearTimers(): void {
    if (this.enterTimer !== -1) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.floatTimer !== -1) {
      clearTimeout(this.floatTimer);
      this.floatTimer = -1;
    }
  }

  private pal(): Palette { return paletteFor(this.currentTheme, this.accent); }

  private accentHex(): string {
    return /^#[0-9A-Fa-f]{6}$/.test(this.accent) ? this.accent : '#007DFF';
  }

  private hueOf(page: AppIntroPage): string {
    return /^#[0-9A-Fa-f]{6}$/.test(page.hue) ? page.hue : this.accentHex();
  }

  private currentPage(): AppIntroPage | undefined {
    return this.pages.length > 0 ? this.pages[Math.min(this.index, this.pages.length - 1)] : undefined;
  }

  private currentHue(): string {
    const page: AppIntroPage | undefined = this.currentPage();
    return page !== undefined ? this.hueOf(page) : this.accentHex();
  }

  private last(): boolean { return this.index >= this.pages.length - 1; }

  private counter(): string {
    return `${Math.min(this.index + 1, Math.max(1, this.pages.length))} / ${Math.max(1, this.pages.length)}`;
  }

  private next(): void {
    if (this.last()) {
      this.onFinish();
    } else if (this.wide) {
      this.index = Math.min(this.index + 1, this.pages.length - 1);
    } else {
      this.controller.showNext();
    }
  }

  /** 直接跳到某一页（点按分段进度）。 */
  private jump(at: number): void {
    const target: number = Math.max(0, Math.min(at, this.pages.length - 1));
    if (target === this.index) { return; }
    if (this.wide) {
      this.index = target;
    } else {
      this.controller.changeIndex(target, true);
    }
  }

  /** 左右滑动翻页（Pad 分栏没有 Swiper）：最后一页左滑不会直接完成，只能点主按钮。 */
  private swipe(offsetX: number): void {
    if (offsetX < -SWIPE_PAGE_DISTANCE && !this.last()) {
      this.index = Math.min(this.index + 1, this.pages.length - 1);
    } else if (offsetX > SWIPE_PAGE_DISTANCE && this.index > 0) {
      this.index = Math.max(this.index - 1, 0);
    }
  }

  private previous(): void {
    if (this.index > 0) {
      if (this.wide) {
        this.index = Math.max(this.index - 1, 0);
      } else {
        this.controller.showPrevious();
      }
    }
  }

  /**
   * 主视觉：光晕 + 两张倾斜的衬卡 + 前景渐变卡片；当前页放大、其余页收小。
   * 传入页序号而不是布尔值：@Builder 按值传参，只有在内部读取 this.index 才会随切页刷新。
   */
  @Builder private hero(page: AppIntroPage, at: number, size: number) {
    Stack() {
      Column().width(size).height(size).borderRadius(size / 2)
        .radialGradient({ center: ['50%', '50%'], radius: size / 2,
          colors: [[tint(this.hueOf(page), '3D'), 0], [tint(this.hueOf(page), '00'), 1]] })
      // 衬卡：左右各一张，倾斜叠放，营造层次。
      Column().width(size * 0.46).height(size * 0.46).borderRadius(size * 0.14)
        .backgroundColor(tint(mixHex(this.hueOf(page), '#FFFFFF', 0.25), '40'))
        .border({ width: 0.5, color: tint(this.hueOf(page), '4D') })
        .rotate({ angle: this.index === at ? -14 : -4 }).translate({ x: this.index === at ? -size * 0.15 : -size * 0.05, y: size * 0.02 })
        .animation({ duration: 620, curve: curves.springMotion(0.55, 0.78) })
      Column().width(size * 0.46).height(size * 0.46).borderRadius(size * 0.14)
        .backgroundColor(tint(mixHex(this.hueOf(page), '#000000', 0.1), '33'))
        .border({ width: 0.5, color: tint(this.hueOf(page), '40') })
        .rotate({ angle: this.index === at ? 12 : 4 }).translate({ x: this.index === at ? size * 0.15 : size * 0.05, y: size * 0.04 })
        .animation({ duration: 620, curve: curves.springMotion(0.55, 0.78) })
      Stack() {
        Column().width('100%').height('100%')
          .linearGradient({ angle: 135, colors: [[mixHex(this.hueOf(page), '#FFFFFF', 0.38), 0],
            [this.hueOf(page), 0.55], [mixHex(this.hueOf(page), '#000000', 0.2), 1]] })
        // 玻璃高光：上半部分。
        Column().width('100%').height('50%')
          .linearGradient({ angle: 180, colors: [['#47FFFFFF', 0], ['#00FFFFFF', 1]] })
          .position({ x: 0, y: 0 })
        SymbolGlyph(guideSymbol(page.symbol)).fontSize(size * 0.2).fontColor([Color.White])
      }
      .width(size * 0.46).height(size * 0.46).borderRadius(size * 0.14).clip(true)
      .border({ width: 1, color: '#40FFFFFF' })
      .shadow({ radius: 32, color: tint(this.hueOf(page), '73'), offsetY: 16 })
      .scale({ x: this.index === at ? 1 : 0.82, y: this.index === at ? 1 : 0.82 })
      .animation({ duration: 560, curve: curves.springMotion(0.5, 0.72) })
    }
    .width(size).height(size)
    .translate({ y: this.floating && this.index === at ? -6 : 0 })
    .animation({ duration: FLOAT_PERIOD_MS, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate })
  }

  @Builder private tagChip(text: string, hue: string) {
    Text(this.tr(text)).fontSize(AppTheme.fontSize.caption).fontWeight(FontWeight.Medium).fontColor(hue)
      .padding({ left: 12, right: 12, top: 4, bottom: 4 }).borderRadius(12)
      .backgroundColor(tint(hue, '1A')).border({ width: 0.5, color: tint(hue, '40') })
  }

  /** 要点：当前页出现时逐条浮现；离开时淡出（同样在内部读取 this.index）。 */
  @Builder private pointsCard(page: AppIntroPage, at: number) {
    Column() {
      ForEach(page.points, (point: string, row: number): void => {
        Row({ space: 12 }) {
          Text((row + 1).toString()).fontSize(12).fontWeight(FontWeight.Bold).fontColor(Color.White)
            .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
            .linearGradient({ angle: 135, colors: [[mixHex(this.hueOf(page), '#FFFFFF', 0.35), 0],
              [this.hueOf(page), 1]] })
          Text(this.tr(point)).fontSize(AppTheme.fontSize.body - 1).fontColor(this.pal().text).lineHeight(21)
            .layoutWeight(1)
        }
        .width('100%').alignItems(VerticalAlign.Top).padding({ top: 11, bottom: 11 })
        .border({ width: { top: row > 0 ? 0.5 : 0 }, color: this.pal().divider })
        .opacity(this.index === at && this.entered ? 1 : 0)
        .translate({ y: this.index === at && this.entered ? 0 : 14 })
        .animation({ duration: 460, delay: this.index === at ? 160 + row * 80 : 0, curve: Curve.FastOutSlowIn })
      }, (point: string, row: number): string => page.id + row.toString() + point)
    }
    .width('100%').padding({ left: 16, right: 16, top: 4, bottom: 4 }).borderRadius(AppTheme.radius.lg)
    .backgroundColor(this.pal().card)
    .border({ width: 0.5, color: tint(this.hueOf(page), '2E') })
    .shadow({ radius: 18, color: tint(this.hueOf(page), '14'), offsetY: 6 })
  }

  @Builder private slide(page: AppIntroPage, at: number) {
    Scroll() {
      Column() {
        this.hero(page, at, 236)
        Column({ space: 10 }) {
          this.tagChip(page.tag, this.hueOf(page))
          Text(this.tr(page.title)).fontSize(28).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
            .textAlign(TextAlign.Center)
          Text(this.tr(page.desc)).fontSize(AppTheme.fontSize.body).fontColor(this.pal().text2)
            .lineHeight(23).textAlign(TextAlign.Center)
        }
        .alignItems(HorizontalAlign.Center).width('100%').margin({ top: 8, bottom: 20 })
        .opacity(this.index === at && this.entered ? 1 : 0.4)
        .translate({ y: this.index === at && this.entered ? 0 : 10 })
        .animation({ duration: 420, curve: Curve.FastOutSlowIn })
        this.pointsCard(page, at)
      }
      .width('100%').padding({ left: 24, right: 24, top: 4, bottom: 16 })
      .alignItems(HorizontalAlign.Center)
      .constraintSize({ maxWidth: 520 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring)
  }

  /** 分段进度：已看过的段以当前主色填满，当前段更宽。 */
  @Builder private progress() {
    Row({ space: 5 }) {
      ForEach(this.pages, (page: AppIntroPage, at: number): void => {
        // 外层加高到 20 作为点按区域，内部 4 高的细条才是可见进度。
        Column() {
          Column().width('100%').height(4).borderRadius(2)
            .backgroundColor(at <= this.index ? this.currentHue() : this.pal().divider)
            .opacity(at < this.index ? 0.5 : 1)
            .animation({ duration: 360, curve: curves.springMotion(0.4, 0.86) })
        }
        .layoutWeight(at === this.index ? 2 : 1).height(20).justifyContent(FlexAlign.Center)
        .animation({ duration: 360, curve: curves.springMotion(0.4, 0.86) })
        .accessibilityText(this.tr(`第 ${at + 1} 页：${page.title}`))
        .onClick((): void => { this.jump(at); })
      }, (page: AppIntroPage): string => 'p' + page.id)
    }
    .layoutWeight(1)
  }

  @Builder private dots() {
    Row({ space: 6 }) {
      ForEach(this.pages, (page: AppIntroPage, at: number): void => {
        Column().width(this.index === at ? 22 : 7).height(7).borderRadius(4)
          .backgroundColor(at <= this.index ? this.currentHue() : this.pal().divider)
          .opacity(at < this.index ? 0.45 : 1)
          .animation({ duration: 320, curve: curves.springMotion(0.4, 0.86) })
      }, (page: AppIntroPage): string => page.id)
    }
  }

  @Builder private primaryButton() {
    Button() {
      Row({ space: 6 }) {
        Text(this.tr(this.last() ? this.finishLabel : '下一步')).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
        if (!this.last()) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([Color.White])
        }
      }
    }
    .id('app_intro_next')
    .height(50).width('100%').borderRadius(25)
    .linearGradient({ angle: 100, colors: [[mixHex(this.currentHue(), '#FFFFFF', 0.32), 0],
      [this.currentHue(), 1]] })
    .shadow({ radius: 18, color: tint(this.currentHue(), '59'), offsetY: 8 })
    .animation({ duration: HUE_TRANSITION_MS, curve: Curve.FastOutSlowIn })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
    .onClick((): void => { this.next(); })
  }

  /** 圆形「上一步」：第一页隐藏并收起宽度，主按钮随之平滑展开。 */
  @Builder private backButton() {
    Button() {
      SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([this.pal().text])
    }
    .id('app_intro_previous')
    .width(this.index > 0 ? 50 : 0).height(50).borderRadius(25)
    .backgroundColor(this.pal().surface)
    .opacity(this.index > 0 ? 1 : 0)
    .margin({ right: this.index > 0 ? 10 : 0 })
    .enabled(this.index > 0)
    .animation({ duration: 320, curve: curves.springMotion(0.4, 0.86) })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
    .accessibilityText(this.tr('上一步'))
    .onClick((): void => { this.previous(); })
  }

  /** 整页背景：主视觉后方一团当前主色的柔光（无硬边），切页时颜色过渡。 */
  @Builder private backdrop() {
    Column().width(560).height(560).borderRadius(280)
      .radialGradient({ center: ['50%', '50%'], radius: 280,
        colors: [[tint(this.currentHue(), '2E'), 0], [tint(this.currentHue(), '12'), 0.5], [tint(this.currentHue(), '00'), 1]] })
      .margin({ top: -120 })
      .animation({ duration: HUE_TRANSITION_MS, curve: Curve.FastOutSlowIn })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder private wideDetail(page: AppIntroPage) {
    Scroll() {
      Column() {
        this.tagChip(page.tag, this.hueOf(page))
        Text(this.tr(page.title))
          .fontSize(30).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
          .width('100%').margin({ top: 14 })
        Text(this.tr(page.desc))
          .fontSize(15).lineHeight(24).fontColor(this.pal().text2)
          .width('100%').margin({ top: 10, bottom: 20 })
        this.pointsCard(page, this.index)
      }
      .width('100%').alignItems(HorizontalAlign.Start).padding({ top: 8, bottom: 8 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
    .align(Alignment.Center)
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.translate({ x: 28 }).combine(TransitionEffect.OPACITY)
        .animation({ duration: 360, curve: curves.springMotion(0.42, 0.9) }),
      TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.Sharp })))
  }

  @Builder private wideBody() {
    Row() {
      Stack() {
        Column().width('100%').height('100%')
          .linearGradient({ angle: 160, colors: [[tint(this.currentHue(), '33'), 0], [tint(this.currentHue(), '0D'), 1]] })
          .animation({ duration: HUE_TRANSITION_MS, curve: Curve.FastOutSlowIn })
        Column({ space: 10 }) {
          Row() {
            Text(this.pageNumber(this.index + 1)).fontSize(30).fontWeight(FontWeight.Bold)
              .fontColor(this.currentHue())
              .animation({ duration: HUE_TRANSITION_MS, curve: Curve.FastOutSlowIn })
            Text(' / ' + this.pageNumber(this.pages.length)).fontSize(15).fontColor(this.pal().text3)
              .margin({ bottom: 4 })
            Blank()
            if (this.heading.length > 0) {
              Text(this.tr(this.heading)).fontSize(13).fontColor(this.pal().text2)
            }
          }.width('100%').alignItems(VerticalAlign.Bottom)
          Row() { this.progress() }.width('100%')
          Blank().layoutWeight(1)
          Stack() {
            ForEach(this.currentPage() !== undefined ? [this.currentPage() as AppIntroPage] : [],
              (page: AppIntroPage): void => {
                Column() { this.hero(page, this.index, 280) }
                  .transition(TransitionEffect.scale({ x: 0.9, y: 0.9 }).combine(TransitionEffect.OPACITY)
                    .animation({ duration: 360, curve: curves.springMotion(0.45, 0.86) }))
              }, (page: AppIntroPage): string => page.id)
          }.width(280).height(280)
          Blank().layoutWeight(1)
          Text(this.tr('左右滑动或点按进度条切换')).fontSize(12).fontColor(this.pal().text3)
        }
        .width('100%').height('100%')
        .padding({ left: 28, right: 28, top: 20, bottom: 22 })
        .alignItems(HorizontalAlign.Center)
      }
      .width('42%').height('100%').borderRadius(24).clip(true)
      .border({ width: 0.5, color: tint(this.currentHue(), '2E') })
      .animation({ duration: HUE_TRANSITION_MS, curve: Curve.FastOutSlowIn })

      Column() {
        if (this.skipLabel.length > 0 && !this.last()) {
          Row() {
            Blank()
            Text(this.tr(this.skipLabel)).fontSize(14).fontColor(this.pal().text2)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(16)
              .backgroundColor(this.pal().surface)
              .constraintSize({ minHeight: 36 })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
              .accessibilityText(this.tr(this.skipLabel))
              .onClick((): void => { this.onSkip(); })
          }
          .width('100%').margin({ bottom: 8 })
        }
        Stack({ alignContent: Alignment.TopStart }) {
          ForEach(this.currentPage() !== undefined ? [this.currentPage() as AppIntroPage] : [],
            (page: AppIntroPage): void => {
              this.wideDetail(page)
            }, (page: AppIntroPage): string => page.id)
        }
        .width('100%').layoutWeight(1)
        Row() {
          this.backButton()
          Column() { this.primaryButton() }.layoutWeight(1)
        }
        .width('100%').margin({ top: 16 })
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 36, right: 36, top: 20, bottom: 24 })
    }
    .width('100%').height('100%')
    .padding({ left: 20, top: 4, bottom: 20 })
    .backgroundColor(this.pal().bg)
    .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 24 })
      .onActionEnd((event: GestureEvent): void => { this.swipe(event.offsetX); }))
  }

  /** 两位页码：01、02……超过 99 页时原样显示。 */
  private pageNumber(value: number): string {
    return value < 10 ? '0' + value.toString() : value.toString();
  }

  build() {
    if (this.wide) {
      this.wideBody()
    } else {
      Stack({ alignContent: Alignment.Top }) {
        this.backdrop()
        Column() {
          Row({ space: 12 }) {
            if (this.heading.length > 0) {
              Text(this.tr(this.heading)).fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
              Blank()
            } else {
              this.progress()
            }
            if (this.skipLabel.length > 0 && !this.last()) {
              Text(this.tr(this.skipLabel)).fontSize(14).fontColor(this.pal().text2)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(14)
                .backgroundColor(this.pal().surface)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                .onClick((): void => { this.onSkip(); })
            }
          }
          .width('100%').height(52).padding({ left: 22, right: 16 })

          Swiper(this.controller) {
            ForEach(this.pages, (page: AppIntroPage, at: number): void => {
              this.slide(page, at)
            }, (page: AppIntroPage): string => page.id)
          }
          .loop(false).indicator(false).duration(380).curve(curves.springMotion(0.45, 0.92))
          .onChange((at: number): void => { this.index = at; })
          .layoutWeight(1).width('100%')

          Column({ space: 14 }) {
            Row() {
              this.dots()
              Blank()
              Text(this.counter()).fontSize(12).fontColor(this.pal().text3)
            }.width('100%')
            Row() {
              this.backButton()
              Column() { this.primaryButton() }.layoutWeight(1)
            }.width('100%')
          }
          .width('100%').padding({ left: 24, right: 24, top: 8, bottom: 28 })
          .constraintSize({ maxWidth: 520 })
        }
        .width('100%').height('100%')
      }
      .width('100%').height('100%')
      .backgroundColor(this.pal().bg)
    }
  }
}
