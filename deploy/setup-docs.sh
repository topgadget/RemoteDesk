#!/usr/bin/env bash
# 配置 docs.hdmp.cn —— 客户端里的帮助链接（X11 要求、登录界面、macOS 权限等）指向这里。
#
# 默认做法：nginx 反向代理到上游 RustDesk 文档站。这样链接立即可用，
# 不需要自己维护一份文档；等你要写自己的部署文档时，把 proxy_pass 换成本地静态目录即可。
#
# 前置条件：`docs.hdmp.cn` 的 A 记录已指向本机。

set -euo pipefail

DOCS_DOMAIN="${DOCS_DOMAIN:-docs.hdmp.cn}"
UPSTREAM="${UPSTREAM:-https://rustdesk.com/docs}"
SITE="/etc/nginx/sites-available/hdmp-docs"

log() { echo "[$(date '+%F %T')] $*"; }

log "写入 nginx 站点 ${SITE}"
cat > "$SITE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${DOCS_DOMAIN};

    # 客户端里的链接形如 /en/manual/linux/#x11-required
    # 上游是 /docs/en/manual/linux/#x11-required
    location / {
        proxy_pass ${UPSTREAM};
        proxy_http_version 1.1;
        proxy_set_header Host rustdesk.com;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_redirect off;
        proxy_read_timeout 60s;
    }
}
EOF
ln -sf "$SITE" /etc/nginx/sites-enabled/hdmp-docs
nginx -t
systemctl reload nginx

if certbot certificates 2>/dev/null | grep -q "$DOCS_DOMAIN"; then
  log "证书已存在，跳过签发"
else
  log "签发证书（需要 ${DOCS_DOMAIN} 已解析到本机）"
  certbot --nginx -d "$DOCS_DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email \
    --redirect || log "certbot 失败：请检查 DNS 解析后重跑本脚本"
fi

log "完成"
