/**
 * WallpaperProjectResolver.ets — 壁纸包项目清单与入口解析（纯函数）
 *
 * 只依据包内相对路径列表、project.json 文本以及调用方注入的读取器判断入口，不直接访问文件系统、
 * 不依赖 ArkUI 或 RDB，因此可以在 Node 中直接验证。调用方负责列目录与读取文件。
 *
 * 判定顺序：清单声明的 type/file → 入口存在性、扩展名与实际内容 → 结果状态。
 * 清单缺 type 时按 file 指向资源的实际内容判定（例如 file="techno.json" 读出 objects/camera 才是场景），
 * 记录为 inspected；不能把 project.json 本身当作场景，也不能把“缺 type”解释成损坏。
 * 没有清单时只允许明确的旧式回退（legacy-fallback），同一层级出现多个候选时报告歧义，不按目录顺序猜测。
 *
 * 不要在此文件引入 enum 或其它 import：测试会用类型擦除直接加载本文件，MpkgReader 也反向依赖本文件。
 *
 * ArkTS strict mode: 禁止 any
 */

/** 项目清单文件名（大小写不敏感）。 */
export const PROJECT_MANIFEST_NAME: string = 'project.json';
/** 清单文件上限；超过视为不可信数据，不解析。 */
export const PROJECT_MANIFEST_MAX_BYTES: number = 512 * 1024;
/** 场景描述读取上限；与 SceneRendererPage 的元数据上限保持一致。 */
export const SCENE_DESCRIPTION_MAX_BYTES: number = 4 * 1024 * 1024;
/** 视频文件头嗅探长度。 */
export const MEDIA_HEAD_BYTES: number = 512;

/** 入口种类：与本地库的壁纸类型一一对应，unsupported 表示无法在本应用中运行。 */
export type ProjectEntryKind = 'image' | 'video' | 'web' | 'scene' | 'unsupported';
/** 类型来源：declared 来自清单；inspected 为按入口实际内容/扩展名判定；legacy-fallback 为无清单回退。 */
export type ProjectTypeSource = 'declared' | 'inspected' | 'legacy-fallback' | 'legacy-preview' | 'unknown';
export const PACKAGE_PREVIEW_IMAGE_NOTICE: string =
  '当前显示的是包内的 preview 图片。需要更高画质时，请重新导入高清版本或原文件。';
/**
 * 兼容状态（计划第04节）：
 * - ready：入口可直接交给现有预览后端；
 * - readyWithLimitations：可基础预览但有明确限制（例如 Scene 只有 BasicPreview）；
 * - requiresConversion：网页包首次打开时先解包；requiresRuntime：旧版本登记的场景包，现可直接打开；
 * - 其余为不可用状态，记录原因但不登记为可播放入口。
 */
export type ProjectCompatStatus =
  'ready' | 'readyWithLimitations' | 'requiresRuntime' | 'requiresConversion' | 'missingAssets' |
  'unsupportedFormat' | 'unsupportedFeature' | 'invalidManifest' | 'ambiguousProject' | 'corrupt';

const VIDEO_EXTENSIONS: string[] = ['.mp4', '.mov', '.m4v', '.mkv', '.ts', '.webm'];
// 扩展名只用于无清单旧式入口的候选提示；真正能否解码仍交给 ImageSource/file-header 探测。
// 覆盖常见静态、动图和现代容器，避免把合法的 APNG/AVIF/HEIF/JXL 误判成不支持的入口。
const IMAGE_EXTENSIONS: string[] = [
  '.jpg', '.jpeg', '.png', '.apng', '.gif', '.webp', '.avif', '.avis', '.heic', '.heif', '.heifs',
  '.bmp', '.tif', '.tiff', '.jxl', '.mng',
];
const WEB_EXTENSIONS: string[] = ['.html', '.htm'];
/** MP4/MOV 顶层 box 类型：出现在偏移 4 处时认为是 ISO BMFF 容器。 */
const ISO_BMFF_BOXES: string[] = ['ftyp', 'moov', 'mdat', 'free', 'skip', 'wide', 'pnot'];

export interface ProjectManifest {
  /** 清单声明的类型原文（容错大小写），如 scene / video / web / application；未声明为空串。 */
  declaredType: string;
  /** 清单声明的入口文件，相对项目根；未声明为空串。 */
  file: string;
  title: string;
  /** 清单声明的预览图（只作封面，不作为入口）；未声明为空串。 */
  preview: string;
}

export interface ProjectManifestParse {
  ok: boolean;
  manifest: ProjectManifest | null;
  errorMessage: string;
}

export interface ProjectEntryResolution {
  kind: ProjectEntryKind;
  typeSource: ProjectTypeSource;
  status: ProjectCompatStatus;
  /** 相对于包根（解包目录）的入口路径；没有可用入口时为空串。 */
  entryPath: string;
  /** 面向用户的原因说明或限制说明；完全可用时为空串。 */
  reason: string;
}

export interface ProjectManifestChoice {
  /** 选中的清单相对路径；没有清单时为空串。 */
  path: string;
  /** 最浅层级存在多个清单时为 true，此时不能无歧义选择。 */
  ambiguous: boolean;
  /** 歧义时列出全部候选清单，供界面让用户选择。 */
  candidates: string[];
}

/**
 * 包内文件读取器（由调用方按平台实现）。path 为解析器传入的包内相对路径。
 * 读取失败或超过 maxBytes 时抛出；解析器把异常视为“入口不可读”，不会当作成功。
 */
export interface ProjectEntryInspector {
  /** 读取 UTF-8 文本。 */
  readText: (path: string, maxBytes: number) => string;
  /** 读取文件开头至多 maxBytes 字节，用于判断真实媒体容器。 */
  readHead: (path: string, maxBytes: number) => Uint8Array;
}

/** 场景描述检查结果：kind 为 we-scene（objects + camera/general）、legacy-scene（仅 objects）或 none。 */
export interface SceneDescriptionCheck {
  kind: string;
  reason: string;
}

/** 本地库旧记录的迁移计划（纯函数结果）。 */
export interface LegacyRecordPlan {
  /** ready：按扩展名登记过的普通记录；reidentify：受管包内的 project.json；orphanManifest：没有包可解析的孤立清单。 */
  action: string;
  /** reidentify 时清单所在目录（绝对路径，不带结尾斜杠），只会落在受管的 workshop_/local_package_ 目录内。 */
  projectRoot: string;
}

/** .mpkg 导入计划：extract 表示把入口媒体按已校验范围提取成独立文件；register 表示只登记原包。 */
export interface MpkgImportPlan {
  action: string;
  kind: ProjectEntryKind;
  status: ProjectCompatStatus;
  typeSource: string;
  /** 包内入口条目名；register 且没有可用入口时为空串。 */
  entryPath: string;
  reason: string;
  /** 清单标题（用作本地库显示名）；未声明为空串。 */
  title: string;
  /** 包内存在的预览图条目（project.preview），用于本地库缩略图；没有为空串。 */
  previewPath: string;
  /** 提取后是否保留原包：纯视频/图片包不保留（避免重复占用），场景包保留给将来的场景运行时。 */
  keepPackage: boolean;
}

/** 取路径中的文件名部分。 */
function baseNameOf(path: string): string {
  const slash: number = path.lastIndexOf('/');
  return slash >= 0 ? path.substring(slash + 1) : path;
}

/** 按扩展名取小写后缀（含点）；没有后缀返回空串。 */
function extensionOf(lowerName: string): string {
  const dot: number = lowerName.lastIndexOf('.');
  return dot >= 0 ? lowerName.substring(dot) : '';
}

function depthOf(path: string): number {
  return path.split('/').length;
}

/** 按扩展名推断单个文件的媒体种类；清单文件与未知扩展返回 null。只用于“单独导入一个文件”与扩展名辅助判断。 */
export function inspectMediaKind(fileName: string): ProjectEntryKind | null {
  const normalized: string = fileName.trim().toLowerCase();
  if (normalized.length === 0 || normalized === PROJECT_MANIFEST_NAME) {
    return null;
  }
  if (normalized.endsWith('.scene.json')) {
    return 'scene';
  }
  const extension: string = extensionOf(normalized);
  if (IMAGE_EXTENSIONS.indexOf(extension) >= 0) {
    return 'image';
  }
  if (VIDEO_EXTENSIONS.indexOf(extension) >= 0) {
    return 'video';
  }
  if (WEB_EXTENSIONS.indexOf(extension) >= 0) {
    return 'web';
  }
  return null;
}

/** 包内可作为场景描述候选的文件名：*.scene.json 与裸 scene.json（不因旧后缀规则丢失）。 */
export function isSceneDescriptionName(fileName: string): boolean {
  const lower: string = baseNameOf(fileName.trim()).toLowerCase();
  return lower === 'scene.json' || lower.endsWith('.scene.json');
}

/** 兼容状态是否允许交给现有预览后端打开（ready 或带限制的基础预览）。 */
export function isPlayableCompatStatus(status: string): boolean {
  return status === 'ready' || status === 'readyWithLimitations';
}

/**
 * 清单声明的相对路径必须留在项目根内：拒绝绝对路径、盘符、冒号（含 URL scheme）、NUL 与控制字符、
 * 空段（含 UNC 的 `\\server`）与 `..` 穿越。反斜杠按 Windows 分隔符处理；`.` 段被忽略。非法时返回空串。
 * MpkgReader 用同一函数校验条目名，修改时必须保持“合法路径规范化后不变”的性质。
 */
export function normalizeProjectRelativePath(raw: string): string {
  const path: string = raw.trim().replace(/\\/g, '/');
  if (path.length === 0 || path.startsWith('/') || path.indexOf(':') >= 0) {
    return '';
  }
  for (let i: number = 0; i < path.length; i++) {
    const code: number = path.charCodeAt(i);
    if (code < 0x20 || code === 0x7F) {
      return '';
    }
  }
  const kept: string[] = [];
  const parts: string[] = path.split('/');
  for (let i: number = 0; i < parts.length; i++) {
    const part: string = parts[i];
    if (part.length === 0 || part === '..') {
      return '';
    }
    if (part !== '.') {
      kept.push(part);
    }
  }
  return kept.join('/');
}

/** 统一大小写与 Unicode 组合形式（macOS 打包的中文/重音名常为 NFD），用于路径比较。 */
function foldPath(path: string): string {
  return path.normalize('NFC').toLowerCase();
}

/**
 * 在包内路径中查找声明的入口：精确匹配优先；否则忽略大小写/Unicode 组合形式匹配。
 * 忽略大小写后出现多个候选时返回 null 表示歧义，找不到返回空串。
 */
function findPackagePath(wanted: string, paths: string[]): string | null {
  for (let i: number = 0; i < paths.length; i++) {
    if (paths[i] === wanted) {
      return paths[i];
    }
  }
  const folded: string = foldPath(wanted);
  const matches: string[] = [];
  for (let i: number = 0; i < paths.length; i++) {
    if (foldPath(paths[i]) === folded) {
      matches.push(paths[i]);
    }
  }
  if (matches.length > 1) {
    return null;
  }
  return matches.length === 1 ? matches[0] : '';
}

/** 解析 project.json 文本。超大、非 JSON 或顶层不是对象时失败，不做任何猜测。 */
export function parseProjectManifest(rawText: string): ProjectManifestParse {
  if (rawText.length > PROJECT_MANIFEST_MAX_BYTES) {
    return { ok: false, manifest: null, errorMessage: 'project.json 超过大小上限' };
  }
  // Windows 生成的清单常带 UTF-8 BOM，解析前去掉。
  const text: string = rawText.charCodeAt(0) === 0xFEFF ? rawText.substring(1) : rawText;
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (_error) {
    return { ok: false, manifest: null, errorMessage: 'project.json 不是有效的 JSON' };
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return { ok: false, manifest: null, errorMessage: 'project.json 顶层不是对象' };
  }
  const record: Record<string, Object> = parsed as Record<string, Object>;
  const typeValue: Object | undefined = record['type'];
  const fileValue: Object | undefined = record['file'];
  const titleValue: Object | undefined = record['title'];
  const previewValue: Object | undefined = record['preview'];
  const manifest: ProjectManifest = {
    declaredType: typeof typeValue === 'string' ? typeValue.trim() : '',
    file: typeof fileValue === 'string' ? fileValue.trim() : '',
    title: typeof titleValue === 'string' ? titleValue.trim() : '',
    preview: typeof previewValue === 'string' ? previewValue.trim() : '',
  };
  return { ok: true, manifest: manifest, errorMessage: '' };
}

/**
 * 判断一段 JSON 文本是否为场景描述：必须是对象且含 objects 数组。
 * 同时含 camera 或 general 对象的按 Wallpaper Engine 场景结构（we-scene）记录；
 * 只有 objects 的是本应用已有的简化 JSON（legacy-scene，LegacySceneDescriptor），不宣称为官方格式。
 * project.json 的 general.properties 是作者属性，不是场景 objects，因此清单本身会被判为 none。
 */
export function inspectSceneDescription(rawText: string): SceneDescriptionCheck {
  const text: string = rawText.charCodeAt(0) === 0xFEFF ? rawText.substring(1) : rawText;
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (_error) {
    return { kind: 'none', reason: '场景描述不是有效的 JSON' };
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return { kind: 'none', reason: '场景描述顶层不是对象' };
  }
  const record: Record<string, Object> = parsed as Record<string, Object>;
  const objects: Object | undefined = record['objects'];
  if (objects === undefined || !Array.isArray(objects)) {
    return { kind: 'none', reason: '文件中没有场景对象列表（objects）' };
  }
  const camera: Object | undefined = record['camera'];
  const general: Object | undefined = record['general'];
  const hasCamera: boolean = camera !== undefined && camera !== null && typeof camera === 'object';
  const hasGeneral: boolean = general !== undefined && general !== null && typeof general === 'object';
  return { kind: hasCamera || hasGeneral ? 'we-scene' : 'legacy-scene', reason: '' };
}

/** 按文件头识别视频容器：mp4（ISO BMFF）、matroska（MKV/WebM）、mpegts；无法识别返回空串。 */
export function sniffVideoContainer(head: Uint8Array): string {
  if (head.length >= 8) {
    let box: string = '';
    for (let i: number = 4; i < 8; i++) {
      box += String.fromCharCode(head[i]);
    }
    if (ISO_BMFF_BOXES.indexOf(box) >= 0) {
      return 'mp4';
    }
  }
  if (head.length >= 4 && head[0] === 0x1A && head[1] === 0x45 && head[2] === 0xDF && head[3] === 0xA3) {
    return 'matroska';
  }
  // MPEG-TS 以 188 字节为包，至少要看到连续两个同步字节，避免把以 “G” 开头的 GIF/文本误判为视频。
  if (head.length > 188 && head[0] === 0x47 && head[188] === 0x47) {
    return 'mpegts';
  }
  return '';
}

function makeResolution(
  kind: ProjectEntryKind,
  typeSource: ProjectTypeSource,
  status: ProjectCompatStatus,
  entryPath: string,
  reason: string,
): ProjectEntryResolution {
  return { kind: kind, typeSource: typeSource, status: status, entryPath: entryPath, reason: reason };
}

function failedEntry(
  status: ProjectCompatStatus,
  reason: string,
  typeSource: ProjectTypeSource,
  kind: ProjectEntryKind = 'unsupported',
): ProjectEntryResolution {
  return makeResolution(kind, typeSource, status, '', reason);
}

/** 声明类型对应的入口种类；未知或 application 返回 unsupported。 */
function declaredKind(declared: string): ProjectEntryKind {
  if (declared === 'image' || declared === 'video' || declared === 'web' || declared === 'scene') {
    return declared;
  }
  return 'unsupported';
}

/** 视频入口的真实文件检查：有读取器时验证文件头，空文件或未知容器不当作视频。 */
function checkVideoEntry(
  actual: string,
  typeSource: ProjectTypeSource,
  inspector: ProjectEntryInspector | null,
): ProjectEntryResolution {
  if (inspector !== null) {
    let head: Uint8Array;
    try {
      head = inspector.readHead(actual, MEDIA_HEAD_BYTES);
    } catch (_error) {
      return failedEntry('missingAssets', `视频入口无法读取：${actual}`, typeSource, 'video');
    }
    if (head.length === 0) {
      return failedEntry('corrupt', `视频入口是空文件：${actual}`, typeSource, 'video');
    }
    if (sniffVideoContainer(head).length === 0) {
      return failedEntry('corrupt', `视频入口的文件头不是可识别的视频容器：${actual}`, typeSource, 'video');
    }
  }
  return makeResolution('video', typeSource, 'ready', actual, '');
}

/**
 * 场景 JSON 入口检查：读取实际内容确认是场景描述。场景只有基础预览，因此状态为 readyWithLimitations，
 * 不冒充完整支持。没有读取器时只能按名称接受 scene.json / *.scene.json。
 */
function checkSceneJsonEntry(
  actual: string,
  typeSource: ProjectTypeSource,
  inspector: ProjectEntryInspector | null,
  failStatus: ProjectCompatStatus,
): ProjectEntryResolution {
  if (baseNameOf(actual).toLowerCase() === PROJECT_MANIFEST_NAME) {
    return failedEntry('invalidManifest', '清单把 project.json 自身声明为入口', typeSource, 'scene');
  }
  if (inspector === null) {
    if (isSceneDescriptionName(actual)) {
      return makeResolution('scene', typeSource, 'readyWithLimitations', actual, '场景仅提供基础预览');
    }
    return failedEntry(failStatus, `无法在不读取内容的情况下确认场景入口：${actual}`, typeSource);
  }
  let text: string;
  try {
    text = inspector.readText(actual, SCENE_DESCRIPTION_MAX_BYTES);
  } catch (_error) {
    return failedEntry('missingAssets', `场景入口无法读取或超过大小上限：${actual}`, typeSource, 'scene');
  }
  const check: SceneDescriptionCheck = inspectSceneDescription(text);
  if (check.kind === 'none') {
    return failedEntry(failStatus, `${check.reason}：${actual}`, typeSource, 'scene');
  }
  const limitation: string = check.kind === 'we-scene'
    ? 'Wallpaper Engine 场景：当前仅基础预览，材质、shader、脚本需要场景运行时'
    : '简化场景 JSON（Legacy）：仅基础预览';
  return makeResolution('scene', typeSource, 'readyWithLimitations', actual, limitation);
}

/**
 * 清单声明了类型时：入口必须是声明的文件，并且与类型匹配。
 * 失败时仍保留声明的种类，便于诊断（例如“这是 Scene，但包读取器尚未接入”）。
 */
function resolveDeclaredEntry(
  declared: string,
  manifest: ProjectManifest,
  paths: string[],
  inspector: ProjectEntryInspector | null,
): ProjectEntryResolution {
  const kind: ProjectEntryKind = declaredKind(declared);
  const entry: string = normalizeProjectRelativePath(manifest.file);
  if (entry.length === 0) {
    return failedEntry('invalidManifest', `清单声明的 ${declared} 类型没有可用的入口文件`, 'declared', kind);
  }
  const actual: string | null = findPackagePath(entry, paths);
  if (actual === null) {
    return failedEntry('ambiguousProject', `入口文件名只有大小写不同的多个候选：${entry}`, 'declared', kind);
  }
  if (actual.length === 0) {
    // 桌面版作品清单写 scene.json，实际内容打在同目录的 scene.pkg 里。
    const packed: string = kind === 'scene' ? packedScenePath(entry, paths) : '';
    if (packed.length > 0) { return makeResolution('scene', 'declared', 'readyWithLimitations', packed, SCENE_PACKAGE_NOTE); }
    return failedEntry('missingAssets', `清单声明的入口文件不存在：${entry}`, 'declared', kind);
  }
  const lowerName: string = baseNameOf(actual).toLowerCase();
  if (declared === 'image') {
    if (inspectMediaKind(lowerName) !== 'image') {
      return failedEntry('unsupportedFormat', `声明为图片，但入口不是支持的图片格式：${entry}`, 'declared', kind);
    }
    return makeResolution('image', 'declared', 'ready', actual, '');
  }
  if (declared === 'video') {
    if (inspectMediaKind(lowerName) !== 'video') {
      return failedEntry('unsupportedFormat', `声明为视频，但入口不是支持的视频格式：${entry}`, 'declared', kind);
    }
    return checkVideoEntry(actual, 'declared', inspector);
  }
  if (declared === 'web') {
    if (inspectMediaKind(lowerName) !== 'web') {
      return failedEntry('unsupportedFormat', `声明为 Web，但入口不是 HTML 文件：${entry}`, 'declared', kind);
    }
    // 只返回入口；包根目录整体保留，相对 JS/CSS/图片路径由沙箱按包根解析。
    return makeResolution('web', 'declared', 'ready', actual, '');
  }
  // scene：scene.json 与 scene.pkg 都交给场景渲染器；文字、声音、脚本等暂不还原，因此是受限可用。
  if (lowerName.endsWith('.pkg')) {
    return makeResolution('scene', 'declared', 'readyWithLimitations', actual, SCENE_PACKAGE_NOTE);
  }
  if (!lowerName.endsWith('.json')) {
    return failedEntry('unsupportedFormat', `声明为 Scene，但入口不是 JSON 或 PKG 文件：${entry}`, 'declared', kind);
  }
  return checkSceneJsonEntry(actual, 'declared', inspector, 'invalidManifest');
}

const SCENE_PACKAGE_NOTE: string = '场景由内置渲染器播放，文字、声音与脚本等内容可能缺失';

/** 清单入口（xxx.json）对应的同目录场景包；没有时为空串。 */
function packedScenePath(entry: string, paths: string[]): string {
  if (!entry.toLowerCase().endsWith('.json')) { return ''; }
  const folder: string = entry.substring(0, entry.lastIndexOf('/') + 1);
  for (const candidate of [`${entry.substring(0, entry.length - 5)}.pkg`, `${folder}scene.pkg`]) {
    const found: string | null = findPackagePath(candidate, paths);
    if (found !== null && found.length > 0) { return found; }
  }
  return '';
}

/** 清单没有声明类型时：按 file 指向资源的扩展名与实际内容判定，记录 inspected。 */
function resolveInspectedEntry(
  manifest: ProjectManifest,
  paths: string[],
  inspector: ProjectEntryInspector | null,
): ProjectEntryResolution {
  const entry: string = normalizeProjectRelativePath(manifest.file);
  if (entry.length === 0) {
    return failedEntry('invalidManifest', '清单没有声明类型，也没有可用的入口文件', 'unknown');
  }
  const actual: string | null = findPackagePath(entry, paths);
  if (actual === null) {
    return failedEntry('ambiguousProject', `入口文件名只有大小写不同的多个候选：${entry}`, 'inspected');
  }
  if (actual.length === 0) {
    return failedEntry('missingAssets', `清单声明的入口文件不存在：${entry}`, 'inspected');
  }
  const lowerName: string = baseNameOf(actual).toLowerCase();
  if (lowerName.endsWith('.pkg')) {
    return makeResolution('scene', 'inspected', 'readyWithLimitations', actual, SCENE_PACKAGE_NOTE);
  }
  if (lowerName.endsWith('.json')) {
    return checkSceneJsonEntry(actual, 'inspected', inspector, 'unsupportedFormat');
  }
  const kind: ProjectEntryKind | null = inspectMediaKind(lowerName);
  if (kind === 'video') {
    return checkVideoEntry(actual, 'inspected', inspector);
  }
  if (kind === 'web' || kind === 'image') {
    return makeResolution(kind, 'inspected', 'ready', actual, '');
  }
  return failedEntry('unsupportedFormat', `无法识别入口文件的类型：${entry}`, 'inspected');
}

/** 按清单解析入口。paths 为清单所在目录内的相对路径（清单位于该目录的根）。 */
export function resolveProjectEntry(
  manifest: ProjectManifest,
  paths: string[],
  inspector: ProjectEntryInspector | null = null,
): ProjectEntryResolution {
  const declared: string = manifest.declaredType.toLowerCase();
  if (declared === 'application') {
    return failedEntry('unsupportedFeature', '应用类项目需要执行程序，本应用不运行可执行文件', 'declared');
  }
  if (declaredKind(declared) !== 'unsupported') {
    return resolveDeclaredEntry(declared, manifest, paths, inspector);
  }
  if (declared.length > 0) {
    return failedEntry('unsupportedFeature', `未知的项目类型：${manifest.declaredType}`, 'declared');
  }
  return resolveInspectedEntry(manifest, paths, inspector);
}

/**
 * 在一组候选中选唯一项：先取最浅层级，仍有多个则返回 null 表示歧义；没有候选返回空串。
 * 结果与输入顺序无关。
 */
function uniqueShallowest(candidates: string[]): string | null {
  if (candidates.length === 0) {
    return '';
  }
  let shallowest: number = Number.MAX_SAFE_INTEGER;
  for (let i: number = 0; i < candidates.length; i++) {
    shallowest = Math.min(shallowest, depthOf(candidates[i]));
  }
  const atShallowest: string[] = candidates.filter((path: string): boolean => depthOf(path) === shallowest);
  return atShallowest.length === 1 ? atShallowest[0] : null;
}

function pathsWhere(paths: string[], matches: (lowerName: string) => boolean): string[] {
  const out: string[] = [];
  for (let i: number = 0; i < paths.length; i++) {
    if (matches(baseNameOf(paths[i]).toLowerCase())) {
      out.push(paths[i]);
    }
  }
  out.sort();
  return out;
}

function ambiguousLegacy(label: string, candidates: string[]): ProjectEntryResolution {
  const shown: string[] = candidates.slice(0, 6);
  const more: string = candidates.length > shown.length ? ` 等 ${candidates.length} 个` : '';
  return failedEntry('ambiguousProject',
    `没有项目清单，且有多个同层级${label}候选，无法唯一确定主文件：${shown.join('、')}${more}`, 'legacy-fallback');
}

/**
 * 无清单时的旧式回退，层级优先级固定：场景描述 → index.html → 视频 → 其它 HTML → 图片。
 * 每一层只在“最浅层级唯一”时选中；同层多个候选报告歧义，不按文件名排序或大小碰运气。
 * 图片层优先选择作品图。只有 preview.* 时仍可打开，并标记为包内预览图。
 */
export function resolveLegacyEntry(
  paths: string[],
  inspector: ProjectEntryInspector | null = null,
): ProjectEntryResolution {
  let scenes: string[] = pathsWhere(paths, (lower: string): boolean => isSceneDescriptionName(lower));
  if (inspector !== null) {
    // 有读取器时只保留真正的场景描述，避免名字像 scene.json 的普通配置抢占主文件。
    const reader: ProjectEntryInspector = inspector;
    scenes = scenes.filter((path: string): boolean => {
      try {
        return inspectSceneDescription(reader.readText(path, SCENE_DESCRIPTION_MAX_BYTES)).kind !== 'none';
      } catch (_error) {
        return false;
      }
    });
  }
  const scene: string | null = uniqueShallowest(scenes);
  if (scene === null) {
    return ambiguousLegacy('场景描述', scenes);
  }
  if (scene.length === 0) {
    const packages: string[] = pathsWhere(paths, (lower: string): boolean => lower === 'scene.pkg');
    const packed: string | null = uniqueShallowest(packages);
    if (packed === null) { return ambiguousLegacy(' scene.pkg ', packages); }
    if (packed.length > 0) { return makeResolution('scene', 'legacy-fallback', 'readyWithLimitations', packed, SCENE_PACKAGE_NOTE); }
  }
  if (scene.length > 0) {
    const limitation: ProjectEntryResolution = checkSceneJsonEntry(scene, 'legacy-fallback', inspector, 'unsupportedFormat');
    return limitation;
  }
  const indexes: string[] = pathsWhere(paths, (lower: string): boolean => lower === 'index.html' || lower === 'index.htm');
  const index: string | null = uniqueShallowest(indexes);
  if (index === null) {
    return ambiguousLegacy(' index.html ', indexes);
  }
  if (index.length > 0) {
    return makeResolution('web', 'legacy-fallback', 'ready', index, '');
  }
  const videos: string[] = pathsWhere(paths, (lower: string): boolean => inspectMediaKind(lower) === 'video');
  const video: string | null = uniqueShallowest(videos);
  if (video === null) {
    return ambiguousLegacy('视频', videos);
  }
  if (video.length > 0) {
    return checkVideoEntry(video, 'legacy-fallback', inspector);
  }
  const pages: string[] = pathsWhere(paths, (lower: string): boolean => inspectMediaKind(lower) === 'web');
  const page: string | null = uniqueShallowest(pages);
  if (page === null) {
    return ambiguousLegacy(' HTML ', pages);
  }
  if (page.length > 0) {
    return makeResolution('web', 'legacy-fallback', 'ready', page, '');
  }
  const allImages: string[] = pathsWhere(paths, (lower: string): boolean => inspectMediaKind(lower) === 'image');
  const nonPreview: string[] = allImages.filter((path: string): boolean => !isPackagePreviewImage(path));
  const images: string[] = nonPreview.length > 0 ? nonPreview : allImages;
  const picture: string | null = uniqueShallowest(images);
  if (picture === null) {
    return ambiguousLegacy('图片', images);
  }
  if (picture.length > 0) {
    if (nonPreview.length === 0) {
      return makeResolution('image', 'legacy-preview', 'readyWithLimitations', picture, PACKAGE_PREVIEW_IMAGE_NOTICE);
    }
    return makeResolution('image', 'legacy-fallback', 'ready', picture, '');
  }
  return failedEntry('unsupportedFormat', '原始资源包内没有可预览的图片、视频、Web 或 Scene 主文件', 'legacy-fallback');
}

/** Recognize the conventional poster filename in a package, including legacy library records. */
export function isPackagePreviewImage(path: string): boolean {
  const name: string = baseNameOf(path).toLowerCase();
  return name.startsWith('preview.') && inspectMediaKind(name) === 'image';
}

/** 在全部包内路径中找出 project.json：最浅层级唯一时选中，最浅层级并列时报告歧义。 */
export function chooseProjectManifest(paths: string[]): ProjectManifestChoice {
  const found: string[] = [];
  for (let i: number = 0; i < paths.length; i++) {
    if (baseNameOf(paths[i]).toLowerCase() === PROJECT_MANIFEST_NAME) {
      found.push(paths[i]);
    }
  }
  if (found.length === 0) {
    return { path: '', ambiguous: false, candidates: [] };
  }
  let shallowest: number = Number.MAX_SAFE_INTEGER;
  for (let i: number = 0; i < found.length; i++) {
    const depth: number = depthOf(found[i]);
    if (depth < shallowest) {
      shallowest = depth;
    }
  }
  const atShallowest: string[] = found.filter((path: string): boolean => depthOf(path) === shallowest);
  atShallowest.sort();
  if (atShallowest.length === 1) {
    return { path: atShallowest[0], ambiguous: false, candidates: [] };
  }
  return { path: '', ambiguous: true, candidates: atShallowest };
}

/** 把面向包根的读取器包装为面向项目根（root 前缀）的读取器。 */
function scopedInspector(inspector: ProjectEntryInspector | null, root: string): ProjectEntryInspector | null {
  if (inspector === null || root.length === 0) {
    return inspector;
  }
  const base: ProjectEntryInspector = inspector;
  const scoped: ProjectEntryInspector = {
    readText: (path: string, maxBytes: number): string => base.readText(root + path, maxBytes),
    readHead: (path: string, maxBytes: number): Uint8Array => base.readHead(root + path, maxBytes),
  };
  return scoped;
}

function resolvePackageEntryWith(
  paths: string[],
  readManifestText: (manifestPath: string) => string,
  inspector: ProjectEntryInspector | null,
  allowLegacyFallback: boolean,
): ProjectEntryResolution {
  const choice: ProjectManifestChoice = chooseProjectManifest(paths);
  if (choice.ambiguous) {
    return failedEntry('ambiguousProject',
      `包内有 ${choice.candidates.length} 个同层级项目清单，请选择要导入的项目：${choice.candidates.join('、')}`,
      'unknown');
  }
  if (choice.path.length === 0) {
    if (!allowLegacyFallback) {
      return failedEntry('invalidManifest', '包内没有 project.json 项目清单', 'unknown');
    }
    return resolveLegacyEntry(paths, inspector);
  }
  const parsed: ProjectManifestParse = parseProjectManifest(readManifestText(choice.path));
  if (!parsed.ok || parsed.manifest === null) {
    return failedEntry('invalidManifest', parsed.errorMessage, 'unknown');
  }
  // 清单所在目录即项目根：只在该目录内解析入口，结果再加回目录前缀，保持包根相对路径。
  const slash: number = choice.path.lastIndexOf('/');
  const root: string = slash >= 0 ? choice.path.substring(0, slash + 1) : '';
  const scoped: string[] = [];
  for (let i: number = 0; i < paths.length; i++) {
    if (paths[i].startsWith(root)) {
      scoped.push(paths[i].substring(root.length));
    }
  }
  const resolved: ProjectEntryResolution =
    resolveProjectEntry(parsed.manifest, scoped, scopedInspector(inspector, root));
  if (resolved.entryPath.length === 0) {
    return resolved;
  }
  return makeResolution(resolved.kind, resolved.typeSource, resolved.status, root + resolved.entryPath, resolved.reason);
}

/**
 * 解析整个包的入口。readManifestText 只在选中清单时调用，返回清单原文；读取失败由调用方抛出。
 * inspector 用于读取入口实际内容（场景结构、视频文件头）；生产调用方必须提供，测试可省略。
 * 返回的 entryPath 相对于包根，调用方可直接拼接解包目录得到真实路径。
 */
export function resolvePackageEntry(
  paths: string[],
  readManifestText: (manifestPath: string) => string,
  inspector: ProjectEntryInspector | null = null,
): ProjectEntryResolution {
  return resolvePackageEntryWith(paths, readManifestText, inspector, true);
}

/**
 * 规划 .mpkg 导入（调用方已用 MpkgReader 完成索引校验）：
 * - 入口为视频/图片且可用：提取该条目为独立文件，type_source 记为 mpkg-extracted；
 * - 入口为场景：登记原包，由场景渲染器直接读取，状态 readyWithLimitations（部分内容不还原）；
 * - 入口为 Web：登记原包，状态 requiresConversion，首次打开时整包解出后转为 ready；
 * - 其它失败：只登记原包并保留诊断状态；登记原包时种类绝不为 video/image，避免播放器把整包当媒体。
 * containerProfile 为 MpkgReader 的 profile；unknownVersion 时把 ready 降为 readyWithLimitations。
 */
export function planMpkgImport(
  entryNames: string[],
  containerProfile: string,
  inspector: ProjectEntryInspector,
): MpkgImportPlan {
  let resolution: ProjectEntryResolution;
  try {
    resolution = resolvePackageEntryWith(entryNames, (manifestPath: string): string => {
      return inspector.readText(manifestPath, PROJECT_MANIFEST_MAX_BYTES);
    }, inspector, false);
  } catch (_error) {
    resolution = failedEntry('corrupt', 'mpkg 内的 project.json 无法读取', 'unknown');
  }
  const verified: boolean = containerProfile === 'verified';
  const versionNote: string = verified ? '' : '容器版本未经样本验证，仅做了边界校验';
  const meta: MpkgManifestMeta = readMpkgManifestMeta(entryNames, inspector);
  // 官方电脑端为手机导出的场景包：清单 type=scene，但 file 指向电脑端预先录好的视频（例如 Razer Bedroom 的
  // wallpaper.mp4），scene.json 另存一份。先验证视频文件头再决定提取，避免伪装视频或空文件被当成可播放入口；
  // 场景交互与作者属性在视频中不可用，原包保留给将来的运行时。
  if (meta.declaredType === 'scene' && meta.fileEntry.length > 0 && isVideoName(meta.fileEntry)) {
    const videoCheck: ProjectEntryResolution = checkVideoEntry(meta.fileEntry, 'declared', inspector);
    if (videoCheck.status === 'ready') {
      return {
        action: 'extract',
        kind: 'video',
        status: 'readyWithLimitations',
        typeSource: 'mpkg-scene-video',
        entryPath: meta.fileEntry,
        reason: '场景已由电脑端导出为视频，可直接播放；交互与作者属性在视频中不可用',
        title: meta.title,
        previewPath: meta.previewEntry,
        keepPackage: true,
      };
    }
    return {
      action: 'register',
      kind: 'unsupported',
      status: videoCheck.status,
      typeSource: 'mpkg-scene-video',
      entryPath: '',
      reason: videoCheck.reason,
      title: meta.title,
      previewPath: meta.previewEntry,
      keepPackage: true,
    };
  }
  const playable: boolean = isPlayableCompatStatus(resolution.status) && resolution.entryPath.length > 0;
  if (playable && (resolution.kind === 'video' || resolution.kind === 'image')) {
    return {
      action: 'extract',
      kind: resolution.kind,
      status: verified ? resolution.status : 'readyWithLimitations',
      typeSource: 'mpkg-extracted',
      entryPath: resolution.entryPath,
      reason: versionNote,
      title: meta.title,
      previewPath: meta.previewEntry,
      keepPackage: false,
    };
  }
  if (playable && resolution.kind === 'scene') {
    return {
      action: 'register',
      kind: 'scene',
      status: 'readyWithLimitations',
      typeSource: resolution.typeSource,
      entryPath: resolution.entryPath,
      reason: `${SCENE_PACKAGE_NOTE}${versionNote.length > 0 ? `；${versionNote}` : ''}`,
      title: meta.title,
      previewPath: meta.previewEntry,
      keepPackage: true,
    };
  }
  if (playable && resolution.kind === 'web') {
    return {
      action: 'register',
      kind: 'web',
      status: 'requiresConversion',
      typeSource: resolution.typeSource,
      entryPath: resolution.entryPath,
      reason: 'Web 壁纸在首次打开时解包，以保留相对资源',
      title: meta.title,
      previewPath: meta.previewEntry,
      keepPackage: true,
    };
  }
  const keptKind: ProjectEntryKind = resolution.kind === 'scene' || resolution.kind === 'web'
    ? resolution.kind : 'unsupported';
  return {
    action: 'register',
    kind: keptKind,
    status: playable ? 'unsupportedFeature' : resolution.status,
    typeSource: resolution.typeSource,
    entryPath: '',
    reason: resolution.reason,
    title: meta.title,
    previewPath: meta.previewEntry,
    keepPackage: true,
  };
}

/** mpkg 清单中用于本地库展示的字段：入口与预览图都已确认存在于包内。 */
export interface MpkgManifestMeta {
  declaredType: string;
  fileEntry: string;
  title: string;
  previewEntry: string;
}

function isVideoName(name: string): boolean {
  const lower: string = name.toLowerCase();
  return VIDEO_EXTENSIONS.some((ext: string): boolean => lower.endsWith(ext));
}

/** 按项目根与包内条目列表查找相对路径，兼容大小写与 Unicode 组合形式；歧义或找不到返回空串。 */
function findScopedEntryName(entryNames: string[], root: string, wanted: string): string {
  const normalized: string = normalizeProjectRelativePath(wanted);
  if (normalized.length === 0) {
    return '';
  }
  const scoped: string[] = [];
  for (let i: number = 0; i < entryNames.length; i++) {
    if (entryNames[i].startsWith(root)) {
      scoped.push(entryNames[i].substring(root.length));
    }
  }
  const matched: string | null = findPackagePath(normalized, scoped);
  if (matched === null || matched.length === 0) {
    return '';
  }
  return root + matched;
}

/** 读取选定 project.json 的标题、声明类型、入口与预览图；存在歧义或读取失败返回空字段（不影响入口判定）。 */
export function readMpkgManifestMeta(entryNames: string[], inspector: ProjectEntryInspector): MpkgManifestMeta {
  const empty: MpkgManifestMeta = { declaredType: '', fileEntry: '', title: '', previewEntry: '' };
  const choice: ProjectManifestChoice = chooseProjectManifest(entryNames);
  if (choice.ambiguous || choice.path.length === 0) {
    return empty;
  }
  try {
    const parsed: ProjectManifestParse = parseProjectManifest(inspector.readText(choice.path, PROJECT_MANIFEST_MAX_BYTES));
    const manifest: ProjectManifest | null = parsed.manifest;
    if (!parsed.ok || manifest === null) {
      return empty;
    }
    const slash: number = choice.path.lastIndexOf('/');
    const root: string = slash >= 0 ? choice.path.substring(0, slash + 1) : '';
    const previewEntry: string = manifest.preview.length > 0 ? findScopedEntryName(entryNames, root, manifest.preview) : '';
    const lowerPreview: string = previewEntry.toLowerCase();
    const previewIsImage: boolean = IMAGE_EXTENSIONS.some((ext: string): boolean => lowerPreview.endsWith(ext));
    return {
      declaredType: manifest.declaredType.trim().toLowerCase(),
      fileEntry: manifest.file.length > 0 ? findScopedEntryName(entryNames, root, manifest.file) : '',
      title: manifest.title.trim().substring(0, 120),
      previewEntry: previewIsImage ? previewEntry : '',
    };
  } catch (_error) {
    return empty;
  }
}

/** 受管包目录名：Workshop 解包目录与本地包导入目录。 */
function isManagedPackageDirectory(name: string): boolean {
  return /^workshop_\d+$/.test(name) || /^local_package_\d+_\d+$/.test(name);
}

/**
 * 规划一条 compat_status = uninspected 的旧记录如何迁移（不访问文件系统）：
 * - 文件为受管包目录内的 project.json → reidentify，projectRoot 为清单所在目录；
 * - 文件或登记名是 project.json 但不在受管包内（例如单独导入的清单副本）→ orphanManifest，
 *   不能拿整个壁纸目录当项目根去解析，否则会把其它作品的文件误挂到这条记录上；
 * - 其它记录按扩展名登记过 → ready。
 * wallpaperRoot 为 filesDir/wallpapers/（带结尾斜杠）。
 */
export function planLegacyRecordMigration(filePath: string, fileName: string, wallpaperRoot: string): LegacyRecordPlan {
  const pathBase: string = baseNameOf(filePath).toLowerCase();
  const nameLower: string = fileName.trim().toLowerCase();
  if (pathBase !== PROJECT_MANIFEST_NAME) {
    return { action: nameLower === PROJECT_MANIFEST_NAME ? 'orphanManifest' : 'ready', projectRoot: '' };
  }
  if (wallpaperRoot.length === 0 || !filePath.startsWith(wallpaperRoot)) {
    return { action: 'orphanManifest', projectRoot: '' };
  }
  const relative: string = filePath.substring(wallpaperRoot.length);
  if (normalizeProjectRelativePath(relative) !== relative) {
    return { action: 'orphanManifest', projectRoot: '' };
  }
  const parts: string[] = relative.split('/');
  if (parts.length < 2 || !isManagedPackageDirectory(parts[0])) {
    return { action: 'orphanManifest', projectRoot: '' };
  }
  return { action: 'reidentify', projectRoot: filePath.substring(0, filePath.length - pathBase.length - 1) };
}
