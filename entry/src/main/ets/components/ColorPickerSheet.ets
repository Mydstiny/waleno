/**
 * ColorPickerSheet.ets — 主题色选择面板
 *
 * 从 RemoteDesktop 迁移: 预设色系 + HSV 二维色板 + 灰阶选择。
 */
import { preferences } from '@kit.ArkData';
import { COLOR_PRESETS, ColorPreset, normalizeHex, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { LiquidSurface } from './liquid/GlassSurface';
import { liquidSlider } from './liquid/LiquidSlider';
import { WpSegmented } from './WpSegmented';

const PREFS_NAME: string = 'WallpaperEnginePrefs';
/** 色相行左侧标题宽度（36vp）+ 色相条左边距（8vp）的偏移量。 */
const HUE_BAR_LEFT_OFFSET: number = 44;

@Component
export struct ColorPickerSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }

  @StorageLink('currentTheme') theme: string = 'light';
  @StorageLink('accentColor') accentColor: string = '#007DFF';
  @Prop showTitle: boolean = true;
  @State selectedHex: string = '#007DFF';
  @State hue: number = 211;
  @State sat: number = 100;
  @State bri: number = 100;
  @State gray: number = 128;
  @State activeTab: number = 0;
  @State paletteWidth: number = 300;
  @State paletteHeight: number = 180;
  @State hueBarWidth: number = 280;
  onColorChange?: (hex: string) => void;

  aboutToAppear(): void {
    this.selectedHex = normalizeHex(this.accentColor);
    const rgb: number[] = this.hexToRgb(this.selectedHex);
    const hsv: number[] = this.rgbToHsv(rgb[0], rgb[1], rgb[2]);
    this.hue = hsv[0];
    this.sat = hsv[1];
    this.bri = hsv[2];
    this.gray = Math.round((rgb[0] + rgb[1] + rgb[2]) / 3);
  }

  private pal(): Palette {
    return paletteFor(this.theme, this.accentColor);
  }

  private hexToRgb(hex: string): number[] {
    const r: number = parseInt(hex.substring(1, 3), 16);
    const g: number = parseInt(hex.substring(3, 5), 16);
    const b: number = parseInt(hex.substring(5, 7), 16);
    return [r, g, b];
  }

  private rgbToHex(r: number, g: number, b: number): string {
    return '#' + [r, g, b].map((v: number): string => {
      return Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, '0');
    }).join('').toUpperCase();
  }

  private rgbToHsv(r: number, g: number, b: number): number[] {
    const max: number = Math.max(r, g, b) / 255;
    const min: number = Math.min(r, g, b) / 255;
    const d: number = max - min;
    let h: number = 0;
    const s: number = max === 0 ? 0 : Math.round((d / max) * 100);
    const v: number = Math.round(max * 100);
    if (d !== 0) {
      if (max === r / 255) {
        h = ((g - b) / 255 / d + (g < b ? 6 : 0)) * 60;
      } else if (max === g / 255) {
        h = ((b - r) / 255 / d + 2) * 60;
      } else {
        h = ((r - g) / 255 / d + 4) * 60;
      }
    }
    return [Math.round(h), s, v];
  }

  private hsvToRgb(h: number, s: number, v: number): number[] {
    const pct: number = v / 100;
    const spct: number = s / 100;
    const c: number = pct * spct;
    const x: number = c * (1 - Math.abs((h / 60) % 2 - 1));
    const m: number = pct - c;
    let rgb: number[] = [0, 0, 0];
    if (h < 60) {
      rgb = [c, x, 0];
    } else if (h < 120) {
      rgb = [x, c, 0];
    } else if (h < 180) {
      rgb = [0, c, x];
    } else if (h < 240) {
      rgb = [0, x, c];
    } else if (h < 300) {
      rgb = [x, 0, c];
    } else {
      rgb = [c, 0, x];
    }
    return [
      Math.round((rgb[0] + m) * 255),
      Math.round((rgb[1] + m) * 255),
      Math.round((rgb[2] + m) * 255)
    ];
  }

  private persistAccent(hex: string): void {
    try {
      const prefs: preferences.Preferences = preferences.getPreferencesSync(getContext(this), { name: PREFS_NAME });
      prefs.putSync('accentColor', hex);
      prefs.flushSync();
    } catch (_e) {
      // 偏好写入失败不阻塞即时预览。
    }
  }

  private commitColor(hex: string, persist: boolean): void {
    this.accentColor = hex;
    AppStorage.setOrCreate('accentColor', hex);
    if (persist) {
      this.persistAccent(hex);
    }
    if (this.onColorChange) {
      this.onColorChange(hex);
    }
  }

  private applyHsvColor(h: number, s: number, b: number, persist: boolean = true): void {
    this.hue = h;
    this.sat = s;
    this.bri = b;
    const rgb: number[] = this.hsvToRgb(h, s, b);
    this.selectedHex = this.rgbToHex(rgb[0], rgb[1], rgb[2]);
    this.gray = Math.round((rgb[0] + rgb[1] + rgb[2]) / 3);
    this.commitColor(this.selectedHex, persist);
  }

  private applyGray(persist: boolean = true): void {
    const hex: string = this.rgbToHex(this.gray, this.gray, this.gray);
    this.selectedHex = hex;
    const rgb: number[] = this.hexToRgb(hex);
    const hsv: number[] = this.rgbToHsv(rgb[0], rgb[1], rgb[2]);
    this.hue = hsv[0];
    this.sat = hsv[1];
    this.bri = hsv[2];
    this.commitColor(hex, persist);
  }

  private selectPreset(hex: string): void {
    this.selectedHex = hex;
    const rgb: number[] = this.hexToRgb(hex);
    const hsv: number[] = this.rgbToHsv(rgb[0], rgb[1], rgb[2]);
    this.hue = hsv[0];
    this.sat = hsv[1];
    this.bri = hsv[2];
    this.gray = Math.round((rgb[0] + rgb[1] + rgb[2]) / 3);
    this.commitColor(hex, true);
  }

  private getHueColor(): string {
    const rgb: number[] = this.hsvToRgb(this.hue, 100, 100);
    return this.rgbToHex(rgb[0], rgb[1], rgb[2]);
  }

  private onSatBriTap(x: number, y: number, w: number, h: number, persist: boolean): void {
    const safeW: number = Math.max(1, w);
    const safeH: number = Math.max(1, h);
    const s: number = Math.round(Math.max(0, Math.min(100, (x / safeW) * 100)));
    const b: number = Math.round(Math.max(0, Math.min(100, 100 - (y / safeH) * 100)));
    this.applyHsvColor(this.hue, s, b, persist);
  }

  private handleSatBriGesture(event: GestureEvent, persist: boolean): void {
    if (!event.fingerList || event.fingerList.length === 0) {
      if (persist) {
        this.persistAccent(this.selectedHex);
      }
      return;
    }
    this.onSatBriTap(event.fingerList[0].localX, event.fingerList[0].localY,
      this.paletteWidth, this.paletteHeight, persist);
  }

  private handleHueGesture(event: GestureEvent, persist: boolean): void {
    if (!event.fingerList || event.fingerList.length === 0) {
      if (persist) {
        this.persistAccent(this.selectedHex);
      }
      return;
    }
    const barX: number = event.fingerList[0].localX - HUE_BAR_LEFT_OFFSET;
    const ratio: number = Math.max(0, Math.min(1, barX / Math.max(1, this.hueBarWidth)));
    this.applyHsvColor(Math.round(ratio * 360), this.sat, this.bri, persist);
  }

  private hueThumbX(): number {
    const radius: number = 9;
    const width: number = Math.max(radius * 2, this.hueBarWidth);
    const raw: number = (this.hue / 360) * width;
    return Math.max(radius, Math.min(width - radius, raw));
  }

  build() {
    Column() {
      if (this.showTitle) {
        Row() {
          Text(this.tr('主题色'))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
          Blank()
          Column()
            .width(36)
            .height(36)
            .borderRadius(12)
            .backgroundColor(this.selectedHex)
            .border({ width: 2, color: this.pal().cardBorder, style: BorderStyle.Solid })
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 20 })
        .margin({ bottom: 12 })
      } else {
        Row() {
          Blank()
          Column()
            .width(36)
            .height(36)
            .borderRadius(12)
            .backgroundColor(this.selectedHex)
            .border({ width: 2, color: this.pal().cardBorder, style: BorderStyle.Solid })
        }
        .width('100%')
        .padding({ left: 24, right: 24 })
        .margin({ bottom: 12 })
      }

      Row() {
        Row() {
          WpSegmented({
            labels: ['预设色系', '自定义'],
            selected: this.activeTab,
            surface: LiquidSurface.APP,
            neutral: true,
            itemHeight: 36,
            labelSize: 14,
            onSelect: (index: number): void => { this.activeTab = index; },
          })
        }.width(196)
      }
      .width('100%')
      .padding({ left: 24, right: 24 })
      .margin({ bottom: 14 })

      if (this.activeTab === 0) {
        this.presetGrid()
      } else {
        this.customPicker()
      }
      Blank().height(24)
    }
    .width('100%')
    .backgroundColor(this.pal().bg)
    .borderRadius(20)
  }

  @Builder presetGrid(): void {
    Grid() {
      ForEach(COLOR_PRESETS, (preset: ColorPreset) => {
        GridItem() {
          Column() {
            Column()
              .width(48)
              .height(48)
              .borderRadius(14)
              .backgroundColor(preset.hex)
              .border({ width: this.selectedHex === preset.hex ? 3 : 0, color: this.pal().text })
            Text(this.tr(preset.cnName))
              .fontSize(9)
              .fontColor(this.pal().text3)
              .margin({ top: 4 })
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Center)
          .accessibilityGroup(true)
          .accessibilityText(this.tr(`${preset.cnName}，${preset.hex}${this.selectedHex === preset.hex ? '，已选中' : '，点击选择'}`))
          .onClick(() => {
            this.selectPreset(preset.hex);
          })
        }
      })
    }
    .columnsTemplate('1fr 1fr 1fr 1fr')
    .rowsGap(14)
    .columnsGap(8)
    .width('100%')
    .padding({ left: 24, right: 24 })
    .height(260)
  }

  @Builder customPicker(): void {
    Column() {
      Text(this.tr('色板'))
        .fontSize(12)
        .fontColor(this.pal().text3)
        .fontWeight(FontWeight.Medium)
        .margin({ bottom: 6 })
        .width('90%')

      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(12)
          .backgroundColor(this.getHueColor())
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(12)
          .linearGradient({
            direction: GradientDirection.Right,
            colors: [['#FFFFFF', 0], ['rgba(255,255,255,0)', 1]]
          })
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(12)
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [['rgba(0,0,0,0)', 0], ['#000000', 1]]
          })
        Column()
          .width(12)
          .height(12)
          .borderRadius(6)
          .backgroundColor(this.selectedHex)
          .border({ width: 2, color: '#FFFFFF', style: BorderStyle.Solid })
          .shadow({ radius: 4, color: 'rgba(0,0,0,0.3)' })
          .position({ x: `${this.sat}%`, y: `${100 - this.bri}%` })
          .translate({ x: '-50%', y: '-50%' })
      }
      .width('90%')
      .height(180)
      .borderRadius(12)
      .onAreaChange((_old: Area, area: Area): void => {
        const w: number = Number(area.width);
        const h: number = Number(area.height);
        if (w > 0 && Math.abs(w - this.paletteWidth) > 0.5) {
          this.paletteWidth = w;
        }
        if (h > 0 && Math.abs(h - this.paletteHeight) > 0.5) {
          this.paletteHeight = h;
        }
      })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`自定义色板，当前颜色 ${this.selectedHex}，饱和度 ${this.sat}% ，亮度 ${this.bri}%；滑动调整`))
      .gesture(
        GestureGroup(GestureMode.Parallel,
          PanGesture({ direction: PanDirection.All, distance: 5 })
            .onActionStart((event: GestureEvent) => {
              this.handleSatBriGesture(event, false);
            })
            .onActionUpdate((event: GestureEvent) => {
              this.handleSatBriGesture(event, false);
            })
            .onActionEnd((event: GestureEvent) => {
              this.handleSatBriGesture(event, true);
            })
            .onActionCancel(() => {
              this.persistAccent(this.selectedHex);
            }),
          TapGesture({ count: 1 })
            .onAction((event: GestureEvent) => {
              this.handleSatBriGesture(event, true);
            })
        )
      )
      .margin({ bottom: 16 })

      Row() {
        Text(this.tr('色相')).fontSize(12).fontColor(this.pal().text3).width(36)
        Stack() {
          Column()
            .width('100%')
            .height('100%')
            .borderRadius(14)
            .linearGradient({
              direction: GradientDirection.Right,
              colors: [
                ['#FF0000', 0],
                ['#FFFF00', 0.17],
                ['#00FF00', 0.33],
                ['#00FFFF', 0.5],
                ['#0000FF', 0.67],
                ['#FF00FF', 0.83],
                ['#FF0000', 1]
              ]
            })
          // 色相条滑块指示圆点，拖动时实时反馈当前色相位置。
          Column()
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor(this.getHueColor())
            .border({ width: 2.5, color: '#FFFFFF', style: BorderStyle.Solid })
            .shadow({ radius: 4, color: 'rgba(0,0,0,0.35)' })
            .position({ x: this.hueThumbX(), y: 14 })
            .translate({ x: '-50%', y: '-50%' })
        }
        .layoutWeight(1)
        .height(28)
        .margin({ left: 8, right: 8 })
        .onAreaChange((_old: Area, area: Area): void => {
          const w: number = Number(area.width);
          if (w > 0 && Math.abs(w - this.hueBarWidth) > 0.5) {
            this.hueBarWidth = w;
          }
        })
      }
      .width('90%')
      .height(44)
      .margin({ bottom: 14 })
      .accessibilityGroup(true)
      .accessibilityText(this.tr(`色相 ${this.hue} 度，滑动调整`))
      .gesture(
        GestureGroup(GestureMode.Parallel,
          PanGesture({ direction: PanDirection.Horizontal, distance: 5 })
            .onActionStart((event: GestureEvent) => {
              this.handleHueGesture(event, false);
            })
            .onActionUpdate((event: GestureEvent) => {
              this.handleHueGesture(event, false);
            })
            .onActionEnd((event: GestureEvent) => {
              this.handleHueGesture(event, true);
            })
            .onActionCancel(() => {
              this.persistAccent(this.selectedHex);
            }),
          TapGesture({ count: 1 })
            .onAction((event: GestureEvent) => {
              this.handleHueGesture(event, true);
            })
        )
      )

      Row() {
        Text(this.tr('灰阶')).fontSize(12).fontColor(this.pal().text3).width(36)
        Slider({ style: SliderStyle.OutSet, value: this.gray, min: 0, max: 255, step: 1 })
          .layoutWeight(1)
          .margin({ left: 8, right: 8 })
          .contentModifier(liquidSlider(this.selectedHex))
          .accessibilityText(this.tr(`灰阶 ${this.gray}，滑动调整`))
          .onChange((value: number, mode: SliderChangeMode) => {
            this.gray = Math.round(value);
            this.applyGray(mode === SliderChangeMode.End || mode === SliderChangeMode.Click);
          })
      }
      .width('90%')
      .height(44)
      .margin({ bottom: 14 })

      Row() {
        Text(this.tr(this.selectedHex))
          .fontSize(16)
          .fontFamily('monospace')
          .fontColor(this.pal().text)
        Blank()
        Text(this.tr(`H:${this.hue} S:${this.sat}% B:${this.bri}%`))
          .fontSize(11)
          .fontColor(this.pal().text3)
      }
      .width('90%')
      .margin({ top: 4 })
      .accessibilityText(this.tr(`当前颜色 ${this.selectedHex}，色相 ${this.hue} 度，饱和度 ${this.sat}% ，亮度 ${this.bri}%`))
    }
    .width('100%')
  }
}
