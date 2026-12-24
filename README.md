<div align="center">

<img src="entry/src/main/resources/base/media/wallpaper_logo.png" alt="Waleno 图标" width="120" />

# Waleno

**在鸿蒙设备上浏览、收藏和预览 Steam 创意工坊里的 Wallpaper Engine 壁纸。**

HarmonyOS NEXT 原生客户端，适配手机与平板，配套可以自己部署的下载后端。

[![HarmonyOS NEXT](https://img.shields.io/badge/HarmonyOS-NEXT-147DFF?style=flat-square)](docs/BUILD.md) [![ArkTS + C++](https://img.shields.io/badge/ArkTS%20%2B%20C%2B%2B-Native-334155?style=flat-square)](docs/BUILD.md) [![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=flat-square)](LICENSE)

[功能](#功能) · [从源码构建](docs/BUILD.md) · [部署后端](#自己的后端) · [反馈问题](https://github.com/Mydstiny/waleno/issues)

</div>

---

> [!IMPORTANT]
> Waleno 是个人开发的第三方应用，与 Valve、Steam、Wallpaper Engine 及其开发者没有隶属或合作关系，也未获其认可。相关名称和商标归各自权利人所有。壁纸作品的版权属于原作者，请只下载和使用你有权使用的内容。

## 功能

| 部分 | 能做什么 |
| :--- | :--- |
| **发现** | 浏览和搜索创意工坊的公开作品，按类型筛选；粘贴作品链接或编号直接打开 |
| **Steam 账号** | 在 Steam 官方页面登录后查看自己的订阅、收藏和已购买内容，登录信息只留在本机 |
| **下载** | 通过你自己部署的后端取回原件，下载完成后自动加入本地库 |
| **本地库** | 导入图片、GIF、WebP、APNG、视频、网页壁纸、`.mpkg`、`.pkg` 和创意工坊 zip |
| **播放** | 网页壁纸直接全屏运行，可以联网，但不能访问本机和局域网设备；场景壁纸由内置的 OpenGL ES 引擎渲染，支持常见特效、粒子、骨骼、脚本和视频贴图 |
| **转换** | 把视频、动图和场景片段转成动态照片，或导出为静态图片，再到系统图库里设为壁纸 |
| **桌面卡片** | 把视频作品的前 4 秒做成桌面动态卡片，不经过图库 |
| **网络加速** | 导入自己的订阅，只作用于本应用的请求，不修改系统代理 |

界面支持中文和英文、深色和浅色。

### 需要提前知道的限制

- 本仓库是**开源免费版**，不含 Pro 功能，也不含从电脑接收壁纸的功能。转换时最多选取 10 秒片段，最多重复 3 次。
- 动态照片设为壁纸后，锁屏和桌面会不会动、播放多久，由系统和设备决定。应用不能让所有设备都循环播放。
- 场景引擎没有覆盖 Wallpaper Engine 的全部能力，少数作品的画面会和电脑上不同。应用读不到其他应用的声音，音频类作品用模拟节奏代替。
- 部分壁纸相关的系统接口只对系统应用开放。自行构建的安装包能否使用这些接口、能否上架，需要你自己确认。
- 仓库不提供安装包。

## 从源码构建

需要 DevEco Studio、Rust 和 Python 3。完整步骤见 [docs/BUILD.md](docs/BUILD.md)。

```sh
git clone --recurse-submodules https://github.com/Mydstiny/waleno.git
cd waleno
sh tools/build-clash-rs-ohos.sh
```

然后用 DevEco Studio 打开项目，配置自己的签名后运行。

## 自己的后端

Steam 只把 Wallpaper Engine 的原件发给拥有它的账号，所以下载需要一台能访问 Steam 的服务器，并用你自己的账号登录。浏览、预览和本地导入不需要后端。

应用里有逐步引导，提示词可以直接交给你的 AI 助手执行。手动部署见 [backend/README.md](backend/README.md)。

- 在应用的“我的后端”里查看 Steam 登录状态、服务器空间和已存作品，也可以清理。
- Steam 登录使用二维码，不输入密码。登录会话保存在你自己的服务器上。
- 后端默认只监听本机，通过 HTTPS 和访问令牌对外提供服务。
- 不要把访问令牌发给别人，也不要公开分发下载到的作品。
- [Steam 订户协议](https://store.steampowered.com/subscriber_agreement/)限制用第三方工具获取内容。后端通过 DepotDownloader 取回作品，可能不符合协议，账号风险由部署者自己承担。下载接口默认关闭，部署脚本会为你开启，请先自行判断。

## 目录

```text
AppScope/        应用信息
entry/           鸿蒙客户端：ArkTS 界面与服务、C++ 场景引擎和编码
backend/         FastAPI 后端与部署脚本
third_party/     clash-rs 子模块和鸿蒙补丁
tools/           构建、检查脚本和测试
docs/            构建指南与第三方声明
```

## 参与

欢迎提交问题和改动。提交前请运行 [docs/BUILD.md](docs/BUILD.md) 里的测试。不要在问题、日志或截图里附上 Steam 登录信息、访问令牌、代理订阅地址，也不要上传他人的壁纸原件。

## 许可证

本项目以 [AGPL-3.0](LICENSE) 发布。你可以使用、修改和分发，但分发修改版，或把修改版作为网络服务提供给他人时，需要按同样的许可证公开源码。

第三方组件保留各自的许可证，见 [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md)。
