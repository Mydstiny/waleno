import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { methodBody, readEtsSource } from './ets-source.mjs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const serviceUrl = new URL('../../entry/src/main/ets/services/WorkshopDownloadService.ets', import.meta.url);
const pageUrl = new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets', import.meta.url);
const service = readEtsSource(serviceUrl, 'utf8');
const page = readEtsSource(pageUrl, 'utf8');
const detail = readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
  'utf8',
);
const card = readEtsSource(new URL('../../entry/src/main/ets/components/WallpaperCard.ets', import.meta.url),
  'utf8',
);
const itemModel = readEtsSource(new URL('../../entry/src/main/ets/model/WallpaperItem.ets', import.meta.url),
  'utf8',
);
const apiClient = readEtsSource(new URL('../../entry/src/main/ets/services/ApiClient.ets', import.meta.url),
  'utf8',
);
const localStore = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url),
  'utf8',
);

test('Workshop package cache exposes bounded, app-owned metadata operations', () => {
  assert.match(service, /const PACKAGE_CACHE_LIMIT_BYTES: number = 1024 \* 1024 \* 1024;/);
  assert.match(service, /export const WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES: number = PACKAGE_CACHE_LIMIT_BYTES;/);
  assert.match(service, /const WORKSHOP_ID_PATTERN: RegExp = \/\^\\d\+\$\//);
  assert.match(service, /export interface WorkshopPackageRecord/);
  assert.match(service, /const PACKAGE_METADATA_STORE_NAME: string = 'workshop_package_metadata';/);
  assert.match(service, /titleHint: string;/);
  assert.match(service, /validation: 'zip-structure' \| 'invalid';/);
  assert.match(service, /status: 'ready' \| 'invalid';/);
  assert.match(service, /lastAccessedAt: number;/);
  assert.match(service, /function readPackageMetadata\(\): WorkshopPackageMetadata\[\]/);
  assert.match(service, /function upsertPackageMetadata\(workshopId: string, title: string, bytes: number\)/);
  assert.match(service, /validation: 'zip-structure'/);
  assert.match(service, /upsertPackageMetadata\(normalizedWorkshopId, title, cachedStat\.size\)/);
  assert.match(service, /upsertPackageMetadata\(normalizedWorkshopId, title, transferBytes\)/);
  assert.match(service, /removePackageMetadata\(workshopId\)/);
  assert.match(service, /export async function queryCachedWorkshopPackages/);
  assert.match(service, /export async function deleteCachedWorkshopPackage/);
  assert.match(service, /export async function clearCachedWorkshopPackages/);
  assert.match(service, /const records: WorkshopPackageRecord\[\] = await queryCachedWorkshopPackages\(\)/);
  assert.match(service, /deletedCount\+\+/);
  assert.match(service, /export async function extractWorkshopPackage/);
  assert.match(service, /zlib\.decompressFile\(packagePath, extractionDirectory/);
  assert.match(service, /zlib\.getOriginalSize\(packagePath\)/);
  assert.match(service, /isValidWorkshopPackage\(cachedFilePath\)/);
  assert.match(service, /isValidWorkshopPackage\(tempFilePath\)/);
  assert.match(service, /后端返回的资源不是有效 Workshop zip/);
  assert.match(service, /if \(!await isValidWorkshopPackage\(filePath\)\)/);
  assert.match(service, /await fileIo\.unlink\(filePath\)/);
  assert.match(service, /PATH_SEPARATOR_STRATEGY_REPLACE_BACKSLASH/);
  assert.match(service, /LOCAL_WALLPAPER_CACHE_LIMIT_BYTES/);
  // 主文件由 resolveExtractedMainFile 按清单解析，不再使用排名函数。
  assert.match(service, /resolveExtractedMainFile\(extractionDirectory\)/);
  assert.match(service, /storageBytes: number/);
  assert.match(service, /fileSizeBytes: Math\.max\(mainFile\.bytes, storageBytes\)/);
  assert.match(service, /workshopPackageCacheVersion/);
  assert.match(service, /notifyWorkshopPackageCacheChanged\(\)/);
  assert.match(service, /return `\$\{context\.filesDir\}\/workshop_packages`;/);
  assert.match(service, /if \(!\/\^\\d\+\$\//);
  assert.match(service, /if \(!name\.toLowerCase\(\)\.endsWith\('\.zip'\)\)/);
  assert.match(service, /ensurePackageCacheCapacity\(directory, filePath, transferBytes\)/);
  assert.match(service, /async function cleanupStalePackageParts\(directory: string\): Promise<void>/);
  assert.match(service, /name\.toLowerCase\(\)\.endsWith\(suffix\)/);
  assert.match(service, /const suffix: string = '\.zip\.part';/);
  assert.match(service, /const isActive: boolean = activeWorkshopDownloads\.some\(/);
  assert.match(service, /if \(isActive\) \{\s+continue;/);
  assert.match(service, /cleanupStalePackageParts\(directory\);/);
  assert.equal((service.match(/if \(!WORKSHOP_ID_PATTERN\.test\(normalizedWorkshopId\)\)/g) ?? []).length, 4);
  assert.match(service, /const normalizedWorkshopId: string = item\.workshopId\.trim\(\);/);
  assert.match(service, /const normalizedWorkshopId: string = workshopId\.trim\(\);/);
  assert.match(service, /function extensionForContentType\(contentType: string, fallback: string\): string/);
  assert.match(service, /normalized === 'image\/webp'/);
  assert.match(service, /normalized === 'image\/avif'/);
  assert.match(service, /normalized === 'image\/heic'/);
  assert.match(service, /normalized === 'image\/heif'/);
  assert.match(service, /function isSupportedPreviewContentType\(contentType: string\): boolean/);
  assert.match(service, /Steam 返回了暂不支持的预览格式/);
  assert.doesNotMatch(service, /Accept': 'image\/avif,image\/webp/);
  assert.match(service, /function responseContentType\(header: Object\): string/);
  assert.match(service, /function sniffPreviewContentType\(data: ArrayBuffer\): string/);
  assert.match(service, /new Uint8Array\(data\)/);
  assert.match(service, /Steam 返回了无法识别的预览图/);
  assert.match(service, /const effectiveContentType: string/);
  assert.match(service, /function findCachedWorkshopPreviewPath\([\s\S]*supported: string\[\] = \['\.jpg', '\.png', '\.apng', '\.gif', '\.webp', '\.avif', '\.avis', '\.heic', '\.heif'\]/);
  assert.match(service, /const stat: fileIo\.Stat = fileIo\.statSync\(filePath\);[\s\S]*if \(stat\.size > 0 && previewFileHasImageHeader\(filePath\)\) \{[\s\S]*return filePath;/);
  assert.match(service, /async function ensureWorkshopPreviewIndex\([\s\S]*await existsByPath\(filePath\)[\s\S]*await insertWallpaper\(/);
  assert.match(service, /export async function isWorkshopPreviewCached[\s\S]*ensureWorkshopPreviewIndex\(/);
  assert.match(service, /预览图已存在，但本地索引无法恢复，请稍后重试/);
  assert.match(service, /createDownloadTask\(normalizedWorkshopId\)/);
  assert.match(service, /const cachedFilePath: string = `\$\{packageDirectory\(\)\}\/\$\{normalizedWorkshopId\}\.zip`;/);
  assert.match(service, /const cachedStat: fileIo\.Stat = fileIo\.statSync\(cachedFilePath\);/);
  assert.match(service, /cachedStat\.size > 0 && await isValidWorkshopPackage\(cachedFilePath\)/);
  assert.match(service, /onProgress\(100\)/);
});

test('Workshop detail and Steam deeplink share a bounded ID validator', () => {
  assert.match(itemModel, /export function isValidWorkshopId\(raw: string\): boolean/);
  assert.match(itemModel, /18446744073709551615/);
  assert.match(apiClient, /isValidWorkshopId\(normalizedWorkshopId\)/);
  assert.match(apiClient, /message: normalizedWorkshopId\.length === 0 \? '缺少 Workshop ID' : 'Workshop ID 无效'/);
  assert.match(detail, /isValidWorkshopId\(normalizedWorkshopId\)/);
  assert.match(detail, /Workshop ID 无效，请返回重新打开/);
  assert.match(detail, /buildSteamOfficialCommunityUrl\(path\)/);
  assert.match(detail, /encodeURIComponent\(normalizedWorkshopId\)/);
});

test('raw package task failures are localized instead of exposing backend codes', () => {
  assert.match(service, /workshopTaskErrorMessage\(task\.error, `下载任务状态为 \$\{task\.status\}`\)/);
  assert.match(service, /DEPOT_EMPTY/);
  assert.match(service, /manifest 暂不可用/);
  assert.match(service, /CACHE_QUOTA_EXCEEDED/);
  assert.match(service, /DOWNLOAD_CANCELLED/);
  assert.match(service, /DEPOT_CRASH/);
  assert.match(service, /下载器运行异常，请让后端更换受支持的平台版本后重试/);
  assert.match(service, /原始资源下载失败，请稍后重试/);
  assert.doesNotMatch(service, /return packageFailure\(task\.error\.length > 0 \? task\.error/);
});

test('resource provenance stays explicit from download through local library', () => {
  assert.match(itemModel, /export enum WallpaperResourceSource/);
  for (const source of ['PUBLIC_PREVIEW', 'ORIGINAL_PACKAGE', 'EXTRACTED_PACKAGE', 'LOCAL_IMPORT']) {
    assert.match(itemModel, new RegExp(`${source} =`));
  }
  assert.match(service, /resourceSource: WallpaperResourceSource\.PUBLIC_PREVIEW/);
  assert.match(service, /resourceSource: WallpaperResourceSource\.ORIGINAL_PACKAGE/);
  assert.match(service, /resourceSource: WallpaperResourceSource\.EXTRACTED_PACKAGE/);
  assert.match(localStore, /resource_source TEXT DEFAULT 'local-import'/);
  assert.match(localStore, /ADD COLUMN resource_source TEXT DEFAULT 'local-import'/);
  assert.match(localStore, /'resource_source': item\.resourceSource \?\? WallpaperResourceSource\.LOCAL_IMPORT/);
  assert.match(localStore, /resourceSource: parseWallpaperResourceSource/);
  assert.match(page, /wallpaperResourceSourceLabel\(item\.resourceSource\)/);
  assert.match(detail, /wallpaperResourceSourceLabel\(this\.detail\.resourceSource/);
});

test('local Workshop zip import is bounded and keeps local provenance', () => {
  assert.match(service, /export async function importPickedWorkshopPackage/);
  assert.match(service, /cleanupLocalPackageTemps\(temporaryDirectory\)/);
  assert.match(service, /local_\$\{importId\}\.zip\.part/);
  assert.match(service, /await fileIo\.copyFile\(sourceFile\.fd, temporaryFile\.fd\)/);
  assert.match(service, /本地 Workshop zip 不是有效压缩包/);
  // 上限随用户扩容生效，提示中带当前上限与扩容入口。
  assert.match(service, /本地 Workshop zip 解包内容超过本地缓存上限（\$\{formatLocalWallpaperLimit\(getLocalWallpaperLimitBytes\(\)\)\}），可在下载页扩容/);
  assert.match(service, /resourceSource: WallpaperResourceSource = WallpaperResourceSource\.LOCAL_IMPORT/);
  assert.match(service, /ensureLocalExtractedMainIndex\(\s*mainFile, Math\.max\(expandedBytes, mainFile\.storageBytes\), resourceSource\)/);
  assert.match(service, /tags: 'local-workshop-package'/);
  assert.match(service, /return extractSuccess\(mainFile, resourceSource, libraryId\)/);
  assert.match(service, /const LOCAL_PACKAGE_TEMP_TTL_MS: number = 60 \* 60 \* 1000;/);
  assert.match(page, /importPickedWorkshopPackage/);
  assert.match(page, /fileSuffixFilters: \[[\s\S]*'\.zip'/);
  assert.match(page, /fileName\.toLowerCase\(\)\.endsWith\('\.zip'\)/);
  assert.match(page, /文件无法复制或解包/);
});

test('Downloads page renders and confirms deletion of original packages', () => {
  assert.match(page, /queryCachedWorkshopPackages/);
  assert.match(page, /deleteCachedWorkshopPackage/);
  assert.match(page, /原始资源包/);
  assert.match(page, /原始 Workshop zip 保留在下载缓存/);
  assert.match(page, /extractWorkshopPackage/);
  assert.match(page, /导入 Workshop 壁纸 .* 到本地库/);
  assert.match(page, /packageDeleteConfirmSheet/);
  assert.match(page, /showClearPackageSheet/);
  assert.match(page, /clearPackageConfirmSheet/);
  assert.match(page, /clearCachedWorkshopPackages\(\)/);
  assert.match(page, /清空原始包缓存/);
  assert.match(page, /不会删除已导入的本地壁纸/);
  assert.match(page, /accessibilityLabel: `删除 Workshop/);
  assert.match(page, /Text\(item\.titleHint\.length > 0 \? item\.titleHint : `Workshop 壁纸 \$\{item\.workshopId\}`\)/);
  assert.match(page, /openNotice\('无法打开文件选择器', '请稍后重试'\)/);
  assert.match(service, /Workshop 壁纸 \$\{item\.workshopId\}/);
  assert.match(page, /Text\('下载'\)/);
  assert.match(page, /buttonHeight: 44,[\s\S]*accessibilityLabel: '清空原始包缓存'/);
  assert.match(page, /boxSize: 44,[\s\S]*accessibilityLabel: `导入 Workshop 壁纸/);
  assert.match(page, /boxSize: 44,[\s\S]*accessibilityLabel: `删除 Workshop 壁纸/);
  assert.doesNotMatch(page, /Text\('我的壁纸'\)/);
  assert.match(detail, /保存预览到本地库/);
  assert.doesNotMatch(detail, /保存预览到我的壁纸/);
});

test('Downloads page exposes active original package progress', () => {
  assert.match(service, /export function queryActiveWorkshopDownloads/);
  assert.match(service, /export async function cancelWorkshopPackage/);
  assert.match(service, /ApiClient\.cancelDownloadTask\(taskId\)/);
  assert.match(service, /已取消原始资源下载/);
  assert.match(service, /publishDownloadActivity\(/);
  assert.match(service, /clearDownloadActivity\(/);
  assert.match(service, /'cancelling'/);
  assert.match(service, /该资源正在下载，请前往“下载”页查看进度/);
  assert.match(service, /取消请求已提交，请等待当前任务收敛/);
  assert.match(service, /workshopDownloadActivityVersion/);
  assert.match(page, /@StorageLink\('workshopDownloadActivityVersion'\)/);
  assert.match(page, /activeDownloadSection\(\)/);
  assert.match(page, /Text\('正在下载'\)/);
  assert.match(page, /activity\.phaseText/);
  assert.match(page, /取消 Workshop 壁纸 \$\{activity\.workshopId\} 下载/);
  assert.match(page, /boxSize: 44,[\s\S]*accessibilityLabel: `取消 Workshop 壁纸/);
  assert.match(page, /cancelActiveDownload\(activity\)/);
  assert.match(page, /activity\.phase !== 'cancelling'/);
});

test('Downloads cancellation copy stays truthful until the backend task settles', () => {
  assert.match(page, /this\.openNotice\('已提交取消', `Workshop 壁纸 \$\{activity\.workshopId\} 的原始资源正在停止；任务收敛后会从活动列表移除。`\)/);
  assert.doesNotMatch(page, /已取消下载.*原始资源下载已停止/);
});

test('cancel failure restores the active activity and keeps polling the backend task', () => {
  assert.match(service, /取消请求未确认，已恢复等待当前任务；请稍后重试/);
  assert.match(service, /catch \(_error\) \{[\s\S]*removeCancellationRequest\(normalizedWorkshopId\)[\s\S]*publishDownloadActivity\([\s\S]*currentActivity\.phase/);
});

test('package cache remains distinct from previewable local wallpaper records', () => {
  assert.match(page, /原始资源包已保存，但当前仅作为下载缓存；导入图片、GIF、WebP、视频、HTML、Scene 元数据或本地 Workshop zip 后即可预览/);
  assert.match(service, /也不把 zip 伪装成本地可预览壁纸/);
  assert.match(service, /zip 本身仍保留在独立下载缓存/);
});

test('detail page reflects an existing package cache and routes to Downloads', () => {
  assert.match(detail, /queryCachedWorkshopPackages/);
  assert.match(detail, /isPackageCached: boolean = false/);
  assert.match(detail, /已保存 · 查看下载/);
  assert.match(detail, /initialTab: 1/);
  assert.match(detail, /router\.replaceUrl\(\{ url: 'pages\/Index', params: \{ initialTab: 1 \} \}\)/);
  assert.match(detail, /this\.isPackageCached = true/);
  assert.match(detail, /@StorageLink\('localWallpaperDataVersion'\) @Watch\('onLocalWallpaperDataVersionChange'\)/);
  assert.match(detail, /@StorageLink\('workshopPackageCacheVersion'\) @Watch\('onWorkshopPackageCacheVersionChange'\)/);
  assert.match(detail, /private onLocalWallpaperDataVersionChange\(\): void/);
  assert.match(detail, /this\.refreshPreviewCacheState\(this\.detail, this\.detailLoadSequence\)/);
  assert.match(detail, /private onWorkshopPackageCacheVersionChange\(\): void/);
  assert.match(detail, /this\.loadPackageCapability\(\);/);
  assert.match(detail, /const PACKAGE_CAPABILITY_TIMEOUT_MS: number = 3000;/);
  assert.match(detail, /private readPackageCapability\(\): Promise<PackageCapabilityResult>/);
  assert.match(detail, /const originalAvailable: boolean = config\.downloaderAvailable \|\| config\.cachedPackageAvailable === true;/);
  assert.match(detail, /enabled: downloadEnabled && originalAvailable/);
  assert.match(detail, /暂时无法读取原始资源下载能力，请检查后端地址后重试/);
  assert.match(detail, /原始资源下载后端未启用；当前仍可保存公开预览图/);
  assert.match(detail, /原始资源下载器未配置或不可执行，请先在后端配置 DepotDownloader/);
  assert.doesNotMatch(detail, /if \(result\.wallpaperType !== WallpaperType\.IMAGE\) \{/);
  assert.doesNotMatch(detail, /if \(this\.detail\.wallpaperType !== WallpaperType\.IMAGE\) \{/);
});

test('detail page says what can be done with each type after download, without claiming a system live wallpaper', () => {
  assert.match(detail, /private capabilityHintText\(\): string \{|capabilityHint/);
  assert.match(detail, /下载后可在应用内播放，并制作成动态照片设为壁纸/);
  assert.match(detail, /下载后可在应用内互动，并转为视频或动态照片设为壁纸/);
  assert.match(detail, /应用听不到其他应用的声音，律动用模拟节奏代替/);
  assert.doesNotMatch(detail, /系统动态壁纸已支持|直接设为系统动态壁纸/);
  assert.match(detail, /打开 Steam 官方页面/);
});

test('a finished download is imported into the library, and an older cached package is imported on demand', () => {
  const done = detail.slice(detail.indexOf('private downloadOriginalPackage('), detail.indexOf('private async openCachedPackage('));
  assert.match(done, /this\.importDownloadedPackage\(operationSequence, result\.fileName\)/);
  assert.match(detail, /if \(this\.isPackageCached\) \{\s*this\.openCachedPackage\(\);/);
  assert.match(detail, /const reason: string = await this\.importCachedPackage\(\);/);
});

test('detail page mirrors active package progress and can submit cancellation', () => {
  assert.match(detail, /queryActiveWorkshopDownloads/);
  assert.match(detail, /@State activePackageActivity: WorkshopPackageDownloadActivity \| null = null;/);
  assert.match(detail, /@StorageLink\('workshopDownloadActivityVersion'\)/);
  assert.match(detail, /原始资源下载中/);
  assert.match(detail, /取消原始资源下载/);
  assert.match(detail, /cancelWorkshopPackage\(workshopId\)/);
  assert.match(detail, /正在取消 · 查看下载/);
  assert.match(detail, /activePackageActivity\.phase !== 'cancelling'/);
});

test('detail page fences metadata work in the background without cancelling shared downloads', () => {
  assert.match(detail, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(detail, /private backgroundPaused: boolean = false;/);
  assert.match(detail, /private onAppBackgroundChange\(\): void/);
  // 后台只记录暂停，不作废详情加载或原始包查询；完成结果直接写回。
  const detailBackground = methodBody(detail, 'private onAppBackgroundChange(): void {');
  assert.doesNotMatch(detailBackground, /Sequence \+= 1/);
  assert.match(detailBackground, /this\.refreshPackageActivity\(\);/);
  assert.match(detail, /this\.refreshPackageActivity\(\);[\s\S]*this\.loadDetail\(\);/);
  assert.match(detail, /!this\.isActive \|\| this\.appInBackground/);
  assert.match(detail, /private isCurrentDetailLoad\(sequence: number\): boolean \{\s*return this\.isActive && sequence === this\.detailLoadSequence;/);
  assert.match(detail, /private downloadOriginalPackage\(\): void \{[\s\S]*this\.appInBackground/);
  assert.match(detail, /queryActiveWorkshopDownloads\(\)/);
});

test('detail page reflects an existing preview cache and avoids duplicate saves', () => {
  assert.match(service, /export async function isWorkshopPreviewCached/);
  assert.match(service, /export async function getCachedWorkshopPreviewPathById\(workshopId: string\): Promise<string>/);
  assert.match(service, /export async function getWorkshopPreviewCachePath/);
  assert.match(service, /steam_\$\{normalizedWorkshopId\}\$\{extension\}/);
  assert.match(detail, /isPreviewCached: boolean = false/);
  assert.match(detail, /已保存 · 查看下载/);
  assert.match(detail, /@State cachedPreviewPath: string = '';/);
  assert.match(detail, /private previewSource\(\): string/);
  assert.match(detail, /getWorkshopPreviewCachePath\(detail\)/);
  assert.match(detail, /@State previewScale: number = 1;/);
  assert.match(detail, /PinchGesture\(\{ fingers: 2, distance: 5 \}\)/);
  assert.match(detail, /TapGesture\(\{ count: 2 \}\)/);
  assert.match(detail, /clampPreviewScale\(\s*this\.previewPinchStartScale \* event\.scale/);
  assert.match(detail, /this\.cachedPreviewPath = result\.filePath;/);
  assert.match(detail, /this\.isPreviewCached = true;[\s\S]*this\.previewFailed = false;/);
  assert.match(detail, /getCachedWorkshopPreviewPathById\(this\.workshopId\)/);
  assert.match(detail, /this\.errorMessage = '';\n    const requestSequence/);
  assert.match(detail, /let cachedPath: string = await getWorkshopPreviewCachePath\(detail\);/);
  assert.match(detail, /if \(cachedPath\.length === 0 && detail\.previewUrl\.length === 0\) \{[\s\S]*getCachedWorkshopPreviewPathById\(detail\.workshopId\)/);
  assert.match(detail, /if \(cachedPath\.length > 0 && detail\.previewUrl\.length === 0\) \{[\s\S]*当前显示已保存的本地预览/);
  assert.match(detail, /网络暂时不可用，当前显示已保存的本地预览/);
  assert.match(detail, /this\.isPreviewCached \|\| this\.detail\.previewUrl\.length > 0/);
  assert.match(detail, /if \(this\.errorMessage\.length > 0\) \{[\s\S]*accessibilityText\(this\.errorMessage\)/);
  assert.match(page, /accessibilityText\('清除本地壁纸搜索'\)/);
  assert.match(page, /accessibilityText\(this\.sortMode === mode/);
});

test('Workshop preview failures expose a clear visual fallback', () => {
  assert.match(card, /@State previewFailed: boolean = false;/);
  assert.match(card, /@State resolvingCachedPreview: boolean = false;/);
  assert.match(card, /@StorageLink\('localWallpaperDataVersion'\) @Watch\('onLocalWallpaperDataVersionChange'\)/);
  assert.match(card, /private onLocalWallpaperDataVersionChange\(\): void/);
  assert.match(card, /this\.item\.previewUrl\.length > 0 && !this\.previewFailed && this\.cachedPreviewPath\.length === 0/);
  assert.match(card, /if \(this\.item\.previewUrl\.length === 0 && this\.item\.workshopId\.length > 0\) \{[\s\S]*this\.resolveCachedPreview\(\);/);
  assert.match(card, /getCachedWorkshopPreviewPathById\(this\.item\.workshopId\)/);
  assert.match(card, /getWorkshopPreviewCachePath\(itemDetail\)/);
  assert.match(card, /const cachedPathPromise: Promise<string>/);
  assert.match(card, /正在尝试本地预览/);
  assert.match(card, /使用本地预览/);
  assert.match(card, /onError\(\(\) => \{[\s\S]*resolveCachedPreview\(\)/);
  assert.match(card, /if \(this\.cachedPreviewPath\.length > 0\) \{[\s\S]*this\.cachedPreviewPath = '';[\s\S]*this\.previewFailed = true;/);
  assert.match(card, /this\.previewFailed = true;/);
  assert.match(card, /预览不可用/);
  assert.match(card, /作者 ' \+ this\.item\.author/);
  assert.match(card, /评分 ' \+ this\.item\.score\.toFixed\(2\)/);
  assert.match(card, /点击打开详情/);
  assert.match(detail, /@State previewFailed: boolean = false;/);
  assert.match(detail, /@State proxyPreviewRetrying: boolean = false;/);
  assert.match(detail, /retryPreviewThroughAppProxy\(this\.detail, this\.detailLoadSequence\)/);
  assert.match(detail, /AppStorage\.get<boolean>\('proxyEnabled'\) !== true/);
  assert.match(detail, /loadWorkshopDisplayPreview\(detail\)/);
  assert.match(detail, /if \(result\.ok\) \{[\s\S]*公开预览图暂时无法加载，请稍后重试或保存本地文件/);
  assert.match(detail, /正在通过应用内加速重试公开预览图/);
  assert.match(detail, /预览图暂不可用/);
  assert.match(detail, /accessibilityText\(this\.proxyPreviewRetrying[\s\S]*正在通过应用内加速获取 Workshop 详情预览图[\s\S]*Workshop 详情预览图暂不可用/);
});

test('downloads toolbar keeps search and sorting actions reachable', () => {
  assert.match(page, /Row\(\) \{[\s\S]*SymbolGlyph\(\$r\('sys\.symbol\.xmark_circle_fill'\)\)[\s\S]*\.width\(44\)[\s\S]*\.height\(44\)[\s\S]*清除本地壁纸搜索/);
  assert.match(page, /TextInput\(\{ text: this\.searchText, placeholder: '搜索文件名或标签' \}\)[\s\S]*\.height\(44\)/);
  assert.match(page, /this\.sortChip\(LocalSortMode\.Recent, '最近使用'\)[\s\S]*\.height\(44\)[\s\S]*\.margin\(\{ top: WpSpacing\.xs \}\)/);
  assert.match(page, /\.height\(44\)[\s\S]*\.padding\(\{ left: WpSpacing\.sm, right: WpSpacing\.sm \}\)[\s\S]*\.textAlign\(TextAlign\.Center\)/);
});

test('detail description toggle exposes expanded and collapsed semantics', () => {
  assert.match(detail, /accessibilityText\(this\.descExpanded \? '收起详情描述' : '展开详情描述'\)/);
  assert.match(detail, /Row\(\) \{[\s\S]*Text\(this\.descExpanded \? '收起' : '展开'\)[\s\S]*\.height\(44\)[\s\S]*\.justifyContent\(FlexAlign\.Center\)[\s\S]*\.onClick\(\(\) => \{/);
});

console.log(`checked ${fileURLToPath(serviceUrl)} and ${fileURLToPath(pageUrl)}`);

test('local library quota is user-expandable within preset tiers', () => {
  const store = readEtsSource(new URL('../../entry/src/main/ets/services/LocalWallpaperStore.ets', import.meta.url), 'utf8');
  assert.match(store, /export const LOCAL_WALLPAPER_LIMIT_OPTIONS_MB: number\[\] = \[512, 1024, 2048, 4096, 8192\];/);
  assert.match(store, /const limitBytes: number = getLocalWallpaperLimitBytes\(\);/);
  assert.match(store, /if \(!isValidLocalWallpaperLimit\(bytes\)\) \{\s*return false;/);
  assert.match(page, /@StorageProp\('localWallpaperLimitBytes'\) limitBytes: number/);
  // 低于已用缓存或超过手机剩余空间的档位不可选。
  assert.match(page, /private quotaOptionEnabled\(bytes: number\): boolean \{[\s\S]*const used: number = this\.quotaUsedBytes\(\);[\s\S]*bytes < used[\s\S]*this\.deviceFreeBytes \+ used/);
  assert.match(page, /this\.storageCapsule\(\);/);
});
