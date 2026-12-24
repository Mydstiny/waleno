import { readFileSync } from 'node:fs';

/**
 * 读取 ETS 源码供结构测试使用。界面文字包在 this.tr(…) 里，这里按括号配对去掉这层包裹，
 * 让结构测试继续按中文字面量检查界面结构。
 */
export function readEtsSource(url) {
  return normalizeTranslationWrappers(readFileSync(url, 'utf8'));
}

export function normalizeTranslationWrappers(src) {
  const token = 'this.tr(';
  let out = '';
  let i = 0;
  while (i < src.length) {
    const at = src.indexOf(token, i);
    if (at < 0) {
      out += src.slice(i);
      break;
    }
    out += src.slice(i, at);
    const argStart = at + token.length;
    const argEnd = matchingParen(src, argStart - 1);
    if (argEnd < 0) {
      out += src.slice(at);
      break;
    }
    out += normalizeTranslationWrappers(src.slice(argStart, argEnd));
    i = argEnd + 1;
  }
  return out;
}

/**
 * 取出单个方法体：从签名开始到同级的闭合花括号（两格缩进的 `  }`）为止。
 * 结构测试用它把断言限定在某个方法内，避免跨方法误匹配。
 */
export function methodBody(src, signature) {
  const start = src.indexOf(signature);
  if (start < 0) return '';
  const end = src.indexOf('\n  }\n', start);
  return end < 0 ? src.slice(start) : src.slice(start, end + 4);
}

function matchingParen(src, openIndex) {
  let depth = 0;
  for (let j = openIndex; j < src.length; j++) {
    const c = src[j];
    if (c === "'" || c === '"' || c === '`') {
      const q = c;
      j++;
      while (j < src.length && src[j] !== q) {
        if (src[j] === '\\') j++;
        j++;
      }
      continue;
    }
    if (c === '(') depth++;
    else if (c === ')') {
      depth--;
      if (depth === 0) return j;
    }
  }
  return -1;
}
