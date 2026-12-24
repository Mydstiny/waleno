/**
 * SetupJourney.ets — 分步引导弹窗的内容：配置网络加速（flow=network）或部署自己的后端（flow=backend）。
 *
 * 每一步满足条件后才能继续：能自动验证的由应用验证，只有用户知道的由用户逐条确认。
 * 进度保存在本机，中途离开可以接着做；应用不收集服务器地址、账号或密钥；访问令牌只在最后一步验证通过后存入系统安全存储。
 * 由宿主用 bindSheet 打开：Pad 居中大窗左右分栏，手机从底部弹出。高宽见 journeySheetHeight / journeySheetWidth。
 */
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import { translateAppText } from '../../common/AppI18n';
import { WpButtonKind } from '../../common/DesignTokens';
import { LiquidMotion } from '../../common/LiquidMotion';
import { hexToRgba, Palette, paletteFor } from '../../common/Theme';
import { WpButton } from '../WpButton';
import { ProxyNodeSheet } from '../ProxyNodeSheet';
import { ProxySubscriptionAddSheet } from '../ProxySubscriptionSheet';
import { JourneyCheckRow, JourneyConfirm, JourneyTrack } from './JourneyParts';
import { JourneyMood, JourneyScene } from './JourneyScene';
import { accessTokenProblem, BACKEND_PACKAGE_NAME, backendUrlProblem, BackendReply, buildDeployPrompt,
  OPEN_SOURCE_URL, parseBackendReply } from '../../model/BackendDeploy';
import { ProxyNodePublic, ProxyRuntimeSnapshot, ProxyRuntimeStatus, ProxySubscriptionPublic } from '../../model/ProxyModels';
import { SearchResult } from '../../model/WallpaperItem';
import { ApiClient } from '../../services/ApiClient';
import { BackendCheckId, BackendCheckResult, BackendCheckState, checkBackend, saveBackendToken } from '../../services/BackendAccess';
import { proxyConfigStore } from '../../services/proxy/ProxyConfigStore';
import { proxyLifecycleService } from '../../services/proxy/ProxyLifecycleService';
import { proxyRuntimeService } from '../../services/proxy/ProxyRuntimeService';
import { ProxySubscriptionImportResult, proxySubscriptionService } from '../../services/proxy/ProxySubscriptionService';

const STORE: string = 'setup_journey';
const APP_PREFERENCES: string = 'WallpaperEnginePrefs';
const WIDE_WIDTH: number = 640;
const REPLY_SETTLE_MS: number = 700;

/** Pad 上的弹窗宽度；手机返回 undefined，由系统铺满。 */
export function journeySheetWidth(breakpoint: string, viewport: number): number | undefined {
  return breakpoint === 'sm' ? undefined : Math.min(940, Math.max(360, viewport - 96));
}

/** 弹窗高度：留出上下边距，最高 680。 */
export function journeySheetHeight(breakpoint: string, viewport: number): number {
  const room: number = viewport > 0 ? viewport : 720;
  return breakpoint === 'sm' ? Math.max(420, room - 60) : Math.min(680, Math.max(420, room - 72));
}

interface JourneyStep { id: string; title: string; summary: string; }

const NETWORK_STEPS: JourneyStep[] = [
  { id: 'probe', title: '检查能否直连', summary: '有些网络可以直接访问 Steam，先看看你需不需要加速。' },
  { id: 'subscribe', title: '添加加速订阅', summary: '粘贴你自备的订阅链接，应用会解析出可用节点。链接只保存在本机。' },
  { id: 'node', title: '选一个节点', summary: '先点全部测速，再选延迟低的节点。' },
  { id: 'enable', title: '开启加速', summary: '只影响本应用的请求，不改变系统网络。' },
  { id: 'preview', title: '确认能看到预览图', summary: '从 Steam 取几张真实预览图，看到它们就说明已经连通。' },
];

const BACKEND_STEPS: JourneyStep[] = [
  { id: 'intro', title: '开始之前', summary: '原件由你自己的服务器、用你自己的 Steam 账号取回。先确认三件事。' },
  { id: 'server', title: '准备服务器', summary: '应用不会询问你的服务器地址、账号或密钥，这些只在你和自己的 AI 之间沟通。' },
  { id: 'agent', title: '交给 AI 部署', summary: '把提示词发给你电脑上能执行命令的 AI 助手，例如 Claude Code 或 Codex。它会向你询问服务器信息，然后通过 SSH 完成安装。' },
  { id: 'steam', title: '扫码登录 Steam', summary: 'AI 会给你一条命令，在自己的终端运行后出现二维码，用 Steam 手机 App 扫描并确认。' },
  { id: 'connect', title: '填入接口', summary: '把 AI 最后返回的两行粘贴到这里，应用会逐项检查。' },
];

@Component
export struct SetupJourney {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  @StorageProp('haloColor') haloColor: string = '#FFFFFF';
  @StorageProp('bottomRectHeight') bottomRectHeight: number = 0;
  @Prop flow: string = 'network';
  /** 直接打开某一步；小于 0 时接着上次的进度。 */
  @Prop startStep: number = -1;
  /** done 表示整条路线已完成。 */
  onClose: (done: boolean) => void = (_done: boolean): void => {};
  @State private step: number = 0;
  @State private heading: number = 1;
  @State private ready: boolean = false;
  @State private mood: JourneyMood = 'idle';
  @State private message: string = '';
  @State private finished: boolean = false;
  @State private wide: boolean = false;
  @State private keyboard: number = 0;
  // 网络路线
  @State private subscriptions: number = 0;
  @State private nodes: number = 0;
  @State private nodeName: string = '';
  @State private addingAnother: boolean = false;
  @State private previews: string[] = [];
  @State private loadedPreviews: number = 0;
  // 后端路线
  @State private confirms: boolean[] = [false, false, false];
  @State private copied: boolean = false;
  @State private exported: boolean = false;
  @State private reply: string = '';
  @State private backendUrl: string = '';
  @State private token: string = '';
  @State private checks: BackendCheckState[] = ['waiting', 'waiting', 'waiting', 'waiting'];
  private alive: boolean = true;
  private work: number = 0;
  private replyTimer: number = -1;

  private tr(text: string): string { return translateAppText(text, this.appLanguage); }
  private pal(): Palette { return paletteFor(this.currentTheme, this.accentColor, this.haloColor); }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }
  private steps(): JourneyStep[] { return this.flow === 'backend' ? BACKEND_STEPS : NETWORK_STEPS; }
  private now(): string { return this.steps()[Math.min(this.step, this.steps().length - 1)].id; }
  private toast(text: string): void { promptAction.showToast({ message: this.tr(text), duration: 2200 }); }

  aboutToAppear(): void {
    let start: number = 0;
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(this.ctx(), { name: STORE });
      if (this.flow === 'backend') { start = store.getSync('backendStep', 0) as number; }
    } catch (_error) {
      // 没有保存过进度。
    }
    if (this.startStep >= 0) { start = this.startStep; }
    this.step = Number.isInteger(start) ? Math.max(0, Math.min(this.steps().length - 1, start)) : 0;
    this.enter();
  }

  aboutToDisappear(): void {
    this.persist();
    clearTimeout(this.replyTimer);
    this.alive = false;
    this.work += 1;
  }

  private persist(): void {
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(this.ctx(), { name: STORE });
      if (this.flow === 'backend') { store.putSync('backendStep', this.finished ? 0 : this.step); }
      store.flush();
    } catch (_error) {
      // 保存失败只影响下次能否接着做。
    }
  }

  private tone(): string { return this.mood === 'failed' ? this.pal().danger : this.mood === 'ok' ? this.pal().success : this.pal().primary; }

  /** 已打通的线段数，决定示意图点亮到哪里。 */
  private reached(): number {
    if (this.finished) { return 2; }
    if (this.flow === 'network') { return this.now() === 'preview' ? (this.ready ? 2 : 1) : this.now() === 'enable' && this.ready ? 1 : 0; }
    return this.now() === 'connect' ? (this.checks[3] === 'ok' ? 2 : this.checks[1] === 'ok' ? 1 : 0) : this.now() === 'steam' ? 1 : 0;
  }

  private go(delta: number): void {
    const next: number = this.step + delta;
    if (next < 0 || next >= this.steps().length) { return; }
    this.heading = delta;
    this.getUIContext().animateTo({ duration: LiquidMotion.duration(360), curve: Curve.FastOutSlowIn }, (): void => {
      this.step = next;
      this.enter();
    });
    this.persist();
  }

  /** 进入一步：恢复这一步的条件，并启动可以自动进行的检查。 */
  private enter(): void {
    this.work += 1;
    this.message = '';
    this.mood = 'idle';
    this.ready = false;
    this.confirms = [false, false, false];
    const id: string = this.now();
    if (id === 'probe') { this.probe(); }
    else if (id === 'subscribe') { this.addingAnother = false; this.readSubscriptions(); }
    else if (id === 'node') { this.readNode(); }
    else if (id === 'enable') { this.ready = proxyRuntimeService.getSnapshot().status === ProxyRuntimeStatus.Running; this.mood = this.ready ? 'ok' : 'idle'; }
    else if (id === 'preview') { this.loadPreviews(); }
    else if (id === 'agent') { this.copied = false; this.exported = false; }
    else if (id === 'connect') { this.checks = ['waiting', 'waiting', 'waiting', 'waiting']; }
  }

  private current(id: number): boolean { return this.alive && id === this.work; }

  // ───────── 网络路线 ─────────

  private async probe(): Promise<void> {
    const id: number = ++this.work;
    this.mood = 'working';
    this.message = '正在尝试直接访问 Steam…';
    let direct: boolean = false;
    try { direct = (await ApiClient.trendingDirect(1)).items.length > 0; } catch (_error) { direct = false; }
    if (!this.current(id)) { return; }
    this.ready = true;
    this.mood = direct ? 'ok' : 'failed';
    this.message = direct ? '可以访问 Steam，不需要再配置加速。' : '无法直接访问 Steam，需要配置加速。';
    if (direct) { this.finished = true; }
  }

  private async readSubscriptions(): Promise<void> {
    const id: number = this.work;
    const list: ProxySubscriptionPublic[] = await proxySubscriptionService.getSubscriptions();
    if (!this.current(id)) { return; }
    this.subscriptions = list.length;
    this.nodes = list.reduce((sum: number, item: ProxySubscriptionPublic): number => sum + item.nodeCount, 0);
    this.ready = this.nodes > 0;
    this.mood = this.ready ? 'ok' : 'idle';
    this.message = this.ready ? '' : this.subscriptions > 0 ? '已有订阅但没有可用节点，请换一个链接。' : '';
  }

  private async readNode(): Promise<void> {
    const id: number = this.work;
    let name: string = '';
    try { name = (await proxyConfigStore.getSelectedNodeId()).length > 0 ? proxyRuntimeService.getSnapshot().selectedNodeName : ''; } catch (_error) {}
    if (!this.current(id)) { return; }
    this.nodeName = name;
    this.ready = name.length > 0;
  }

  private async chooseNode(node: ProxyNodePublic): Promise<void> {
    const id: number = this.work;
    this.nodeName = node.name;
    try {
      await proxyConfigStore.setSelectedNodeId(node.id);
      await proxySubscriptionService.applySelectedNode(node.runtimeName ?? node.name);
      if (this.current(id)) { this.ready = true; this.mood = 'ok'; }
    } catch (_error) {
      if (this.current(id)) { this.ready = false; this.message = '节点切换失败，请换一个再试。'; }
    }
  }

  private async enableProxy(): Promise<void> {
    const id: number = ++this.work;
    this.mood = 'working';
    this.message = '正在启动加速…';
    let snapshot: ProxyRuntimeSnapshot | null = null;
    try {
      await proxyLifecycleService.setUserEnabledIntent(true);
      snapshot = await proxyRuntimeService.startSelectedNode();
    } catch (_error) {
      snapshot = null;
    }
    const running: boolean = snapshot !== null && snapshot.status === ProxyRuntimeStatus.Running;
    // 启动失败时撤回自动恢复，避免每次回到前台都重复失败。
    if (!running) { try { await proxyLifecycleService.setUserEnabledIntent(false); } catch (_error) {} }
    if (!this.current(id)) { return; }
    this.ready = running;
    this.mood = running ? 'ok' : 'failed';
    this.message = running ? '加速已开启。' : '加速没有启动，请返回上一步换一个节点。';
  }

  private async loadPreviews(): Promise<void> {
    const id: number = ++this.work;
    this.mood = 'working';
    this.previews = [];
    this.loadedPreviews = 0;
    this.message = '正在从 Steam 获取预览图…';
    try {
      const result: SearchResult = await ApiClient.trendingDirect(1);
      if (!this.current(id)) { return; }
      this.previews = result.items.map((item): string => item.previewUrl).filter((url: string): boolean => url.length > 0).slice(0, 6);
      if (this.previews.length === 0) { throw new Error('empty'); }
    } catch (_error) {
      if (!this.current(id)) { return; }
      this.mood = 'failed';
      this.message = '还是连不上 Steam。可以重试，或返回换一个节点。';
    }
  }

  private previewLoaded(): void {
    this.loadedPreviews += 1;
    if (this.loadedPreviews >= 1 && this.now() === 'preview' && !this.ready) {
      this.ready = true;
      this.mood = 'ok';
      this.message = '已经能看到 Steam 的预览图。';
    }
  }

  // ───────── 后端路线 ─────────

  private toggle(index: number, needed: number): void {
    const next: boolean[] = this.confirms.slice();
    next[index] = !next[index];
    this.confirms = next;
    this.ready = next.slice(0, needed).every((value: boolean): boolean => value);
    this.mood = this.ready ? 'ok' : 'idle';
  }

  private async copyPrompt(): Promise<void> {
    try {
      const text: string = buildDeployPrompt();
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.copied = true;
      this.toast('提示词已复制');
    } catch (_error) {
      this.toast('复制失败，请重试');
    }
  }

  private async exportPackage(): Promise<void> {
    try {
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [BACKEND_PACKAGE_NAME];
      const uris: string[] = await new picker.DocumentViewPicker(this.ctx()).save(options);
      if (uris.length === 0) { return; }
      const data: Uint8Array = await this.ctx().resourceManager.getRawFileContent(BACKEND_PACKAGE_NAME);
      const file: fileIo.File = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        const bytes: ArrayBuffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
        if (fileIo.writeSync(file.fd, bytes) !== bytes.byteLength) { throw new Error('short write'); }
        fileIo.fsyncSync(file.fd);
      } finally {
        fileIo.closeSync(file);
      }
      this.exported = true;
      this.toast('部署包已保存，请一起发给 AI');
    } catch (_error) {
      this.toast('部署包保存失败，请重试');
    }
  }

  /** 停止输入片刻后再识别：逐字输入时令牌还不完整，不能提前取用。 */
  private replyChanged(value: string): void {
    this.reply = value;
    this.work += 1;
    this.mood = 'idle';
    this.ready = false;
    this.checks = ['waiting', 'waiting', 'waiting', 'waiting'];
    this.message = '';
    clearTimeout(this.replyTimer);
    this.replyTimer = setTimeout((): void => {
      if (!this.alive) { return; }
      const found: BackendReply = parseBackendReply(this.reply);
      if (found.url.length > 0) { this.backendUrl = found.url; }
      if (found.token.length > 0) { this.token = found.token; }
      if (found.url.length > 0 && found.token.length > 0) {
        // 识别成功后清空原文，令牌不以明文留在屏幕上。
        this.reply = '';
        this.message = '已识别地址和令牌，点“检查并保存”。';
      }
    }, REPLY_SETTLE_MS);
  }

  private async verify(): Promise<void> {
    const url: string = this.backendUrl.trim().replace(/\/+$/, '');
    const token: string = this.token.trim();
    const problem: string = backendUrlProblem(url).length > 0 ? backendUrlProblem(url) : accessTokenProblem(token);
    if (problem.length > 0) { this.message = problem; this.mood = 'failed'; return; }
    const id: number = ++this.work;
    this.message = '';
    this.mood = 'working';
    const order: BackendCheckId[] = ['reach', 'token', 'tool', 'steam'];
    this.checks = ['waiting', 'waiting', 'waiting', 'waiting'];
    const result: BackendCheckResult = await checkBackend(url, token, (item: BackendCheckId, state: BackendCheckState): void => {
      if (!this.current(id)) { return; }
      const next: BackendCheckState[] = this.checks.slice();
      next[order.indexOf(item)] = state;
      this.checks = next;
    });
    if (!this.current(id)) { return; }
    if (!result.ok) { this.mood = 'failed'; this.message = result.message; return; }
    if (!(await saveBackendToken(url, token))) { this.mood = 'failed'; this.message = '令牌保存失败，请解锁设备后重试'; return; }
    if (!this.current(id)) { return; }
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(this.ctx(), { name: APP_PREFERENCES });
      store.putSync('apiBaseUrl', url);
      store.flushSync();
    } catch (_error) {
      // 偏好写入失败时本次运行仍可使用，下次启动需重新填写。
    }
    AppStorage.setOrCreate<string>('apiBaseUrl', url);
    this.reply = '';
    this.token = '';
    this.mood = 'ok';
    this.ready = true;
    this.message = '全部通过，现在可以下载原件了。';
    this.finished = true;
    this.persist();
  }

  // ───────── 视图 ─────────

  private primaryLabel(): string {
    if (this.finished) { return this.flow === 'backend' ? '去下载原件' : '去看壁纸'; }
    const id: string = this.now();
    if (id === 'enable' && !this.ready) { return '开启加速'; }
    if (id === 'preview') { return this.ready ? '完成' : '重试'; }
    if (id === 'connect') { return '检查并保存'; }
    if (id === 'agent') { return 'AI 说可以扫码了，继续'; }
    return '确认，下一步';
  }

  private primaryEnabled(): boolean {
    if (this.mood === 'working') { return false; }
    const id: string = this.now();
    if (this.finished || (id === 'enable' && !this.ready) || (id === 'preview' && !this.ready)) { return true; }
    if (id === 'agent') { return this.copied; }
    if (id === 'connect') { return this.backendUrl.trim().length > 0 && this.token.trim().length > 0; }
    return this.ready;
  }

  private primary(): void {
    if (this.finished) { this.onClose(true); return; }
    const id: string = this.now();
    if (id === 'enable' && !this.ready) { this.enableProxy(); }
    else if (id === 'preview') { if (this.ready) { this.finished = true; this.onClose(true); } else { this.loadPreviews(); } }
    else if (id === 'connect') { this.verify(); }
    else { this.go(1); }
  }

  @Builder
  private bullet(text: string) {
    Row({ space: 10 }) {
      Circle().width(6).height(6).fill(this.pal().primary).margin({ top: 8 })
      Text(this.tr(text)).fontSize(14).lineHeight(21).fontColor(this.pal().text2).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  private body() {
    Column({ space: 12 }) {
      if (this.now() === 'subscribe') {
        if (this.nodes > 0 && !this.addingAnother) {
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(24).fontColor([this.pal().success])
            Text(`${this.tr('已有节点')} ${this.nodes}`).fontSize(16).fontColor(this.pal().text).layoutWeight(1)
            Text(this.tr('再添加一个')).fontSize(14).fontColor(this.pal().accentText).onClick((): void => { this.addingAnother = true; })
          }.width('100%').padding(16).borderRadius(18).backgroundColor(this.pal().card)
        } else {
          ProxySubscriptionAddSheet({ onImported: (result: ProxySubscriptionImportResult): void => {
            this.message = result.ok ? '' : result.message;
            if (result.ok) { this.addingAnother = false; }
            this.readSubscriptions();
          } })
        }
      } else if (this.now() === 'node') {
        ProxyNodeSheet({ showTitle: false, selectedNodeName: this.nodeName, listMaxHeight: 360, onSelect: (node: ProxyNodePublic): void => { this.chooseNode(node); } })
      } else if (this.now() === 'preview') {
        Grid() {
          ForEach(this.previews, (url: string, index: number) => {
            GridItem() {
              Image(url).objectFit(ImageFit.Cover).width('100%').aspectRatio(1.4).borderRadius(14).backgroundColor(this.pal().surface)
                .onComplete((): void => { this.previewLoaded(); })
            }.transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.9, y: 0.9 }))
              .animation({ duration: LiquidMotion.duration(320), delay: index * 60, curve: Curve.FastOutSlowIn }))
          }, (url: string): string => url)
        }.columnsTemplate('1fr 1fr 1fr').columnsGap(10).rowsGap(10).width('100%').height(this.previews.length > 3 ? 190 : this.previews.length > 0 ? 95 : 0)
      } else if (this.now() === 'intro') {
        JourneyConfirm({ title: '我的 Steam 账号拥有 Wallpaper Engine', detail: 'Steam 只允许拥有它的账号获取原件。', on: this.confirms[0], onToggle: (): void => { this.toggle(0, 3); } })
        JourneyConfirm({ title: '我有或愿意租一台境外服务器', detail: '最低 1 核 1 GB 内存、20 GB 空闲磁盘。费用由云服务商收取。', on: this.confirms[1], onToggle: (): void => { this.toggle(1, 3); } })
        JourneyConfirm({ title: '我知道 Steam 登录会话会留在这台服务器上', detail: '只有后端程序能读取，可以随时在 Steam 里注销。请不要用别人的服务器。', on: this.confirms[2], onToggle: (): void => { this.toggle(2, 3); } })
      } else if (this.now() === 'server') {
        JourneyConfirm({ title: '服务器在境外，系统是 Ubuntu 24.04', detail: '香港、日本、新加坡、美国等地区都可以，x86 或 ARM 均可。', on: this.confirms[0], onToggle: (): void => { this.toggle(0, 3); } })
        JourneyConfirm({ title: '已放行 80 和 443 端口', detail: '在云服务商控制台的安全组或安全列表里添加入站规则：TCP，端口 80 和 443，来源 0.0.0.0/0。不会操作可以先继续，AI 会告诉你点哪里。', on: this.confirms[1], onToggle: (): void => { this.toggle(1, 3); } })
        JourneyConfirm({ title: '电脑上有能执行命令的 AI 助手', detail: '部署在电脑上进行，这台设备只负责最后填写接口。', on: this.confirms[2], onToggle: (): void => { this.toggle(2, 3); } })
      } else if (this.now() === 'agent') {
        Text(buildDeployPrompt()).fontSize(12).lineHeight(18).fontColor(this.pal().text2)
          .maxLines(9).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').padding(14).borderRadius(16).backgroundColor(this.pal().surface)
        WpButton({ label: this.copied ? '已复制，再复制一次' : '复制提示词', kind: this.copied ? WpButtonKind.Secondary : WpButtonKind.Primary, buttonHeight: 46,
          onPress: (): void => { this.copyPrompt(); } }).width('100%')
        WpButton({ label: this.exported ? '部署包已保存' : '保存部署包', kind: WpButtonKind.Secondary, buttonHeight: 46, onPress: (): void => { this.exportPackage(); } }).width('100%')
        this.bullet('在电脑上打开 AI 助手，粘贴提示词，并把部署包一起给它。可以用华为分享或聊天软件传到电脑。')
        this.bullet('AI 会向你询问服务器地址，并发来一条添加密钥的命令，在服务器上执行后回复它“加好了”。')
      } else if (this.now() === 'steam') {
        this.bullet('在 Steam 手机 App 打开“Steam 令牌”，点“扫描二维码”。')
        this.bullet('二维码过期就重新运行那条命令。')
        this.bullet('任何时候都不要把 Steam 密码或验证码发给 AI。')
        JourneyConfirm({ title: '终端显示“完成”，AI 也确认成功了', detail: '这时 AI 会单独发给你两行接口信息。', on: this.confirms[0], onToggle: (): void => { this.toggle(0, 1); } })
      } else if (this.now() === 'connect') {
        if (!this.finished) {
          TextArea({ text: this.reply, placeholder: this.tr('粘贴 AI 返回的两行，会自动识别地址和令牌') }).height(92).fontSize(14).fontColor(this.pal().text)
            .placeholderColor(this.pal().text3).backgroundColor(this.pal().surface).borderRadius(16).enableAutoFill(false)
            .onChange((value: string): void => { if (value !== this.reply) { this.replyChanged(value); } })
          TextInput({ text: this.backendUrl, placeholder: 'https://' }).enableAutoFill(false).height(48).fontSize(15).fontColor(this.pal().text)
            .placeholderColor(this.pal().text3).backgroundColor(this.pal().surface).borderRadius(14).accessibilityText(this.tr('接口地址'))
            .onChange((value: string): void => { this.backendUrl = value; })
          TextInput({ text: this.token, placeholder: this.tr('访问令牌') }).type(InputType.Password).enableAutoFill(false).height(48).fontSize(15)
            .fontColor(this.pal().text).placeholderColor(this.pal().text3).backgroundColor(this.pal().surface).borderRadius(14)
            .onChange((value: string): void => { this.token = value; })
        }
        // 还没开始检查时先不占位置。
        Column() {
          JourneyCheckRow({ title: '能连上你的服务器', state: this.checks[0] })
          JourneyCheckRow({ title: '访问令牌有效', state: this.checks[1] })
          JourneyCheckRow({ title: '下载组件已就绪', state: this.checks[2] })
          JourneyCheckRow({ title: 'Steam 账号已登录', state: this.checks[3] })
        }.width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 }).borderRadius(18).backgroundColor(this.pal().card)
      }
    }.width('100%')
  }

  @Builder
  private stepContent() {
    Column({ space: 14 }) {
      Text(this.tr(this.steps()[this.step].title)).fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.pal().text).width('100%')
      Text(this.tr(this.steps()[this.step].summary)).fontSize(15).lineHeight(23).fontColor(this.pal().text2).width('100%')
      this.body()
    }.width('100%')
  }

  /** 说明固定在按钮上方，内容再长也看得到。 */
  @Builder
  private footer() {
    Column({ space: 10 }) {
      if (this.message.length > 0) {
        Text(this.tr(this.message)).id('journey_message').fontSize(14).lineHeight(21).width('100%')
          .fontColor(this.mood === 'failed' ? this.pal().danger : this.mood === 'ok' ? this.pal().success : this.pal().text2)
          .transition(TransitionEffect.OPACITY.animation({ duration: LiquidMotion.duration(200) }))
      }
      this.buttons()
    }.width('100%')
  }

  @Builder
  private buttons() {
    Row({ space: 12 }) {
      if (this.step > 0 && !this.finished) {
        WpButton({ label: '上一步', kind: WpButtonKind.Secondary, buttonHeight: 50, isEnabled: this.mood !== 'working', onPress: (): void => { this.go(-1); } }).width(104)
      }
      Column() {
        WpButton({ label: this.primaryLabel(), kind: WpButtonKind.Primary, buttonHeight: 50, isEnabled: this.primaryEnabled(), onPress: (): void => { this.primary(); } }).width('100%')
      }.layoutWeight(1)
    }.width('100%')
  }

  /** 宽窗左栏的步骤列表；做过的步骤可以点回去看。 */
  @Builder
  private stepList() {
    Column() {
      ForEach(this.steps(), (item: JourneyStep, index: number) => {
        Row({ space: 12 }) {
          Stack() {
            Circle().width(26).height(26).fill(index < this.step || this.finished ? this.pal().success : index === this.step ? this.pal().primary : hexToRgba(this.pal().primary, 0.12))
            if (index < this.step || this.finished) { SymbolGlyph($r('sys.symbol.checkmark')).fontSize(13).fontColor(['#FFFFFF']) }
            else { Text(`${index + 1}`).fontSize(13).fontWeight(FontWeight.Medium).fontColor(index === this.step ? this.pal().onPrimary : this.pal().text3) }
          }
          Text(this.tr(item.title)).fontSize(15).fontColor(index === this.step ? this.pal().text : this.pal().text2).maxLines(1)
            .fontWeight(index === this.step ? FontWeight.Medium : FontWeight.Normal)
        }
        .width('100%').height(42).padding({ left: 8, right: 8 }).borderRadius(14)
        .backgroundColor(index === this.step ? hexToRgba(this.pal().primary, 0.1) : Color.Transparent)
        .enabled(index < this.step && !this.finished && this.mood !== 'working')
        .onClick((): void => { this.go(index - this.step); })
      }, (item: JourneyStep, index: number): string => `${item.id}_${index}_${this.step}_${this.finished}`)
    }.width('100%')
  }

  @Builder
  private stage() {
    Scroll() {
      Column() {
        ForEach([this.step], (_step: number) => {
          Column() { this.stepContent() }
            .transition(TransitionEffect.asymmetric(
              TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: this.heading * 40 })),
              TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: this.heading * -40 }))))
        }, (step: number): string => `${this.flow}_${step}`)
      }.width('100%').padding({ top: 4, bottom: 16 })
    }
    .layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring).clip(true)
  }

  @Builder
  private titleBlock() {
    Column({ space: 2 }) {
      Text(this.tr(this.flow === 'backend' ? '部署自己的后端' : '配置网络加速')).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.pal().text)
      Text(this.appLanguage === 'zh' ? `第 ${this.step + 1} 步，共 ${this.steps().length} 步` : `Step ${this.step + 1} of ${this.steps().length}`)
        .fontSize(12).fontColor(this.pal().text3)
    }.alignItems(HorizontalAlign.Start)
  }

  /** 随步骤缓慢移动的主题色光晕，给弹窗一点纵深；减少动画时静止。 */
  @Builder
  private aura() {
    // 用径向渐变而不是模糊圆形：模糊会在自身边界处被裁出直边。
    Stack({ alignContent: Alignment.TopStart }) {
      Column().width(520).height(520)
        .radialGradient({ center: ['50%', '50%'], radius: 260, colors: [[hexToRgba(this.tone(), this.currentTheme === 'dark' ? 0.34 : 0.24), 0], [hexToRgba(this.tone(), 0), 1]] })
        .translate({ x: -200 + this.step * 36, y: -240 })
        .animation({ duration: LiquidMotion.duration(900), curve: Curve.FastOutSlowIn })
      Column().width(460).height(460)
        .radialGradient({ center: ['50%', '50%'], radius: 230, colors: [[hexToRgba(this.pal().primary, this.currentTheme === 'dark' ? 0.2 : 0.14), 0], [hexToRgba(this.pal().primary, 0), 1]] })
        .translate({ x: 160 - this.step * 24, y: 300 })
        .animation({ duration: LiquidMotion.duration(1100), curve: Curve.FastOutSlowIn })
    }.width('100%').height('100%').clip(true).hitTestBehavior(HitTestMode.None)
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      if (this.wide) {
        Row() {
          Stack() {
            this.aura()
            Column({ space: 12 }) {
              Row() { this.titleBlock() }.width('100%')
              JourneyScene({ flow: this.flow, reached: this.reached(), mood: this.mood })
              this.stepList()
              Blank()
              if (this.flow === 'backend') {
                Text(this.tr('在 GitHub 查看源码')).fontSize(13).fontColor(this.pal().accentText).padding({ top: 8, bottom: 8 })
                  .onClick((): void => { this.ctx().openLink(OPEN_SOURCE_URL).catch((): void => { this.toast('无法打开浏览器'); }); })
              }
            }.width('100%').height('100%').padding({ left: 24, right: 24, top: 28, bottom: 20 }).alignItems(HorizontalAlign.Start)
          }.width('40%').height('100%').backgroundColor(this.pal().surface)
          Column({ space: 14 }) {
            this.stage()
            this.footer()
          }.layoutWeight(1).height('100%').padding({ left: 32, right: 32, top: 32, bottom: 24 })
        }.width('100%').height('100%')
      } else {
        Stack({ alignContent: Alignment.Top }) {
          this.aura()
          Column({ space: 12 }) {
            Row() { this.titleBlock() }.width('100%').padding({ right: 48 })
            JourneyTrack({ total: this.steps().length, step: this.step, ready: this.ready || this.finished })
            JourneyScene({ flow: this.flow, reached: this.reached(), mood: this.mood })
            this.stage()
            this.footer()
          }.width('100%').height('100%').padding({ left: 20, right: 20, top: 20, bottom: this.bottomRectHeight + 16 })
        }.width('100%').height('100%')
      }
      Button() { SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.pal().text2]) }
        .type(ButtonType.Circle).width(36).height(36).backgroundColor(hexToRgba(this.pal().primary, 0.1)).margin({ top: 16, right: 16 })
        .accessibilityText(this.tr('稍后继续')).onClick((): void => { this.onClose(false); })
    }
    .width('100%').height('100%').backgroundColor(this.pal().bg)
    .onAreaChange((_old: Area, next: Area): void => { this.wide = Number(next.width) >= WIDE_WIDTH; })
  }
}
