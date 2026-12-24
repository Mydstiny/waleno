import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

/** 纯数据模块没有 import：去掉 export 后在新上下文中执行，与 proxy-dns-policy 测试的做法一致。 */
function loadModule(relativePath, names) {
  const source = readEtsSource(new URL(relativePath, import.meta.url), 'utf8');
  const code = source.replace(/\bexport\s+/g, '') + `\n({ ${names.join(', ')} });`;
  return runInNewContext(stripTypeScriptTypes(code), {});
}

/** 沙箱里创建的数组与对象原型不同，比较前转换成本地普通值。 */
function plain(value) {
  return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
}

const guide = loadModule('../../entry/src/main/ets/services/GuideContentRegistry.ets', [
  'GUIDE_CATEGORY_ALL',
  'guideCategoryOptions',
  'guideCategoryLabel',
  'guideLessonsFor',
  'guideLessonsMatching',
  'guideLessonCount',
]);
const notes = loadModule('../../entry/src/main/ets/services/ReleaseNotesRegistry.ets', [
  'APP_RELEASE_VERSION',
  'RELEASE_NOTE_TAGS',
  'releaseNotes',
  'releaseNoteFor',
]);

const CATEGORIES = ['start', 'proxy', 'workshop', 'steam', 'storage'];

/** 收集 ETS 源码中所有文字，用来核对引导里的界面名称确实存在。 */
function collectEtsText(dir) {
  let text = '';
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) {
      text += collectEtsText(full);
    } else if (name.endsWith('.ets')) {
      text += readEtsSource(full, 'utf8');
    }
  }
  return text;
}

const ETS_ROOT = fileURLToPath(new URL('../../entry/src/main/ets/', import.meta.url));

test('every guide category has complete, ordered lessons with an entry path', () => {
  const all = plain(guide.guideLessonsFor(guide.GUIDE_CATEGORY_ALL));
  assert.equal(all.length, guide.guideLessonCount());
  assert.equal(new Set(all.map((lesson) => lesson.id)).size, all.length, '引导 id 必须唯一');
  for (const category of CATEGORIES) {
    const lessons = plain(guide.guideLessonsFor(category));
    assert.ok(lessons.length >= 2, `${category} 至少两篇引导`);
  }
  for (const lesson of all) {
    assert.ok(lesson.title.length > 0 && lesson.summary.length > 0, `${lesson.id} 需要标题和摘要`);
    assert.ok(lesson.steps.length >= 2 && lesson.steps.length <= 5, `${lesson.id} 步骤数应在 2 到 5 之间`);
    assert.ok(lesson.path.length > 0, `${lesson.id} 需要入口路径`);
    assert.ok(lesson.keywords.length >= 2, `${lesson.id} 需要搜索关键词`);
    assert.ok(CATEGORIES.includes(lesson.category), `${lesson.id} 分类必须是已知分类`);
  }
});

test('guide categories list 全部 first and every lesson category has a label', () => {
  const options = plain(guide.guideCategoryOptions());
  assert.equal(options[0].id, 'all');
  assert.equal(options[0].label, '全部');
  for (const category of CATEGORIES) {
    assert.ok(options.some((option) => option.id === category), `缺少分类 ${category}`);
    assert.ok(guide.guideCategoryLabel(category).length > 0, `${category} 需要中文名`);
  }
});

test('guide search is case-insensitive, spans categories and returns everything for blank input', () => {
  const subscription = plain(guide.guideLessonsMatching('订阅')).map((lesson) => lesson.id);
  assert.ok(subscription.includes('proxy-subscription'));
  assert.ok(subscription.includes('steam-library'), '关键词与步骤文字都应参与匹配');
  assert.equal(plain(guide.guideLessonsMatching('   ')).length, guide.guideLessonCount());
  assert.equal(plain(guide.guideLessonsMatching('zzz-no-such-step')).length, 0);
  const upper = plain(guide.guideLessonsMatching('WORKSHOP')).map((lesson) => lesson.id);
  assert.ok(upper.includes('workshop-direct') && upper.includes('workshop-source'));
});

test('quoted interface names in guide text exist in the ETS sources', () => {
  const sources = collectEtsText(ETS_ROOT);
  const labels = new Set();
  for (const lesson of plain(guide.guideLessonsFor(guide.GUIDE_CATEGORY_ALL))) {
    const texts = [lesson.path, lesson.note, ...lesson.steps];
    for (const text of texts) {
      for (const match of text.matchAll(/「([^」]+)」/g)) {
        labels.add(match[1]);
      }
    }
  }
  assert.ok(labels.size > 10, '引导里应当引用足够多的界面名称');
  for (const label of labels) {
    // 「导入本地壁纸或 Workshop zip」之类的组合名称拆开后逐段核对。
    for (const part of label.split(/或|→/).map((item) => item.trim()).filter((item) => item.length > 0)) {
      assert.ok(sources.includes(part), `引导引用的界面文字「${part}」在源码中找不到`);
    }
  }
});

test('release notes version matches AppScope and the latest entry comes first', () => {
  const app = readEtsSource(new URL('../../AppScope/app.json5', import.meta.url), 'utf8');
  const versionName = app.match(/"versionName":\s*"([^"]+)"/)?.[1];
  assert.equal(notes.APP_RELEASE_VERSION, versionName);
  const all = plain(notes.releaseNotes());
  assert.equal(all[0].version, notes.APP_RELEASE_VERSION);
  assert.ok(plain(notes.releaseNoteFor(notes.APP_RELEASE_VERSION)) !== undefined);
  assert.equal(plain(notes.releaseNoteFor('9.9.9')), undefined);
});

test('release note items use known tags, unique ids and titles, and carry a headline', () => {
  const tags = plain(notes.RELEASE_NOTE_TAGS);
  assert.deepEqual(tags, ['新功能', '改进', '修复', '即将推出']);
  for (const note of plain(notes.releaseNotes())) {
    assert.ok(note.headline.length > 0, `${note.version} 需要一句话概括`);
    assert.ok(note.items.length >= 1, `${note.version} 至少一条更新`);
    const ids = new Set();
    const titles = new Set();
    for (const item of note.items) {
      assert.ok(tags.includes(item.tag), `未知标签 ${item.tag}`);
      assert.ok(item.symbol.length > 0, `${item.id} 需要图标`);
      assert.ok(item.title.length > 0 && item.desc.length > 0, `${item.id} 需要标题和说明`);
      assert.ok(item.title.trim() === item.title && item.desc.trim() === item.desc, '首尾不能有空白');
      assert.equal(ids.has(item.id), false, `重复 id：${item.id}`);
      assert.equal(titles.has(item.title), false, `重复标题：${item.title}`);
      ids.add(item.id);
      titles.add(item.title);
    }
  }
});

test('quick intro and proxy tutorial pages have three points each and reference real interface text', () => {
  const intro = loadModule('../../entry/src/main/ets/services/AppIntroRegistry.ets', [
    'appIntroUsagePages',
    'appIntroProxyPages',
  ]);
  const sources = collectEtsText(ETS_ROOT);
  for (const pages of [plain(intro.appIntroUsagePages()), plain(intro.appIntroProxyPages())]) {
    assert.ok(pages.length >= 4, '每组引导至少四页');
    assert.equal(new Set(pages.map((page) => page.id)).size, pages.length, '页面 id 必须唯一');
    for (const page of pages) {
      assert.ok(page.title.length > 0 && page.desc.length > 0, `${page.id} 需要标题和说明`);
      assert.equal(page.points.length, 3, `${page.id} 需要三条要点`);
      assert.match(page.hue, /^#[0-9A-Fa-f]{6}$/, `${page.id} 主色必须是 #RRGGBB`);
      assert.ok(page.symbol.length > 0, `${page.id} 需要图标`);
      for (const point of page.points) {
        for (const match of point.matchAll(/「([^」]+)」/g)) {
          for (const part of match[1].split(/或|→/).map((item) => item.trim()).filter((item) => item.length > 0)) {
            assert.ok(sources.includes(part), `引导要点引用的界面文字「${part}」在源码中找不到`);
          }
        }
      }
    }
  }
});
