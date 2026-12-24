/**
 * GuideStyle.ets — 引导页（快速认识、网络加速教程、新功能列表）共用的图标映射与颜色工具。
 *
 * 注册表里只保存 SF 符号名；这里统一映射为系统资源，并列出项目中实际使用的符号。
 */

/** SF 符号名 → 系统资源。未知名称回退到信息图标。 */
export function guideSymbol(name: string): Resource {
  if (name === 'magnifyingglass') { return $r('sys.symbol.magnifyingglass'); }
  if (name === 'folder_fill') { return $r('sys.symbol.folder_fill'); }
  if (name === 'picture_fill') { return $r('sys.symbol.picture_fill'); }
  if (name === 'paintpalette_fill') { return $r('sys.symbol.paintpalette_fill'); }
  if (name === 'bolt_fill') { return $r('sys.symbol.bolt_fill'); }
  if (name === 'lock_shield_fill') { return $r('sys.symbol.lock_shield_fill'); }
  if (name === 'arrow_down_to_line') { return $r('sys.symbol.arrow_down_to_line'); }
  if (name === 'list_bullet') { return $r('sys.symbol.list_bullet'); }
  if (name === 'wifi_slash') { return $r('sys.symbol.wifi_slash'); }
  if (name === 'arrow_clockwise') { return $r('sys.symbol.arrow_clockwise'); }
  if (name === 'doc_plaintext') { return $r('sys.symbol.doc_plaintext'); }
  if (name === 'person_fill') { return $r('sys.symbol.person_fill'); }
  if (name === 'gamecontroller_fill') { return $r('sys.symbol.gamecontroller_fill'); }
  if (name === 'exclamationmark_triangle_fill') { return $r('sys.symbol.exclamationmark_triangle_fill'); }
  if (name === 'cloud_fill') { return $r('sys.symbol.cloud_fill'); }
  if (name === 'checkmark_shield_fill') { return $r('sys.symbol.checkmark_shield_fill'); }
  if (name === 'play_circle_fill') { return $r('sys.symbol.play_circle_fill'); }
  if (name === 'star_fill') { return $r('sys.symbol.star_fill'); }
  if (name === 'moon_fill') { return $r('sys.symbol.moon_fill'); }
  if (name === 'wand_and_stars') { return $r('sys.symbol.wand_and_stars'); }
  return $r('sys.symbol.info_circle_fill');
}

/** 标签颜色：新功能跟随应用主题色，其余使用固定语义色。 */
export function guideTagColor(tag: string, accent: string): string {
  if (tag === '改进') { return '#30A46C'; }
  if (tag === '修复') { return '#F08C00'; }
  if (tag === '即将推出') { return '#9B5DE5'; }
  return accent;
}

/** 给 #RRGGBB 颜色加上两位十六进制透明度；不是 #RRGGBB 时原样返回。 */
export function tint(color: string, alpha: string): string {
  return /^#[0-9A-Fa-f]{6}$/.test(color) ? '#' + alpha + color.substring(1) : color;
}

/** 两个 #RRGGBB 颜色按 weight 混合（0 为 from，1 为 to）。 */
export function mixHex(from: string, to: string, weight: number): string {
  if (!/^#[0-9A-Fa-f]{6}$/.test(from) || !/^#[0-9A-Fa-f]{6}$/.test(to)) {
    return from;
  }
  let out: string = '#';
  for (let i: number = 1; i < 7; i += 2) {
    const a: number = parseInt(from.substring(i, i + 2), 16);
    const b: number = parseInt(to.substring(i, i + 2), 16);
    const value: number = Math.round(a + (b - a) * weight);
    out += (value < 16 ? '0' : '') + value.toString(16).toUpperCase();
  }
  return out;
}
