# 第三方组件声明

本项目以 AGPL-3.0 发布。下列组件保留各自的许可证。

## 随源码或应用分发

| 组件 | 版本与来源 | 许可证 | 用途 |
|---|---|---|---|
| clash-rs | v0.10.7，提交 `7260749`，<https://github.com/Watfaq/clash-rs> | Apache-2.0；启用 `tuic` 功能时为 GPL-3.0 | 应用内网络加速核心。以子模块引用，构建时套用 `third_party/clash-rs/patches/`，构建脚本启用了 `tuic` |
| Liquid Glass UI | v3.4，<https://github.com/bilalgursen/liquid-glass> | MIT，Copyright (c) 2026 Bilal Abdullah Gürşen | 玻璃滑块、开关和分段控件。片元着色器原样使用，全文见 `entry/src/main/cpp/glasscontrol/glass_control_shaders.h`；尺寸与弹簧参数移植到 `glass_control.cpp` |
| Lucide | <https://lucide.dev> | ISC，Copyright (c) 2026 Lucide Icons and Contributors；部分图标来自 Feather，MIT，Copyright (c) 2013-present Cole Bemis | `entry/src/main/resources/base/media/` 下的 `icon_*.svg` 和 `tab_*.svg` |

`entry/src/main/cpp/glasscontrol/`、`entry/src/main/ets/components/liquid/` 以及注释中标明“移植自 RemoteDesktop”的代码，来自同一作者的 [RemoteDesktopHarmonyOS](https://github.com/Mydstiny/RemoteDesktopHarmonyOS)（AGPL-3.0）。

## 单独安装，不随本仓库分发

| 组件 | 来源 | 许可证 | 用途 |
|---|---|---|---|
| DepotDownloader | <https://github.com/SteamRE/DepotDownloader> | GPL-2.0 | 后端以独立进程调用，由部署者自行下载 |
| FastAPI、Uvicorn、Pydantic 等 | `backend/requirements.txt` | 见各自项目 | 后端运行依赖 |
| Hypium、Hamock | `oh-package.json5` | Apache-2.0 | 客户端开发依赖 |

## 页面切换效果

`entry/src/main/cpp/mist/` 是独立编写的实现，思路参考 SwiftUI 的 blurReplace、[gl-transitions](https://github.com/gl-transitions/gl-transitions) 的 DefocusBlur 和 Jimenez 2014 年的多级泛光方法，没有复制代码。

## 场景引擎

`entry/src/main/cpp/wpscene/` 是独立编写的实现。作品自带的着色器和脚本由用户的壁纸包提供，仓库不包含 Wallpaper Engine 的程序、着色器或素材。

## Lucide 许可证全文

```text
ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

---

The following Lucide icons are derived from the Feather project:

airplay, alert-circle, alert-octagon, alert-triangle, aperture, arrow-down-circle, arrow-down-left, arrow-down-right, arrow-down, arrow-left-circle, arrow-left, arrow-right-circle, arrow-right, arrow-up-circle, arrow-up-left, arrow-up-right, arrow-up, at-sign, calendar, cast, check, chevron-down, chevron-left, chevron-right, chevron-up, chevrons-down, chevrons-left, chevrons-right, chevrons-up, circle, clipboard, clock, code, columns, command, compass, corner-down-left, corner-down-right, corner-left-down, corner-left-up, corner-right-down, corner-right-up, corner-up-left, corner-up-right, crosshair, database, divide-circle, divide-square, dollar-sign, download, external-link, feather, frown, hash, headphones, help-circle, info, italic, key, layout, life-buoy, link-2, link, loader, lock, log-in, log-out, maximize, meh, minimize, minimize-2, minus-circle, minus-square, minus, monitor, moon, more-horizontal, more-vertical, move, music, navigation-2, navigation, octagon, pause-circle, percent, plus-circle, plus-square, plus, power, radio, rss, search, server, share, shopping-bag, sidebar, smartphone, smile, square, table-2, tablet, target, terminal, trash-2, trash, triangle, tv, type, upload, x-circle, x-octagon, x-square, x, zoom-in, zoom-out

The MIT License (MIT) (for the icons listed above)

Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
