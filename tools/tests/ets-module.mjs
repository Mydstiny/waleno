import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';

/**
 * 把不依赖平台 API 的 .ets 纯模块加载进 Node 进行行为测试。
 * 类型擦除后写入临时目录，相对导入递归转换为对应 .mjs。生产构建仍由 hvigor 编译 .ets。
 * 模块若导入 @kit.* 等平台包会直接加载失败，这是有意的边界。
 */
const outputDir = mkdtempSync(join(tmpdir(), 'wpe-ets-'));
const emitted = new Map();

function emit(absolutePath) {
  if (emitted.has(absolutePath)) {
    return emitted.get(absolutePath);
  }
  const target = join(outputDir, `${emitted.size}-${absolutePath.split('/').pop().replace(/\.ets$/, '')}.mjs`);
  emitted.set(absolutePath, target);
  const source = stripTypeScriptTypes(readFileSync(absolutePath, 'utf8'));
  // 具名导入里可能包含仅类型的接口（擦除后没有运行时导出），因此改为命名空间导入再解构：
  // 缺失的类型名解构为 undefined，只要运行时代码不引用它们就不影响结果。
  let counter = 0;
  const rewritten = source.replace(/import\s*\{([^}]*)\}\s*from\s*'(\.\.?\/[^']+)';/g, (_match, names, specifier) => {
    const dependency = resolve(dirname(absolutePath), specifier.endsWith('.ets') ? specifier : `${specifier}.ets`);
    const namespace = `__dep${counter++}`;
    return `import * as ${namespace} from '${pathToFileURL(emit(dependency)).href}';\n` +
      `const {${names}} = ${namespace};`;
  });
  writeFileSync(target, rewritten);
  return target;
}

/** 加载一个 .ets 纯模块（绝对路径），返回其导出对象。 */
export async function loadEtsModule(absolutePath) {
  return import(pathToFileURL(emit(absolutePath)).href);
}
