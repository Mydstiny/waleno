import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { methodBody, readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const preview = readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets', import.meta.url),
  'utf8',
);
const applyService = readEtsSource(new URL('../../entry/src/main/ets/services/WallpaperApplyService.ets', import.meta.url),
  'utf8',
);
const sandbox = readEtsSource(new URL('../../entry/src/main/ets/pages/SandboxWebPage.ets', import.meta.url),
  'utf8',
);
const detail = readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
  'utf8',
);
const library = readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url),
  'utf8',
);
const localStore = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
  'utf8',
);
const mediaSave = readEtsSource(new URL('../../entry/src/main/ets/services/MediaSaveService.ets', import.meta.url),
  'utf8',
);

test('local preview and system apply both enforce app-owned wallpaper paths', () => {
  assert.match(preview, /isAppOwnedWallpaperPath\(requestedPath\)/);
  assert.match(preview, /this\.pathError = '';[\s\S]*this\.isVideo = false;[\s\S]*this\.isStaticSupported = false;/);
  assert.match(preview, /this\.wallpaperTarget = WallpaperApplyTarget\.SYSTEM;/);
  assert.match(preview, /this\.operationSequence \+= 1;[\s\S]*this\.chromeSequence \+= 1;/);
  assert.match(preview, /const wallpaperRoot: string = `\$\{filesDir\}\/\$\{LOCAL_WALLPAPER_DIRECTORY\}\//);
  assert.match(preview, /import \{ getAppContext \} from '\.\.\/services\/AppContext';/);
  assert.match(preview, /const context: Context = getAppContext\(\);[\s\S]*const filesDir: string = context\.filesDir/);
  assert.match(preview, /normalizedPath\.indexOf\(wallpaperRoot\) === 0/);
  assert.match(preview, /仅支持应用内已导入的壁纸文件/);
  assert.match(preview, /controlsVisible: boolean = true/);
  assert.match(preview, /@State isVideoPlaying: boolean = false;/);
  assert.match(preview, /private videoWasPlayingBeforeBackground: boolean = false;/);
  assert.match(preview, /\.muted\(this\.videoMuted\)/);
  assert.match(preview, /@State imageScale: number = 1;/);
  assert.match(preview, /PinchGesture\(\{ fingers: 2, distance: 5 \}\)/);
  assert.match(preview, /TapGesture\(\{ count: 2 \}\)/);
  assert.match(preview, /拖动调整构图 · 双指缩放 · 双击还原/);
  assert.match(preview, /PanGesture\(\{ direction: PanDirection\.All, distance: 5 \}\)/);
  assert.match(preview, /focusX: this\.cropFocusX/);
  assert.match(preview, /focusY: this\.cropFocusY/);
  assert.match(preview, /clampImageScale\(this\.pinchStartScale \* event\.scale\)/);
  assert.match(preview, /aboutToDisappear\(\): void[\s\S]*this\.videoController\.stop\(\)/);
  assert.match(preview, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  // 后台不再把提示框延后或隐藏，pendingNotice 已移除。
  assert.doesNotMatch(preview, /pendingNotice/);
  assert.match(preview, /this\.videoController\.pause\(\)/);
  assert.match(preview, /this\.videoController\.start\(\)/);
  assert.match(preview, /this\.videoWasPlayingBeforeBackground =\s*this\.videoWasPlayingBeforeBackground \|\| this\.isVideoPlaying;/);
  assert.match(preview, /this\.isVideoReady && this\.videoWasPlayingBeforeBackground/);
  assert.match(preview, /private toggleVideoPlayback\(\): void/);
  // 播放控制改为圆形图标按钮；视频可用当前画面设为静态壁纸（截帧后走同一系统设置路径）。
  assert.match(preview, /SymbolGlyph\(this\.isVideoPlaying \? \$r\('sys\.symbol\.pause_fill'\) : \$r\('sys\.symbol\.play_fill'\)\)/);
  // 视频/动图的任意帧经截帧工作台截取后，以临时 JPEG 进入同一构图与系统设置路径。
  assert.match(preview, /url: 'pages\/FrameStudioPage'/);
  assert.match(preview, /removeTemporaryFrame\(this\.filePath\);/);
  assert.match(preview, /accessibilityText\(this\.isVideoPlaying \? '暂停视频预览' : '继续视频预览'\)/);
  assert.match(preview, /private applyToSystem\(\): void \{[\s\S]*this\.appInBackground/);
  assert.match(preview, /sequence !== this\.operationSequence/);
  const notice = methodBody(preview, 'private openNotice(title: string, message: string): void {');
  assert.doesNotMatch(notice, /appInBackground/);
  assert.match(notice, /this\.showNoticeSheet = true;/);
  assert.match(preview, /syncChromeForControls\(\)/);
  assert.match(preview, /restoreThemedChrome\(context\)/);
  assert.match(preview, /setImmersivePageChrome\(context, true\)/);
  assert.match(preview, /点按进入沉浸预览/);
  assert.match(preview, /result\.errorCode === 201/);
  assert.match(preview, /prepareStaticWallpaper/);
  assert.match(preview, /JPEG、PNG、GIF 或 WebP/);
  assert.match(preview, /MP4、MOV、M4V、MKV、TS 或 WebM/);
  assert.match(preview, /isAnimatedImageSource\(\)/);
  assert.match(preview, /使用首帧准备静态壁纸/);
  assert.match(preview, /请从“下载”页重新打开/);
  assert.doesNotMatch(preview, /请从“我的壁纸”重新打开/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url), 'utf8'), /'\.gif', '\.webp'/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url), 'utf8'), /'\.mkv', '\.ts', '\.webm'/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url), 'utf8'), /SymbolGlyph\(\$r\('sys\.symbol\.play_circle_fill'\)\)/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url), 'utf8'), /'\.mkv', '\.ts', '\.webm'/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url), 'utf8'), /'\.mkv', '\.ts', '\.webm'/);
  assert.match(localStore, /const LOCAL_WALLPAPER_DIRECTORY = 'wallpapers';/);
  assert.match(localStore, /function normalizeOwnedWallpaperPath\(filePath: string\): string/);
  assert.match(localStore, /const normalizedPath: string = normalizeOwnedWallpaperPath\(item\.filePath\)/);
  assert.match(localStore, /壁纸文件必须位于应用壁纸目录内/);
  assert.match(localStore, /filePath: normalizeOwnedWallpaperPath\(resultSet\.getString\(resultSet\.getColumnIndex\('file_path'\)\)/);
  assert.match(localStore, /仅删除应用 filesDir\/wallpapers 内部的副本/);
  assert.match(localStore, /const normalizedPath: string = normalizeOwnedWallpaperPath\(filePath\)/);
  assert.match(localStore, /const localPackagePrefix: string = `\$\{wallpaperRoot\(\)\}local_package_`/);
  assert.match(localStore, /if \(\/\^\\d\+_\\d\+\$\/\.test\(importId\)\)/);
  assert.match(applyService, /validateStaticWallpaperPath\(filePath\)/);
  assert.match(applyService, /WallpaperApplyTarget/);
  assert.match(applyService, /WALLPAPER_LOCKSCREEN/);
  assert.match(applyService, /applyWallpaperToBothTargets\(normalizedPath, options\)/);
  assert.match(applyService, /import \{ image \} from '@kit\.ImageKit';/);
  assert.match(applyService, /async function setWallpaperFromOwnedFile\(/);
  assert.match(applyService, /image\.createImageSource\(filePath\)/);
  assert.match(applyService, /await source\.createPixelMap\(\)/);
  assert.match(applyService, /await pixelMap\.release\(\)/);
  assert.match(applyService, /lowerPath\.endsWith\('\.gif'\)/);
  assert.match(applyService, /lowerPath\.endsWith\('\.webp'\)/);
  assert.match(applyService, /桌面已设置；锁屏设置失败/);
  assert.match(applyService, /const wallpaperRoot: string = `\$\{filesDir\}\/wallpapers\//);
  assert.match(applyService, /normalizedPath\.indexOf\(wallpaperRoot\) !== 0/);
  assert.match(applyService, /请从“下载”页重新打开/);
  assert.doesNotMatch(applyService, /请从我的壁纸重新打开/);
  assert.match(sandbox, /accessibilityLabel: '返回下载页'/);
  assert.match(sandbox, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(sandbox, /private onAppBackgroundChange\(\): void/);
  assert.match(sandbox, /this\.appInBackground\) \{[\s\S]*this\.stopWebView\(\);/);
  assert.match(sandbox, /this\.webController\.loadUrl\(this\.filePath\)/);
  assert.match(sandbox, /!this\.isActive \|\| this\.appInBackground/);
  assert.match(detail, /已加入本地库/);
  assert.match(preview, /wallpaperTargetPicker\(\)/);
  assert.match(preview, /桌面 \+ 锁屏/);
  // 目标顺序与分段文字一致；应用过程中不接受切换。
  assert.match(preview, /WALLPAPER_TARGETS: WallpaperApplyTarget\[\] = \[WallpaperApplyTarget\.SYSTEM, WallpaperApplyTarget\.LOCKSCREEN,\s*WallpaperApplyTarget\.BOTH\]/);
  assert.match(preview, /labels: \['桌面', '锁屏', '桌面 \+ 锁屏'\][\s\S]*?!this\.isApplying\) \{\s*this\.wallpaperTarget = WALLPAPER_TARGETS\[index\];/);
  assert.match(preview, /前往设置壁纸/);
  assert.match(preview, /SaveButton\(\{/);
  assert.match(preview, /SaveDescription\.SAVE_TO_GALLERY/);
  assert.match(preview, /SaveButtonOnClickResult\.SUCCESS/);
  // 保存到图库改用页面 UIAbilityContext + MediaAssetChangeRequest（应用级 Context 会导致媒体库通道创建失败）。
  assert.match(preview, /saveMediaFile\(context, originalPhoto \? this\.originalPhotoPath : this\.filePath, this\.displayTitle\(\),\s*this\.isVideo && !originalPhoto\)/);
  assert.match(preview, /this\.typeSource === 'single-file-moving-photo' && this\.isAppOwnedWallpaperPath\(original\)/);
  assert.match(preview, /url: 'pages\/MotionWallpaperPage'/);
  assert.match(mediaSave, /export async function saveLocalMediaToAlbum/);
  assert.match(mediaSave, /createAssetWithShortTermPermission/);
  assert.match(mediaSave, /调用方必须在 SaveButton 的成功回调期间调用本方法/);
  assert.match(mediaSave, /photoAccessHelper\.PhotoType\.VIDEO/);
  assert.match(mediaSave, /fileIo\.readSync\(source\.fd, buffer\)/);
  assert.match(mediaSave, /仅支持应用壁纸目录中的本地媒体/);
  const module = readEtsSource(
    new URL('../../entry/src/main/module.json5', import.meta.url),
    'utf8',
  );
  assert.doesNotMatch(module, /WRITE_IMAGEVIDEO|SHORT_TERM_WRITE_IMAGEVIDEO/);
});

test('local library cards expose failed image previews instead of blank tiles', () => {
  assert.match(library, /@State failedPreviewPaths: string\[\] = \[\];/);
  assert.match(library, /Image\(this\.toDisplayUri\(item\.filePath\)\)[\s\S]*\.onError\(\(\): void => \{[\s\S]*markPreviewFailed\(item\.filePath\)/);
  assert.match(library, /Image\(this\.toDisplayUri\(item\.filePath\)\)[\s\S]*\.alt\(`\$\{item\.fileName\} 预览图`\)/);
  assert.match(library, /failedImagePreview\(item\)/);
  assert.match(library, /Text\('图片无法预览'\)/);
  assert.match(library, /点击查看或重新导入/);
  assert.match(library, /this\.failedPreviewPaths = \[\];/);
});

test('local library cards distinguish animated-image first-frame downgrades', () => {
  assert.match(library, /Text\(this\.getTypeLabel\(item\)\)/);
  assert.match(library, /this\.getTypeLabel\(item\) \+\n\s+'，' \+ wallpaperResourceSourceLabel/);
  assert.match(library, /if \(item\.wallpaperType === WallpaperType\.IMAGE\) \{[\s\S]*normalizedFileName\.endsWith\('\.gif'\)[\s\S]*return 'GIF 首帧'/);
  assert.match(library, /normalizedFileName\.endsWith\('\.webp'\)[\s\S]*return 'WebP 首帧'/);
});

test('local preview gives Web, Scene and video truthful next-step copy', () => {
  assert.match(preview, /private unsupportedSystemActionLabel\(\): string {[\s\S]*动态壁纸能力未开放[\s\S]*Web 壁纸仅支持应用内预览[\s\S]*Scene 壁纸仅支持应用内预览/);
  assert.match(preview, /private unsupportedMediaHint\(\): string {[\s\S]*视频仅支持应用内循环预览[\s\S]*Web 壁纸仅在应用内本地沙箱预览[\s\S]*Scene 壁纸仅在应用内受限预览/);
  assert.match(preview, /this\.isStaticSupported \? '前往设置壁纸' : this\.unsupportedSystemActionLabel\(\)/);
  assert.match(preview, /private isWebSource\(\): boolean {/);
  assert.match(preview, /private isSceneSource\(\): boolean {/);
});

test('local preview carries resource provenance from the downloads card', () => {
  const model = readEtsSource(new URL('../../entry/src/main/ets/model/WallpaperItem.ets', import.meta.url),
    'utf8',
  );
  assert.match(model, /export function parseWallpaperResourceSource\(raw: string\): WallpaperResourceSource/);
  assert.match(preview, /@State resourceSource: WallpaperResourceSource = WallpaperResourceSource\.LOCAL_IMPORT;/);
  assert.match(preview, /this\.resourceSource = parseWallpaperResourceSource\(\(params\['resourceSource'\] as string\) \?\? ''\)/);
  assert.match(preview, /private sourceAwareHint\(hint: string\): string/);
  assert.match(preview, /来源：\$\{wallpaperResourceSourceLabel\(this\.resourceSource\)\}/);
  assert.match(library, /url: 'pages\/LocalWallpaperPreviewPage'[\s\S]*fileName: item\.fileName,[\s\S]*resourceSource: item\.resourceSource/);
});

test('local library cards expose bounded press feedback without competing gestures', () => {
  assert.match(library, /@State pressedLocalPath: string = '';/);
  assert.match(library, /\.scale\(\{[\s\S]*this\.pressedLocalPath === item\.filePath \? 0\.985 : 1/);
  assert.match(library, /AppMotion\.press/);
  // 最新要求：长按查看详情，再从弹窗明确进入分享/多选。
  assert.match(library, /\.gesture\(LongPressGesture\(\{ duration: 450 \}\)\.onAction\(\(\): void => \{\s*this\.openDetails\(item\);/);
  assert.match(library, /private selectedDetails\(\): void[\s\S]*this\.openDetails\(item\)/);
  assert.match(library, /\.bindSheet\(\$\$this\.showDetailSheet, this\.detailSheet\(\)/);
  assert.match(library, /\.onTouch\(\(event: TouchEvent\): void => \{[\s\S]*TouchType\.Down[\s\S]*this\.pressedLocalPath = item\.filePath[\s\S]*TouchType\.Up \|\| event\.type === TouchType\.Cancel[\s\S]*this\.pressedLocalPath = ''/);
  assert.match(library, /aboutToDisappear\(\): void \{[\s\S]*this\.pressedLocalPath = '';/);
});

test('local library cards expose an explicit 44vp delete action', () => {
  // 竖屏缩略图右上角的半透明圆钮：视觉 26vp，触控热区保持 44vp，与整卡点击分开。
  assert.match(library, /SymbolGlyph\(\$r\('sys\.symbol\.xmark'\)\)[\s\S]*?\.width\(26\)[\s\S]*?\.height\(26\)[\s\S]*?\.width\(44\)\s*\.height\(44\)/);
  assert.match(library, /\.accessibilityText\(`删除本地壁纸 \$\{item\.fileName\}`\)\s*\.onClick\(\(\) => \{\s*this\.requestDeleteItem\(item\);/);
  const cell = methodBody(library, 'wallpaperCell(item: LocalWallpaper): void {');
  assert.match(cell, /\.onClick\(\(\) => \{\s*this\.onCellClick\(item\);/);
  assert.match(library, /点击右上角删除按钮可删除/);
  assert.match(library, /private requestDeleteItem\(item: LocalWallpaper\): void \{[\s\S]*this\.isActive = true;[\s\S]*this\.showDeleteSheet = true;/);
  const iconButton = readEtsSource(new URL('../../entry/src/main/ets/components/WpIconButton.ets', import.meta.url), 'utf8');
  assert.doesNotMatch(iconButton, /hitTestBehavior\(HitTestMode\.Block\)/);
  assert.doesNotMatch(iconButton, /event\.stopPropagation\(\)/);
});

test('downloads tab resets local library and package state on re-entry', () => {
  assert.match(library, /private resetRouteState\(\): void/);
  assert.match(library, /this\.items = \[\];[\s\S]*this\.packages = \[\];[\s\S]*this\.activeDownloads = \[\];/);
  assert.match(library, /this\.isLoading = true;[\s\S]*this\.isPackageLoading = true;/);
  assert.match(library, /this\.showDeleteSheet = false;[\s\S]*this\.showNoticeSheet = false;/);
  assert.match(library, /this\.deleteTarget = null;[\s\S]*this\.packageDeleteTarget = null;/);
  assert.match(library, /this\.searchText = '';[\s\S]*this\.sortMode = LocalSortMode\.Recent;/);
  assert.match(library, /this\.isActive = true;[\s\S]*this\.resetRouteState\(\);[\s\S]*this\.loadItems\(\);/);
});

test('local storage summary blends into the floating tab material', () => {
  assert.match(library, /storageSummary\(\): void \{[\s\S]*GradientDirection\.Bottom[\s\S]*hexToRgba\(wpColor\(\)\.bg, 0\)/);
  assert.match(library, /与主壳 HdsTabs 的浮动渐变层衔接/);
  assert.match(library, /\.hitTestBehavior\(HitTestMode\.None\)/);
});

test('downloads page fences local index work in the background without cancelling shared downloads', () => {
  assert.match(library, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(library, /private backgroundPaused: boolean = false;/);
  assert.match(library, /private onAppBackgroundChange\(\): void/);
  // 后台不取消进行中的导入/删除，也不关闭弹窗；操作完成后结果直接写回。
  const libraryBackground = methodBody(library, 'private onAppBackgroundChange(): void {');
  assert.match(libraryBackground, /if \(this\.appInBackground\) \{\s*this\.cancelPreviewPreparation\(\);\s*if \(!this\.backgroundPaused\) \{\s*this\.backgroundPaused = true;/);
  assert.doesNotMatch(libraryBackground, /Sequence \+= 1|isImporting|isRemoving|Sheet = false|showNoticeSheet/);
  assert.match(library, /this\.loadItems\(\);[\s\S]*this\.loadPackages\(\);[\s\S]*this\.loadActiveDownloads\(\);/);
  assert.match(library, /private loadItems\(\): void \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(library, /private loadPackages\(\): void \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(library, /private isCurrentOperation\(sequence: number\): boolean \{\s*return this\.isActive && sequence === this\.operationSequence;/);
  assert.match(library, /queryActiveWorkshopDownloads\(\)/);
  assert.match(library, /private filePickerOpen: boolean = false;/);
  assert.match(library, /this\.filePickerOpen = true;[\s\S]*documentPicker\.select/);
  assert.match(library, /this\.filePickerOpen = false;[\s\S]*private openNotice/);
});

test('detail route resets stale item state before loading new parameters', () => {
  assert.match(detail, /private resetRouteState\(\): void/);
  assert.match(detail, /this\.detailLoadSequence \+= 1;[\s\S]*this\.fileOperationSequence \+= 1;[\s\S]*this\.packageCapabilitySequence \+= 1;/);
  assert.match(detail, /this\.workshopId = '';[\s\S]*this\.initialTitle = '';[\s\S]*this\.state = DetailState\.LOADING;/);
  assert.match(detail, /this\.detail = \{[\s\S]*workshopId: '',[\s\S]*previewUrl: '',[\s\S]*description: ''/);
  assert.match(detail, /this\.errorMessage = '';[\s\S]*this\.descExpanded = false;[\s\S]*this\.showNoticeSheet = false;/);
  assert.match(detail, /this\.isPreviewCached = false;[\s\S]*this\.isPackageCached = false;[\s\S]*this\.activePackageActivity = null;/);
  assert.match(detail, /this\.previewScale = 1;[\s\S]*this\.previewFailed = false;[\s\S]*this\.cachedPreviewPath = '';/);
  assert.match(detail, /this\.isActive = true;[\s\S]*this\.resetRouteState\(\);[\s\S]*const chromeSequence/);
  assert.match(detail, /private filePickerOpen: boolean = false;/);
  // 后台不作废文件操作，也不收起提示框。
  const detailBackground = methodBody(detail, 'private onAppBackgroundChange(): void {');
  assert.doesNotMatch(detailBackground, /Sequence \+= 1|isDownloadingPackage|isSavingPreview|showNoticeSheet/);
  assert.match(detail, /this\.filePickerOpen = true;[\s\S]*documentPicker\.select/);
  assert.match(detail, /private isCurrentFileOperation\(sequence: number\): boolean \{\s*return this\.isActive && sequence === this\.fileOperationSequence;/);
  assert.doesNotMatch(methodBody(detail, 'private openNotice(title: string, message: string): void {'), /appInBackground/);
});

test('detail file picker cancellation cannot leave the import action locked', () => {
  assert.match(detail, /FILE_PICKER_RETURN_GRACE_MS/);
  assert.match(detail, /FILE_PICKER_WATCHDOG_MS/);
  assert.match(detail, /private filePickerRecoveryTimer: number = -1;/);
  assert.match(detail, /private filePickerWatchdogTimer: number = -1;/);
  assert.match(detail, /private scheduleFilePickerRecovery\(operationSequence: number\): void/);
  assert.match(detail, /private scheduleFilePickerWatchdog\(operationSequence: number\): void/);
  assert.match(detail, /if \(this\.filePickerOpen\) \{[\s\S]*this\.scheduleFilePickerRecovery\(this\.fileOperationSequence\);/);
  assert.match(detail, /this\.filePickerOpen = true;[\s\S]*this\.scheduleFilePickerWatchdog\(operationSequence\);/);
  assert.match(detail, /documentPicker\.select\(options\)[\s\S]*this\.clearFilePickerTimers\(\);[\s\S]*this\.filePickerOpen = false;/);
});

test('detail file picker accepts bounded Workshop zip imports', () => {
  assert.match(detail, /importPickedWorkshopPackage/);
  assert.match(detail, /fileSuffixFilters: \[[\s\S]*'\.zip'/);
  assert.match(detail, /fileName\.toLowerCase\(\)\.endsWith\('\.zip'\)/);
  assert.match(detail, /Workshop zip 已解包并加入本地库/);
  assert.match(detail, /文件无法读取或解包/);
});
