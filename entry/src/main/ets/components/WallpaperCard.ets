/**
 * WallpaperCard.ets — 壁纸搜索结果卡片
 *
 * 海报式方形卡片：Workshop 预览多为方图，画面占满整张卡片，标题与作者压在底部渐变上，
 * 类型角标为半透明胶囊。
 */
import { fileUri } from '@kit.CoreFileKit';
import { AppMotion, AppTheme, Palette, paletteFor } from '../common/Theme';
import { WallpaperItem, WallpaperItemDetail, WallpaperType } from '../model/WallpaperItem';
import {
  getCachedWorkshopPreviewPathById,
  getWorkshopPreviewCachePath,
} from '../services/WorkshopDownloadService';
import { translateAppText } from '../common/AppI18n';

/** 卡片图片样式：铺满裁切（画面占满卡片，可能裁掉边缘）。 */
export const CARD_IMAGE_STYLE_COVER: string = 'cover';
/** 卡片图片样式：完整显示画面，空余部分用同一张图的模糊放大版填充。 */
export const CARD_IMAGE_STYLE_BLUR: string = 'blur';

/** 与精选大图同族的圆角。 */
const CARD_RADIUS: number = 20;

@Component
export struct WallpaperCard {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop @Watch('onItemChange') item: WallpaperItem = {
    workshopId: '',
    title: '',
    author: '',
    previewUrl: '',
    fileSizeBytes: 0,
    tags: [] as string[],
    score: 0.0,
    wallpaperType: WallpaperType.UNKNOWN,
  };
  @State previewFailed: boolean = false;
  @State resolvingCachedPreview: boolean = false;
  @State cachedPreviewPath: string = '';
  @State cardPressed: boolean = false;
  /** 外观设置中的“卡片图片”选项，默认完整画面 + 模糊填充。 */
  @StorageProp('cardImageStyle') cardImageStyle: string = CARD_IMAGE_STYLE_BLUR;
  @StorageLink('localWallpaperDataVersion') @Watch('onLocalWallpaperDataVersionChange')
  localWallpaperDataVersion: number = 0;
  private isActive: boolean = false;
  private lastItemKey: string = '';
  private previewResolveSequence: number = 0;
  onCardClick?: (item: WallpaperItem) => void;

  aboutToAppear(): void {
    this.isActive = true;
    this.lastItemKey = this.currentItemKey();
    // 用户库离线缓存可能只有 Workshop ID 和标题，没有新的远程 previewUrl；
    // 这时也要主动查找按 ID 保存的本地副本，而不是把卡片误显示为空预览。
    if (this.item.previewUrl.length === 0 && this.item.workshopId.length > 0) {
      this.resolveCachedPreview();
    }
  }

  aboutToDisappear(): void {
    this.isActive = false;
    this.cardPressed = false;
    this.previewResolveSequence += 1;
  }

  private currentItemKey(): string {
    return `${this.item.workshopId}|${this.item.previewUrl}`;
  }

  /** 列表复用或结果更新更换 item 时重置预览回退状态，避免沿用旧卡片的失败/缓存路径。 */
  private onItemChange(): void {
    const nextKey: string = this.currentItemKey();
    if (nextKey === this.lastItemKey) {
      return;
    }
    this.lastItemKey = nextKey;
    this.previewResolveSequence += 1;
    this.previewFailed = false;
    this.cachedPreviewPath = '';
    this.resolvingCachedPreview = false;
    if (this.isActive && this.item.previewUrl.length === 0 && this.item.workshopId.length > 0) {
      this.resolveCachedPreview();
    }
  }

  /** 详情页保存/删除预览后，刷新仍驻留在 TabContent 中的卡片回退状态。 */
  private onLocalWallpaperDataVersionChange(): void {
    if (!this.isActive || this.resolvingCachedPreview || this.item.workshopId.length === 0) {
      return;
    }
    // 远程预览正常时无需重新探测；只有空 URL、失败态或旧本地路径需要回读。
    if (this.item.previewUrl.length > 0 && !this.previewFailed && this.cachedPreviewPath.length === 0) {
      return;
    }
    this.cachedPreviewPath = '';
    this.previewFailed = false;
    this.resolveCachedPreview();
  }

  build() {
    Column() {
      // 预览图区域 (16:9)
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.previewSource().length > 0 && !this.previewFailed) {
          Stack() {
            if (this.cardImageStyle === CARD_IMAGE_STYLE_BLUR) {
              // 背景层：同一张图铺满后模糊，填充完整画面两侧/上下的空白，不拦截触摸。
              Image(this.previewSource())
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
                .blur(28)
                .scale({ x: 1.15, y: 1.15 })
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
                .accessibilityLevel('no')
            }
          Image(this.previewSource())
            .width('100%')
            .height('100%')
            .objectFit(this.cardImageStyle === CARD_IMAGE_STYLE_BLUR ? ImageFit.Contain : ImageFit.Cover)
            .alt('Workshop 预览图')
            .onError(() => {
              if (this.cachedPreviewPath.length > 0) {
                // 已保存副本本身损坏时清掉当前来源，避免同一张缓存图反复触发 onError。
                this.cachedPreviewPath = '';
                this.previewFailed = true;
                this.resolvingCachedPreview = false;
              } else {
                this.resolveCachedPreview();
              }
            })
          }
          .width('100%')
          .aspectRatio(1)
          .clip(true)
          .backgroundColor(this.pal().surface)
          .borderRadius(CARD_RADIUS)
        } else {
          // 无预览图或远程预览加载失败时的明确占位
          Column() {
            if (this.previewFailed) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                .fontSize(30)
                .fontColor([this.pal().text3])
            } else {
              Image($r('app.media.tab_search'))
                .width(36)
                .height(36)
                .fillColor(this.pal().text3)
            }
            if (this.resolvingCachedPreview) {
              Text(this.tr('正在尝试本地预览'))
                .fontSize(AppTheme.fontSize.caption)
                .fontColor(this.pal().text3)
                .margin({ top: AppTheme.spacing.xs })
            } else if (this.previewFailed) {
              Text(this.tr('预览不可用'))
                .fontSize(AppTheme.fontSize.caption)
                .fontColor(this.pal().text3)
                .margin({ top: AppTheme.spacing.xs })
            }
          }
          .width('100%')
          .aspectRatio(1)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.pal().surface)
          .borderRadius(CARD_RADIUS)
          .accessibilityText(this.tr(this.resolvingCachedPreview
            ? '正在尝试读取本地 Workshop 预览'
            : (this.previewFailed ? 'Workshop 预览图不可用' : '暂无 Workshop 预览图')))
        }

        // 底部渐变与文字：标题压在画面上，浅色画面也保证可读。
        Column({ space: 3 }) {
          Text(this.item.title).fontSize(14).lineHeight(19).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            .textShadow({ radius: 6, color: 'rgba(0,0,0,0.5)' })
          if (this.item.score > 0 || this.hasAuthor()) {
            Row({ space: 4 }) {
              if (this.item.score > 0) {
                Image($r('app.media.icon_favorite')).width(11).height(11).fillColor(this.pal().score)
                Text(this.item.score.toFixed(2)).fontSize(AppTheme.fontSize.caption).fontColor('rgba(255,255,255,0.86)')
              }
              if (this.hasAuthor()) {
                Text(this.item.author).fontSize(AppTheme.fontSize.caption).fontColor('rgba(255,255,255,0.78)').maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              }
            }.width('100%')
          }
        }
        .width('100%').height('100%').justifyContent(FlexAlign.End).alignItems(HorizontalAlign.Start)
        .padding({ left: 12, right: 12, bottom: 12 }).borderRadius(CARD_RADIUS)
        .linearGradient({ direction: GradientDirection.Bottom, colors: [['rgba(0,0,0,0)', 0.45], ['rgba(0,0,0,0.72)', 1]] })
        .hitTestBehavior(HitTestMode.None)

        if (this.item.wallpaperType !== WallpaperType.UNKNOWN) {
          Row({ space: 5 }) {
            Circle().width(6).height(6).fill(this.getTypeColor())
            Text(this.tr(this.getTypeLabel())).fontSize(11).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
          }
          .height(24).padding({ left: 9, right: 10 }).borderRadius(12)
          .backgroundColor('rgba(0,0,0,0.36)').backdropBlur(18).margin({ top: 10, left: 10 })
        }
      }
      .width('100%').aspectRatio(1)
    }
    .width('100%')
    .borderRadius(CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.pal().card)
    .scale({
      x: this.cardPressed ? 0.985 : 1,
      y: this.cardPressed ? 0.985 : 1,
    })
    .animation({ duration: AppMotion.press, curve: Curve.Friction })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(this.accessibilityLabel()))
    .onClick(() => {
      if (this.onCardClick) {
        this.onCardClick(this.item);
      }
    })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.cardPressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.cardPressed = false;
      }
    })
  }

  private getTypeLabel(): string {
    switch (this.item.wallpaperType) {
      case WallpaperType.VIDEO:
        return '视频';
      case WallpaperType.SCENE:
        return '场景';
      case WallpaperType.WEB:
        return 'Web';
      case WallpaperType.AUDIO:
        return '音频';
      case WallpaperType.UNKNOWN:
        return '';
      default:
        return '图片';
    }
  }

  private previewSource(): string {
    if (this.cachedPreviewPath.length > 0) {
      try {
        return fileUri.getUriFromPath(this.cachedPreviewPath);
      } catch (_error) {
        return this.cachedPreviewPath;
      }
    }
    return this.item.previewUrl;
  }

  private resolveCachedPreview(): void {
    if (!this.isActive || this.resolvingCachedPreview || this.item.workshopId.length === 0) {
      return;
    }
    this.previewFailed = true;
    this.resolvingCachedPreview = true;
    const itemDetail: WallpaperItemDetail = {
      workshopId: this.item.workshopId,
      title: this.item.title,
      author: this.item.author,
      previewUrl: this.item.previewUrl,
      fileSizeBytes: this.item.fileSizeBytes,
      tags: this.item.tags,
      score: this.item.score,
      wallpaperType: this.item.wallpaperType,
      resourceSource: this.item.resourceSource,
      description: '',
      createdAt: '',
      updatedAt: '',
    };
    const resolveSequence: number = ++this.previewResolveSequence;
    const cachedPathPromise: Promise<string> = this.item.previewUrl.length > 0
      ? getWorkshopPreviewCachePath(itemDetail)
      : getCachedWorkshopPreviewPathById(this.item.workshopId);
    cachedPathPromise.then((path: string): void => {
      if (!this.isActive || resolveSequence !== this.previewResolveSequence) {
        return;
      }
      this.cachedPreviewPath = path;
      this.previewFailed = path.length === 0;
      this.resolvingCachedPreview = false;
    }).catch((): void => {
      if (this.isActive && resolveSequence === this.previewResolveSequence) {
        this.resolvingCachedPreview = false;
      }
    });
  }

  private getTypeColor(): string {
    const palette: Palette = this.pal();
    switch (this.item.wallpaperType) {
      case WallpaperType.VIDEO:
        return palette.typeVideo;
      case WallpaperType.SCENE:
        return palette.typeScene;
      case WallpaperType.WEB:
        return palette.typeWeb;
      case WallpaperType.AUDIO:
        return palette.typeAudio;
      default:
        return palette.primary;
    }
  }

  private hasAuthor(): boolean {
    return this.item.author.length > 0 && this.item.author !== 'Unknown' && this.item.author !== '未知作者';
  }

  private accessibilityLabel(): string {
    const parts: string[] = [this.item.title];
    if (this.item.wallpaperType !== WallpaperType.UNKNOWN) {
      parts.push(this.getTypeLabel() + '壁纸');
    }
    if (this.hasAuthor()) {
      parts.push('作者 ' + this.item.author);
    }
    if (this.item.score > 0) {
      parts.push('评分 ' + this.item.score.toFixed(2));
    }
    if (this.resolvingCachedPreview) {
      parts.push('正在尝试读取本地预览');
    } else if (this.cachedPreviewPath.length > 0) {
      parts.push('使用本地预览');
    } else if (this.previewFailed) {
      parts.push('预览不可用');
    }
    parts.push('点击打开详情');
    return parts.join('，');
  }
}
