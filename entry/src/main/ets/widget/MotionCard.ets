/**
 * MotionCard.ets — 桌面动态卡片：按时间移动图集，循环播放一段画面。
 *
 * 卡片里不能用视频、计时函数和无限次动画，由不可见的 TextTimer 逐帧驱动。
 */
import { CARD_COLUMNS, CARD_ROWS, cardCell } from '../model/MotionCard';

const cardStorage: LocalStorage = new LocalStorage();

@Entry(cardStorage)
@Component
struct MotionCard {
  @LocalStorageProp('sheets') sheets: string[] = [];
  @LocalStorageProp('frames') frames: number = 0;
  @LocalStorageProp('loopMs') loopMs: number = 0;
  @LocalStorageProp('title') title: string = '';
  @State private index: number = 0;
  private readonly timer: TextTimerController = new TextTimerController();

  build() {
    Stack() {
      if (this.sheets.length > 0 && this.frames > 1) {
        // 所有图集常驻，切换时不会闪白。
        // 卡片的宽不小于高：方格与卡片同宽，多出的高度上下裁掉。
        Stack({ alignContent: Alignment.TopStart }) {
          ForEach(this.sheets, (sheet: string, order: number) => {
            Image(sheet).syncLoad(true).objectFit(ImageFit.Fill).width(`${CARD_COLUMNS * 100}%`).height(`${CARD_ROWS * 100}%`)
              .translate({ x: `${-cardCell(this.index)[1] * 100 / CARD_COLUMNS}%`, y: `${-cardCell(this.index)[2] * 100 / CARD_ROWS}%` })
              .opacity(cardCell(this.index)[0] === order ? 1 : 0)
          }, (sheet: string): string => sheet)
        }.width('100%').aspectRatio(1).clip(true)
        TextTimer({ isCountDown: false, controller: this.timer }).format('mm:ss.SS').opacity(0).width(1).height(1)
          .onTimer((): void => {
            const next: number = Math.floor(Date.now() % this.loopMs * this.frames / this.loopMs) % this.frames;
            if (next !== this.index) { this.index = next; }
          })
          .onAppear((): void => { this.timer.start(); })
      } else {
        Column({ space: 8 }) {
          Image($r('app.media.icon_video')).width(30).height(30).fillColor('#FFFFFF')
          Text($r('app.string.motion_card_empty')).fontSize(14).lineHeight(20).fontColor('#E6FFFFFF').textAlign(TextAlign.Center)
        }.width('100%').height('100%').padding(20).justifyContent(FlexAlign.Center)
        .linearGradient({ angle: 160, colors: [['#23304F', 0], ['#4A2B5E', 1]] })
      }
    }
    .width('100%').height('100%').clip(true).backgroundColor('#101014')
    .accessibilityText(this.title)
    .onClick((): void => { postCardAction(this, { action: 'router', abilityName: 'EntryAbility' }); })
  }
}
