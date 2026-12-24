# 从源码构建

## 准备

- DevEco Studio，自带 HarmonyOS SDK 6.1.1(24) 或更新版本
- Rust（`rustup`）和 Git，用来构建网络加速核心
- Python 3.12 或更新版本，用来运行脚本和后端
- Node.js 22.6 或更新版本，用来运行客户端测试

## 1. 取得源码

```sh
git clone --recurse-submodules https://github.com/Mydstiny/waleno.git
cd waleno
```

已经克隆但没有子模块时：

```sh
git submodule update --init third_party/clash-rs/src
```

## 2. 构建 clash-rs 静态库

客户端链接 `libclashrs.a`，缺少任一架构的文件时 CMake 会直接报错。

```sh
rustup target add aarch64-unknown-linux-ohos x86_64-unknown-linux-ohos
sh tools/build-clash-rs-ohos.sh
```

Windows 用 `powershell -ExecutionPolicy Bypass -File tools/build-clash-rs-ohos.ps1`。

脚本会临时套用 `third_party/clash-rs/patches/` 里的补丁，构建结束后还原子模块。DevEco Studio 不在默认位置时，用 `DEVECO_SDK_HOME` 指定 SDK 目录。产物在：

- `third_party/clash-rs/src/target/aarch64-unknown-linux-ohos/release/libclashrs.a`
- `third_party/clash-rs/src/target/x86_64-unknown-linux-ohos/release/libclashrs.a`

## 3. 构建客户端

用 DevEco Studio 打开项目根目录，同步完成后运行 `entry`。命令行（macOS）：

```sh
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export NODE_HOME=/Applications/DevEco-Studio.app/Contents/tools/node
export PATH="$NODE_HOME/bin:$PATH"
/Applications/DevEco-Studio.app/Contents/tools/ohpm/bin/ohpm install
/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw --mode module -p module=entry -p product=default assembleHap --no-daemon
```

没有签名时会得到 `entry-default-unsigned.hap`，不能安装到真机。

### 签名

仓库里的 `build-profile.json5` 不含签名材料。在 DevEco Studio 的“项目结构 → 签名配置”里登录华为账号并自动生成即可。包名 `com.wallpaperengine.probe` 已被占用时，改成自己的包名：

- `AppScope/app.json5` 的 `bundleName`
- `entry/src/main/module.json5` 里的 `shareBundleName` 和分享包类型
- `entry/src/main/resources/rawfile/arkdata/utd/utd.json5`

DevEco 会把签名路径和加密后的密码写进 `build-profile.json5`，不要提交这些改动：

```sh
git update-index --skip-worktree build-profile.json5
```

## 4. 测试

```sh
node --test tools/tests/*.test.mjs
python3 tools/check_ui_structure.py
python3 tools/pack_backend.py --check
```

部分用例会编译 C++ 代码，需要本机有 `clang++`。

后端：

```sh
python3 -m venv backend/venv
backend/venv/bin/pip install -r backend/requirements.txt pytest httpx
cd backend && venv/bin/python -m pytest
```

修改 `backend/` 后运行 `python3 tools/pack_backend.py`，更新应用内附带的部署包。
