#!/usr/bin/env bash
# 输出 App 需要的两行接口信息。用法：sudo waleno-show-access <域名或公网 IPv4>
set -euo pipefail
host=${1:?请给出域名或公网 IPv4}
echo "WALENO_BACKEND_URL=https://$host"
echo "WALENO_ACCESS_TOKEN=$(sed -n 's/^WPE_ACCESS_TOKEN=//p' /etc/waleno/backend.env)"
