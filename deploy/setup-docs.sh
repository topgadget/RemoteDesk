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
# proxy_pass 带 URI 时，nginx 用该 URI 替换 location 前缀：缺尾斜杠会把
# /en/manual/linux/ 拼成 /docsen/manual/linux/（404）。统一补上，proxy_redirect 也用它。
UPSTREAM_BASE="${UPSTREAM%/}"
UPSTREAM="${UPSTREAM_BASE}/"
# 上游域名用变量形式传给 proxy_pass，改成「请求时解析」而不是「启动时解析」。
# 静态 proxy_pass 在 nginx 启动那一刻就要解析上游域名：那一刻 DNS 抖动
# （比如 apt 升级在重启 nginx）会让 nginx 直接拒绝启动，连带下载页和客户端 API
# 一起挂掉（2026-12-26 06:14 就这么挂了 2 小时）。变量形式改成按请求解析，
# nginx 启动不再依赖上游域名。
#
# resolver 指向 systemd-resolved 的 stub（127.0.0.53）；这台机器没有它时，
# 改成公共 DNS（例如 RESOLVER="223.5.5.5 8.8.8.8"）。
RESOLVER="${RESOLVER:-127.0.0.53}"
SITE="/etc/nginx/sites-available/hdmp-docs"

log() { echo "[$(date '+%F %T')] $*"; }

log "写入 nginx 站点 ${SITE}"
# 三个要点：上游在 Cloudflare 后面，proxy_pass 必须带 SNI（proxy_ssl_server_name +
# proxy_ssl_name），否则握手被拒 → 502；proxy_redirect 把上游 302 到 rustdesk.com
# 的响应改回自建域名，浏览器不会离站；尾斜杠见上。
cat > "$SITE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${DOCS_DOMAIN};

    # 客户端里的链接形如 /en/manual/linux/#x11-required
    # 上游是 /docs/en/manual/linux/#x11-required
    location / {
        resolver ${RESOLVER} valid=300s ipv6=off;
        set \$docs_upstream ${UPSTREAM_BASE};
        proxy_pass \$docs_upstream\$uri\$is_args\$args;
        proxy_ssl_server_name on;
        proxy_ssl_name rustdesk.com;
        proxy_http_version 1.1;
        proxy_set_header Host rustdesk.com;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_redirect ${UPSTREAM} https://${DOCS_DOMAIN}/;
        proxy_read_timeout 60s;
    }
}
EOF
ln -sf "$SITE" /etc/nginx/sites-enabled/hdmp-docs
nginx -t
systemctl reload nginx

if certbot certificates 2>/dev/null | grep -q "$DOCS_DOMAIN"; then
  # 上面的 cat > 会把 certbot 之前写进同一文件的 443/证书段清掉；
  # 证书已存在时让 certbot 重新套用一次 nginx TLS 配置，否则 HTTPS 会断。
  log "证书已存在，让 certbot 重新套用 TLS 配置"
  certbot --nginx -d "$DOCS_DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email \
    --redirect || log "certbot 重配置失败：手工执行 certbot --nginx -d $DOCS_DOMAIN --redirect"
else
  log "签发证书（需要 ${DOCS_DOMAIN} 已解析到本机）"
  certbot --nginx -d "$DOCS_DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email \
    --redirect || log "certbot 失败：请检查 DNS 解析后重跑本脚本"
fi

log "完成"
