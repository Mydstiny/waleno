import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import test from 'node:test';

const index = readEtsSource(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url),
  'utf8',
);
const purchased = readEtsSource(new URL('../../entry/src/main/ets/pages/PurchasedPage.ets', import.meta.url),
  'utf8',
);
const profilePage = readEtsSource(new URL('../../entry/src/main/ets/pages/ProfilePage.ets', import.meta.url),
  'utf8',
);
const topBar = readEtsSource(new URL('../../entry/src/main/ets/components/WpTopBar.ets', import.meta.url),
  'utf8',
);
const homePage = readEtsSource(new URL('../../entry/src/main/ets/pages/HomePage.ets', import.meta.url),
  'utf8',
);
const tabsStart = index.indexOf('HdsTabs({ controller: this.tabsCtrl })');
const tabsEnd = index.indexOf('.onChange((i: number)', tabsStart);
assert.ok(tabsStart >= 0 && tabsEnd > tabsStart);
const tabs = index.slice(tabsStart, tabsEnd);

test('main shell exposes discover, downloads and settings tabs', () => {
  assert.equal((tabs.match(/TabContent\(\)/g) ?? []).length, 3);
  assert.match(tabs, /SearchPage\(\)/);
  assert.match(tabs, /MyWallpapersPage\(\{ tabVisible: this\.curTab === TAB_DOWNLOADS && this\.mainPageVisible \}\)/);
  assert.match(tabs, /this\.settingsTab\(\)/);
  assert.doesNotMatch(index, /import \{ HomePage \} from '\.\/HomePage';/);
  assert.doesNotMatch(index, /import \{ ProfilePage \} from '\.\/ProfilePage';/);
  assert.doesNotMatch(tabs, /tabHomeIcon|tabProfileIcon/);
  assert.match(homePage, /当前底栏由[\s\S]*“发现”“下载”“设置”三项/);
  assert.doesNotMatch(homePage, /五项沉浸式底栏/);
});

test('shared navigation controls expose screen-reader semantics', () => {
  assert.match(topBar, /accessibilityText\(this\.backLabel\.length > 0 \? this\.backLabel : '返回'\)/);
  assert.match(index, /accessibilityText\('关闭设置面板'\)/);
  assert.match(index, /Row\(\) \{[\s\S]*SymbolGlyph\(\$r\('sys\.symbol\.xmark'\)\)[\s\S]*\.width\(44\)[\s\S]*\.height\(44\)[\s\S]*\.accessibilityText\('关闭设置面板'\)[\s\S]*\.onClick\(\(\) => this\.closeSettingsSheet\(\)\)/);
  assert.match(readEtsSource(new URL('../../entry/src/main/ets/pages/DetailPage.ets', import.meta.url),
    'utf8',
  ), /\.width\(44\)[\s\S]*\.height\(44\)[\s\S]*\.accessibilityText\('返回'\)/);
  assert.match(index, /accessibilityText\(this\.curTab === TAB_DISCOVER \? \'发现\' \+ \'，当前页\' : \'发现\'\)/);
  assert.match(index, /accessibilityText\(this\.curTab === TAB_DOWNLOADS \? \'下载\' \+ \'，当前页\' : \'下载\'\)/);
  assert.match(index, /accessibilityText\(this\.curTab === TAB_SETTINGS \? \'设置\' \+ \'，当前页\' : \'设置\'\)/);
});

test('release route table does not expose the legacy media test page', () => {
  const routes = readEtsSource(
    new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url),
    'utf8',
  );
  assert.doesNotMatch(routes, /pages\/DownloadTestPage/);
  assert.match(routes, /pages\/WallpaperProbePage/);
});

test('internal return routes target the discover tab after navigation is reduced', () => {
  assert.match(index, /const TAB_DISCOVER = 0;/);
  assert.match(index, /const TAB_DOWNLOADS = 1;/);
  assert.match(index, /const TAB_SETTINGS = 2;/);
  assert.match(index, /requested > TAB_SETTINGS/);
  for (const fileName of ['FavoritesPage.ets', 'RecentWallpapersPage.ets']) {
    const page = readEtsSource(new URL(`../../entry/src/main/ets/pages/${fileName}`, import.meta.url), 'utf8');
    assert.match(page, /params: \{ initialTab: 0 \}/, fileName);
    assert.match(page, /router\.replaceUrl\(\{ url: 'pages\/Index', params: \{ initialTab: 0 \} \}\)/, fileName);
    assert.doesNotMatch(page, /params: \{ initialTab: 1 \}/, fileName);
  }
});

test('initial route tab change is lifecycle guarded and cancelled on exit', () => {
  assert.match(index, /private initialTabTimer: number = -1;/);
  assert.match(index, /this\.clearInitialTabTimer\(\);\n    this\.clearSettingsSectionScrollTimer\(\);\n    this\.clearSettingsSheetOpenTimer\(\);/);
  assert.match(index, /this\.initialTabTimer = setTimeout\(\(\): void => \{/);
  assert.match(index, /this\.initialTabTimer = -1;\n      if \(!this\.isActive \|\| this\.appInBackground\) \{\n        return;\n      \}\n      this\.pendingStartTab = -1;\n      this\.tabsCtrl\.changeIndex\(tab\);/);
  assert.match(index, /private clearInitialTabTimer\(\): void \{/);
  assert.match(index, /clearTimeout\(this\.initialTabTimer\);/);
});

test('cold start restores the last main tab, route params win and bad values fall back to discover', () => {
  assert.match(index, /const LAST_MAIN_TAB_KEY: string = 'lastMainTab';/);
  // 先恢复上次 Tab，再处理路由参数：路由参数后执行，覆盖恢复值。
  assert.match(index, /this\.restoreLastMainTab\(\);\n    this\.applyInitialTabFromRoute\(\);/);
  const restoreStart = index.indexOf('private restoreLastMainTab(): void');
  const restore = index.slice(restoreStart, index.indexOf('private scheduleStartTab(tab: number): void', restoreStart));
  assert.match(restore, /prefs\.getSync\(LAST_MAIN_TAB_KEY, ''\)/);
  assert.match(restore, /typeof raw === 'number' \? raw/);
  assert.match(restore, /!Number\.isInteger\(saved\) \|\| saved <= TAB_DISCOVER \|\| saved > TAB_SETTINGS/);
  assert.match(restore, /\} catch \(_error\) \{/);
  assert.match(restore, /this\.scheduleStartTab\(saved\);/);
  assert.match(index, /this\.scheduleStartTab\(Math\.floor\(requested\)\);/);
  // Tab 切换时写入偏好（写入失败由 persistPref 吞掉），并作废未完成的启动切换。
  assert.match(index, /\.onChange\(\(i: number\) => \{\s*this\.curTab = i;[\s\S]*?this\.pendingStartTab = -1;\s*this\.persistPref\(LAST_MAIN_TAB_KEY, String\(i\)\);/);
  // 启动切换前进入后台：保留目标，回到前台重新安排，底栏高亮与内容保持一致。
  assert.match(index, /this\.backgroundPaused = false;\n    if \(this\.pendingStartTab >= 0\) \{\n      this\.scheduleStartTab\(this\.pendingStartTab\);/);
  // 其它页面请求切换主 Tab 时也做越界保护。
  assert.match(index, /private onRequestedMainTab\(\): void \{[\s\S]*?if \(!Number\.isInteger\(target\) \|\| target > TAB_SETTINGS\) \{\s*return;/);
});

test('going to background never closes settings sheets or the Steam login sheet', () => {
  const start = index.indexOf('private onAppBackgroundChange(): void');
  const body = index.slice(start, index.indexOf('aboutToDisappear(): void', start));
  assert.ok(start >= 0 && body.length > 0);
  assert.doesNotMatch(body, /showSettingsPanel = false|settingsSheetMode = SETTINGS_SHEET_NONE|showSteamLoginSheet = false/);
  assert.doesNotMatch(body, /clearSettingsSheetOpenTimer|clearSteamLoginOpenTimer|clearPendingSteamRouteTimer/);
});

test('settings groups render motion and help sections by their real indices', () => {
  assert.match(index, /\{ title: '动态壁纸', sections: \[SETTINGS_SECTION_MOTION\] \}/);
  assert.match(index, /\{ title: '帮助与关于', sections: \[SETTINGS_SECTION_TUTORIAL, SETTINGS_SECTION_FEEDBACK,\s*SETTINGS_SECTION_ABOUT\] \}/);
});

test('main shell cancels delayed settings scroll and Steam route navigation on exit', () => {
  assert.match(index, /private settingsSectionScrollTimer: number = -1;/);
  assert.match(index, /private pendingSteamRouteTimer: number = -1;/);
  assert.match(index, /this\.clearSettingsSectionScrollTimer\(\);\n    this\.clearSettingsSheetOpenTimer\(\);/);
  assert.match(index, /this\.clearSteamLoginOpenTimer\(\);\n    this\.clearPendingSteamRouteTimer\(\);/);
  // 两个延迟滚动（随展开同步、动画结束后校正）都记录定时器，退出时一并取消。
  assert.match(index, /this\.settingsSectionScrollTimer = timer;/);
  assert.match(index, /this\.settingsSectionSettleTimer = timer;/);
  assert.match(index, /clearTimeout\(this\.settingsSectionSettleTimer\);/);
  assert.match(index, /this\.pendingSteamRouteTimer = setTimeout\(\(\): void => \{/);
  assert.match(index, /private clearSettingsSectionScrollTimer\(\): void/);
  assert.match(index, /private clearPendingSteamRouteTimer\(\): void/);
  assert.match(index, /clearTimeout\(this\.settingsSectionScrollTimer\);/);
  assert.match(index, /clearTimeout\(this\.pendingSteamRouteTimer\);/);
});

test('main shell fences account and proxy state across app background', () => {
  assert.match(index, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(index, /private backgroundPaused: boolean = false;/);
  assert.match(index, /private onAppBackgroundChange\(\): void/);
  assert.match(index, /this\.steamStateSequence \+= 1;[\s\S]*this\.accountStatsSequence \+= 1;[\s\S]*this\.proxySettingsSequence \+= 1;/);
  assert.match(index, /this\.showSettingsPanel = false;[\s\S]*this\.showSteamLoginSheet = false;/);
  assert.match(index, /this\.loadProxySettings\(\);[\s\S]*this\.refreshSteamAccountState\(\);[\s\S]*this\.loadAccountStats\(\);/);
  assert.match(index, /private isCurrentProxySettings\(sequence: number\): boolean \{[\s\S]*!this\.appInBackground/);
  assert.match(index, /private async onProxyToggleChange\(enabled: boolean\): Promise<void> \{[\s\S]*this\.appInBackground/);
});

test('Steam account sheet keeps the former profile library routes reachable', () => {
  const accountStart = index.indexOf('steamAccountSheetContent(): void');
  const accountEnd = index.indexOf('private async logoutSteamAccount', accountStart);
  assert.ok(accountStart >= 0 && accountEnd > accountStart);
  const accountSheet = index.slice(accountStart, accountEnd);
  assert.match(accountSheet, /Text\('Steam 内容'\)/);
  for (const route of ['SubscriptionsPage', 'FavoritesPage', 'RecentWallpapersPage', 'PurchasedPage']) {
    assert.match(accountSheet, new RegExp(`pages/${route}`), route);
  }
  assert.match(accountSheet, /openSteamLibraryEntry\(routeUrl, requiresLogin\)/);
  assert.match(index, /this\.openSteamLoginSheetFromSettings\(\);/);
  assert.match(index, /\.accessibilityText\(`\$\{title\}，\$\{desc\}，\$\{requiresLogin[\s\S]*需要登录 Steam[\s\S]*点击打开`\)/);
  assert.match(index, /private openSteamLibraryEntry\(routeUrl: string, requiresLogin: boolean\): void \{[\s\S]*!this\.isActive \|\| this\.appInBackground/);
  assert.match(index, /if \(this\.steamLoginStatus === '已登录'\) \{[\s\S]*this\.refreshSteamAccountState\(\);[\s\S]*this\.openSettingsSheet\(SETTINGS_SHEET_STEAM_ACCOUNT\)/);
  assert.match(accountSheet, /Text\(this\.steamProfileSummary\(\)\)/);
  // Steam 账号面板走沉浸布局：滚动区占满弹窗高度，内容从顶部穿过标题覆盖层，资料区仍可滚动到底部入口。
  assert.match(index, /@Builder\s+steamAccountImmersiveSheet\(\): void \{[\s\S]*Scroll\(\) \{[\s\S]*this\.steamAccountSheetContent\(\)/);
});

test('Steam logout is single-flight and recoverable when local cleanup fails', () => {
  assert.match(index, /@State steamLoggingOut: boolean = false;/);
  assert.match(index, /Button\(this\.steamLoggingOut \? '正在退出…' : '退出登录'\)/);
  assert.match(index, /\.enabled\(!this\.steamLoggingOut\)/);
  assert.match(index, /private async logoutSteamAccount\(\): Promise<void> \{[\s\S]*if \(!this\.isActive \|\| this\.steamLoggingOut\)/);
  assert.match(index, /this\.steamLoggingOut = true;[\s\S]*await clearLoginState\(\);[\s\S]*this\.closeSettingsSheet\(\);/);
  assert.match(index, /catch \(_error\) \{[\s\S]*this\.steamStateError = '退出登录失败，请重试';/);
  assert.match(index, /finally \{[\s\S]*this\.steamLoggingOut = false;/);
});

test('settings keeps one Steam account entry and routes it to the account sheet', () => {
  const settingsStart = index.indexOf('@Builder settingsTab(): void');
  const settingsEnd = index.indexOf('@Builder settingsCollapsibleGroup', settingsStart);
  assert.ok(settingsStart >= 0 && settingsEnd > settingsStart);
  const settings = index.slice(settingsStart, settingsEnd);
  assert.equal((settings.match(/steamAccountCard\(\)/g) ?? []).length, 1);
  assert.doesNotMatch(settings, /SETTINGS_SECTION_ACCOUNT/);
  assert.doesNotMatch(index, /accountSettingsContent\(\): void/);
  assert.match(index, /private openSteamAccountEntry\(\): void/);
  assert.match(index, /this\.openSettingsSheet\(SETTINGS_SHEET_STEAM_ACCOUNT\);/);
});

test('settings uses grouped sections and every group is a collapsible card', () => {
  const listStart = index.indexOf('@Builder settingsList(): void');
  const listEnd = index.indexOf('@Styles settingsGroupCard()', listStart);
  assert.ok(listStart >= 0 && listEnd > listStart);
  const list = index.slice(listStart, listEnd);
  assert.match(list, /this\.steamAccountCard\(\)/);
  // 参照 RemoteDesktop：一个分组标题下排列多个分区。
  for (const title of ['通用', '网络与存储', '帮助与关于']) {
    assert.match(list, new RegExp(`settingsGroupTitle\\('${title}'\\)`), title);
  }
  // 六个可折叠分区（教程与关于分开）都使用同一种标题卡 + 内容卡。
  for (const section of ['PERSONALIZATION', 'SOURCE', 'PROXY', 'STORAGE', 'TUTORIAL', 'ABOUT']) {
    assert.match(list, new RegExp(`settingsCollapsibleGroup\\(SETTINGS_SECTION_${section}`), section);
  }
  assert.equal((list.match(/settingsCollapsibleGroup\(/g) ?? []).length, 6);
  // 搜索胶囊放在 HDS 标题栏底部，与「设置」一起悬浮；列表只留出占位，搜索时只显示匹配的分组。
  assert.doesNotMatch(list, /this\.settingsSearchField\(\)/);
  assert.match(list, /Column\(\)\.height\(this\.topRectHeight \+ SETTINGS_HEADER_INSET \+ SETTINGS_SEARCH_BAR_HEIGHT\)/);
  assert.match(index, /bottomBuilder: \{ builder: settingsSearchBar, builderComponent: this\.settingsSearchContent, height: SETTINGS_SEARCH_BAR_HEIGHT \}/);
  assert.match(index, /bottomBuilder: \{ builder: settingsWideSearchBar, builderComponent: this\.settingsWideSearchContent, height: SETTINGS_SEARCH_BAR_HEIGHT \}/);
  assert.match(index, /bindToScrollable\(\[this\.settingsWideNavScroller, this\.settingsWideDetailScroller\]\)/);
  assert.match(index, /@Builder settingsCollapsibleGroup\(section: string, icon: Resource, title: string\): void \{\s*if \(this\.settingsSectionMatches\(section\)\)/);
  // 行图标统一为无底色的单色符号（参照 RemoteDesktop 全新视觉）。
  assert.match(index, /@Builder settingsIconTile\(icon: Resource\): void \{[\s\S]*?SymbolGlyph\(icon\)[\s\S]*?fontColor\(\[this\.pal\(\)\.text2\]\)/);
});
test('settings accordion opens one section at a time and summarizes the current preferences', () => {
  // 同一时间只展开一个分区（参照 RemoteDesktop）；打开下方分区时上方分区立即收起并锚定标题卡。
  assert.match(index, /@State expandedSettingsSection: string = '';/);
  assert.match(index, /private settingsSectionExpanded\(section: string\): boolean \{\s*return this\.expandedSettingsSection === section;/);
  assert.match(index, /this\.expandedSettingsSection = opening \? section : '';/);
  assert.match(index, /this\.settingsInstantCollapseSection = previous;/);
  assert.match(index, /scrollToIndex\(headerIndex, false, ScrollAlign\.START,\s*\{ extraOffset: LengthMetrics\.vp\(-anchorY\) \}\)/);
  // 展开后滚到标题栏下方，而不是动画结束后再居中。
  assert.match(index, /scrollToIndex\(index, true, ScrollAlign\.START,\s*\{ extraOffset: LengthMetrics\.vp\(-\(this\.topRectHeight \+ SETTINGS_HEADER_INSET \+ SETTINGS_SEARCH_BAR_HEIGHT \+ 8\)\) \}\)/);
  assert.doesNotMatch(index, /ScrollAlign\.CENTER/);
  // 内容高度取实测值：在不可滚动的 Scroll 中测量，避免写死上限造成收起延迟或裁切。
  assert.match(index, /\.enableScrollInteraction\(false\)/);
  assert.match(index, /\.height\(this\.settingsSectionBodyHeight\(section\)\)/);
  assert.match(index, /this\.recordSettingsBodyHeight\(section, Number\(newArea\.height\)\)/);
  // 图标交叉淡入：正文色与主题色两层符号。
  assert.match(index, /SymbolGlyph\(icon\)\s*\.fontSize\(21\)\s*\.fontColor\(\[this\.pal\(\)\.text\]\)\s*\.opacity\(this\.settingsSectionExpanded\(section\) \? 0 : 1\)/);
  assert.match(index, /SymbolGlyph\(icon\)\s*\.fontSize\(21\)\s*\.fontColor\(\[this\.accentColor\]\)\s*\.opacity\(this\.settingsSectionExpanded\(section\) \? 1 : 0\)/);
  assert.match(index, /if \(section === SETTINGS_SECTION_PERSONALIZATION\) \{[\s\S]*?环境光\$\{ambientOn \? '开' : '关'\}/);
  assert.match(index, /if \(section === SETTINGS_SECTION_STORAGE\) \{[\s\S]*?formatStorageBytes\(this\.workshopPackageBytes\)/);
  assert.match(index, /settingsSectionSubtitleColor\(section: string\): string \{/);
  assert.match(index, /\.fontColor\(this\.settingsSectionSubtitleColor\(section\)\)/);
});

test('settings accordion subtitles read current preference state', () => {
  const headerStart = index.indexOf('settingsAccordionHeader(section: string');
  const headerEnd = index.indexOf('settingsAccordionBody(section: string', headerStart);
  assert.ok(headerStart >= 0 && headerEnd > headerStart);
  const header = index.slice(headerStart, headerEnd);
  assert.match(header, /Text\(this\.settingsSectionSubtitle\(section\)\)/);
  assert.doesNotMatch(header, /Text\(subtitle\)/);
  assert.match(header, /accessibilityText\(`\$\{title\}，\$\{this\.settingsSectionSubtitle\(section\)\}/);
});

test('settings wide layout always shows a section, switches without stacking, and rows give press feedback', () => {
  // 宽屏默认选中第一个匹配分区，空白提示只在搜索无结果时出现；不再显示「已展开」标签。
  assert.match(index, /private wideActiveSettingsSection\(\): string \{/);
  assert.match(index, /if \(this\.wideActiveSettingsSection\(\)\.length === 0\) \{/);
  assert.doesNotMatch(index, /Text\(this\.tr\('已展开'\)\)/);
  assert.doesNotMatch(index, /wideSettingsDetailOpacity|wideSettingsDetailOffset/);
  // 新旧详情叠放在 Stack 里过渡，避免旧详情淡出时把新详情顶下去。
  assert.match(index, /Stack\(\{ alignContent: Alignment\.Top \}\) \{\s*ForEach\(\[this\.wideActiveSettingsSection\(\)\]/);
  // 搜索时自动展开第一个匹配分区。
  assert.match(index, /@Watch\('onSettingsSearchQueryChange'\) settingsSearchQuery/);
  // 标题卡、设置行与左栏导航都有按压反馈。
  assert.match(index, /stateStyles\(\{ normal: this\.settingsPressReleased, pressed: this\.settingsPressShrunk \}\)/);
  assert.match(index, /stateStyles\(\{ normal: this\.settingsRowReleased, pressed: this\.settingsRowPressed \}\)/);
  assert.match(index, /stateStyles\(\{ normal: this\.settingsPressReleased, pressed: this\.settingsPressDimmed \}\)/);
});

test('settings switches expose dynamic accessibility state', () => {
  assert.match(index, /const THEME_MODES: string\[\] = \[THEME_MODE_LIGHT, THEME_MODE_DARK, THEME_MODE_SYSTEM\];/);
  assert.match(index, /labels: \['浅色', '深色', this\.appLanguage === APP_LANGUAGE_EN \? 'System' : '跟随系统'\],\s*spokenLabels: \['外观模式浅色', '外观模式深色', '外观模式跟随系统'\],\s*selected: this\.themeSegmentIndex,/);
  // 先让胶囊滑动再应用主题，避免整页重绘打断滑动。
  assert.match(index, /this\.themeSegmentIndex = target;[\s\S]*?this\.themeApplyTimer = setTimeout/);
  assert.match(index, /仅显示大众级内容，\$\{this\.contentEveryoneOnly \? '已开启' : '已关闭'\}/);
  assert.match(index, /环境光调节光效，\$\{this\.ambientLightEffectEnabled \? '已开启' : '已关闭'\}/);
  assert.match(index, /启用加速，\$\{this\.proxyEnabled \? '已开启' : '已关闭'\}/);
  const proxySheet = readEtsSource(new URL('../../entry/src/main/ets/components/ProxySubscriptionSheet.ets', import.meta.url),
    'utf8',
  );
  // 自动更新改为一个分段选择，选中态通过无障碍文本播报。
  assert.match(proxySheet, /accessibilityText\(this\.refreshChipSelected\(value\) \? `\$\{label\}，已选中` : `\$\{label\}，点击选择`\)/);
});

test('settings action rows expose readable destination and current-value semantics', () => {
  // 设置行统一由 settingsActionRow 生成，无障碍文本为「标题，说明」。
  assert.match(index, /@Builder settingsActionRow\(icon: Resource, title: string, detail: string, action: \(\) => void,\s*detailEn: string = ''\)/);
  assert.match(index, /\.accessibilityText\(`\$\{title\}，\$\{detail\}`\)/);
  assert.match(index, /accessibilityText\(`\$\{title\}，\$\{this\.settingsSectionSubtitle\(section\)\}/);
});
test('operation guide center exposes search, category chips and expandable numbered steps', () => {
  const start = index.indexOf('@Builder guideCenterSheetContent(): void');
  const end = index.indexOf('@Builder guideCategoryChip(option: GuideCategoryOption): void', start);
  assert.ok(start >= 0 && end > start, 'guide center builder must exist');
  const center = index.slice(start, end);
  assert.match(center, /this\.guideSearchField\('搜索，如：订阅、节点、导入'\)/);
  assert.match(center, /this\.guideSearchField\('搜索步骤'\)/);
  assert.match(index, /private guideSearchField\(placeholder: string\): void \{[\s\S]*TextInput\(\{ placeholder: placeholder, text: this\.guideCenterQuery \}\)/);
  // Pad：侧栏分类带图标与数量；标题图标以分类 id 为键重建，切换分类后会刷新。
  assert.match(center, /this\.guideCategoryIcon\(option, 34, 'row'\)/);
  assert.match(center, /\$\{guideLessonsFor\(option\.id\)\.length\}/);
  assert.match(center, /ForEach\(\[this\.guideCenterCategory\][\s\S]*guide_header_icon_\$\{category\}/);
  assert.doesNotMatch(center, /选择左侧分类查看/);
  assert.match(center, /ForEach\(guideCategoryOptions\(\)/);
  assert.match(center, /this\.guideLessonCard\(lesson\)/);
  assert.match(center, /没有找到相关步骤，换个关键词试试/);
  assert.match(index, /@Builder guideLessonCard\(lesson: GuideLesson\): void \{[\s\S]*ForEach\(lesson\.steps,[\s\S]*Text\(`\$\{index \+ 1\}`\)/);
  assert.match(index, /accessibilityText\(`\$\{lesson\.title\}，\$\{lesson\.summary\}\$\{this\.guideLessonExpanded\(lesson\.id\)/);
  // 步骤卡一次只展开一张。
  assert.match(index, /private toggleGuideLesson\(lessonId: string\): void \{[\s\S]*this\.expandedGuideLessonId = this\.expandedGuideLessonId === lessonId \? '' : lessonId;/);
});

test('tutorial rows each open their own content; only 操作引导中心 opens the guide center', () => {
  const start = index.indexOf('@Builder tutorialSettingsContent(): void');
  const end = index.indexOf('@Builder aboutSettingsContent(): void', start);
  assert.ok(start >= 0 && end > start, '教程分组构建函数必须存在');
  const rows = index.slice(start, end);
  // 四个入口分别打开自己的内容（修复：快速认识与网络加速教程不再打开操作引导中心）。
  assert.match(rows, /this\.openSettingsSheet\(SETTINGS_SHEET_CHANGELOG\)/);
  assert.match(rows, /this\.openSettingsSheet\(SETTINGS_SHEET_INTRO\)/);
  assert.match(rows, /this\.openSettingsSheet\(SETTINGS_SHEET_PROXY_TUTORIAL\)/);
  assert.match(rows, /this\.openGuideCenter\(GUIDE_CATEGORY_ALL\)/);
  assert.doesNotMatch(rows, /openGuideCenter\('(start|proxy|workshop)'\)/);
  assert.match(index, /private openGuideCenter\(category: string\): void \{[\s\S]*this\.openSettingsSheet\(SETTINGS_SHEET_GUIDE_CENTER\);/);
  // 每个入口对应的内容各自路由到独立的弹窗。
  assert.match(index, /settingsSheetMode === SETTINGS_SHEET_INTRO\) \{\s*this\.appIntroSheetContent\(\)/);
  assert.match(index, /settingsSheetMode === SETTINGS_SHEET_PROXY_TUTORIAL\) \{\s*this\.proxyTutorialSheetContent\(\)/);
  assert.match(index, /settingsSheetMode === SETTINGS_SHEET_CHANGELOG\) \{\s*this\.changelogSheetContent\(\)/);
});
test('the swiper guide and the unused tutorial sheet are fully removed', () => {
  assert.doesNotMatch(index, /guideSwiperSheetContent|guideItems|GUIDE_KIND_|GuideItem|tutorialSheetContent|workshopGuideSheetContent|proxyGuideSheetContent|proxyGuideLegacySheetContent/);
  assert.doesNotMatch(index, /SETTINGS_SHEET_TUTORIAL|SETTINGS_SHEET_WORKSHOP_GUIDE|SETTINGS_SHEET_PROXY_GUIDE|guideIndex|guideController/);
  assert.equal(existsSync(new URL('../../entry/src/main/ets/components/TutorialSheet.ets', import.meta.url)), false);
});

test('Steam account card exposes a dynamic accessible summary', () => {
  const cardStart = index.indexOf('@Builder steamAccountCard(): void');
  const cardEnd = index.indexOf('private steamProfileSummary(): string', cardStart);
  assert.ok(cardStart >= 0 && cardEnd > cardStart);
  const card = index.slice(cardStart, cardEnd);
  assert.match(card, /accessibilityGroup\(true\)/);
  assert.match(card, /Steam 账号，\$\{this\.steamDisplayName\}/);
  assert.match(card, /Steam 账号，未登录，点击登录/);
});

test('Steam account sheet exposes avatar and profile status semantics', () => {
  const sheetStart = index.indexOf('@Builder steamAccountSheetContent(): void');
  assert.ok(sheetStart >= 0);
  const sheet = index.slice(sheetStart);
  assert.match(sheet, /\.accessibilityGroup\(true\)[\s\S]*Steam 头像与账号信息/);
  assert.match(sheet, /Steam 头像，\$\{this\.steamDisplayName\}，\$\{this\.steamProfileSummary\(\)\}/);
  assert.match(sheet, /Steam 头像，未登录/);
});

test('Steam account state read failures stay distinguishable and retryable', () => {
  assert.match(index, /@State steamStateError: string = '';/);
  assert.match(index, /this\.steamStateError = '无法读取 Steam 登录状态，请重试'/);
  assert.match(index, /this\.steamStateError\.length > 0[\s\S]*?Steam 账号，\$\{this\.steamStateError\}，点击重试/);
  assert.match(index, /['"]状态读取失败['"]/);
  assert.match(index, /Button\('重新读取状态'\)/);
  assert.match(index, /if \(requiresLogin && this\.steamStateError\.length > 0\)/);
});

test('settings and Steam account actions expose readable button labels', () => {
  assert.match(index, /accessibilityText\('保存后端地址'\)/);
  assert.match(index, /accessibilityText\('保存 Workshop 访问源'\)/);
  assert.match(index, /accessibilityText\('重新读取 Steam 登录状态'\)/);
  assert.match(index, /accessibilityText\('登录 Steam'\)/);
  assert.match(index, /accessibilityText\(this\.steamLoggingOut \? '正在退出 Steam 账号' : '退出 Steam 账号'\)/);
  assert.match(index, /accessibilityText\('添加代理订阅'\)/);
  assert.match(index, /accessibilityText\('选择代理节点'\)/);
  assert.match(index, /当前节点，未选择，点击选择代理节点/);
  assert.match(index, /当前节点，\$\{this\.currentProxyNodeMetaText\(\)\}，\$\{this\.proxyNodeName\}，点击更换代理节点/);
});

test('account management statistics use local and cached data instead of fake zeroes', () => {
  assert.match(index, /@State localWallpaperCount: number = 0;/);
  assert.match(index, /@State steamSubscriptionCount: string = '—';/);
  assert.match(index, /queryAllWallpapers\(\)/);
  assert.match(index, /readSteamLibraryCache\(steamId, 'subscriptions'\)/);
  assert.match(index, /readSteamLibraryCache\(steamId, 'favorites'\)/);
  assert.doesNotMatch(index, /statItem\(/);
  assert.doesNotMatch(index, /statItem\('本地壁纸', 0/);
});

test('settings exposes local storage usage and a path back to Downloads', () => {
  assert.match(index, /settingsGroupTitle\('网络与存储'\)[\s\S]*?this\.settingsCollapsibleGroup\(SETTINGS_SECTION_STORAGE/);
  assert.match(index, /@State localWallpaperBytes: number = 0;/);
  assert.match(index, /@State workshopPackageCount: number = 0;/);
  assert.match(index, /@State workshopPackageBytes: number = 0;/);
  assert.match(index, /queryCachedWorkshopPackages\(\)/);
  assert.match(index, /WORKSHOP_PACKAGE_CACHE_LIMIT_BYTES/);
  assert.match(index, /原始包缓存/);
  assert.match(index, /LOCAL_WALLPAPER_CACHE_LIMIT_BYTES/);
  assert.match(index, /打开下载页管理本地壁纸和原始包/);
  assert.match(index, /this\.tabsCtrl\.changeIndex\(TAB_DOWNLOADS\)/);
});

test('Steam login success returns to the account sheet with refreshed profile state', () => {
  const loginStart = index.indexOf('onLoginSuccess: (user: SteamUserInfo) =>');
  const loginEnd = index.indexOf('onLoginCancel:', loginStart);
  assert.ok(loginStart >= 0 && loginEnd > loginStart);
  const callback = index.slice(loginStart, loginEnd);
  assert.match(callback, /this\.showSteamLoginSheet = false;/);
  assert.match(callback, /this\.refreshSteamAccountState\(\);/);
  assert.match(callback, /this\.openSettingsSheet\(SETTINGS_SHEET_STEAM_ACCOUNT\);/);
});

test('Steam library login preserves the originally requested route', () => {
  assert.match(index, /@State pendingSteamLibraryRoute: string = '';/);
  assert.match(index, /this\.pendingSteamLibraryRoute = this\.isSteamLibraryRoute\(routeUrl\) \? routeUrl : '';/);
  assert.match(index, /const pendingRoute: string = this\.pendingSteamLibraryRoute;/);
  assert.match(index, /if \(pendingRoute\.length > 0\) \{[\s\S]*this\.closeSettingsSheet\(\);[\s\S]*router\.pushUrl\(\{ url: pendingRoute \}\)/);
  assert.match(index, /private isSteamLibraryRoute\(routeUrl: string\): boolean/);
  assert.match(index, /this\.pendingSteamLibraryRoute = '';[\s\S]*onLoginCancel/);
});

test('purchased page reloads Steam history after login succeeds', () => {
  const callbackStart = purchased.indexOf('onLoginSuccess: (_user: SteamUserInfo) =>');
  const callbackEnd = purchased.indexOf('onLoginCancel:', callbackStart);
  assert.ok(callbackStart >= 0 && callbackEnd > callbackStart);
  const callback = purchased.slice(callbackStart, callbackEnd);
  assert.match(callback, /this\.showLoginSheet = false;/);
  assert.match(callback, /this\.clearPostLoginReloadTimer\(\);/);
  assert.match(callback, /this\.postLoginReloadTimer = setTimeout\(\(\): void =>/);
  assert.match(callback, /this\.reloadPurchaseHistory\(\);/);
  assert.match(purchased, /this\.clearPostLoginReloadTimer\(\);/);
  assert.match(purchased, /private clearPostLoginReloadTimer\(\): void/);
  assert.match(purchased, /clearTimeout\(this\.postLoginReloadTimer\);/);
  assert.match(purchased, /private reloadPurchaseHistory\(\): void/);
  assert.match(purchased, /this\.controller\.loadUrl\(PURCHASE_HISTORY_URL\)/);
});

test('purchased page hides stale WebView state before checking a new session', () => {
  assert.match(purchased, /\.databaseAccess\(false\)/);
  assert.match(purchased, /\.fileAccess\(false\)/);
  assert.match(purchased, /private resetRouteState\(\): void/);
  assert.match(purchased, /this\.accessSequence \+= 1;[\s\S]*this\.clearLoadTimeout\(\);/);
  assert.match(purchased, /this\.accessChecked = false;[\s\S]*this\.pageReady = false;[\s\S]*this\.hasError = false;/);
  assert.match(purchased, /this\.showLoginSheet = false;[\s\S]*this\.isRetrying = false;/);
  assert.match(purchased, /this\.controller\.stop\(\);/);
  assert.match(purchased, /this\.isActive = true;[\s\S]*this\.resetRouteState\(\);[\s\S]*const accessSequence/);
});

test('purchased page pauses protected WebView work in the background', () => {
  assert.match(purchased, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(purchased, /private backgroundPaused: boolean = false;/);
  assert.match(purchased, /private onAppBackgroundChange\(\): void/);
  assert.match(purchased, /this\.clearLoadTimeout\(\);[\s\S]*this\.clearPostLoginReloadTimer\(\);[\s\S]*this\.controller\.stop\(\);/);
  assert.match(purchased, /!this\.isActive \|\| this\.appInBackground/);
  assert.match(purchased, /if \(!this\.backgroundPaused \|\| !this\.accessChecked \|\| this\.needsLogin\)/);
  assert.match(purchased, /if \(!this\.isActive \|\| this\.appInBackground \|\| this\.isRetrying\)/);
  assert.match(purchased, /if \(this\.appInBackground\) \{[\s\S]*this\.backgroundPaused = true/);
});

test('purchased page keeps Store session expiry local to the purchase route', () => {
  assert.match(purchased, /isSteamLoginPageUrl/);
  assert.match(purchased, /if \(this\.isSteamLoginRedirect\(\)\) \{[\s\S]*this\.handleSessionExpired\(\);/);
  assert.doesNotMatch(purchased, /clearLoginState/);
  assert.match(purchased, /this\.needsLogin = true;/);
  assert.match(purchased, /@State loginTitle: string = '需要登录 Steam';/);
  assert.match(purchased, /this\.loginTitle = '需要重新授权 Steam 商店';/);
  assert.match(purchased, /title: this\.loginTitle/);
  assert.match(purchased, /Steam 商店没有返回当前会话，请重新授权后查看购买记录/);
  assert.match(purchased, /订阅和收藏登录状态不会因此被清除/);
  assert.match(purchased, /this\.controller\.stop\(\);/);
  assert.match(purchased, /private isSteamLoginRedirect\(\): boolean/);
});

test('Steam account sheet exposes persisted public badge details', () => {
  assert.match(index, /@State steamBadges: SteamBadgeInfo\[\] = \[\];/);
  assert.match(index, /this\.steamBadges = user\.badges;/);
  assert.match(index, /this\.steamBadges = refreshed\.badges;/);
  assert.match(index, /steamBadgeSummary\(\)/);
  // 徽章卡标题为“徽章”，数量优先取公开资料页计数。
  assert.match(index, /Text\('徽章'\)/);
  assert.match(index, /Text\(`\$\{this\.steamBadgeTotal\(\)\} 枚`\)/);
  assert.match(index, /Image\(badge\.imageUrl\)/);
  assert.match(index, /@State steamAvatarLoadFailed: boolean = false;/);
  assert.match(index, /@State steamAvatarFrameLoadFailed: boolean = false;/);
  // 头卡挂件是 APNG 动图，由 WebView 承载播放（ArkUI Image 只显示首帧），显示条件不变。
  assert.match(index, /this\.steamAvatarFrameUrl\.length > 0 && !this\.steamAvatarFrameLoadFailed\) \{[\s\S]*this\.steamAvatarFrameAnimated\(\)/);
  assert.match(index, /Image\(this\.steamAvatarUrl\)[\s\S]*\.alt\('Steam 头像'\)/);
  assert.match(index, /steamAvatarFrameAnimated\(\): void \{[\s\S]*\.accessibilityText\('Steam 头像挂件'\)/);
  const profile = readEtsSource(new URL('../../entry/src/main/ets/pages/ProfilePage.ets', import.meta.url), 'utf8');
  assert.match(profile, /Image\(this\.userAvatar\)[\s\S]*\.alt\('Steam 头像'\)/);
  assert.match(profile, /Image\(this\.userAvatarFrame\)[\s\S]*\.alt\('Steam 头像挂件'\)/);
  assert.match(index, /@State steamBadgeImageFailures: string\[\] = \[\];/);
  assert.match(index, /\.onError\(\(\): void => \{[\s\S]*steamAvatarLoadFailed = true/);
  assert.match(index, /steamBadgeImageFailed\(badge\.imageUrl\)/);
  assert.match(index, /图标暂不可用/);
  assert.match(index, /@State steamProfileRefreshing: boolean = false;/);
  // 刷新入口改为头卡右上角的圆形按钮，读屏文案保持“刷新 Steam 公开资料”。
  assert.match(index, /刷新 Steam 公开资料/);
  assert.match(index, /refreshSteamProfileManually\(\)/);
});

test('ProfilePage fences late account state across lifecycle changes', () => {
  assert.match(profilePage, /private isActive: boolean = false;/);
  assert.match(profilePage, /aboutToAppear\(\): void \{[\s\S]*this\.isActive = true;[\s\S]*this\.checkLoginState\(\);/);
  assert.match(profilePage, /aboutToDisappear\(\): void \{[\s\S]*this\.isActive = false;[\s\S]*this\.authCheckSequence \+= 1;/);
  assert.match(profilePage, /private onSteamAuthVersionChange\(\): void \{[\s\S]*if \(!this\.isActive\)/);
  assert.match(profilePage, /if \(!this\.isActive \|\| checkSequence !== this\.authCheckSequence\)/);
  assert.match(profilePage, /if \(!this\.isActive \|\| checkSequence !== this\.authCheckSequence \|\| refreshed === null/);
  assert.match(profilePage, /onLoginSuccess: \(user: SteamUserInfo\) => \{[\s\S]*if \(!this\.isActive\)/);
});

test('production Steam account card has bounded press feedback and resets on lifecycle changes', () => {
  assert.match(index, /@State steamAccountCardPressed: boolean = false;/);
  const accountCardStart = index.indexOf('@Builder steamAccountCard(): void');
  const accountCardEnd = index.indexOf('private steamProfileSummary()', accountCardStart);
  assert.ok(accountCardStart >= 0 && accountCardEnd > accountCardStart);
  const accountCard = index.slice(accountCardStart, accountCardEnd);
  assert.match(accountCard, /\.scale\(\{[\s\S]*this\.steamAccountCardPressed \? 0\.985 : 1/);
  assert.match(accountCard, /AppMotion\.press/);
  assert.match(accountCard, /\.onTouch\(\(event: TouchEvent\): void => \{[\s\S]*TouchType\.Down[\s\S]*this\.steamAccountCardPressed = true[\s\S]*TouchType\.Up \|\| event\.type === TouchType\.Cancel[\s\S]*this\.steamAccountCardPressed = false/);
  assert.match(index, /this\.settingsSheetMode = SETTINGS_SHEET_NONE;[\s\S]*this\.steamAccountCardPressed = false;/);
  assert.match(index, /aboutToDisappear\(\): void \{[\s\S]*this\.steamAccountCardPressed = false;/);
});

test('about settings does not expose a dead update action', () => {
  const aboutStart = index.indexOf('aboutSettingsContent(): void');
  const aboutEnd = index.indexOf('settingsSheet(): void', aboutStart);
  assert.ok(aboutStart >= 0 && aboutEnd > aboutStart);
  const about = index.slice(aboutStart, aboutEnd);
  assert.doesNotMatch(about, /检查更新/);
  assert.match(about, /Text\(\'版本\'\)/);
  assert.match(about, /pages\/WallpaperProbePage/);
});

test('optional Workshop server is available in sources and the legacy developer shortcut remains', () => {
  const sourceStart = index.indexOf('sourceSettingsContent(): void');
  const sourceEnd = index.indexOf('proxySettingsContent(): void', sourceStart);
  assert.ok(sourceStart >= 0 && sourceEnd > sourceStart);
  const source = index.slice(sourceStart, sourceEnd);
  assert.match(source, /自托管 Workshop 服务/);
  assert.match(source, /this\.configuredWorkshopSource/);
  assert.match(source, /this\.configuredBackend/);
  assert.match(index, /const DEV_OPTIONS_TAP_COUNT = 7;/);
  assert.match(index, /this\.handleVersionTap\(\)/);
  assert.match(index, /this\.devOptionsEnabled/);
  assert.match(index, /this\.persistPref\('developerOptionsEnabled', true\)/);
  assert.match(index, /if \(this\.devOptionsEnabled\)[\s\S]*Text\(\'后端地址\'\)/);
});

test('application metadata presents the production client identity', () => {
  const app = readEtsSource(
    new URL('../../AppScope/resources/base/element/string.json', import.meta.url),
    'utf8',
  );
  const entryStrings = readEtsSource(
    new URL('../../entry/src/main/resources/base/element/string.json', import.meta.url),
    'utf8',
  );
  assert.match(app, /"value": "Waleno"/);
  assert.doesNotMatch(app, /WallpaperProbe/);
  assert.match(entryStrings, /浏览、下载与预览 Steam Workshop 壁纸/);
  assert.doesNotMatch(entryStrings, /API feasibility probe|WallpaperProbe/);
});

test('Steam account sheet renders every readable public profile field', () => {
  // 头卡：背景、头像挂件、在线状态、等级圆环、注册时间与 ID；下方计数、最近游玩、徽章与账号状态。
  // 头卡背景与账号面板沉浸底图共用 steamBackdropImage，背景 URL 只在这一处读取。
  assert.match(index, /@Builder\s+steamProfileHero\(\): void \{[\s\S]*this\.steamBackdropImage\(0\)[\s\S]*this\.steamStatusLabel\(\)[\s\S]*this\.steamLevelColor\(\)[\s\S]*this\.steamHeroMetaText\(\)/);
  assert.match(index, /@Builder\s+steamBackdropImage\(blurRadius: number\): void \{[\s\S]*this\.steamExtras\.backgroundUrl/);
  assert.match(index, /@Builder\s+steamStatsGrid\(\): void/);
  assert.match(index, /@Builder\s+steamRecentGamesCard\(\): void/);
  assert.match(index, /@Builder\s+steamAccountStatusRow\(\): void/);
  assert.match(index, /this\.steamExtras = user\.extras \?\? emptySteamProfileExtras\(\);/);
  const auth = readEtsSource(new URL('../../entry/src/main/ets/services/SteamAuthService.ets', import.meta.url), 'utf8');
  assert.match(auth, /export function parseProfileExtrasHtml\(html: string\): SteamProfileExtras/);
  assert.match(auth, /export function parseProfileExtrasXml\(xml: string\): SteamProfileExtras/);
  assert.match(auth, /extras: parsePersistedExtras\(parsed\['extras'\]\),/);
});

test('tutorial sheets get a larger centered window on Pad and split layouts inside', async () => {
  const { loadEtsModule } = await import('./ets-module.mjs');
  const layout = await loadEtsModule(new URL('../../entry/src/main/ets/model/SettingsSheetLayout.ets', import.meta.url).pathname);
  assert.equal(layout.settingsTutorialSheetWidth('sm', 400), undefined);
  assert.equal(layout.settingsTutorialSheetWidth('lg', 1078), 960);
  assert.equal(layout.settingsTutorialSheetWidth('md', 700), 636);
  assert.equal(layout.settingsTutorialSheetHeight(674), 618);
  assert.equal(layout.settingsTutorialSheetHeight(2000), 760);
  assert.equal(layout.settingsTutorialSheetHeight(300), 360);
  const index = readFileSync(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  assert.match(index, /private settingsSheetIsTutorialWide\(\): boolean \{\s*return this\.bp\(\) !== 'sm' &&/);
  assert.match(index, /settingsTutorialSheetWidth\(this\.bp\(\), this\.settingsViewportWidth\)/);
  const release = readFileSync(new URL('../../entry/src/main/ets/components/guide/ReleaseShowcase.ets', import.meta.url), 'utf8');
  assert.match(release, /const SPLIT_LAYOUT_MIN_WIDTH: number = 680;/);
  assert.match(release, /if \(this\.split\(\)\) \{\s*this\.splitBody\(\)/);
  const intro = readFileSync(new URL('../../entry/src/main/ets/components/guide/AppIntroShowcase.ets', import.meta.url), 'utf8');
  // Pad 分栏：只保留一套可点按的分段进度，支持左右滑动；最后一页滑动不会直接完成。
  assert.match(intro, /\.onClick\(\(\): void => \{ this\.jump\(at\); \}\)/);
  assert.match(intro, /PanGesture\(\{ direction: PanDirection\.Horizontal/);
  assert.match(intro, /offsetX < -SWIPE_PAGE_DISTANCE && !this\.last\(\)/);
  const wideBody = intro.slice(intro.indexOf('@Builder private wideBody()'), intro.indexOf('build() {'));
  assert.doesNotMatch(wideBody, /this\.dots\(\)/);
});
