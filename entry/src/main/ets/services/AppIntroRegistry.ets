/**
 * AppIntroRegistry.ets — 「快速认识应用」与「网络加速教程」的逐页内容源（参照 RemoteDesktop 的快速认识）。
 *
 * 每一页只讲一件事：是什么、在哪里、怎么做。图标以 SF 符号名保存，界面里映射为系统资源。
 * 页面里的入口与按钮名称必须与界面一致（测试会校验引用的界面文字）。
 */

export interface AppIntroPage {
  id: string;
  /** 小标签，例如「开始」「本地库」。 */
  tag: string;
  /** SF 符号名。 */
  symbol: string;
  /** 页面主色（#RRGGBB），用于图标、圆点与进度条。 */
  hue: string;
  title: string;
  desc: string;
  /** 三条要点，按顺序编号。 */
  points: string[];
}

const USAGE_PAGES: AppIntroPage[] = [
  {
    id: 'intro-discover', tag: '开始', symbol: 'magnifyingglass', hue: '#3BA7FF',
    title: '发现壁纸',
    desc: '首页直接浏览 Steam Workshop 的公开壁纸，无需登录。',
    points: ['上下滑动浏览，或在顶部搜索框输入关键词', '右上角「全部」可以按类型筛选', '点开卡片查看预览、作者与说明'],
  },
  {
    id: 'intro-local', tag: '本地库', symbol: 'folder_fill', hue: '#7B61FF',
    title: '导入本地壁纸',
    desc: '图片、视频、HTML 和 Workshop zip 都可以放进本地库。',
    points: ['下载页点「导入本地壁纸或 Workshop zip」', '一次最多选择 5 个文件', '本地库可预览、删除，超出上限会清理最久未访问的项目'],
  },
  {
    id: 'intro-apply', tag: '设置壁纸', symbol: 'picture_fill', hue: '#00B8A9',
    title: '设为系统壁纸',
    desc: '调整预览构图，保存图片后在图库确认设置壁纸。',
    points: ['在本地库中点开一项，进入预览页', '拖动调整位置，双指缩放画面', '点「前往设置壁纸」，保存图片后打开图库，在菜单中选择设为壁纸'],
  },
  {
    id: 'intro-motion', tag: '动态壁纸', symbol: 'play_circle_fill', hue: '#E25B8A',
    title: '动态壁纸',
    desc: '动态效果取决于系统和应用位置。',
    points: ['MLR-AL10 曾在亮屏后播放长片段，片尾未自动重播。其他机型请实测。',
      '建议先试兼容短片。60 帧是兼容档总帧数上限。',
      '编辑页可选「画布方向」：自动、竖向或横向，折叠屏展开时也能生成横向壁纸'],
  },
  {
    id: 'intro-personalize', tag: '个性化', symbol: 'paintpalette_fill', hue: '#FF8A3D',
    title: '个性化外观',
    desc: '浅色、深色或跟随系统，主题色和卡片图片都可以调整。',
    points: ['设置 → 展开「个性化」', '「主题色」选择喜欢的颜色', '「卡片图片」可选完整或铺满'],
  },
  {
    id: 'intro-proxy', tag: '网络加速', symbol: 'bolt_fill', hue: '#F5A524',
    title: '应用内加速',
    desc: '只让本应用的请求经过所选节点，不修改系统代理。',
    points: ['添加你自备的订阅链接', '测速后选择延迟低的节点', '打开「加速」开关即可生效'],
  },
  {
    id: 'intro-privacy', tag: '数据与边界', symbol: 'lock_shield_fill', hue: '#30A46C',
    title: '数据留在本机',
    desc: 'Steam 登录状态与订阅链接只保存在本机，后端不接收 Cookie 或 Token。',
    points: ['密码只在 Steam 官方登录页输入', '订阅链接不会写入日志', '退出 Steam 账号会清除本机登录状态'],
  },
  {
    id: 'intro-probe', tag: '本机能力', symbol: 'checkmark_shield_fill', hue: '#00B8A9',
    title: '先探测这台设备',
    desc: '引导会接着在应用内播放一张测试动态照片，不保存到图库，也不改动当前壁纸。',
    points: ['确认系统能否播放动态照片', '仅验证应用内播放',
      '仅为编辑建议，系统效果请分别实测。'],
  },
];

const PROXY_PAGES: AppIntroPage[] = [
  {
    id: 'proxy-step-subscription', tag: '第 1 步', symbol: 'arrow_down_to_line', hue: '#F5A524',
    title: '添加订阅',
    desc: '导入你自备的代理订阅，应用会解析其中的节点。',
    points: ['设置 → 展开「网络加速」', '点「添加订阅」，填写名称并粘贴链接', '节点会出现在节点列表中'],
  },
  {
    id: 'proxy-step-speed', tag: '第 2 步', symbol: 'list_bullet', hue: '#3BA7FF',
    title: '测速选节点',
    desc: '一次测完全部节点，选择延迟低、可用的线路。',
    points: ['点「当前节点」打开节点列表', '点「全部测速」等待结果出现', '选中节点后点「使用此节点」'],
  },
  {
    id: 'proxy-step-enable', tag: '第 3 步', symbol: 'bolt_fill', hue: '#7B61FF',
    title: '开启加速',
    desc: '打开开关后，只有本应用的请求经过所选节点。',
    points: ['卡片会显示当前节点与延迟', '不需要时关闭开关即可停止', '不修改系统代理，不影响其他应用'],
  },
  {
    id: 'proxy-step-trouble', tag: '排查', symbol: 'wifi_slash', hue: '#E2557B',
    title: '连不上怎么办',
    desc: '多数情况换一个节点，或重新测速即可解决。',
    points: ['在「管理订阅」中确认订阅仍然存在', '点「全部测速」，排除超时的节点', '订阅会按周期自动刷新，也可以手动刷新'],
  },
];

/** 「快速认识应用」的页面。 */
export function appIntroUsagePages(): AppIntroPage[] {
  return USAGE_PAGES.slice();
}

/** 「网络加速教程」的页面。 */
export function appIntroProxyPages(): AppIntroPage[] {
  return PROXY_PAGES.slice();
}
