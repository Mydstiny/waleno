#!/usr/bin/env bash
# 在 Ubuntu 上安装或更新后端。用法：sudo ./install.sh <后端源码目录> <DepotDownloader 目录>
# 可重复执行：保留 /etc/waleno/backend.env 与 /var/lib/waleno 里的令牌、会话和缓存。
set -euo pipefail
source_dir=$1
depot_dir=$2
dpkg -s python3-venv >/dev/null 2>&1 || DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -y -qq python3-venv >/dev/null
id waleno >/dev/null 2>&1 || useradd --system --home-dir /var/lib/waleno --shell /usr/sbin/nologin waleno
install -d -m 755 /opt/waleno /opt/waleno/backend
install -d -m 700 -o waleno -g waleno /var/lib/waleno /var/lib/waleno/cache /var/lib/waleno/storage
install -d -m 750 -o root -g waleno /etc/waleno
rm -rf /opt/waleno/backend/app
cp -r "$source_dir/app" "$source_dir/run.py" "$source_dir/requirements.txt" /opt/waleno/backend/
# 源码包可能带着开发机的 700 权限，服务用户只需要读取。
chmod -R u=rwX,go=rX /opt/waleno/backend
install -D -m 755 "$depot_dir/DepotDownloader" /opt/waleno/bin/DepotDownloader
[ -x /opt/waleno/venv/bin/python ] || python3 -m venv /opt/waleno/venv
/opt/waleno/venv/bin/pip install --quiet --disable-pip-version-check -r /opt/waleno/backend/requirements.txt
if [ ! -f /etc/waleno/backend.env ]; then
  umask 027
  cat > /etc/waleno/backend.env <<ENV
WPE_BACKEND_HOST=127.0.0.1
WPE_BACKEND_PORT=8431
WPE_CACHE_DIR=/var/lib/waleno/cache
WPE_STORAGE_DIR=/var/lib/waleno/storage
WPE_CACHE_QUOTA_BYTES=32212254720
WPE_DEPOTDOWNLOADER_PATH=/opt/waleno/bin/DepotDownloader
WPE_DOWNLOAD_ENABLED=true
WPE_ACCESS_TOKEN=$(openssl rand -hex 24)
WPE_ADMIN_TOKEN=$(openssl rand -hex 24)
WPE_STEAM_USERNAME=
ENV
  chgrp waleno /etc/waleno/backend.env
fi
install -m 644 "$source_dir/deploy/waleno-backend.service" /etc/systemd/system/waleno-backend.service
install -m 755 "$source_dir/deploy/steam-login.sh" /usr/local/sbin/waleno-steam-login
install -m 755 "$source_dir/deploy/show-access.sh" /usr/local/sbin/waleno-show-access
systemctl daemon-reload
systemctl enable --quiet waleno-backend
systemctl restart waleno-backend
