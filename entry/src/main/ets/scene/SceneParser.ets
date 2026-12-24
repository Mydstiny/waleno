/**
 * SceneParser.ets — project.json 解析器
 *
 * 将 repkg 输出的 project.json 转为 SceneWallpaper 对象图。
 * 纯 ArkTS 实现, 不依赖任何外部库。
 *
 * ArkTS strict mode: 禁止 any
 */
import {
  SceneWallpaper,
  SceneObject,
  ImageObject,
  ParticleObject,
  SoundObject,
  ShaderPass,
  ShaderUniform,
  SceneTransform,
  Vec2,
  Vec3,
  Vec4,
  CoordinateSpace,
  BlendMode,
} from './SceneTypes';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0009;
const TAG = 'SceneParser';
const MAX_SCENE_DEPTH: number = 32;
const MAX_SCENE_NODES: number = 1000;

class ParseBudget {
  nodes: number = 0;
}

/** 生成新的默认变换副本，避免跨对象共享同一可变引用。 */
function defaultTransform(): SceneTransform {
  return {
    origin: { x: 0.5, y: 0.5 },
    scale: 1.0,
    angle: 0.0,
    alpha: 1.0,
    position: { x: 0, y: 0 },
    size: { x: 1, y: 1 },
  };
}

/** 生成新的默认颜色副本 (白色, 不透明)。 */
function defaultColor(): Vec4 {
  return { x: 1.0, y: 1.0, z: 1.0, w: 1.0 };
}

function isRecord(value: Object | null | undefined): boolean {
  return value !== null && value !== undefined && typeof value === 'object' && !Array.isArray(value);
}

function stringField(value: Object | null | undefined, fallback: string): string {
  return typeof value === 'string' ? value : fallback;
}

function booleanField(value: Object | null | undefined, fallback: boolean): boolean {
  return typeof value === 'boolean' ? value : fallback;
}

/**
 * 从 project.json 字符串解析场景。
 *
 * @param jsonStr - project.json 文件内容
 * @returns SceneWallpaper 或 null (解析失败)
 */
export function parseScene(jsonStr: string): SceneWallpaper | null {
  try {
    const parsed: Object | null = JSON.parse(jsonStr) as Object | null;
    if (!isRecord(parsed)) {
      return null;
    }
    const raw: Record<string, Object> = parsed as Record<string, Object>;

    const version: string = stringField(raw['version'], '1.0');
    const title: string = stringField(raw['title'], 'Unnamed Scene');
    const author: string = stringField(raw['author'], 'Unknown');
    const width: number = finiteNumber(raw['width'], 1920);
    const height: number = finiteNumber(raw['height'], 1080);

    // 视差
    let parallaxIntensity: number = 0;
    const parallaxRaw: Object | null | undefined = raw['parallax'] as Object | null | undefined;
    if (isRecord(parallaxRaw)) {
      const parallax: Record<string, Object> = parallaxRaw as Record<string, Object>;
      parallaxIntensity = finiteNumber(parallax['intensity'], 0);
    }

    // 背景色
    const bgRaw: Object | null | undefined = raw['background_color'] as Object | null | undefined;
    const backgroundColor: Vec3 = parseVec3(bgRaw) ?? { x: 0, y: 0, z: 0 };

    // 对象列表（限制递归深度与总节点数，防止恶意嵌套耗尽栈或内存）
    const rawObjectsField: Object | null | undefined = raw['objects'] as Object | null | undefined;
    const rawObjects: Object[] = Array.isArray(rawObjectsField) ? rawObjectsField as Object[] : [];
    const objects: SceneObject[] = [];
    const budget: ParseBudget = new ParseBudget();
    for (let i: number = 0; i < rawObjects.length && budget.nodes < MAX_SCENE_NODES; i++) {
      const obj: SceneObject | null = parseObject(rawObjects[i], 0, budget);
      if (obj !== null) {
        objects.push(obj);
      }
    }

    hilog.info(DOMAIN, TAG, 'Scene project parsed');

    return {
      version: version,
      title: title,
      author: author,
      width: width,
      height: height,
      parallaxIntensity: parallaxIntensity,
      objects: objects,
      backgroundColor: backgroundColor,
    };
  } catch (_error) {
    hilog.warn(DOMAIN, TAG, 'Scene project parse failed');
    return null;
  }
}

/** 解析单个场景对象 */
function parseObject(rawValue: Object | null | undefined, depth: number, budget: ParseBudget): SceneObject | null {
  if (depth > MAX_SCENE_DEPTH || budget.nodes >= MAX_SCENE_NODES || !isRecord(rawValue)) {
    return null;
  }
  budget.nodes += 1;
  const raw: Record<string, Object> = rawValue as Record<string, Object>;
  const type: string = stringField(raw['type'], 'image');
  const id: string = stringField(raw['id'], '');
  const name: string = stringField(raw['name'], id);
  const visible: boolean = booleanField(raw['visible'], true);
  const origin: CoordinateSpace = parseCoordSpace(stringField(raw['origin'], 'scene'));
  const blend: BlendMode = parseBlendMode(stringField(raw['blend'], 'translucent'));
  const transform: SceneTransform = parseTransform(raw['transform'] as Object | null | undefined);

  // 子对象
  const rawChildrenField: Object | null | undefined = raw['children'] as Object | null | undefined;
  const rawChildren: Object[] = Array.isArray(rawChildrenField) ? rawChildrenField as Object[] : [];
  const children: SceneObject[] = [];
  for (let i: number = 0; i < rawChildren.length && budget.nodes < MAX_SCENE_NODES; i++) {
    const child: SceneObject | null = parseObject(rawChildren[i], depth + 1, budget);
    if (child !== null) {
      children.push(child);
    }
  }

  if (type === 'image') {
    return parseImage(raw, id, name, visible, origin, blend, transform, children);
  }
  if (type === 'particle') {
    return parseParticle(raw, id, name, visible, origin, blend, transform, children);
  }
  if (type === 'sound') {
    return parseSound(raw, id, name, visible, origin, blend, transform, children);
  }

  // 未知类型 — 返回基类
  return {
    id: id,
    name: name,
    objectType: 'unknown',
    image: '',
    visible: visible,
    origin: origin,
    blend: blend,
    transform: transform,
    children: children,
  };
}

/** 解析图片对象 */
function parseImage(
  raw: Record<string, Object>,
  id: string, name: string, visible: boolean,
  origin: CoordinateSpace, blend: BlendMode, transform: SceneTransform,
  children: SceneObject[],
): ImageObject {
  const passes: ShaderPass[] = [];
  const rawPassesField: Object | null | undefined = raw['passes'] as Object | null | undefined;
  const rawPasses: Object[] = Array.isArray(rawPassesField) ? rawPassesField as Object[] : [];
  for (let i: number = 0; i < rawPasses.length; i++) {
    const pass: ShaderPass | null = parsePass(rawPasses[i], i);
    if (pass !== null) {
      passes.push(pass);
    }
  }

  return {
    objectType: 'image',
    id: id,
    name: name,
    visible: visible,
    origin: origin,
    blend: blend,
    transform: transform,
    children: children,
    image: stringField(raw['image'], ''),
    passes: passes,
    fullscreen: booleanField(raw['fullscreen'], false),
    color: parseVec4(raw['color'] as Object | null | undefined) ?? defaultColor(),
    brightness: finiteNumber(raw['brightness'], 1.0),
    contrast: finiteNumber(raw['contrast'], 1.0),
    saturation: finiteNumber(raw['saturation'], 1.0),
  };
}

/** 解析粒子对象 */
function parseParticle(
  raw: Record<string, Object>,
  id: string, name: string, visible: boolean,
  origin: CoordinateSpace, blend: BlendMode, transform: SceneTransform,
  children: SceneObject[],
): ParticleObject {
  return {
    objectType: 'particle',
    id: id,
    name: name,
    visible: visible,
    origin: origin,
    blend: blend,
    transform: transform,
    children: children,
    image: stringField(raw['image'], ''),
    count: finiteNumber(raw['count'], 100),
    rate: finiteNumber(raw['rate'], 10),
    lifetime: finiteNumber(raw['lifetime'], 2.0),
    speed: parseVec2(raw['speed'] as Object | null | undefined) ?? { x: 0, y: 0 },
    gravity: parseVec2(raw['gravity'] as Object | null | undefined) ?? { x: 0, y: 9.8 },
    startSize: finiteNumber(raw['start_size'], 16),
    endSize: finiteNumber(raw['end_size'], 0),
    startColor: parseVec4(raw['start_color'] as Object | null | undefined) ?? defaultColor(),
    endColor: parseVec4(raw['end_color'] as Object | null | undefined) ?? defaultColor(),
  };
}

/** 解析音频对象 */
function parseSound(
  raw: Record<string, Object>,
  id: string, name: string, visible: boolean,
  origin: CoordinateSpace, blend: BlendMode, transform: SceneTransform,
  children: SceneObject[],
): SoundObject {
  return {
    objectType: 'sound',
    id: id,
    name: name,
    visible: visible,
    origin: origin,
    blend: blend,
    transform: transform,
    children: children,
    path: stringField(raw['path'], ''),
    volume: Math.max(0, Math.min(1, finiteNumber(raw['volume'], 1.0))),
    loop: booleanField(raw['loop'], false),
  };
}

/** 解析 Shader Pass */
function parsePass(rawValue: Object | null | undefined, index: number): ShaderPass | null {
  if (!isRecord(rawValue)) {
    return null;
  }
  const raw: Record<string, Object> = rawValue as Record<string, Object>;
  const uniforms: ShaderUniform[] = [];
  const rawUniformsField: Object | null | undefined = raw['uniforms'] as Object | null | undefined;
  if (isRecord(rawUniformsField)) {
    const rawUniforms: Record<string, Object> = rawUniformsField as Record<string, Object>;
    const keys: string[] = Object.keys(rawUniforms);
    for (let i: number = 0; i < keys.length; i++) {
      const uniformRaw: Object | null | undefined = rawUniforms[keys[i]] as Object | null | undefined;
      const values: number[] = [];
      if (Array.isArray(uniformRaw)) {
        const items: Object[] = uniformRaw as Object[];
        for (let j: number = 0; j < items.length; j++) {
          values.push(finiteNumber(items[j], 0));
        }
      } else if (typeof uniformRaw === 'number' && Number.isFinite(uniformRaw)) {
        values.push(uniformRaw);
      }
      uniforms.push({
        name: keys[i],
        type: '',
        value: values,
      });
    }
  }

  return {
    index: index,
    material: stringField(raw['material'], ''),
    target: stringField(raw['target'], ''),
    pingpong: booleanField(raw['pingpong'], false),
    uniforms: uniforms,
  };
}

// ==================== 解析工具函数 ====================

function parseCoordSpace(raw: string): CoordinateSpace {
  if (raw === 'copy') {
    return CoordinateSpace.COPY;
  }
  if (raw === 'pass') {
    return CoordinateSpace.PASS;
  }
  return CoordinateSpace.SCENE;
}

function parseBlendMode(raw: string): BlendMode {
  if (raw === 'additive') {
    return BlendMode.ADDITIVE;
  }
  if (raw === 'normal') {
    return BlendMode.NORMAL;
  }
  return BlendMode.TRANSLUCENT;
}

function parseTransform(rawValue: Object | null | undefined): SceneTransform {
  if (!isRecord(rawValue)) {
    return defaultTransform();
  }
  const raw: Record<string, Object> = rawValue as Record<string, Object>;
  return {
    origin: parseVec2(raw['origin'] as Object | null | undefined) ?? { x: 0.5, y: 0.5 },
    scale: finiteNumber(raw['scale'], 1.0),
    angle: finiteNumber(raw['angle'], 0.0),
    alpha: finiteNumber(raw['alpha'], 1.0),
    position: parseVec2(raw['position'] as Object | null | undefined) ?? { x: 0, y: 0 },
    size: parseVec2(raw['size'] as Object | null | undefined) ?? { x: 1, y: 1 },
  };
}

function parseVec2(raw: Object | null | undefined): Vec2 | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  if (Array.isArray(raw)) {
    const values: Object[] = raw as Object[];
    return {
      x: finiteNumber(values.length > 0 ? values[0] : undefined, 0),
      y: finiteNumber(values.length > 1 ? values[1] : undefined, 0),
    };
  }
  if (typeof raw !== 'object') {
    return null;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  return {
    x: finiteNumber(record['x'], 0),
    y: finiteNumber(record['y'], 0),
  };
}

function parseVec3(raw: Object | null | undefined): Vec3 | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  if (Array.isArray(raw)) {
    const values: Object[] = raw as Object[];
    return {
      x: finiteNumber(values.length > 0 ? values[0] : undefined, 0),
      y: finiteNumber(values.length > 1 ? values[1] : undefined, 0),
      z: finiteNumber(values.length > 2 ? values[2] : undefined, 0),
    };
  }
  if (typeof raw !== 'object') {
    return null;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  return {
    x: finiteNumber(record['x'] ?? record['r'], 0),
    y: finiteNumber(record['y'] ?? record['g'], 0),
    z: finiteNumber(record['z'] ?? record['b'], 0),
  };
}

function parseVec4(raw: Object | null | undefined): Vec4 | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  if (Array.isArray(raw)) {
    const values: Object[] = raw as Object[];
    return {
      x: finiteNumber(values.length > 0 ? values[0] : undefined, 0),
      y: finiteNumber(values.length > 1 ? values[1] : undefined, 0),
      z: finiteNumber(values.length > 2 ? values[2] : undefined, 0),
      w: finiteNumber(values.length > 3 ? values[3] : undefined, 1.0),
    };
  }
  if (typeof raw !== 'object') {
    return null;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  return {
    x: finiteNumber(record['x'] ?? record['r'], 0),
    y: finiteNumber(record['y'] ?? record['g'], 0),
    z: finiteNumber(record['z'] ?? record['b'], 0),
    w: finiteNumber(record['w'] ?? record['a'], 1.0),
  };
}

function finiteNumber(value: Object | undefined, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}
