/**
 * SceneCompatibility.ets — Scene 基础预览（BasicPreview/LegacyScene）能力报告
 *
 * 当前 SceneRendererPage 只是 ArkUI 图片层 + 受限粒子近似的基础预览后端，
 * 不执行 shader/材质/脚本/视差/音频响应。本模块把“哪些图层真正显示了、哪些被降级或缺失”
 * 变成可测试的结构化结果，页面据此显示 readyWithLimitations / missingAssets，
 * 不再把成功加载的基础内容一律标成 UNSUPPORTED，也不冒充完整支持。
 *
 * 纯逻辑模块：不依赖平台 API，便于 Node 测试。
 * ArkTS strict mode: 禁止 any
 */

/** 页面传入的单个图层事实（资源是否存在由页面在应用沙箱内实际 stat 得出）。 */
export class SceneLayerFact {
  /** image / particle / sound / unknown */
  kind: string = 'unknown';
  /** 声明的资源相对路径 */
  assetPath: string = '';
  /** 资源在项目根内是否真实存在 */
  assetResolved: boolean = false;
  /** 声明的 shader pass 数量 */
  passCount: number = 0;
  /** 图层是否可见 */
  visible: boolean = true;
}

/** 基础预览状态：至少有一个图层被真实显示，但存在明确的降级清单。 */
export const SCENE_STATUS_READY_WITH_LIMITATIONS: string = 'readyWithLimitations';
/** 基础预览状态：没有任何可由基础预览显示的图层（缺资源或全部需要材质/引擎）。 */
export const SCENE_STATUS_MISSING_ASSETS: string = 'missingAssets';

export class SceneCompatibilityReport {
  status: string = SCENE_STATUS_MISSING_ASSETS;
  /** 资源存在且为位图、可由 ArkUI Image 直接显示的图片层 */
  renderableImages: number = 0;
  /** 图片层指向模型/材质 JSON（真实 WE 场景常见），基础预览无法执行 */
  materialImages: number = 0;
  /** 图片层资源缺失 */
  missingImages: number = 0;
  /** 声明了 shader pass 的图片层（pass 未执行） */
  shaderLayers: number = 0;
  /** 粒子层（仅受限近似） */
  particles: number = 0;
  /** 音频对象（仅可手动播放，不含频谱响应） */
  sounds: number = 0;
  /** 未知对象类型 */
  unknownObjects: number = 0;
  /** 场景声明了视差，但基础预览未接传感器，不做任何伪造摆动 */
  parallaxDeclared: boolean = false;
  /** 用户可读的降级清单（中文键，交给 AppI18n 翻译） */
  limitations: string[] = [];
}

const RASTER_EXTENSIONS: string[] = ['.png', '.jpg', '.jpeg', '.webp', '.bmp', '.gif'];

/** 资源是否为 ArkUI Image 可直接解码的位图格式（按扩展名，不读内容）。 */
export function isRasterImagePath(path: string): boolean {
  const lower: string = path.trim().toLowerCase();
  for (let i: number = 0; i < RASTER_EXTENSIONS.length; i++) {
    if (lower.endsWith(RASTER_EXTENSIONS[i])) {
      return true;
    }
  }
  return false;
}

/** 图层资源是否指向模型/材质描述（例如 models/foo.json、materials/bar.json）。 */
export function isMaterialDescriptorPath(path: string): boolean {
  const lower: string = path.trim().toLowerCase();
  return lower.endsWith('.json') || lower.endsWith('.mdl') || lower.endsWith('.tex');
}

/** 图片层在基础预览中能否真实显示。 */
export function isRenderableImageFact(fact: SceneLayerFact): boolean {
  return fact.visible && fact.kind === 'image' && fact.assetResolved && isRasterImagePath(fact.assetPath);
}

/**
 * 汇总基础预览能力。只要存在一个真实显示的位图层或粒子近似层，就是 readyWithLimitations；
 * 否则为 missingAssets，页面不得用空画布 + 默认标题包装成成功。
 */
export function buildSceneCompatibilityReport(facts: SceneLayerFact[],
  parallaxIntensity: number): SceneCompatibilityReport {
  const report: SceneCompatibilityReport = new SceneCompatibilityReport();
  for (let i: number = 0; i < facts.length; i++) {
    const fact: SceneLayerFact = facts[i];
    if (!fact.visible) {
      continue;
    }
    if (fact.kind === 'image') {
      if (fact.passCount > 0) {
        report.shaderLayers += 1;
      }
      if (isRenderableImageFact(fact)) {
        report.renderableImages += 1;
      } else if (isMaterialDescriptorPath(fact.assetPath)) {
        report.materialImages += 1;
      } else {
        report.missingImages += 1;
      }
    } else if (fact.kind === 'particle') {
      report.particles += 1;
    } else if (fact.kind === 'sound') {
      report.sounds += 1;
    } else {
      report.unknownObjects += 1;
    }
  }
  report.parallaxDeclared = Number.isFinite(parallaxIntensity) && parallaxIntensity > 0;

  if (report.materialImages > 0) {
    report.limitations.push(`${report.materialImages} 个图层需要材质/模型解析（基础预览未显示）`);
  }
  if (report.missingImages > 0) {
    report.limitations.push(`${report.missingImages} 个图层资源缺失`);
  }
  if (report.shaderLayers > 0) {
    report.limitations.push(`${report.shaderLayers} 个图层的 shader 效果未执行`);
  }
  if (report.particles > 0) {
    report.limitations.push('粒子为简化近似，不是原作粒子系统');
  }
  if (report.unknownObjects > 0) {
    report.limitations.push(`${report.unknownObjects} 个未知类型对象未显示`);
  }
  if (report.parallaxDeclared) {
    report.limitations.push('视差未接入传感器，保持静止');
  }
  if (report.sounds > 0) {
    report.limitations.push('音频仅可播放，不驱动画面');
  }
  report.status = report.renderableImages > 0 || report.particles > 0
    ? SCENE_STATUS_READY_WITH_LIMITATIONS
    : SCENE_STATUS_MISSING_ASSETS;
  return report;
}
