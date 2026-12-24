# 给部署助手（AI）的说明

把 Waleno 后端装到用户自己的服务器上。用户的 App 用它取回自己有权访问的 Wallpaper Engine 创意工坊原件。

## 规则

- 开始前先只读查看：系统版本、架构、磁盘、已占用端口、已有的 nginx 站点和服务。不改动、不停止用户已有的服务。
- 不要索取、输入或记录 Steam 密码、验证码。登录只用二维码，由用户自己用手机扫。
- 不要把访问令牌写进日志、代码仓库或公开位置。只在最后一步单独给用户。
- 需要用户在云服务商控制台操作时（例如放行端口），说清楚点哪里，等用户确认后再继续。
- 每完成一步告诉用户结果。出错时先看日志再处理，不要反复重试同一条命令。

## 步骤

1. 检查：Ubuntu 22.04 或 24.04（Debian 12 也可），x86_64 或 aarch64，空闲磁盘 20 GB 以上，能访问 GitHub 和 Steam。
2. 取得源码：解开用户提供的 `waleno-backend.tar.gz`，或从开源仓库取 `backend/` 目录。
3. 从 https://github.com/SteamRE/DepotDownloader/releases 下载与架构对应的 linux 版本并解压。
4. 安装：`sudo bash deploy/install.sh <源码目录> <DepotDownloader 目录>`。服务只监听 127.0.0.1:8431，访问令牌自动生成。
5. 检查：`curl http://127.0.0.1:8431/api/v1/health` 返回 200；不带令牌访问 `/api/v1/config` 返回 401。
6. 确认用户已在云控制台放行 TCP 80 和 443。用外部网络访问验证，不要只在服务器本机测。
7. 启用 HTTPS：`sudo bash deploy/enable-https.sh <域名或公网 IPv4>`。没有域名就用 IP。
8. 请用户在自己的终端运行 `ssh -t <登录参数> sudo waleno-steam-login`，用 Steam 手机 App 扫码。账号需要拥有 Wallpaper Engine。看到“完成”才算成功。
9. 用外部网络验证 `https://<主机>/api/v1/health` 返回 200。
10. 运行 `sudo waleno-show-access <主机>`，把输出的两行原样单独发给用户，提醒只填进 App，不要发给别人。

## 更新与卸载

- 更新：重复第 2、4 步，令牌、登录会话和缓存会保留。
- 卸载：停用 `waleno-backend`、`waleno-certs.timer`，删除 `/opt/waleno`、`/etc/waleno`、`/var/lib/waleno`、`/etc/nginx/conf.d/waleno.conf`、`/usr/local/sbin/waleno-*` 和对应的 systemd 单元，再删除 `waleno` 用户。删除前先让用户确认。
