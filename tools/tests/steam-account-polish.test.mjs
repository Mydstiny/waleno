import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const search = readEtsSource(new URL('../../entry/src/main/ets/pages/SearchPage.ets', import.meta.url),
  'utf8',
);
const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url),
  'utf8',
);
const auth = readEtsSource(new URL('../../entry/src/main/ets/services/SteamAuthService.ets', import.meta.url),
  'utf8',
);

test('discover pull-to-refresh always collapses its capsule when the request ends', () => {
  const start = search.indexOf('private async refreshCurrent(): Promise<void>');
  const end = search.indexOf('private currentTags(): string[]', start);
  assert.ok(start >= 0 && end > start, 'refreshCurrent must exist');
  const body = search.slice(start, end);
  // 收起胶囊必须在 finally 中无条件执行，不能只在仍是最新请求时执行。
  assert.match(body, /\} finally \{[\s\S]*this\.refreshInFlight = false;[\s\S]*this\.isRefreshing = false;[\s\S]*\}/);
  assert.doesNotMatch(body, /if \(requestSequence === this\.requestSequence\) \{\s*this\.isRefreshing = false;/);
});

test('Steam logout requires an in-sheet confirmation before clearing the identity', () => {
  // 账号面板的退出按钮只打开确认层，不再直接调用退出。
  assert.match(index, /\.onClick\(\(\) => \{\s*\/\/ 先进入二次确认[^\n]*\n\s*this\.steamLogoutConfirming = true;\s*\}\)/);
  assert.doesNotMatch(index, /\.onClick\(\(\) => \{\s*this\.logoutSteamAccount\(\);\s*\}\)/);
  assert.match(index, /@State steamLogoutConfirming: boolean = false;/);
  assert.match(index, /private handleSettingsSheetDisappear\(\): void \{[\s\S]*this\.steamLogoutConfirming = false;/);
  // 确认层复用通用 ActionSheet；只有点“退出”才执行清除，点遮罩或“取消”只关闭。
  assert.match(index, /import \{ ActionSheet \} from '\.\.\/components\/ActionSheet';/);
  assert.match(index, /@Builder\s+steamLogoutConfirmOverlay\(\): void \{[\s\S]*ActionSheet\(\{[\s\S]*confirmDanger: true[\s\S]*onConfirm: \(\): void => \{[\s\S]*this\.logoutSteamAccount\(\);/);
  assert.match(index, /@Builder\s+steamLogoutConfirmOverlay\(\): void \{[\s\S]*onCancel: \(\): void => \{\s*this\.steamLogoutConfirming = false;/);
});

test('Steam account sheet is always immersive: transparent container, content under a floating header', () => {
  // 账号面板容器不再铺纯色底，布局沉浸；底图由开关决定，不再回退到截断的标题栏布局。
  assert.match(
    index,
    /backgroundColor: this\.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT \? Color\.Transparent : this\.pal\(\)\.bg,/,
  );
  assert.match(
    index,
    /blurStyle: this\.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT \? BlurStyle\.NONE : BlurStyle\.Regular,/,
  );
  assert.match(index, /@Builder settingsSheet\(\): void \{\s*if \(this\.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT\) \{\s*this\.steamAccountImmersiveSheet\(\);/);
  assert.match(index, /@Builder standardSettingsSheet\(\): void \{/);
  assert.doesNotMatch(index, /\} else if \(this\.settingsSheetMode === SETTINGS_SHEET_STEAM_ACCOUNT\) \{\s*\/\/ Steam 资料/);
  // 滚动内容从弹窗顶部开始，标题栏是叠在内容之上的透明覆盖层（不占高度、点击穿透）。
  assert.match(index, /@Builder\s+steamAccountImmersiveSheet\(\): void \{[\s\S]*this\.steamSheetBackdrop\(\)[\s\S]*Scroll\(\) \{[\s\S]*this\.steamAccountSheetContent\(\)[\s\S]*fontColor\(this\.steamImmersiveBackground \? '#FFFFFF' : this\.pal\(\)\.text\)[\s\S]*\.hitTestBehavior\(HitTestMode\.Transparent\)/);
  assert.match(index, /\.borderRadius\(\{ topLeft: 24, topRight: 24 \}\)/);
  // 顶部渐变：开关开启时压暗，关闭时淡入应用底色，标题下的内容不会硬切。
  assert.match(index, /\.height\(132\)[\s\S]*colors: this\.steamImmersiveBackground[\s\S]*\.hitTestBehavior\(HitTestMode\.Transparent\)/);
});

test('Steam background immersion is a personalization switch that defaults to off', () => {
  // 开关默认关闭：偏好缺省值为 false，并与环境光开关使用同一套存储方式。
  assert.match(index, /setIfAbsent\('steamImmersiveBackground', false\);/);
  assert.match(index, /const savedSteamImmersive: boolean = prefs\.getSync\('steamImmersiveBackground', false\) as boolean;/);
  assert.match(index, /AppStorage\.setOrCreate\('steamImmersiveBackground', savedSteamImmersive\);/);
  assert.match(index, /@StorageLink\('steamImmersiveBackground'\) steamImmersiveBackground: boolean = false;/);
  assert.match(index, /private saveSteamImmersiveBackground\(on: boolean\): void \{[\s\S]*this\.persistPref\('steamImmersiveBackground', on\);/);
  // 个性化设置里的开关行，标题与说明都明确是 Steam 资料背景。
  assert.match(index, /Text\(\'Steam 背景沉浸\'\)/);
  assert.match(index, /Toggle\(\{ type: ToggleType\.Switch, isOn: this\.steamImmersiveBackground \}\)[\s\S]*onChange\(\(on: boolean\) => this\.saveSteamImmersiveBackground\(on\)\)/);
});

test('sheet backdrop uses the Steam profile background only when the switch is on', () => {
  const start = index.indexOf('steamSheetBackdrop(): void');
  const end = index.indexOf('steamAvatarFrameAnimated(): void', start);
  assert.ok(start >= 0 && end > start, 'steamSheetBackdrop must exist');
  const body = index.slice(start, end);
  // 开关开启：动态背景视频循环静音播放并截取铺满；无视频时回退静态背景。
  assert.match(body, /if \(this\.steamImmersiveBackground\) \{/);
  assert.match(body, /Video\(\{ src: this\.steamExtras\.backgroundVideoUrl/);
  assert.match(body, /\.objectFit\(ImageFit\.Cover\)[\s\S]*\.autoPlay\(true\)[\s\S]*\.loop\(true\)[\s\S]*\.muted\(true\)[\s\S]*\.controls\(false\)/);
  assert.match(body, /this\.steamBackdropImage\(0\)/);
  // 开关关闭：只用应用底色，不再加载 Steam 背景。
  assert.match(body, /\} else \{[\s\S]*\.backgroundColor\(this\.pal\(\)\.bg\)/);
});

test('avatar frame is an APNG rendered by the WebView so its animation plays', () => {
  // 挂件地址是 APNG，ArkUI Image 只显示首帧；这里改用 WebView 承载 img 播放动画。
  assert.match(index, /this\.steamAvatarFrameAnimated\(\)/);
  assert.doesNotMatch(index, /Image\(this\.steamAvatarFrameUrl\)/);
  // 挂件图片直接作为 WebView 页面加载（原生播放 APNG），加载完成后执行样式脚本铺满挂件区域。
  // WebView 载入只含挂件图片的透明 HTML（loadData，基础地址为 Steam CDN），挂件地址变化时重新载入。
  assert.match(index, /@Builder\s+steamAvatarFrameAnimated\(\): void \{[\s\S]*Web\(\{ src: 'about:blank', controller: this\.steamFrameWebController \}\)[\s\S]*\.onPageEnd\(\(event\) => \{[\s\S]*about:blank/);
  assert.match(index, /@State @Watch\('onSteamAvatarFrameChange'\) steamAvatarFrameUrl: string = '';/);
  assert.match(index, /private loadSteamAvatarFrameHtml\(\): void \{[\s\S]*loadData\(html, 'text\/html', 'UTF-8', 'https:\/\/shared\.fastly\.steamstatic\.com\/'\)/);
  assert.match(index, /background:transparent!important/);
  assert.doesNotMatch(index, /STEAM_AVATAR_FRAME_FIT_SCRIPT/);
  assert.doesNotMatch(index, /data:text\/html/);
  assert.match(index, /import \{ webview \} from '@kit\.ArkWeb';/);
});

test('animated profile background is parsed from the video source and persisted', () => {
  // 解析动态背景的 mp4 源（不接受其它格式），并与海报帧分开保存。
  assert.match(auth, /backgroundVideoUrl: string;/);
  assert.match(auth, /profile_animated_background\[\\s\\S\]\{0,1200\}\?<source\[\^>\]\+src=\["'\]\(\[\^"'\]\+\\\.mp4\)\["'\]/);
  assert.match(auth, /extras\.backgroundVideoUrl = videoMatch !== null \? normalizeSteamAssetUrl\(videoMatch\[1\]\) : '';/);
  assert.match(auth, /extras\.backgroundVideoUrl = normalizeSteamAssetUrl\(persistedString\(record, 'backgroundVideoUrl', 500\)\);/);
  assert.match(auth, /backgroundVideoUrl: '',/);
});
