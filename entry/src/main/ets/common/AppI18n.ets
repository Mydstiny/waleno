/**
 * 应用内英文界面。
 *
 * 默认中文；英文只覆盖已经翻译的界面（底部 Tab、设置页主体）。
 * 没有收录的文字保持中文，所以新增界面时可以先写中文，再补到这里。
 * 语言保存在 AppStorage('appLanguage') 与偏好里，切换时所有读取它的界面会自动刷新。
 */

import { EN_ENTRIES } from './AppI18nEntries';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { EN_PATTERNS } from './AppI18nPatterns';

export const APP_LANGUAGE_ZH: string = 'zh';
export const APP_LANGUAGE_EN: string = 'en';

const EN_TEXT: Map<string, string> = new Map<string, string>(EN_ENTRIES);

/** 编译模板规则；个别规则在设备引擎上编译失败时跳过并记日志，不能因此让界面崩溃。 */
function buildPatternRules(): [RegExp, string][] {
  const rules: [RegExp, string][] = [];
  for (let i: number = 0; i < EN_PATTERNS.length; i++) {
    try {
      rules.push([new RegExp(EN_PATTERNS[i][0]), EN_PATTERNS[i][1]]);
    } catch (error) {
      hilog.error(0x0000, 'AppI18n', 'pattern %{public}d skipped: %{public}s', i, EN_PATTERNS[i][0]);
    }
  }
  return rules;
}

const EN_PATTERN_RULES: [RegExp, string][] = buildPatternRules();

/** 按语言返回文字：英文且已收录时返回译文，其余原样返回中文。 */
export function translateAppText(text: string, language: string): string {
  if (language !== APP_LANGUAGE_EN) {
    return text;
  }
  const translated: string | undefined = EN_TEXT.get(text);
  if (translated !== undefined) {
    return translated;
  }
  for (let i: number = 0; i < EN_PATTERN_RULES.length; i++) {
    const match: RegExpExecArray | null = EN_PATTERN_RULES[i][0].exec(text);
    if (match === null) {
      continue;
    }
    // 变量本身也可能是待翻译的词（如「已选中」「本地库」），递归查词条与规则；单次替换避免 {0} 内的 {1} 被二次误替换。
    const values: string[] = [];
    for (let g: number = 1; g < match.length; g++) {
      // 捕获值与原文相同时不再递归，避免无限递归。
      const captured: string = match[g] ?? '';
      values.push(captured === text ? captured : translateAppText(captured, language));
    }
    return EN_PATTERN_RULES[i][1].replace(/\{(\d+)\}/g, (token: string, rawIdx: string): string => {
      const idx: number = parseInt(rawIdx, 10);
      return idx >= 0 && idx < values.length ? values[idx] : token;
    });
  }
  return text;
}
