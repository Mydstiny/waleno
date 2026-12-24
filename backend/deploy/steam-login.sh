#!/usr/bin/env bash
# 用 Steam 手机 App 扫码登录，把会话保存给后端服务用户。不需要也不接收密码。用法：sudo waleno-steam-login
set -uo pipefail
work=$(mktemp -d /var/lib/waleno/login.XXXXXX)
log=$work/log
chown waleno:waleno "$work"
trap 'rm -rf "$work"' EXIT
echo "请用 Steam 手机 App（Steam 令牌 → 扫描二维码）扫描下面的二维码："
# 顺带下载一个 3 MB 的公开作品，证明账号能取到 Wallpaper Engine 内容。
sudo -u waleno env HOME=/var/lib/waleno /opt/waleno/bin/DepotDownloader -app 431960 -pubfile 3122339805 \
  -dir "$work/item" -qr -remember-password 2>&1 | tee "$log"
name=$(grep -oE -- '-username [A-Za-z0-9_]+' "$log" | tail -1 | cut -d' ' -f2)
if ! find "$work/item" -type f -not -path '*/.DepotDownloader/*' 2>/dev/null | grep -q .; then
  echo "没有取到作品文件。账号需要拥有 Wallpaper Engine；也可能是扫码超时，请重试。"
  exit 1
fi
if [ -z "$name" ]; then echo "登录成功，但没有识别到账号名，请把上面的输出告诉维护者。"; exit 1; fi
sed -i "s/^WPE_STEAM_USERNAME=.*/WPE_STEAM_USERNAME=$name/" /etc/waleno/backend.env
systemctl restart waleno-backend
echo "完成：账号会话已保存，后端已重启。"
