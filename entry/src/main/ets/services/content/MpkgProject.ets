/**
 * MpkgProject.ets — 按 MPKG 内 project.json 解析入口（纯函数，无平台依赖）
 *
 * 顺序（第06节 C.9）：索引已由 MpkgReader 校验完 → 读取包根 project.json（大小上限、严格 UTF-8、BOM）→
 * 取 type/file/title/preview → 按 file 在包内解析真正的入口，不强制入口名为 scene.json。
 *
 * 类型规则：
 *   - 声明 scene/video/web（大小写不敏感）：入口必须存在且扩展名与类型匹配；
 *   - 声明 application 或其它值：unsupportedFeature；
 *   - 未声明 type（资料样本 techno.mpkg 即如此，R21 不能硬判损坏）：按入口推断，typeSource=inferred。
 *     MPKG 约定 project.json 的 file 指向场景描述 JSON（《壁纸动态核心.md》§2.4），因此 .json 推断为 scene；
 *     视频/Web/图片按扩展名推断。
 *   - scene 入口额外做有界的形状检查：必须是 JSON 对象且含 objects 数组，否则 invalidManifest（清单成功≠场景有效）。
 *
 * 只给出“入口是否存在、是什么”，不代表场景渲染能力已支持；容器 unknownVersion 原样透出。
 *
 * ArkTS strict mode: 禁止 any
 */
import { ContainerError, containerErrorCode } from './ContainerIo';
import { MpkgEntry, MpkgReader } from './MpkgReader';
import {
  PROJECT_MANIFEST_MAX_BYTES,
  PROJECT_MANIFEST_NAME,
  inspectMediaKind,
  normalizeProjectRelativePath,
} from '../WallpaperProjectResolver';

/** 解析结果；字段均有确定的默认值，status 为 ready 时 entryPath 一定存在于包内。 */
export class MpkgProjectInfo {
  /** ready、missingManifest、invalidManifest、missingAssets、unsupportedFormat、unsupportedFeature；
   * 平台入口 readMpkgProjectFile 在容器打不开或无效时为 invalidContainer。 */
  status: string = '';
  /** 诊断原因码（ready 时为空串），如 manifestTooLarge、manifestNotJson、unsafeEntryPath、sceneMissingObjects。 */
  reason: string = '';
  /** 容器 profile：verified 或 unknownVersion。 */
  containerProfile: string = '';
  /** 包内清单条目名；没有清单时为空串。 */
  manifestPath: string = '';
  /** 清单声明的 type 原文（已 trim）；未声明为空串。 */
  declaredType: string = '';
  /** scene、video、web、image、unsupported；无法判断时为空串。 */
  kind: string = '';
  /** declared（清单声明）或 inferred（按入口推断）。 */
  typeSource: string = '';
  /** 清单 file 字段原文（已 trim）。 */
  file: string = '';
  /** 包内实际条目名（精确名或大小写折叠匹配到的名称）；不存在时为空串。 */
  entryPath: string = '';
  entryExists: boolean = false;
  entrySize: number = 0;
  title: string = '';
  /** 清单 preview 字段原文（已 trim）。 */
  preview: string = '';
  previewPath: string = '';
  previewExists: boolean = false;
  /** scene 入口形状检查：ok、notJson、notObject、missingObjects、tooLarge、skipped；非 scene 为空串。 */
  sceneCheck: string = '';
}

/** 解析选项。 */
export class MpkgProjectOptions {
  manifestMaxBytes: number = PROJECT_MANIFEST_MAX_BYTES;
  /** scene JSON 形状检查读取上限；超过时 sceneCheck=tooLarge，不读入内存。 */
  sceneMaxBytes: number = 8 * 1024 * 1024;
  checkScene: boolean = true;
}

function stringField(record: Record<string, Object>, key: string): string {
  const value: Object | undefined = record[key];
  return typeof value === 'string' ? (value as string).trim() : '';
}

/** 解析 JSON 文本为对象记录；不是 JSON 或顶层不是对象时返回 null。 */
function parseJsonObject(text: string): Record<string, Object> | null {
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (_error) {
    return null;
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return null;
  }
  return parsed as Record<string, Object>;
}

function finish(info: MpkgProjectInfo, status: string, reason: string): MpkgProjectInfo {
  info.status = status;
  info.reason = reason;
  return info;
}

function lowerExtension(name: string): string {
  const lower: string = name.toLowerCase();
  const slash: number = lower.lastIndexOf('/');
  const dot: number = lower.lastIndexOf('.');
  return dot > slash ? lower.substring(dot) : '';
}

/** 有界检查 scene 入口：JSON 对象且含 objects 数组。 */
function checkSceneEntry(reader: MpkgReader, entry: MpkgEntry, maxBytes: number): string {
  if (entry.dataSize > maxBytes) {
    return 'tooLarge';
  }
  let text: string = '';
  try {
    text = reader.readEntryText(entry.name, maxBytes);
  } catch (_error) {
    return 'notJson';
  }
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (_error) {
    return 'notJson';
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return 'notObject';
  }
  const record: Record<string, Object> = parsed as Record<string, Object>;
  const objects: Object | undefined = record['objects'];
  if (objects === undefined || !Array.isArray(objects)) {
    return 'missingObjects';
  }
  return 'ok';
}

/**
 * 读取并解析 MPKG 根目录的 project.json，返回入口信息。不抛异常：读取或解析失败体现在 status/reason。
 */
export function readMpkgProject(reader: MpkgReader, options: MpkgProjectOptions | null = null): MpkgProjectInfo {
  const opts: MpkgProjectOptions = options !== null ? options : new MpkgProjectOptions();
  const info: MpkgProjectInfo = new MpkgProjectInfo();
  info.containerProfile = reader.index.profile;

  const manifest: MpkgEntry | null = reader.resolveEntry(PROJECT_MANIFEST_NAME);
  if (manifest === null) {
    return finish(info, 'missingManifest', 'noProjectJson');
  }
  info.manifestPath = manifest.name;
  if (manifest.dataSize > opts.manifestMaxBytes) {
    return finish(info, 'invalidManifest', 'manifestTooLarge');
  }
  let text: string = '';
  try {
    text = reader.readEntryText(manifest.name, opts.manifestMaxBytes);
  } catch (error) {
    return finish(info, 'invalidManifest', containerErrorCode(error as Error, 'manifestUnreadable'));
  }
  const record: Record<string, Object> | null = parseJsonObject(text);
  if (record === null) {
    return finish(info, 'invalidManifest', 'manifestNotJson');
  }
  info.declaredType = stringField(record, 'type');
  info.file = stringField(record, 'file');
  info.title = stringField(record, 'title');
  info.preview = stringField(record, 'preview');

  // 预览图与入口独立解析；预览缺失不影响入口判定。
  const previewNormalized: string = info.preview.length > 0 ? normalizeProjectRelativePath(info.preview) : '';
  if (previewNormalized.length > 0) {
    const previewEntry: MpkgEntry | null = reader.resolveEntry(previewNormalized);
    if (previewEntry !== null) {
      info.previewPath = previewEntry.name;
      info.previewExists = true;
    }
  }

  const declared: string = info.declaredType.toLowerCase();
  if (declared === 'application') {
    info.kind = 'unsupported';
    info.typeSource = 'declared';
    return finish(info, 'unsupportedFeature', 'applicationType');
  }
  if (declared.length > 0 && declared !== 'scene' && declared !== 'video' && declared !== 'web') {
    info.kind = 'unsupported';
    info.typeSource = 'declared';
    return finish(info, 'unsupportedFeature', 'unknownType');
  }

  if (info.file.length === 0) {
    return finish(info, 'invalidManifest', 'missingEntryFile');
  }
  const normalized: string = normalizeProjectRelativePath(info.file);
  if (normalized.length === 0) {
    return finish(info, 'invalidManifest', 'unsafeEntryPath');
  }
  const normalizedBase: string = normalized.substring(normalized.lastIndexOf('/') + 1).toLowerCase();
  if (normalizedBase === PROJECT_MANIFEST_NAME) {
    if (declared.length > 0) {
      info.kind = declared;
      info.typeSource = 'declared';
    }
    return finish(info, 'invalidManifest', 'selfManifestEntry');
  }
  const entry: MpkgEntry | null = reader.resolveEntry(normalized);
  if (declared.length > 0) {
    info.kind = declared;
    info.typeSource = 'declared';
  }
  if (entry === null) {
    return finish(info, 'missingAssets', 'entryNotFound');
  }
  info.entryPath = entry.name;
  info.entryExists = true;
  info.entrySize = entry.dataSize;

  const extension: string = lowerExtension(entry.name);
  const inspected: string | null = inspectMediaKind(entry.name.substring(entry.name.lastIndexOf('/') + 1));
  if (declared.length === 0) {
    info.typeSource = 'inferred';
    if (extension === '.json') {
      info.kind = 'scene';
    } else if (inspected !== null && inspected !== 'unsupported') {
      info.kind = inspected;
    } else {
      info.kind = 'unsupported';
      return finish(info, 'unsupportedFormat', 'unrecognizedEntry');
    }
  }

  if (info.kind === 'video' && inspected !== 'video') {
    return finish(info, 'unsupportedFormat', 'entryNotVideo');
  }
  if (info.kind === 'web' && inspected !== 'web') {
    return finish(info, 'unsupportedFormat', 'entryNotHtml');
  }
  if (info.kind === 'scene') {
    if (extension === '.pkg') {
      return finish(info, 'unsupportedFeature', 'scenePkgInsideMpkg');
    }
    if (extension !== '.json') {
      return finish(info, 'unsupportedFormat', 'sceneEntryNotJson');
    }
    if (!opts.checkScene) {
      info.sceneCheck = 'skipped';
    } else {
      info.sceneCheck = checkSceneEntry(reader, entry, opts.sceneMaxBytes);
      if (info.sceneCheck === 'notJson' || info.sceneCheck === 'notObject') {
        return finish(info, 'invalidManifest', 'sceneNotJson');
      }
      if (info.sceneCheck === 'missingObjects') {
        return finish(info, 'invalidManifest', 'sceneMissingObjects');
      }
    }
  }
  return finish(info, 'ready', '');
}

/** 便于调用方在 catch 中区分：MpkgReader 构造失败（容器无效）时的错误码。 */
export function mpkgOpenErrorCode(error: Error): string {
  if (error instanceof ContainerError) {
    return error.code;
  }
  return 'openFailed';
}
