/**
 * GuideContentRegistry.ets — 操作引导中心的唯一内容源。
 *
 * 每篇引导只回答三件事：功能在哪里、按哪几步操作、需要注意什么。
 * 设置 → 教程 中的「操作引导中心」「使用教程」「网络加速教程」「访问 Steam Workshop」都从这里按分类展开。
 * 步骤文字必须与界面上的真实按钮和位置一致；改界面时同步改这里（测试会校验结构）。
 */

/** 引导分类：开始、网络加速、Workshop、Steam 账号、存储。 */
export type GuideCategory = 'start' | 'proxy' | 'workshop' | 'steam' | 'storage';

/** 「全部」不是真正的分类，只用于筛选。 */
export const GUIDE_CATEGORY_ALL: string = 'all';

export interface GuideCategoryOption {
  id: string;
  label: string;
  /** SF 符号名，由 GuideStyle.guideSymbol 映射为系统图标。 */
  symbol: string;
  /** 分类主色（#RRGGBB），用于图标底色与选中态。 */
  hue: string;
}

export interface GuideLesson {
  id: string;
  category: GuideCategory;
  title: string;
  summary: string;
  /** 功能入口，如「设置 → 网络加速」；没有单一入口时为空串。 */
  path: string;
  /** 按顺序排列的操作步骤。 */
  steps: string[];
  /** 需要注意的事项；没有时为空串。 */
  note: string;
  /** 搜索用关键词，与标题、摘要一起匹配。 */
  keywords: string[];
}

const GUIDE_CATEGORY_OPTIONS: GuideCategoryOption[] = [
  { id: GUIDE_CATEGORY_ALL, label: '全部', symbol: 'list_bullet', hue: '#5B8CFF' },
  { id: 'start', label: '开始', symbol: 'play_circle_fill', hue: '#1FB89A' },
  { id: 'proxy', label: '网络加速', symbol: 'bolt_fill', hue: '#F5A623' },
  { id: 'workshop', label: 'Workshop', symbol: 'picture_fill', hue: '#9B5DE5' },
  { id: 'steam', label: 'Steam 账号', symbol: 'gamecontroller_fill', hue: '#3A7BFF' },
  { id: 'storage', label: '存储', symbol: 'folder_fill', hue: '#FF7A45' },
];

const GUIDE_LESSONS: GuideLesson[] = [
  {
    id: 'start-discover',
    category: 'start',
    title: '发现与预览壁纸',
    summary: '浏览 Steam Workshop 壁纸，搜索关键词或按类型筛选。',
    path: '底部「发现」',
    steps: [
      '在发现页上下滑动浏览，或点顶部搜索框输入关键词。',
      '点右上角「全部」可以按类型筛选。',
      '点开卡片进入详情，查看预览、作者和说明。',
    ],
    note: '发现页与搜索直接访问 Steam Workshop 的公开页面，不依赖后端服务。',
    keywords: ['发现', '搜索', '筛选', '详情', '预览'],
  },
  {
    id: 'start-import',
    category: 'start',
    title: '导入本地壁纸',
    summary: '把图片、视频、HTML 或 Workshop zip 放进本地库。',
    path: '底部「下载」→「导入本地壁纸或 Workshop zip」',
    steps: [
      '打开下载页，点「导入本地壁纸或 Workshop zip」。',
      '在系统文件选择器里选择文件，一次最多 5 个。',
      '导入完成后，文件会出现在本地库中，可以预览或删除。',
    ],
    note: '支持图片、GIF、WebP、MP4 / MOV / M4V / MKV / TS / WebM 视频、HTML 和 Workshop zip；视频能否播放取决于本机解码能力。',
    keywords: ['导入', '本地', 'zip', '图片', '视频', 'HTML'],
  },
  {
    id: 'start-apply',
    category: 'start',
    title: '设为系统壁纸',
    summary: '从本地库调整构图，保存图片后在图库中设置壁纸。',
    path: '下载页 → 本地库 → 点开壁纸',
    steps: [
      '在本地库中点开一项，进入预览页。',
      '拖动调整构图，双指缩放；可切换桌面或锁屏构图参考。',
      '点「前往设置壁纸」，保存图片后打开图库，在菜单中选择设为壁纸。',
    ],
    note: '保存和打开图库不代表已设置壁纸，请在图库完成最后确认。',
    keywords: ['应用', '设为壁纸', '裁切', '锁屏', '系统壁纸'],
  },
  {
    id: 'start-personalize',
    category: 'start',
    title: '个性化外观',
    summary: '切换浅色、深色或跟随系统，调整主题色和卡片图片。',
    path: '设置 → 个性化',
    steps: [
      '展开「个性化」卡片。',
      '在「外观」里选择浅色、深色或跟随系统。',
      '点「主题色」选择颜色；「卡片图片」可选完整或铺满。',
    ],
    note: '环境光效与 Steam 背景沉浸开关也在这张卡片里，可随时关闭。',
    keywords: ['主题', '深色', '浅色', '颜色', '卡片', '环境光', '背景'],
  },
  {
    id: 'proxy-subscription',
    category: 'proxy',
    title: '添加代理订阅',
    summary: '导入你自备的订阅链接，应用解析其中的节点。',
    path: '设置 → 网络加速 → 添加订阅',
    steps: [
      '展开「网络加速」卡片，点「添加订阅」。',
      '填写名称，粘贴你的订阅链接并确认。',
      '应用下载并解析订阅，节点会出现在节点列表中。',
    ],
    note: '订阅链接只保存在本机，不会写入日志。',
    keywords: ['订阅', '链接', '导入', '节点'],
  },
  {
    id: 'proxy-speed',
    category: 'proxy',
    title: '测速并选择节点',
    summary: '一次测完全部节点的延迟，选择响应快的线路。',
    path: '设置 → 网络加速 → 当前节点',
    steps: [
      '点「当前节点」打开节点列表。',
      '点「全部测速」，等待结果出现。',
      '选中一个节点，点「使用此节点」。',
    ],
    note: '超时或异常的节点不会被推荐，可以换一个再试。',
    keywords: ['测速', '节点', '延迟', '选择'],
  },
  {
    id: 'proxy-enable',
    category: 'proxy',
    title: '开启应用内加速',
    summary: '只让本应用的请求经过所选节点。',
    path: '设置 → 网络加速',
    steps: [
      '确认已经选好节点。',
      '打开「加速」开关，卡片会显示当前节点和延迟。',
      '不需要时关闭开关即可停止。',
    ],
    note: '加速只作用于本应用，不修改系统代理，也不影响其他应用的网络。',
    keywords: ['加速', '开关', '代理', '系统'],
  },
  {
    id: 'proxy-troubleshoot',
    category: 'proxy',
    title: '节点连不上怎么办',
    summary: '按顺序排查，多数情况换节点或重新测速就能解决。',
    path: '设置 → 网络加速',
    steps: [
      '在「管理订阅」中确认订阅仍在，且节点数量不为 0。',
      '点「全部测速」，排除超时的节点。',
      '换一个延迟低的节点，重新开启加速。',
    ],
    note: '订阅会按设定周期自动刷新，也可以在「管理订阅」中手动刷新。',
    keywords: ['连不上', '超时', 'DNS', '失败', '异常', '刷新'],
  },
  {
    id: 'workshop-direct',
    category: 'workshop',
    title: '直接浏览 Workshop',
    summary: '首页、搜索和详情默认直连 Steam Workshop 公开页面。',
    path: '底部「发现」',
    steps: [
      '打开发现页即可浏览，无需登录。',
      '网络受限时，先开启应用内加速，再下拉刷新。',
    ],
    note: '发现页与搜索不依赖后端服务。',
    keywords: ['直连', '浏览', '访问', 'Workshop'],
  },
  {
    id: 'workshop-source',
    category: 'workshop',
    title: '更换 Workshop 访问源',
    summary: '国内网络受限时，可以改用你信任的镜像或自建反代地址。',
    path: '设置 → 内容与来源 → Workshop 访问源',
    steps: [
      '展开「内容与来源」卡片，点「Workshop 访问源」。',
      '填入你信任的镜像或反代地址并保存。',
      '回到发现页下拉刷新。',
    ],
    note: '只填写你自己信任的地址；地址错误会导致列表加载失败，改回默认地址即可恢复。',
    keywords: ['访问源', '镜像', '反代', '国内', '网络'],
  },
  {
    id: 'workshop-filter',
    category: 'workshop',
    title: '只显示大众级内容',
    summary: '打开开关后，发现页与搜索会隐藏高分级壁纸。',
    path: '设置 → 内容与来源',
    steps: [
      '展开「内容与来源」卡片。',
      '打开「仅显示大众级内容」开关。',
      '回到发现页刷新，列表会按新设置重新加载。',
    ],
    note: '这个开关只过滤公开 Workshop 中的高分级内容。',
    keywords: ['分级', '过滤', '大众级', '高分级'],
  },
  {
    id: 'workshop-backend',
    category: 'workshop',
    title: '部署自己的后端',
    summary: '让 AI 帮你在境外服务器上部署，用自己的 Steam 账号下载壁纸原件。',
    path: '设置 → 教程 → 部署自己的后端',
    steps: [
      '准备一台境外服务器，系统为 Ubuntu 24.04，并放行 80 和 443 端口。',
      '复制教程里的提示词，和部署包一起发给电脑上的 AI 助手，按它的提示操作。',
      '用 Steam 手机 App 扫码登录，再把 AI 返回的两行接口信息粘贴到最后一步。',
    ],
    note: '应用不收集服务器地址、账号或密钥。任何时候都不要把 Steam 密码发给 AI。',
    keywords: ['后端', '服务器', '部署', '原件', '下载', 'AI'],
  },
  {
    id: 'steam-login',
    category: 'steam',
    title: '登录 Steam',
    summary: '登录后可以查看订阅、收藏和已购买的内容。',
    path: '设置 → 顶部「Steam 账号」卡片',
    steps: [
      '点击设置顶部的「Steam 账号」卡片。',
      '在弹出的 Steam 官方登录页输入账号、密码或扫码。',
      '登录成功后，账号卡片会显示你的名称和头像。',
    ],
    note: '密码只在 Steam 官方登录页输入；登录状态留在本机，后端不会接收 Cookie 或 Token。',
    keywords: ['登录', '账号', 'Steam', '扫码'],
  },
  {
    id: 'steam-library',
    category: 'steam',
    title: '查看订阅、收藏与已购买',
    summary: '登录后，在 Steam 账号面板中进入对应列表。',
    path: '设置 → Steam 账号',
    steps: [
      '打开 Steam 账号面板。',
      '选择「订阅」「收藏」或「已购买」。',
      '列表加载后，点开壁纸即可查看详情。',
    ],
    note: '列表需要能访问 Steam 社区；加载较慢时可以稍等，或点「重试」。',
    keywords: ['订阅', '收藏', '已购买', '列表'],
  },
  {
    id: 'steam-logout',
    category: 'steam',
    title: '退出 Steam 账号',
    summary: '清除本机保存的 Steam 登录状态。',
    path: '设置 → Steam 账号',
    steps: [
      '打开 Steam 账号面板，点「退出登录」。',
      '在确认弹窗中点「退出」即可完成。',
    ],
    note: '退出只清除本机的登录状态，不会改变你在 Steam 上的账号。',
    keywords: ['退出', '登出', '清除'],
  },
  {
    id: 'storage-usage',
    category: 'storage',
    title: '查看存储占用',
    summary: '本地库和原始包缓存分别统计占用空间。',
    path: '设置 → 存储',
    steps: [
      '展开「存储」卡片，查看两项占用。',
      '需要整理时，点「打开下载页管理本地壁纸和原始包」。',
    ],
    note: '设置页会显示当前的上限；超过上限时，应用会清理最久未访问的旧缓存。',
    keywords: ['占用', '空间', '缓存', '上限'],
  },
  {
    id: 'storage-expand',
    category: 'storage',
    title: '扩大本地库上限',
    summary: '空间够用时可以调高本地库上限，减少清理。',
    path: '下载页 → 扩容',
    steps: [
      '打开下载页，点「扩容」。',
      '在「本地库空间上限」中选择新的容量。',
    ],
    note: '缓存上限不影响分享接收和手动导入。这些壁纸占用设备空间，需手动删除。缓存不足时只会自动清理可回收的预览图。',
    keywords: ['扩容', '上限', '容量', '本地库'],
  },
  {
    id: 'storage-delete',
    category: 'storage',
    title: '删除本地壁纸',
    summary: '不需要的副本可以在本地库中删除。',
    path: '下载页 → 本地库',
    steps: [
      '在本地库中找到要删除的壁纸。',
      '点卡片右上角的删除按钮即可删除。',
    ],
    note: '删除只影响应用内的副本，不会删除 Steam 上的内容。',
    keywords: ['删除', '清理', '本地壁纸'],
  },
];

/** 分类筛选项，顺序即界面顺序。 */
export function guideCategoryOptions(): GuideCategoryOption[] {
  return GUIDE_CATEGORY_OPTIONS.slice();
}

export function guideCategoryLabel(category: string): string {
  for (let i = 0; i < GUIDE_CATEGORY_OPTIONS.length; i++) {
    if (GUIDE_CATEGORY_OPTIONS[i].id === category) {
      return GUIDE_CATEGORY_OPTIONS[i].label;
    }
  }
  return '';
}

/** 分类的展示信息；未知分类回退到「全部」。 */
export function guideCategoryOption(category: string): GuideCategoryOption {
  for (let i = 0; i < GUIDE_CATEGORY_OPTIONS.length; i++) {
    if (GUIDE_CATEGORY_OPTIONS[i].id === category) {
      return GUIDE_CATEGORY_OPTIONS[i];
    }
  }
  return GUIDE_CATEGORY_OPTIONS[0];
}

/** 某个分类的引导；「全部」返回所有引导。 */
export function guideLessonsFor(category: string): GuideLesson[] {
  const result: GuideLesson[] = [];
  for (let i = 0; i < GUIDE_LESSONS.length; i++) {
    if (category === GUIDE_CATEGORY_ALL || GUIDE_LESSONS[i].category === category) {
      result.push(GUIDE_LESSONS[i]);
    }
  }
  return result;
}

/** 搜索：忽略大小写，匹配标题、摘要、关键词与步骤文字；可选翻译回调支持英文搜索。 */
export function guideLessonsMatching(query: string, translate?: (text: string) => string): GuideLesson[] {
  const needle: string = query.trim().toLowerCase();
  if (needle.length === 0) {
    return guideLessonsFor(GUIDE_CATEGORY_ALL);
  }
  const result: GuideLesson[] = [];
  for (let i = 0; i < GUIDE_LESSONS.length; i++) {
    if (guideLessonMatches(GUIDE_LESSONS[i], needle, translate)) {
      result.push(GUIDE_LESSONS[i]);
    }
  }
  return result;
}

export function guideLessonCount(): number {
  return GUIDE_LESSONS.length;
}

function guideTextMatches(text: string, needle: string, translate?: (value: string) => string): boolean {
  if (text.toLowerCase().indexOf(needle) >= 0) {
    return true;
  }
  if (translate !== undefined) {
    const translated: string = translate(text);
    if (translated !== text && translated.toLowerCase().indexOf(needle) >= 0) {
      return true;
    }
  }
  return false;
}

function guideLessonMatches(lesson: GuideLesson, needle: string, translate?: (value: string) => string): boolean {
  if (guideTextMatches(lesson.title, needle, translate) || guideTextMatches(lesson.summary, needle, translate)) {
    return true;
  }
  if (lesson.path.length > 0 && guideTextMatches(lesson.path, needle, translate)) {
    return true;
  }
  if (lesson.note.length > 0 && guideTextMatches(lesson.note, needle, translate)) {
    return true;
  }
  for (let i = 0; i < lesson.keywords.length; i++) {
    if (guideTextMatches(lesson.keywords[i], needle, translate)) {
      return true;
    }
  }
  for (let i = 0; i < lesson.steps.length; i++) {
    if (guideTextMatches(lesson.steps[i], needle, translate)) {
      return true;
    }
  }
  return false;
}
