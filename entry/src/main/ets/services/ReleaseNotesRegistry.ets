/**
 * ReleaseNotesRegistry.ets — 版本更新日志（「新功能」列表）的唯一内容源，最新版本在前。
 *
 * APP_RELEASE_VERSION 必须与 AppScope/app.json5 的 versionName 一致（测试校验）。
 * 图标以 SF 符号名保存，界面里映射为 $r('sys.symbol.<name>')，这样内容可以在 Node 中校验。
 */

/** 当前应用版本：设置页「版本」与日志页顶部显示它。 */
export const APP_RELEASE_VERSION: string = '1.0.4';

/** 标签文字：新功能 / 改进 / 修复 / 即将推出。 */
export const RELEASE_NOTE_TAGS: string[] = ['新功能', '改进', '修复', '即将推出'];

export interface ReleaseNotePage {
  id: string;
  /** SF 符号名，例如 magnifyingglass。 */
  symbol: string;
  title: string;
  desc: string;
  tag: string;
  /** 展开后逐条显示的详情；为空时卡片不可展开。 */
  points?: string[];
}

export interface ReleaseNote {
  version: string;
  /** 版本的一句话概括，显示在「新功能」标题下方。 */
  headline: string;
  items: ReleaseNotePage[];
}

const RELEASE_NOTES: ReleaseNote[] = [
  {
    version: '1.0.4',
    headline: '新增桌面动态卡片，网页壁纸直接打开。',
    items: [
      { id: 'rn104-card', symbol: 'list_bullet', tag: '新功能', title: '新增桌面动态卡片',
        desc: '把视频作品放进桌面卡片循环播放，在“更多导出”里制作。' },
      { id: 'rn104-web', symbol: 'magnifyingglass', tag: '改进', title: '网页壁纸点开就能看',
        desc: '直接全屏运行并可联网，不再先弹出提示。' },
      { id: 'rn104-focus', symbol: 'play_circle_fill', tag: '改进', title: '页面切换像镜头对焦',
        desc: '旧页面柔和化开，新页面渐渐清晰；详情页不再先闪白。' },
      { id: 'rn104-server', symbol: 'arrow_down_to_line', tag: '新功能', title: '管理自己的后端',
        desc: '查看 Steam 登录、服务器空间和已存作品，下载进度也更准确。' },
      { id: 'rn104-library', symbol: 'magnifyingglass', tag: '修复', title: '搜索和本地筛选',
        desc: '输入新关键词后忽略旧响应。按实际帧信息识别动图，支持按类型筛选。' },
      { id: 'rn104-transfer', symbol: 'arrow_down_to_line', tag: '修复', title: '大文件传输与保存',
        desc: '分享接收和手动导入按设备可用空间保存。分享包仍受 ZIP32 格式限制。' },
    ],
  },
  {
    version: '1.0.3',
    headline: '在发现页直接打开作品，分组浏览 Steam 订阅与收藏，也能从自托管服务获取已获授权的原件。',
    items: [
      { id: 'rn103-open', symbol: 'magnifyingglass', tag: '新功能', title: '用链接或编号打开作品',
        desc: '在发现页粘贴 Steam 创意工坊作品链接或输入编号，点「打开作品」即可查看详情。',
        points: ['详情页可以打开 Steam 官方页面。使用自选浏览源时，也可单独前往该来源查看。'] },
      { id: 'rn103-library', symbol: 'list_bullet', tag: '改进', title: '订阅与收藏可以继续翻页',
        desc: '作品较多时，点「继续读取」查看下一组，点「返回开头」回到第一组。',
        points: ['批量加载作品标题和封面，减少只显示编号的卡片。',
          '下一组加载期间仍可查看当前列表，首页离线缓存会保留。'] },
      { id: 'rn103-offline', symbol: 'wifi_slash', tag: '修复', title: '离线时显示对应的搜索结果',
        desc: '修复切换浏览源、筛选或排序后，离线时可能显示旧列表的问题。',
        points: ['上次联网查询确实没有匹配作品时，离线页也会说明这一结果。'] },
      { id: 'rn103-original', symbol: 'arrow_down_to_line', tag: '改进', title: '自托管原件下载与导入',
        desc: '在「设置 → 内容与来源」配置自托管 Workshop 服务，详情页会显示原件是否可获取。',
        points: ['服务开启分发后，即使下载器离线，也可获取服务中已有的授权 ZIP。',
          '修复原件 ZIP 已下载，但声明为图片的静态项目无法导入本地库的问题。'] },
      { id: 'rn103-export', symbol: 'picture_fill', tag: '改进', title: '改善 HDR 视频与照片导出',
        desc: '改进 HDR 视频转 SDR 实况的画面处理，修正部分照片导出后旋转或镜像方向错误的问题。',
        points: ['导出完成后可查看成品的实际分辨率和音轨信息。'] },
      { id: 'rn103-receive', symbol: 'folder_fill', tag: '修复', title: '从编辑器返回后接收分享',
        desc: '在编辑壁纸时收到分享包，返回下载页后会显示导入确认框。' },
    ],
  },
  {
    version: '1.0.2',
    headline: '画布方向交给你来选，新增近无损输出、本机能力探测与应用市场评分；动态壁纸目前仍只在麒麟 9020 及以下的 Pad 上确认可用。',
    items: [
      { id: 'rn102-orientation', symbol: 'picture_fill', tag: '新功能', title: '画布方向自己选',
        desc: '动态壁纸编辑页新增「画布方向」：自动、竖向、横向。折叠屏展开或横屏使用时，也能生成横向壁纸。',
        points: ['自动：手机按竖向，Pad 与鸿蒙电脑跟随当前屏幕', '竖向 / 横向：不论设备类型，按你的选择生成', '选择会被记住，下次打开沿用'] },
      { id: 'rn102-quality', symbol: 'picture_fill', tag: '新功能', title: '输出画质：近无损 / 一般压缩',
        desc: '动态壁纸转换新增「输出画质」，默认近无损：按屏幕原生分辨率和更高码率生成，画面更清晰。',
        points: ['近无损：屏幕原生分辨率、高码率，文件更大', '一般压缩：常规分辨率与码率，文件更小、兼容性最好',
          '选择会被记住；视频编码无法做到数学意义上的无损，因此称为近无损'] },
      { id: 'rn102-probe', symbol: 'checkmark_shield_fill', tag: '新功能', title: '本机能力探测',
        desc: '引导中会在应用内播放一张测试动态照片（不保存到图库、不改动壁纸），再确认系统是否会对动态照片做实况处理。',
        points: ['能播放、且系统不做实况处理：与麒麟 9020 及以下 Pad 一致，开放长周期动态壁纸', '会做实况处理：使用兼容版，避免生成后退回静态',
          '已检测过的设备升级后会补测一次'] },
      { id: 'rn102-rating', symbol: 'star_fill', tag: '新功能', title: '去应用市场评分',
        desc: '设置 → 关于 新增「去应用市场评分」，喜欢的话欢迎给我们一个好评。' },
      { id: 'rn102-visual', symbol: 'wand_and_stars', tag: '改进', title: '引导与更新说明焕新',
        desc: '新用户介绍、本机能力探测和更新说明重新设计，切页、入场与按钮反馈更顺滑。',
        points: ['Pad 上更新日志改为左右分栏，一屏看到版本概览与全部条目', '快速认识与网络加速教程可点按进度条跳页、左右滑动翻页',
          '操作引导中心的分类带图标与数量，搜索框可一键清除'] },
      { id: 'rn102-chip-limit', symbol: 'exclamationmark_triangle_fill', tag: '改进', title: '动态壁纸适配范围',
        desc: '长周期动态壁纸目前仍只在麒麟 9020 及以下芯片的 Pad 上确认正常；我们仍在尝试绕开更多设备的限制。' },
    ],
  },
  {
    version: '1.0.1',
    headline: '动态壁纸目前仅在麒麟 9020 及以下的 Pad 上确认可用；我们正在尝试绕开更多设备的限制。',
    items: [
      { id: 'rn101-chip-limit', symbol: 'exclamationmark_triangle_fill', tag: '改进', title: '动态壁纸适配范围说明',
        desc: '长周期动态壁纸目前仅在搭载麒麟 9020 及以下芯片的 Pad 上确认正常；更新芯片的 Pad 可能退回静态或无法循环。',
        points: ['麒麟 9020 及以下芯片的 Pad：可正常使用长周期、高帧率动态壁纸', '更新芯片的 Pad：系统处理方式不同，可能退回静态或只播放一次',
          '手机仍为兼容版，鸿蒙电脑筹备中'] },
      { id: 'rn101-workaround', symbol: 'arrow_clockwise', tag: '即将推出', title: '尝试绕开更多设备的限制',
        desc: '我们正在尝试可能的办法，让更新芯片的 Pad、手机与鸿蒙电脑也能使用动态壁纸，有进展会在更新说明中告知。',
        points: ['逐项排查系统对动态照片的处理差异', '验证可行后随版本更新开放', '暂时无法承诺具体时间与机型'] },
    ],
  },
  {
    version: '1.0.0',
    headline: '动态壁纸先向通过检测的 Pad 开放；手机正在探索，鸿蒙电脑筹备中。',
    items: [
      { id: 'rn-motion-pad', symbol: 'play_circle_fill', tag: '新功能', title: '动态壁纸先向 Pad 开放',
        desc: '通过设备能力检测的 Pad 可使用 30/60fps 长周期动态壁纸。',
        points: ['30fps / 60fps 长时长输出，单轮最长 5 分钟',
          '手机提供兼容版，鸿蒙电脑筹备中'] },
      { id: 'rn-capability', symbol: 'checkmark_shield_fill', tag: '新功能', title: '设备能力检测',
        desc: '首次打开自动检测，结果随更新保留；可在设置中重新检测、实测或强制打开。',
        points: ['新装或升级后自动检测一次', '设置 → 动态壁纸能力 可重新检测或实测设为壁纸', '强制打开只放开功能，不改变检测结果'] },
      { id: 'rn-motion-layout', symbol: 'picture_fill', tag: '改进', title: '实况照片转换页重排',
        desc: 'Pad 横屏按片段、画面与输出分组，生成按钮固定在右下角。' },
      { id: 'rn-rename', symbol: 'paintpalette_fill', tag: '改进', title: '更名为 Waleno',
        desc: '应用名称更新为 Waleno，版本号为 1.0.0。静态图片调整构图后，保存到图库确认设置壁纸。' },
      { id: 'rn-phone-motion', symbol: 'exclamationmark_triangle_fill', tag: '即将推出', title: '手机动态壁纸探索',
        desc: '手机系统会限制动态照片帧数，目前提供兼容版，我们仍在探索更好的方案。' },
      { id: 'rn-pc-motion', symbol: 'cloud_fill', tag: '即将推出', title: '鸿蒙电脑适配筹备',
        desc: '我们还没有鸿蒙电脑测试机，正在筹备购置后再适配。' },
      { id: 'rn-discover', symbol: 'magnifyingglass', tag: '新功能', title: '发现与预览',
        desc: '浏览 Steam Workshop 壁纸，支持搜索和类型筛选，详情页可预览。' },
      { id: 'rn-local', symbol: 'folder_fill', tag: '新功能', title: '本地库与设为壁纸',
        desc: '导入图片、GIF、WebP、视频、HTML 与 Workshop zip，图片调整构图后可保存到图库，再确认设置壁纸。' },
      { id: 'rn-proxy', symbol: 'bolt_fill', tag: '新功能', title: '应用内网络加速',
        desc: '导入订阅、测速选择节点，只加速本应用的请求，不修改系统代理。',
        points: ['选择节点面板顶部即可全部测速', '点选节点立即保存并切换，无需再确认', '不修改系统代理，也不提供系统级 VPN'] },
      { id: 'rn-steam', symbol: 'person_fill', tag: '新功能', title: 'Steam 账号',
        desc: '登录后可查看订阅、收藏与已购买内容，凭据只保存在本机。' },
      { id: 'rn-guide', symbol: 'doc_plaintext', tag: '新功能', title: '操作引导中心',
        desc: '按功能查找入口和步骤，支持搜索与分类。' },
      { id: 'rn-settings', symbol: 'paintpalette_fill', tag: '改进', title: '设置页分组',
        desc: '设置分组可折叠，收起时显示当前设置的摘要，每组独立展开。' },
      { id: 'rn-steam-bg', symbol: 'gamecontroller_fill', tag: '改进', title: 'Steam 背景沉浸',
        desc: '账号面板可用 Steam 资料背景作底图，在「个性化」中开启，默认关闭。' },
      { id: 'rn-dns', symbol: 'arrow_clockwise', tag: '改进', title: '节点解析更稳',
        desc: '节点域名按订阅提供的 DNS 策略解析，测速更快，结果更稳定。' },
      { id: 'rn-fix-sub', symbol: 'exclamationmark_triangle_fill', tag: '修复', title: '订阅与收藏加载',
        desc: '列表加载超时后不再空白，并提供重试入口。' },
      { id: 'rn-fix-refresh', symbol: 'arrow_clockwise', tag: '修复', title: '搜索页下拉刷新',
        desc: '刷新结束后指示器会正常收起。' },
      { id: 'rn-fix-dns', symbol: 'wifi_slash', tag: '修复', title: 'DNS 失败与假 IP',
        desc: '修复大量节点因 DNS 失败或假 IP 结果而超时的问题。' },
      { id: 'rn-fix-theme', symbol: 'moon_fill', tag: '修复', title: '跟随系统深浅色',
        desc: '系统按时间自动切换深色后，回到应用不再出现深浅混杂的界面。' },
      { id: 'rn-fix-sheet', symbol: 'list_bullet', tag: '修复', title: 'Pad 与电脑弹窗',
        desc: '选择节点和设置页顶部在 Pad 与电脑上不再被截断或出现色块。' },
    ],
  },
];

/** 全部版本，最新在前。 */
export function releaseNotes(): ReleaseNote[] {
  return RELEASE_NOTES.slice();
}

/** 指定版本的日志；没有记录时返回 undefined。 */
export function releaseNoteFor(version: string): ReleaseNote | undefined {
  for (let i = 0; i < RELEASE_NOTES.length; i++) {
    if (RELEASE_NOTES[i].version === version) {
      return RELEASE_NOTES[i];
    }
  }
  return undefined;
}
