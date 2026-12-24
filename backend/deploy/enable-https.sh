#!/usr/bin/env bash
# 为后端启用 HTTPS。用法：sudo ./enable-https.sh <域名或公网 IPv4> [--staging]
# 用 nginx 反向代理；证书由 Let's Encrypt 签发。没有域名时签发 IP 证书（有效期约 6 天，由定时器自动续期）。
# 只新增自己的站点文件，不改动已有站点；nginx 配置检查不通过时撤回。
set -euo pipefail
host=${1:?请给出域名或公网 IPv4}
staging=${2:-}
[[ $host =~ ^[A-Za-z0-9.-]+$ ]] || { echo "主机名无效"; exit 1; }
site=/etc/nginx/conf.d/waleno.conf
root=/var/www/waleno-acme
live=/etc/letsencrypt/live/waleno
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
command -v nginx >/dev/null || apt-get install -y -qq nginx >/dev/null
dpkg -s python3-venv >/dev/null 2>&1 || apt-get install -y -qq python3-venv >/dev/null
install -d -m 755 "$root"

apply() {
  local backup=""
  if [ -f "$site" ]; then backup=$(mktemp); cp "$site" "$backup"; fi
  cat > "$site"
  if ! nginx -t 2>/tmp/waleno-nginx.log; then
    if [ -n "$backup" ]; then cp "$backup" "$site"; else rm -f "$site"; fi
    cat /tmp/waleno-nginx.log
    exit 1
  fi
  systemctl reload nginx
}

challenge="  listen 80;
  server_name $host;
  location /.well-known/acme-challenge/ { root $root; }"
apply <<CONF
server {
$challenge
  location / { return 404; }
}
CONF

# IP 证书需要 Certbot 5.4 以上，发行版自带的通常较旧，单独装一份。
[ -x /opt/waleno/certbot/bin/certbot ] || { install -d -m 755 /opt/waleno; python3 -m venv /opt/waleno/certbot; }
/opt/waleno/certbot/bin/pip install --quiet --disable-pip-version-check --upgrade 'certbot>=5.4'
request=(certonly --webroot -w "$root" --cert-name waleno --non-interactive --agree-tos --register-unsafely-without-email --keep-until-expiring)
if [[ $host =~ ^[0-9.]+$ ]]; then request+=(--ip-address "$host" --preferred-profile shortlived); else request+=(-d "$host"); fi
[ "$staging" = "--staging" ] && request+=(--staging)
/opt/waleno/certbot/bin/certbot "${request[@]}"

apply <<CONF
server {
$challenge
  location / { return 301 https://\$host\$request_uri; }
}
server {
  listen 443 ssl;
  server_name $host;
  ssl_certificate $live/fullchain.pem;
  ssl_certificate_key $live/privkey.pem;
  ssl_protocols TLSv1.2 TLSv1.3;
  # 令牌在请求头里，访问日志不需要；作品包可能很大，不在代理层缓冲。
  access_log off;
  client_max_body_size 1m;
  location / {
    proxy_pass http://127.0.0.1:8431;
    proxy_set_header Host \$host;
    proxy_buffering off;
    proxy_read_timeout 1300s;
  }
}
CONF

cat > /etc/systemd/system/waleno-certs.service <<UNIT
[Unit]
Description=Renew Waleno certificate
[Service]
Type=oneshot
ExecStart=/opt/waleno/certbot/bin/certbot renew --quiet --cert-name waleno --deploy-hook "systemctl reload nginx"
UNIT
cat > /etc/systemd/system/waleno-certs.timer <<UNIT
[Unit]
Description=Renew Waleno certificate twice a day
[Timer]
OnCalendar=*-*-* 03,15:17:00
RandomizedDelaySec=1800
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --quiet --now waleno-certs.timer
echo "HTTPS 已启用：https://$host"
