/**
 * 更新说明：深色极光主视觉显示大号版本号、一句话概括和各类更新数量，
 * 每项更新一张简介卡（标题、标签、一句话），有详情的点按展开为整行大卡，再点收起。
 * 用于升级后的「新功能」和「设置 → 教程 → 本版本更新日志」。
 */
import { curves } from '@kit.ArkUI';
import { AppConfig, Palette, paletteFor } from '../../common/Theme';
import { ReleaseNotePage } from '../../services/ReleaseNotesRegistry';
import { guideSymbol, tint } from './GuideStyle';
import { translateAppText } from '../../common/AppI18n';

const WIDE_LAYOUT_MIN_WIDTH: number = 560;
/** 达到此宽度时左右分栏：左侧主视觉与按钮固定，右侧更新列表单独滚动（Pad 横屏）。 */
const SPLIT_LAYOUT_MIN_WIDTH: number = 680;
/** 分栏时左侧主视觉的宽度占比。 */
const SPLIT_HERO_RATIO: number = 0.4;
/** 悬浮按钮下方为列表预留的空间。 */
const FLOATING_ACTION_ROOM: number = 72;

interface ReleaseTagCount {
  tag: string;
  count: number;
}

/** 按标签取图标渐变色；未知标签用主题色。 */
function releaseTagHues(tag: string, accent: string): string[] {
  if (tag === '新功能') { return ['#3A7BFF', '#7B5CFF']; }
  if (tag === '改进') { return ['#1FB89A', '#2D8CFF']; }
  if (tag === '修复') { return ['#FF9F0A', '#FF6B3D']; }
  if (tag === '即将推出') { return ['#9B5DE5', '#5B8CFF']; }
  const hue: string = /^#[0-9A-Fa-f]{6}$/.test(accent) ? accent : '#007DFF';
  return [hue, hue];
}

function releaseNoteExpandable(item: ReleaseNotePage): boolean {
  return (item.points ?? []).length > 0;
}

@Component
export struct ReleaseShowcase {
  @StorageProp('currentTheme') theme: string = 'light';
  @StorageProp('accentColor') accent: string = '#007DFF';
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @Prop version: string = '';
  @Prop headline: string = '';
  @Prop items: ReleaseNotePage[] = [];
  @Prop primaryLabel: string = '好的';
  onPrimary: () => void = (): void => {};
  @State areaWidth: number = 360;
  @State entered: boolean = false;
  /** 展开的更新（'' 表示没有），一次一张。 */
  @State expandedId: string = '';

  /** 极光光斑缓慢漂移（首帧之后开启）。 */
  @State drift: boolean = false;
  private enterTimer: number = -1;
  private driftTimer: number = -1;

  aboutToAppear(): void {
    this.clearTimers();
    this.enterTimer = setTimeout((): void => {
      this.enterTimer = -1;
      this.entered = true;
    }, 30);
    this.driftTimer = setTimeout((): void => {
      this.driftTimer = -1;
      this.drift = true;
    }, 700);
  }

  aboutToDisappear(): void {
    this.clearTimers();
  }

  private clearTimers(): void {
    if (this.enterTimer !== -1) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.driftTimer !== -1) {
      clearTimeout(this.driftTimer);
      this.driftTimer = -1;
    }
  }

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private a11ySep(): string { return this.appLanguage === 'en' ? ', ' : '，'; }
  private pal(): Palette { return paletteFor(this.theme, this.accent); }
  private wide(): boolean { return this.areaWidth >= WIDE_LAYOUT_MIN_WIDTH; }
  private split(): boolean { return this.areaWidth >= SPLIT_LAYOUT_MIN_WIDTH; }
  /** 主视觉实际宽度：分栏时只占左侧一栏（扣除左右内边距与栏间距）。 */
  private heroWidth(): number {
    return this.split() ? Math.round((this.areaWidth - 40) * SPLIT_HERO_RATIO) : this.areaWidth - 40;
  }
  private hues(note: ReleaseNotePage): string[] { return releaseTagHues(note.tag, this.accent); }
  private accentHex(): string { return /^#[0-9A-Fa-f]{6}$/.test(this.accent) ? this.accent : '#007DFF'; }

  /** 主视觉的标签计数：每个标签一次，按首次出现的顺序。 */
  private tagSummary(): ReleaseTagCount[] {
    const result: ReleaseTagCount[] = [];
    for (const item of this.items) {
      const tag: string = item.tag.trim();
      if (tag.length === 0) { continue; }
      const found: ReleaseTagCount | undefined = result.find((entry: ReleaseTagCount): boolean => entry.tag === tag);
      if (found !== undefined) { found.count++; } else { result.push({ tag: tag, count: 1 }); }
    }
    return result;
  }

  /** 宽屏两张一行、窄屏一张一行；展开的那张独占一行，其余保持原顺序。 */
  private rows(): ReleaseNotePage[][] {
    const size: number = this.wide() ? 2 : 1;
    const result: ReleaseNotePage[][] = [];
    let line: ReleaseNotePage[] = [];
    for (const item of this.items) {
      if (this.expandedId.length > 0 && item.id === this.expandedId) {
        if (line.length > 0) { result.push(line); line = []; }
        result.push([item]);
        continue;
      }
      line.push(item);
      if (line.length >= size) { result.push(line); line = []; }
    }
    if (line.length > 0) { result.push(line); }
    return result;
  }

  private toggle(note: ReleaseNotePage): void {
    if (!releaseNoteExpandable(note)) { return; }
    animateTo({ duration: 280, curve: Curve.FastOutSlowIn }, (): void => {
      this.expandedId = this.expandedId === note.id ? '' : note.id;
    });
  }

  @Builder private icon(note: ReleaseNotePage, size: number, glyphSize: number, radius: number) {
    Column() {
      SymbolGlyph(guideSymbol(note.symbol)).fontSize(glyphSize).fontColor([Color.White])
    }
    .width(size).height(size).borderRadius(radius).justifyContent(FlexAlign.Center)
    .linearGradient({ angle: 135, colors: [[this.hues(note)[0], 0], [this.hues(note)[1], 1]] })
    .shadow({ radius: size / 4, color: tint(this.hues(note)[0], '55'), offsetY: size / 12 })
  }

  @Builder private tagChip(tag: string, hue: string, size: number) {
    Text(this.tr(tag)).fontSize(size).fontColor(hue).fontFamily(AppConfig.fontFamily)
      .padding({ left: 8, right: 8, top: 2, bottom: 2 }).borderRadius(9)
      .backgroundColor(tint(hue, '1A'))
  }

  /** 主视觉：深色极光底、大号版本号、一句话概括与各类更新数量；入场时内容上浮、光斑缓慢漂移。 */
  @Builder private hero(fill: boolean) {
    Stack({ alignContent: Alignment.TopStart }) {
      Column().width(320).height(320).position({ x: -120, y: -150 })
        .radialGradient({ center: ['50%', '50%'], radius: 160,
          colors: [[tint(this.accentHex(), '66'), 0], [tint(this.accentHex(), '00'), 1]] })
        .translate({ x: this.drift ? 26 : 0, y: this.drift ? 14 : 0 })
        .animation({ duration: 5200, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate })
      Column().width(260).height(260).position({ x: this.heroWidth() - 190, y: 40 })
        .radialGradient({ center: ['50%', '50%'], radius: 130, colors: [['#591FB89A', 0], ['#001FB89A', 1]] })
        .translate({ x: this.drift ? -22 : 0, y: this.drift ? -18 : 0 })
        .animation({ duration: 6400, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate })
      Column().width(200).height(200).position({ x: this.heroWidth() * 0.35, y: fill ? 260 : 150 })
        .radialGradient({ center: ['50%', '50%'], radius: 100, colors: [['#4D9B5DE5', 0], ['#009B5DE5', 1]] })
        .translate({ x: this.drift ? 18 : 0, y: this.drift ? -10 : 0 })
        .animation({ duration: 4800, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate })
      // 右上角的大号装饰图标。
      SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(96).fontColor(['#14FFFFFF'])
        .position({ x: this.heroWidth() - 130, y: 12 }).rotate({ angle: -12 })
        .accessibilityLevel('no')
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize(13).fontColor([Color.White])
          Text(this.tr('版本更新')).fontSize(12).fontWeight(FontWeight.Medium).fontColor(Color.White)
            .fontFamily(AppConfig.fontFamily)
        }
        .padding({ left: 10, right: 12, top: 4, bottom: 4 }).borderRadius(13)
        .backgroundColor('#26FFFFFF').border({ width: 0.5, color: '#40FFFFFF' })
        Text(this.version).fontSize(this.wide() ? 56 : 46).fontWeight(FontWeight.Bolder)
          .fontColor(Color.White).fontFamily(AppConfig.fontFamily).margin({ top: 4 })
          .letterSpacing(1)
        Text(this.tr('新功能与改进')).fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor('#E4EAFA').fontFamily(AppConfig.fontFamily)
        if (this.headline.length > 0) {
          Text(this.tr(this.headline)).fontSize(13).fontColor('#B9C4E2').fontFamily(AppConfig.fontFamily)
            .lineHeight(20).margin({ top: 4 }).constraintSize({ maxWidth: 520 })
        }
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.tagSummary(), (entry: ReleaseTagCount): void => {
            Row({ space: 6 }) {
              Column().width(6).height(6).borderRadius(3)
                .linearGradient({ angle: 135, colors: [[releaseTagHues(entry.tag, this.accent)[0], 0],
                  [releaseTagHues(entry.tag, this.accent)[1], 1]] })
              Text(this.tr(entry.tag) + ' ' + entry.count.toString()).fontSize(12).fontColor('#E8EEF8')
                .fontFamily(AppConfig.fontFamily)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 }).borderRadius(13)
            .margin({ right: 8, top: 8 })
            .backgroundColor('#1FFFFFFF').border({ width: 0.5, color: '#2EFFFFFF' })
          }, (entry: ReleaseTagCount): string => entry.tag + entry.count.toString())
        }.width('100%').margin({ top: 4 })
      }
      .width('100%').alignItems(HorizontalAlign.Start).padding({ top: 22, bottom: fill ? 52 : 22, left: 22, right: 22 })
      .opacity(this.entered ? 1 : 0).translate({ y: this.entered ? 0 : 14 })
      .animation({ duration: 480, curve: curves.springMotion(0.5, 0.86) })
      if (fill) {
        // 分栏时主视觉占满左栏，底部给出回看入口，避免大片空白。
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.info_circle_fill')).fontSize(13).fontColor(['#9AA6C8']).accessibilityLevel('no')
          Text(this.tr('可在「设置 → 教程 → 本版本更新日志」随时回看')).fontSize(11).fontColor('#9AA6C8')
            .fontFamily(AppConfig.fontFamily).layoutWeight(1)
        }
        .width('100%').padding({ left: 22, right: 22, bottom: 20 })
        .position({ left: 0, bottom: 0 })
      }
    }
    .width('100%').height(fill ? '100%' : undefined).borderRadius(28).clip(true)
    .linearGradient({ angle: 155, colors: [['#1E2D5A', 0], ['#0D1430', 0.62], ['#161F45', 1]] })
    .border({ width: 0.5, color: '#2EFFFFFF' })
    .shadow({ radius: 26, color: '#4D1B2A52', offsetY: 12 })
    .scale({ x: this.entered ? 1 : 0.96, y: this.entered ? 1 : 0.96 })
    .animation({ duration: 520, curve: curves.springMotion(0.5, 0.82) })
  }

  /** 展开的更新：整行大卡、自带描边，逐条列出详情。 */
  @Builder private openCard(note: ReleaseNotePage) {
    Column({ space: 14 }) {
      Row({ space: 14 }) {
        this.icon(note, 56, 28, 17)
        Column({ space: 6 }) {
          Text(this.tr(note.title)).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
            .fontFamily(AppConfig.fontFamily)
          this.tagChip(note.tag, this.hues(note)[0], 12)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(18).fontColor([this.pal().text3])
          .accessibilityLevel('no')
      }.width('100%')
      Text(this.tr(note.desc)).fontSize(15).fontColor(this.pal().text).fontFamily(AppConfig.fontFamily)
        .lineHeight(23).width('100%')
      Column({ space: 9 }) {
        ForEach(note.points ?? [], (point: string): void => {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(16).fontColor([this.hues(note)[0]])
              .margin({ top: 2 })
            Text(this.tr(point)).fontSize(13).fontColor(this.pal().text2).fontFamily(AppConfig.fontFamily)
              .lineHeight(20).layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Top)
        }, (point: string): string => point)
      }.width('100%')
    }
    .width('100%').padding(20).borderRadius(24).alignItems(HorizontalAlign.Start)
    .backgroundColor(this.pal().card)
    .border({ width: 1.5, color: tint(this.hues(note)[0], '8C') })
    .shadow({ radius: 22, color: tint(this.hues(note)[1], '33'), offsetY: 8 })
    .onClick((): void => { this.toggle(note); })
    .accessibilityText(this.tr(note.title) + this.a11ySep() + this.tr('已展开，点按收起'))
  }

  /** 收起的更新：左侧渐变色条、图标、标题、标签和一句话；有详情时可点按展开。 */
  @Builder private card(note: ReleaseNotePage, order: number) {
    Row() {
      Column().width(4).alignSelf(ItemAlign.Stretch).borderRadius(2)
        .linearGradient({ angle: 180, colors: [[this.hues(note)[0], 0], [this.hues(note)[1], 1]] })
      Column({ space: 10 }) {
        Row({ space: 12 }) {
          this.icon(note, 44, 22, 14)
          Column({ space: 5 }) {
            Text(this.tr(note.title)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
              .fontFamily(AppConfig.fontFamily).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            this.tagChip(note.tag, this.hues(note)[0], 11)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').alignItems(VerticalAlign.Top)
        Text(this.tr(note.desc)).fontSize(13).fontColor(this.pal().text2).fontFamily(AppConfig.fontFamily)
          .lineHeight(20).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        if (releaseNoteExpandable(note)) {
          Row({ space: 4 }) {
            Text(this.tr('查看 ' + (note.points ?? []).length.toString() + ' 项详情')).fontSize(12)
              .fontColor(this.hues(note)[0]).fontFamily(AppConfig.fontFamily)
            SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontColor([this.hues(note)[0]])
              .accessibilityLevel('no')
          }
        }
      }
      .layoutWeight(1).padding({ left: 14, right: 16, top: 16, bottom: 16 }).alignItems(HorizontalAlign.Start)
    }
    .width('100%').borderRadius(20).clip(true).alignItems(VerticalAlign.Top)
    .backgroundColor(this.pal().card).border({ width: 0.5, color: this.pal().cardBorder })
    .opacity(this.entered ? 1 : 0).translate({ y: this.entered ? 0 : 22 })
    .animation({ duration: 520, delay: 140 + Math.min(order, 6) * 60, curve: curves.springMotion(0.5, 0.86) })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .onClick((): void => { this.toggle(note); })
    .accessibilityText(this.tr(note.title) + this.a11ySep() + this.tr(note.tag) + this.a11ySep() + this.tr(note.desc) +
      (releaseNoteExpandable(note) ? this.a11ySep() + this.tr('点按展开详细内容') : ''))
  }

  /** 更新列表：分栏时一张一行、展开的卡片原位展开；用于右侧滚动区。 */
  @Builder private splitList() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Column({ space: 2 }) {
            Text(this.tr('本次更新')).fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
              .fontFamily(AppConfig.fontFamily)
            if (this.items.some((note: ReleaseNotePage): boolean => releaseNoteExpandable(note))) {
              Text(this.tr('点按条目查看详细内容')).fontSize(12).fontColor(this.pal().text3)
                .fontFamily(AppConfig.fontFamily)
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Text(this.items.length.toString() + ' ' + this.tr('项')).fontSize(12).fontColor(this.pal().text2)
            .padding({ left: 10, right: 10, top: 3, bottom: 3 }).borderRadius(11)
            .backgroundColor(this.pal().surface)
        }.width('100%').padding({ left: 2, right: 2, bottom: 2 })
        ForEach(this.items, (note: ReleaseNotePage, at: number): void => {
          if (note.id === this.expandedId) {
            this.openCard(note)
          } else {
            this.card(note, at)
          }
        }, (note: ReleaseNotePage): string => note.id + (note.id === this.expandedId ? '|open' : ''))
      }.width('100%').padding({ top: 2, bottom: 24 })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top).edgeEffect(EdgeEffect.Spring)
  }

  @Builder private primaryButton() {
    Button(this.tr(this.primaryLabel)).id('release_primary').width('100%').height(50).fontSize(17)
      .fontWeight(FontWeight.Bold).fontColor(Color.White).borderRadius(25)
      .linearGradient({ angle: 100, colors: [[this.accentHex(), 0], ['#7B5CFF', 1]] })
      .shadow({ radius: 22, color: tint(this.accentHex(), '80'), offsetY: 8 })
      .constraintSize({ maxWidth: 520 })
      .opacity(this.entered ? 1 : 0).translate({ y: this.entered ? 0 : 28 })
      .animation({ duration: 560, delay: 220, curve: curves.springMotion(0.5, 0.8) })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => { this.onPrimary(); })
  }

  /** Pad 横屏：左侧主视觉 + 主按钮，右侧更新列表；一屏内同时看到版本概览与全部条目。 */
  @Builder private splitBody() {
    Row({ space: 20 }) {
      Column({ space: 16 }) {
        Column() { this.hero(true) }.width('100%').layoutWeight(1)
        this.primaryButton()
      }
      .width(this.heroWidth()).height('100%')
      Column() { this.splitList() }.layoutWeight(1).height('100%')
    }
    .width('100%').height('100%').alignItems(VerticalAlign.Top)
  }

  build() {
    Column() {
      if (this.split()) {
        this.splitBody()
      } else {
        this.stackedBody()
      }
    }
    // 底部为系统导航条留出空间。
    .width('100%').height('100%').padding({ left: 20, right: 20, top: 4, bottom: this.split() ? 24 : 28 })
    .onAreaChange((_old: Area, area: Area): void => {
      const width: number = Number(area.width);
      if (width > 0 && Math.abs(width - this.areaWidth) > 1) { this.areaWidth = width; }
    })
  }

  @Builder private stackedBody() {
    // 按钮悬浮在列表上（列表从下面滚过），不用会截断卡片的底栏。
    Stack({ alignContent: Alignment.Bottom }) {
      Scroll() {
        Column({ space: 12 }) {
          this.hero(false)
          if (this.items.some((note: ReleaseNotePage): boolean => releaseNoteExpandable(note))) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.info_circle_fill')).fontSize(15).fontColor([this.pal().text3])
                .accessibilityLevel('no')
              Text(this.tr('点按条目查看详细内容')).fontSize(12).fontColor(this.pal().text2)
                .fontFamily(AppConfig.fontFamily).layoutWeight(1)
            }.width('100%').padding({ left: 4, right: 4, top: 2, bottom: 2 })
          }
          ForEach(this.rows(), (line: ReleaseNotePage[], at: number): void => {
            if (line.length === 1 && line[0].id === this.expandedId) {
              this.openCard(line[0])
            } else {
              Row({ space: 12 }) {
                ForEach(line, (note: ReleaseNotePage, column: number): void => {
                  Column() { this.card(note, at * 2 + column) }.layoutWeight(1)
                }, (note: ReleaseNotePage): string => note.id)
                if (line.length === 1 && this.wide()) { Blank().layoutWeight(1) }
              }.width('100%').alignItems(VerticalAlign.Top)
            }
          }, (line: ReleaseNotePage[]): string => (this.wide() ? 'w' : 'n') +
            line.map((note: ReleaseNotePage): string => note.id).join(',') +
            (line.length === 1 && line[0].id === this.expandedId ? '|open' : ''))
          Text(this.tr('可在「设置 → 教程 → 本版本更新日志」随时回看')).fontSize(11).fontColor(this.pal().text3)
            .fontFamily(AppConfig.fontFamily).width('100%').textAlign(TextAlign.Center).margin({ top: 4 })
        }.width('100%').padding({ top: 4, bottom: 12 + FLOATING_ACTION_ROOM })
      }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top).edgeEffect(EdgeEffect.Spring)

      // 悬浮按钮不再垫底色渐变遮罩，避免弹窗底色不同时产生割裂色块。
      this.primaryButton()
    }
    .width('100%').height('100%')
  }
}
