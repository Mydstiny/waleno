import { common } from '@kit.AbilityKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { curves } from '@kit.ArkUI';
import { MovingPhotoView, MovingPhotoViewController, photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppTheme, paletteFor, Palette } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { mixHex, tint } from './guide/GuideStyle';
import { DeviceSupportList } from './guide/DeviceSupportList';
import {
  CameraMovingPhotoSupport, MotionCapabilityAccess, MotionCapabilityRecord, MotionCapabilitySource,
  MotionDeviceProfile, MovingPhotoPlaybackSupport,
  motionCapabilityBasisText, motionDeviceProfile, motionDeviceProfileText,
} from '../model/MotionCapability';
import { PLAYBACK_PROBE_TIMEOUT_MS, cleanupProbeMovingPhoto, loadProbeMovingPhoto } from '../services/MovingPhotoPlaybackProbe';
import {
  MotionCapabilitySnapshot, motionCapabilitySnapshot, recordManualMotionResult, recordMotionObservation, runAutoMotionDetection,
} from '../services/MotionCapabilityService';
import { GallerySaveResult, openGallery, saveMovingPhoto } from '../services/MovingPhotoService';

const DOMAIN: number = 0x0000;
const TAG: string = 'MotionCapabilityPanel';
const TEST_DIR: string = 'capability-test';
const TEST_CLIP: string = 'capability/motion_test.mp4';
const TEST_COVER: string = 'capability/motion_test_cover.jpg';
const SUPPORTED_HUE: string = '#00B8A9';
const LIMITED_HUE: string = '#F08C00';

/** 结果卡片标题：支持即长周期动态壁纸，不支持即兼容版。 */
export function motionCapabilityHeadline(access: MotionCapabilityAccess): string {
  if (!access.detected) { return '尚未检测'; }
  if (access.osChanged) { return '系统已更新，请重新实测'; }
  if (access.supported) { return '可尝试长片段编辑'; }
  return access.forced ? '已强制打开动态壁纸组件' : '使用兼容版动态壁纸';
}

/** 结果说明：告诉用户哪些功能开放、哪些隐藏。 */
export function motionCapabilityDetail(access: MotionCapabilityAccess): string {
  if (!access.detected) { return '检测后会按设备能力开放动态壁纸功能。'; }
  if (access.supported) { return '可尝试高帧率和长片段。锁屏、桌面和自动重播需分别实测。'; }
  if (access.forced) { return '高帧率与长片段已打开，但系统可能退回静态壁纸。'; }
  return '兼容档最多 60 帧。可分别实测锁屏和桌面效果。';
}

type ProbeRowState = 'pending' | 'running' | 'good' | 'limited' | 'unknown';

/** 每一项探测至少停留这么久，让用户看清逐项进行的过程。 */
const PROBE_MIN_STEP_MS: number = 650;

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, Math.max(0, ms)); });
}

function deviceLabel(type: string): string {
  if (type === 'tablet') { return 'Pad'; }
  if (type === 'phone') { return '手机'; }
  if (type === '2in1' || type === 'pc') { return '鸿蒙电脑'; }
  return '其它设备';
}

/**
 * 本机能力探测页：首次引导、老用户升级后的补测都使用它。
 * autoDetect 为 true 时出现即逐项探测：设备类型 → 在沙箱播放一张测试动态照片（不写入图库）→ 相机实况处理能力，
 * 两项组合判断这台设备是否属于“能播放动态照片、系统却不做实况处理”的 Pad 情况，然后保存结果。
 */
@Component
export struct MotionCapabilityPanel {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('motionCapabilityRevision') @Watch('refresh') capabilityRevision: number = 0;
  @Prop autoDetect: boolean = false;
  @Prop primaryLabel: string = '开始使用';
  onDone: () => void = (): void => {};
  @State private detecting: boolean = false;
  @State private access: MotionCapabilityAccess = motionCapabilitySnapshot().access;
  @State private basis: string = '';
  @State private recordSource: MotionCapabilitySource | '' = '';
  @State private deviceType: string = '';
  @State private playbackState: ProbeRowState = 'pending';
  @State private cameraState: ProbeRowState = 'pending';
  @State private playback: MovingPhotoPlaybackSupport = 'unknown';
  @State private camera: CameraMovingPhotoSupport = 'unknown';
  @State private photoReady: boolean = false;
  @State private playing: boolean = false;
  @State private entered: boolean = false;
  private probePhoto: photoAccessHelper.MovingPhoto | null = null;
  private probeController: MovingPhotoViewController = new MovingPhotoViewController();
  private playbackResolve: ((value: MovingPhotoPlaybackSupport) => void) | null = null;
  private playbackTimer: number = -1;
  private active: boolean = false;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }

  aboutToAppear(): void {
    this.active = true;
    try { this.deviceType = deviceInfo.deviceType; } catch (_error) { this.deviceType = ''; }
    this.refresh();
    setTimeout((): void => { if (this.active) { this.entered = true; } }, 30);
    if (this.autoDetect) {
      this.detect();
    } else {
      this.showStoredResult();
    }
  }

  aboutToDisappear(): void {
    this.active = false;
    this.settlePlayback('unknown');
    // 先停止系统动态照片播放，再清理底层沙箱临时文件，避免播放器访问已删除文件。
    try { this.probeController.stopPlayback(); } catch (_error) {}
    this.photoReady = false;
    this.probePhoto = null;
    cleanupProbeMovingPhoto(getContext(this));
  }

  private refresh(): void {
    const snapshot: MotionCapabilitySnapshot = motionCapabilitySnapshot();
    this.access = snapshot.access;
    const record: MotionCapabilityRecord | null = snapshot.record;
    this.basis = record !== null ? motionCapabilityBasisText(record.basis) : '';
    this.recordSource = record !== null ? record.source : '';
  }

  /** 不自动探测时展示上一次保存的结果。 */
  private showStoredResult(): void {
    const record: MotionCapabilityRecord | null = motionCapabilitySnapshot().record;
    if (record === null) { return; }
    this.playback = record.movingPhotoPlayback ?? 'unknown';
    this.camera = record.cameraMovingPhoto;
    this.playbackState = this.playbackRowState(this.playback);
    this.cameraState = this.processingRowState();
  }

  private playbackRowState(value: MovingPhotoPlaybackSupport): ProbeRowState {
    return value === 'supported' ? 'good' : value === 'unsupported' ? 'limited' : 'unknown';
  }

  /** 系统不做实况处理才是长周期能播放的前提，所以“不处理”显示为正面结果。 */
  private processingRowState(): ProbeRowState {
    const profile: MotionDeviceProfile = this.profile();
    return profile === 'play-without-processing' ? 'good' : profile === 'play-with-processing' ? 'limited' : 'unknown';
  }

  private settlePlayback(value: MovingPhotoPlaybackSupport): void {
    if (this.playbackTimer >= 0) { clearTimeout(this.playbackTimer); this.playbackTimer = -1; }
    const resolve: ((value: MovingPhotoPlaybackSupport) => void) | null = this.playbackResolve;
    this.playbackResolve = null;
    if (resolve !== null) { resolve(value); }
  }

  /** 挂上系统 MovingPhotoView，等待开始播放或出错回调；超时记为未确认。 */
  private awaitPlayback(): Promise<MovingPhotoPlaybackSupport> {
    return new Promise<MovingPhotoPlaybackSupport>((resolve: (value: MovingPhotoPlaybackSupport) => void): void => {
      this.playbackResolve = resolve;
      this.playbackTimer = setTimeout((): void => {
        this.playbackTimer = -1;
        this.settlePlayback('unknown');
      }, PLAYBACK_PROBE_TIMEOUT_MS);
      this.photoReady = true;
    });
  }

  private async detect(): Promise<void> {
    if (this.detecting) { return; }
    this.detecting = true;
    this.playbackState = 'running';
    this.cameraState = 'pending';
    const ctx: Context = getContext(this);
    let playback: MovingPhotoPlaybackSupport = 'unknown';
    try {
      let started: number = Date.now();
      const photo: photoAccessHelper.MovingPhoto | null = await loadProbeMovingPhoto(ctx);
      if (!this.active) { return; }
      if (photo !== null) {
        this.probePhoto = photo;
        playback = await this.awaitPlayback();
        if (!this.active) { return; }
      }
      await sleep(PROBE_MIN_STEP_MS - (Date.now() - started));
      if (!this.active) { return; }
      this.playback = playback;
      this.playbackState = this.playbackRowState(playback);
      this.cameraState = 'running';
      started = Date.now();
      const snapshot: MotionCapabilitySnapshot = await runAutoMotionDetection(ctx, playback);
      await sleep(PROBE_MIN_STEP_MS - (Date.now() - started));
      if (!this.active) { return; }
      this.camera = snapshot.record !== null ? snapshot.record.cameraMovingPhoto : 'unknown';
      this.cameraState = this.processingRowState();
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'auto detection failed');
      if (this.active) {
        if (this.playbackState === 'running') { this.playbackState = 'unknown'; }
        this.cameraState = 'unknown';
      }
    } finally {
      if (this.active) {
        animateTo({ duration: 360, curve: Curve.FastOutSlowIn }, (): void => {
          this.detecting = false;
          this.refresh();
        });
      }
    }
  }

  private hue(): string { return this.access.supported ? SUPPORTED_HUE : LIMITED_HUE; }

  private playbackValue(): string {
    if (this.playbackState === 'pending') { return '等待探测'; }
    if (this.playbackState === 'running') { return this.playing ? '正在播放测试动态照片…' : '正在载入测试动态照片…'; }
    if (this.playback === 'supported') { return '能播放'; }
    if (this.playback === 'unsupported') { return '无法播放'; }
    return '未确认';
  }

  /** 系统实况处理：按设备画像说明（手机的相机查询不可靠，见 motionDeviceProfile）。 */
  private cameraValue(): string {
    if (this.cameraState === 'pending') { return '等待探测'; }
    if (this.cameraState === 'running') { return '正在查询…'; }
    const profile: MotionDeviceProfile = this.profile();
    if (profile === 'play-without-processing') { return '仅验证应用内播放'; }
    if (profile === 'play-with-processing') { return '建议先试短片'; }
    return '未确认';
  }

  private observationText(label: string, value: string): string {
    const data = motionCapabilitySnapshot().observations;
    const lock: boolean = label === '锁屏播放';
    const target: boolean = lock || label === '桌面播放';
    const trigger: number = (lock ? data.lockTrigger : data.homeTrigger) ?? 0;
    const repeated: boolean = (lock ? data.lockRepeated : data.homeRepeated) === true;
    const text: string = value === 'failed' ? '未通过' : value !== 'passed' ? '待验证' :
      label === '编码验证' ? '已验证' : target && repeated ? '用户观察到重复' : '观察到运动';
    return target && trigger > 0 ? this.tr(['', '首次应用', '亮屏后', '返回桌面'][trigger]) + ' · ' +
      this.tr(text) : this.tr(text);
  }

  @Builder observationRow(label: string, value: string): void {
    Row({ space: 10 }) {
      Text(this.tr(label)).fontSize(12).fontColor(this.pal().text2).layoutWeight(1)
      Text(this.observationText(label, value))
        .fontSize(12).fontColor(this.pal().text)
    }.width('100%')
  }

  private profile(): MotionDeviceProfile {
    return motionDeviceProfile(this.deviceType, this.playback, this.camera);
  }

  /** 探测舞台：迷你屏幕里播放测试动态照片，外圈光晕随结果变色。 */
  @Builder private stage() {
    Stack() {
      Column().width(230).height(230).borderRadius(115)
        .radialGradient({ center: ['50%', '50%'], radius: 115,
          colors: [[tint(this.detecting ? '#8A93A6' : this.hue(), this.detecting ? '1F' : '38'), 0],
            [tint(this.detecting ? '#8A93A6' : this.hue(), '00'), 1]] })
        .scale({ x: this.entered ? 1 : 0.7, y: this.entered ? 1 : 0.7 })
        .animation({ duration: 700, curve: curves.springMotion(0.5, 0.8) })
      Stack({ alignContent: Alignment.Bottom }) {
        Column().width('100%').height('100%')
          .linearGradient({ angle: 160, colors: [['#26324F', 0], ['#121A2E', 1]] })
        if (this.photoReady && this.probePhoto !== null) {
          MovingPhotoView({ movingPhoto: this.probePhoto as photoAccessHelper.MovingPhoto, controller: this.probeController })
            .width('100%').height('100%').muted(true).objectFit(ImageFit.Cover).repeatPlay(true)
            .onPrepared((): void => { try { this.probeController.startPlayback(); } catch (_error) {} })
            .onStart((): void => { this.playing = true; this.settlePlayback('supported'); })
            .onError((): void => { this.playing = false; this.settlePlayback('unsupported'); })
            .accessibilityLevel('no')
        } else {
          Column() {
            SymbolGlyph($r('sys.symbol.livephoto')).fontSize(34).fontColor(['#99FFFFFF'])
          }.width('100%').height('100%').justifyContent(FlexAlign.Center)
        }
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.livephoto')).fontSize(12).fontColor([Color.White])
          Text(this.tr(this.playing ? '测试动态照片' : '准备中')).fontSize(10).fontColor(Color.White)
        }
        .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(10).backgroundColor('#59000000')
        .margin({ bottom: 10 })
      }
      .width(112).height(176).borderRadius(22).clip(true)
      .border({ width: 3, color: this.detecting ? '#3DFFFFFF' : tint(this.hue(), '99') })
      .shadow({ radius: 26, color: tint(this.hue(), this.detecting ? '26' : '59'), offsetY: 10 })
      .animation({ duration: 420, curve: Curve.FastOutSlowIn })
      // 结果徽标：检测完成后从右下角弹出。
      if (!this.detecting && this.access.detected) {
        Stack() {
          SymbolGlyph(this.access.supported ? $r('sys.symbol.checkmark_circle_fill')
            : $r('sys.symbol.exclamationmark_circle_fill')).fontSize(34).fontColor([this.hue()])
        }
        .width(44).height(44).borderRadius(22).backgroundColor(this.pal().bg)
        .position({ x: 150, y: 168 })
        .transition(TransitionEffect.scale({ x: 0.3, y: 0.3 }).combine(TransitionEffect.OPACITY)
          .animation({ duration: 420, curve: curves.springMotion(0.42, 0.7) }))
      }
    }
    .width(230).height(230)
  }

  @Builder private probeList() {
    Column() {
      CapabilityProbeRow({ icon: this.deviceType === 'phone' ? $r('sys.symbol.phone') : this.deviceType === 'tablet'
        ? $r('sys.symbol.pad') : $r('sys.symbol.computer'), title: '设备类型', value: deviceLabel(this.deviceType),
        state: this.deviceType.length > 0 ? 'good' : 'unknown', order: 0, entered: this.entered })
      Divider().color(this.pal().divider).margin({ left: 48 })
      CapabilityProbeRow({ icon: $r('sys.symbol.livephoto'), title: '动态照片播放', value: this.playbackValue(),
        state: this.playbackState, order: 1, entered: this.entered })
      Divider().color(this.pal().divider).margin({ left: 48 })
      CapabilityProbeRow({ icon: $r('sys.symbol.camera_fill'), title: '系统实况处理', value: this.cameraValue(),
        state: this.cameraState, order: 2, entered: this.entered })
    }
    .width('100%').padding({ left: 14, right: 14, top: 4, bottom: 4 })
    .borderRadius(AppTheme.radius.lg).backgroundColor(this.pal().card)
  }

  @Builder private conclusion() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.tr(motionCapabilityHeadline(this.access))).fontSize(17).fontWeight(FontWeight.Bold)
          .fontColor(this.hue()).layoutWeight(1)
        if (this.recordSource !== 'manual' && this.profile() === 'play-without-processing') {
          Text(this.tr('Pad 同款')).fontSize(11).fontWeight(FontWeight.Medium).fontColor(SUPPORTED_HUE)
            .padding({ left: 8, right: 8, top: 2, bottom: 2 }).borderRadius(9).backgroundColor(tint(SUPPORTED_HUE, '1F'))
        }
      }.width('100%')
      Text(this.tr(this.recordSource === 'manual' && this.basis.length > 0
        ? this.basis : motionDeviceProfileText(this.profile()))).fontSize(13).lineHeight(19)
        .fontColor(this.pal().text).width('100%')
      Text(this.tr(motionCapabilityDetail(this.access))).fontSize(12).lineHeight(18)
        .fontColor(this.pal().text2).width('100%')
      this.observationRow('编码验证', motionCapabilitySnapshot().observations.encoder)
      this.observationRow('图库播放', motionCapabilitySnapshot().observations.gallery)
      this.observationRow('锁屏播放', motionCapabilitySnapshot().observations.lockScreen)
      this.observationRow('桌面播放', motionCapabilitySnapshot().observations.desktop)
    }
    .width('100%').padding(16).borderRadius(AppTheme.radius.lg)
    .linearGradient({ angle: 135, colors: [[tint(this.hue(), '1A'), 0], [tint(this.hue(), '08'), 1]] })
    .border({ width: 0.5, color: tint(this.hue(), '40') })
    .accessibilityGroup(true)
    .transition(TransitionEffect.translate({ y: 16 }).combine(TransitionEffect.OPACITY)
      .animation({ duration: 380, curve: Curve.FastOutSlowIn }))
  }

  /** 弹窗按内容自适应高度：不撑满父容器，按钮紧跟内容；超出屏幕时由系统弹窗滚动。 */
  build() {
    Column() {
      Column({ space: 14 }) {
        this.stage()
        Column({ space: 6 }) {
          Text(this.tr('本机能力探测')).fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
          Text(this.tr('在应用内测试播放并查询相机能力，不修改壁纸。请分别确认锁屏和桌面效果。'))
            .fontSize(AppTheme.fontSize.body - 1).lineHeight(22).fontColor(this.pal().text2).textAlign(TextAlign.Center)
        }.alignItems(HorizontalAlign.Center)
        this.probeList()
        if (!this.detecting && this.access.detected) {
          this.conclusion()
        }
        // 各设备的开放情况：让手机与电脑用户知道这是阶段性安排，而不是检测故障。
        Column({ space: 10 }) {
          Text(this.tr('各设备开放情况')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.pal().text2)
            .width('100%')
          DeviceSupportList({ compact: true })
        }
        .width('100%').padding(16).borderRadius(AppTheme.radius.lg).backgroundColor(this.pal().card)
        Text(this.tr('系统升级后请重新实测。强制打开仅影响编辑工具。'))
          .fontSize(12).lineHeight(18).fontColor(this.pal().text3).textAlign(TextAlign.Center)
      }
      .width('100%').padding({ left: 24, right: 24, top: 4, bottom: 8 }).alignItems(HorizontalAlign.Center)
      .constraintSize({ maxWidth: 520 })

      // 外层容器提供边距：width('100%') 叠加 margin 会溢出到屏幕边缘。
      Column() {
        Button(this.tr(this.detecting ? '正在探测…' : this.primaryLabel)).id('motion_capability_done')
          .height(48).width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Color.White).borderRadius(24)
          .linearGradient({ angle: 100, colors: [[mixHex(this.detecting ? '#8A93A6' : this.hue(), '#FFFFFF', 0.35), 0],
            [this.detecting ? '#8A93A6' : this.hue(), 1]] })
          .enabled(!this.detecting).opacity(this.detecting ? 0.6 : 1)
          .animation({ duration: 300, curve: Curve.FastOutSlowIn })
          .onClick((): void => { this.onDone(); })
      }
      .width('100%').padding({ left: 24, right: 24, top: 8, bottom: 12 }).constraintSize({ maxWidth: 520 })
    }
    .width('100%').alignItems(HorizontalAlign.Center)
  }
}

/** 把打包的测试资源复制到缓存；分块处理短写。 */
function copyRawFile(context: Context, rawPath: string, target: string): void {
  const content: Uint8Array = context.resourceManager.getRawFileContentSync(rawPath);
  const file: fileIo.File = fileIo.openSync(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let written: number = 0;
    while (written < content.byteLength) {
      const chunk: ArrayBuffer = content.buffer.slice(content.byteOffset + written, content.byteOffset + content.byteLength);
      const count: number = fileIo.writeSync(file.fd, chunk, { offset: written });
      if (count <= 0) { throw new Error('写入测试资源失败'); }
      written += count;
    }
  } finally {
    fileIo.closeSync(file);
  }
}

function removeQuietly(path: string): void {
  try { if (fileIo.accessSync(path)) { fileIo.unlinkSync(path); } } catch (_error) { /* 缓存清理失败不影响结果。 */ }
}

/**
 * 实测：保存一张 5 秒/60fps/300 帧的测试实况照片到图库，用户在图库设为壁纸后回来确认。
 * 支持长周期的设备会播放它；会做相机实况处理的设备超过帧数上限会退回静态，从而区分两者。
 */
@Component
export struct MotionCapabilityTest {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('appInBackground') appInBackground: boolean = false;
  onDone: () => void = (): void => {};
  @State private saving: boolean = false;
  @State private confirming: boolean = false;
  @State private targetIndex: number = 2;
  @State private triggerIndex: number = 0;
  @State private savedUri: string = '';
  @State private status: string = '';
  @State private result: string = '';
  private active: boolean = false;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }

  aboutToAppear(): void { this.active = true; }
  aboutToDisappear(): void { this.active = false; }

  /** 必须在 SaveButton 授权回调中立即调用。 */
  private async save(): Promise<void> {
    if (this.saving || this.savedUri.length > 0) { return; }
    this.saving = true;
    this.status = '';
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const dir: string = `${ctx.cacheDir}/${TEST_DIR}`;
    const clip: string = `${dir}/motion_test.mp4`;
    const cover: string = `${dir}/motion_test_cover.jpg`;
    try {
      if (!fileIo.accessSync(dir)) { fileIo.mkdirSync(dir); }
      copyRawFile(ctx, TEST_CLIP, clip);
      copyRawFile(ctx, TEST_COVER, cover);
      const saved: GallerySaveResult = await saveMovingPhoto(ctx, cover, clip, 'Waleno 能力实测');
      if (!this.active) { return; }
      if (!saved.ok) {
        this.status = saved.errorMessage.length > 0 ? saved.errorMessage : '保存失败，请重试。';
        return;
      }
      this.savedUri = saved.uri;
      this.status = saved.verifyChecked && !saved.verifiedMovingPhoto
        ? '已保存，但图库没有把它识别为动态照片；实测结果可能不准确。' : '';
      await this.openSaved();
    } catch (_error) {
      if (this.active) { this.status = '准备测试壁纸失败，请重试。'; }
    } finally {
      removeQuietly(clip);
      removeQuietly(cover);
      if (this.active) { this.saving = false; }
    }
  }

  private async openSaved(): Promise<void> {
    if (this.savedUri.length === 0 || this.appInBackground) { return; }
    const opened: boolean = await openGallery(getContext(this) as common.UIAbilityContext, this.savedUri);
    if (!opened && this.active) { this.status = '已保存，请在图库中打开名为“Waleno 能力实测”的动态照片。'; }
  }

  private async confirm(moving: boolean, repeated: boolean = false): Promise<void> {
    if (this.confirming || this.result.length > 0) { return; }
    this.confirming = true;
    this.status = '';
    try {
      if (this.targetIndex === 0) {
        recordMotionObservation('gallery', moving);
        this.result = '图库播放结果已记录';
        return;
      }
      const snapshot: MotionCapabilitySnapshot = await recordManualMotionResult(getContext(this), moving,
        this.targetIndex === 1 ? 'lockScreen' : 'desktop', this.triggerIndex, repeated);
      if (!this.active) { return; }
      const lock: string = snapshot.observations.lockScreen;
      const home: string = snapshot.observations.desktop;
      this.result = this.tr('锁屏播放') + ' · ' + this.tr(lock === 'passed' ? '观察到运动' : lock === 'failed' ? '没动' : '待验证') +
        '\n' + this.tr('桌面播放') + ' · ' + this.tr(home === 'passed' ? '观察到运动' : home === 'failed' ? '没动' : '待验证');
    } catch (_error) {
      if (this.active) { this.status = '保存实测结果失败，请重试。'; }
    } finally {
      if (this.active) { this.confirming = false; }
    }
  }

  /** 弹窗按内容自适应高度，不使用撑满父容器的 Scroll。 */
  build() {
    Column({ space: 16 }) {
      Text(this.tr('用一张测试壁纸确认这台设备能否播放长周期动态壁纸。测试壁纸为 5 秒、300 帧，设为壁纸后会改变当前壁纸。'))
        .fontSize(14).lineHeight(21).fontColor(this.pal().text2).width('100%')
      CapabilityTestStep({ index: 1, title: '保存测试壁纸',
        desc: '保存一张名为“Waleno 能力实测”的动态照片到图库。', done: this.savedUri.length > 0 })
      if (this.savedUri.length === 0) {
        SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY, buttonType: ButtonType.Capsule })
          .width('100%').height(46).enabled(!this.saving)
          .onClick((_event: ClickEvent, result: SaveButtonOnClickResult, error?: BusinessError<void>): void => {
            if (result === SaveButtonOnClickResult.SUCCESS) { this.save(); }
            else { this.status = (error?.message && error.message.length > 0) ? error.message : '未获得图库保存授权'; }
          })
      } else {
        Button(this.tr('再次打开图库')).width('100%').height(46).fontSize(15)
          .fontColor(this.pal().text).backgroundColor(this.pal().surface)
          .onClick((): void => { this.openSaved(); })
      }
      CapabilityTestStep({ index: 2, title: '在图库中设为壁纸',
        desc: '点开这张动态照片 →「更多」→「设置为壁纸」，打开动态开关后应用。', done: false })
      CapabilityTestStep({ index: 3, title: '回来确认',
        desc: '选择刚才观察的位置，确认画面里的计数和色块是否在动。', done: this.result.length > 0 })
      Select([{ value: this.tr('图库播放') }, { value: this.tr('锁屏播放') }, { value: this.tr('桌面播放') }])
        .selected(this.targetIndex)
        .value(this.tr(['图库播放', '锁屏播放', '桌面播放'][this.targetIndex]))
        .enabled(!this.confirming).width('100%')
        .onSelect((index: number): void => { this.targetIndex = index; this.triggerIndex = 0; this.result = ''; })
      if (this.result.length === 0) {
        if (this.targetIndex > 0) {
          Select([{ value: this.tr('未指定触发方式') }, { value: this.tr('首次应用') },
            { value: this.tr('亮屏后') }, { value: this.tr('返回桌面') }])
            .selected(this.triggerIndex)
            .value(this.tr(['未指定触发方式', '首次应用', '亮屏后', '返回桌面'][this.triggerIndex]))
            .enabled(!this.confirming).width('100%')
            .onSelect((index: number): void => { this.triggerIndex = index; })
        }
        Row({ space: 10 }) {
          Button(this.tr('在动')).id('motion_test_moving').layoutWeight(1).height(46).fontSize(15)
            .fontColor(Color.White).backgroundColor(SUPPORTED_HUE)
            .enabled(this.savedUri.length > 0 && !this.confirming)
            .opacity(this.savedUri.length > 0 && !this.confirming ? 1 : 0.45)
            .onClick((): void => { this.confirm(true); })
          if (this.targetIndex > 0) {
            Button(this.tr('重复播放')).layoutWeight(1).height(46).fontSize(14)
              .enabled(this.savedUri.length > 0 && !this.confirming)
              .onClick((): void => { this.confirm(true, true); })
          }
          Button(this.tr('没动')).id('motion_test_static').layoutWeight(1).height(46).fontSize(15)
            .fontColor(Color.White).backgroundColor(LIMITED_HUE)
            .enabled(this.savedUri.length > 0 && !this.confirming)
            .opacity(this.savedUri.length > 0 && !this.confirming ? 1 : 0.45)
            .onClick((): void => { this.confirm(false); })
        }.width('100%')
        Button(this.tr('没看清，保留上次结果')).enabled(!this.confirming).width('100%')
          .onClick((): void => { this.onDone(); })
      } else {
        Text(this.tr(this.result)).fontSize(14).lineHeight(21).fontColor(this.pal().text).width('100%')
          .padding(14).borderRadius(AppTheme.radius.md).backgroundColor(this.pal().card)
        Button(this.tr('完成')).width('100%').height(46).fontSize(15).fontColor(this.pal().onPrimary)
          .backgroundColor(this.pal().primary).onClick((): void => { this.onDone(); })
      }
      if (this.status.length > 0) {
        Text(this.tr(this.status)).fontSize(13).lineHeight(19).fontColor(this.pal().danger).width('100%')
      }
    }
    .width('100%').padding({ left: 20, right: 20, top: 4, bottom: 12 })
  }
}

/** 实测步骤行：独立组件接收 @Prop done，保证步骤 1/3 完成徽章随状态响应式变绿。 */
@Component
struct CapabilityTestStep {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop index: number = 1;
  @Prop title: string = '';
  @Prop desc: string = '';
  @Prop done: boolean = false;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }

  build() {
    Row({ space: 12 }) {
      Text(this.index.toString()).fontSize(12).fontWeight(FontWeight.Bold).fontColor(Color.White)
        .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
        .backgroundColor(this.done ? SUPPORTED_HUE : this.pal().text3)
      Column({ space: 4 }) {
        Text(this.tr(this.title)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        Text(this.tr(this.desc)).fontSize(13).lineHeight(19).fontColor(this.pal().text2)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Top)
  }
}

/** 探测清单的一行：独立组件，状态变化时随父组件刷新（多参数 @Builder 按值传参不会刷新）。 */
@Component
struct CapabilityProbeRow {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @Prop icon: Resource = $r('sys.symbol.info_circle_fill');
  @Prop title: string = '';
  @Prop value: string = '';
  @Prop state: ProbeRowState = 'pending';
  @Prop order: number = 0;
  @Prop entered: boolean = false;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor); }
  private settled(): boolean { return this.state === 'good' || this.state === 'limited'; }
  private hue(): string { return this.state === 'good' ? SUPPORTED_HUE : LIMITED_HUE; }

  build() {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(this.icon).fontSize(18)
          .fontColor([this.state === 'pending' ? this.pal().text3 : this.settled() ? this.hue() : this.pal().text2])
      }
      .width(36).height(36).borderRadius(12).justifyContent(FlexAlign.Center)
      .backgroundColor(this.settled() ? tint(this.hue(), '1F') : this.pal().surface)
      .animation({ duration: 300, curve: Curve.FastOutSlowIn })
      Column({ space: 2 }) {
        Text(this.tr(this.title)).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.pal().text)
        Text(this.tr(this.value)).fontSize(12).lineHeight(17)
          .fontColor(this.settled() ? this.hue() : this.pal().text2)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.state === 'running') {
        LoadingProgress().width(22).height(22).color(this.pal().text2)
      } else if (this.settled()) {
        SymbolGlyph(this.state === 'good' ? $r('sys.symbol.checkmark_circle_fill')
          : $r('sys.symbol.exclamationmark_circle_fill')).fontSize(20).fontColor([this.hue()])
          .transition(TransitionEffect.scale({ x: 0.4, y: 0.4 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 360, curve: curves.springMotion(0.4, 0.7) }))
      } else if (this.state === 'unknown') {
        Text('—').fontSize(16).fontColor(this.pal().text3)
      }
    }
    .width('100%').padding({ top: 10, bottom: 10 })
    .opacity(this.entered ? (this.state === 'pending' ? 0.55 : 1) : 0)
    .translate({ y: this.entered ? 0 : 14 })
    .animation({ duration: 420, delay: this.order * 70, curve: Curve.FastOutSlowIn })
    .accessibilityGroup(true)
    .accessibilityText(this.tr(this.title) + '，' + this.tr(this.value))
  }
}
