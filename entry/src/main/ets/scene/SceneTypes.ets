/**
 * SceneTypes.ets — Scene 壁纸场景图数据模型
 *
 * 参考 linux-wallpaperengine CScene/CImage/CParticle 结构,
 * 从 project.json 解析而来。所有实现为纯 ArkTS (无 GPL 污染)。
 *
 * ArkTS strict mode: 禁止 any
 */

// ==================== 坐标空间 ====================

export enum CoordinateSpace {
  SCENE = 'scene',   // 场景空间 (origin-based)
  COPY = 'copy',     // 复制空间 (passthrough)
  PASS = 'pass',     // Pass 空间 (per-pass)
}

// ==================== 混合模式 ====================

export enum BlendMode {
  TRANSLUCENT = 'translucent',  // Alpha 混合 (默认)
  ADDITIVE = 'additive',        // 叠加
  NORMAL = 'normal',            // 不透明
}

// ==================== Shader Pass ====================

/** 单个渲染 Pass 定义 */
export interface ShaderPass {
  /** Pass 索引 */
  index: number;
  /** 绑定的材质/纹理索引 */
  material: string;
  /** 目标 FBO 名称 */
  target: string;
  /** 是否使用 ping-pong */
  pingpong: boolean;
  /** 自定义 uniform 列表 */
  uniforms: ShaderUniform[];
}

// ==================== Shader Uniform ====================

export interface ShaderUniform {
  name: string;   // e.g. g_Time, g_ModelViewProjectionMatrix
  type: string;   // float, vec2, vec3, vec4, mat4, sampler2D
  value: number[]; // 原始值数组
}

// ==================== 变换 ====================

export interface SceneTransform {
  /** 原点 (normalized 0-1) */
  origin: Vec2;
  /** 缩放 (1.0 = natural) */
  scale: number;
  /** 旋转角度 (弧度) */
  angle: number;
  /** 透明度 (0-1) */
  alpha: number;
  /** 位置偏移 */
  position: Vec2;
  /** 尺寸 (可选, 未指定则用纹理原始尺寸) */
  size: Vec2;
}

// ==================== 基础类型 ====================

export interface Vec2 {
  x: number;
  y: number;
}

export interface Vec3 {
  x: number;
  y: number;
  z: number;
}

export interface Vec4 {
  x: number;
  y: number;
  z: number;
  w: number;
}

// ==================== 场景对象 ====================

/** 场景中可渲染的对象基类 */
export interface SceneObject {
  id: string;
  name: string;
  /** 解析后的对象类型；未知对象使用 unknown。 */
  objectType: string;
  /** 图片/粒子对象的相对纹理路径；其它对象为空字符串。 */
  image?: string;
  visible: boolean;
  /** 坐标空间 */
  origin: CoordinateSpace;
  /** 混合模式 */
  blend: BlendMode;
  /** 变换 */
  transform: SceneTransform;
  /** 子对象 */
  children: SceneObject[];
}

/** 图片对象 (CImage) */
export interface ImageObject extends SceneObject {
  objectType: 'image';
  /** 纹理路径 (相对项目目录) */
  image: string;
  /** Shader pass 链 */
  passes: ShaderPass[];
  /** 是否使用全屏四边形 */
  fullscreen: boolean;
  /** 颜色校正 */
  color: Vec4; // RGBA
  /** 亮度 */
  brightness: number;
  /** 对比度 */
  contrast: number;
  /** 饱和度 */
  saturation: number;
}

/** 粒子系统 */
export interface ParticleObject extends SceneObject {
  objectType: 'particle';
  /** 粒子纹理 */
  image: string;
  /** 最大粒子数 */
  count: number;
  /** 发射速率 (每秒) */
  rate: number;
  /** 粒子生命周期 (秒) */
  lifetime: number;
  /** 初始速度 */
  speed: Vec2;
  /** 重力 */
  gravity: Vec2;
  /** 初始大小 */
  startSize: number;
  /** 终止大小 */
  endSize: number;
  /** 起始颜色 */
  startColor: Vec4;
  /** 终止颜色 */
  endColor: Vec4;
}

/** 音频响应对象 */
export interface SoundObject extends SceneObject {
  objectType: 'sound';
  /** 音频文件路径 */
  path: string;
  /** 音量 (0-1) */
  volume: number;
  /** 是否循环 */
  loop: boolean;
}

// ==================== Scene 壁纸根对象 ====================

/** Scene 壁纸完整场景描述 */
export interface SceneWallpaper {
  /** project.json 版本 */
  version: string;
  /** 壁纸标题 */
  title: string;
  /** 作者 */
  author: string;
  /** 场景尺寸 (逻辑像素) */
  width: number;
  height: number;
  /** 鼠标视差强度 (0=禁用) */
  parallaxIntensity: number;
  /** 场景对象树 */
  objects: SceneObject[];
  /** 背景颜色 */
  backgroundColor: Vec3;
}
