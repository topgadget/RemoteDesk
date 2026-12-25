#!/usr/bin/env bash
# 部署 HDMP 客户端 API 服务（api.hdmp.cn）+ nginx 反代 + 证书。
#
# 前置条件：
#   1. `api.hdmp.cn` 的 A 记录已指向本机（否则 certbot 签发会失败）
#   2. 已安装 node + pm2
#
# 用法：bash setup-api.sh

set -euo pipefail

APP_DIR="${APP_DIR:-/opt/hdmp-api}"
NGINX_SITE="/etc/nginx/sites-available/hdmp-api"
CERT_NAME="${CERT_NAME:-api.hdmp.cn}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-/var/www/hdmp-downloads}"

log() { echo "[$(date '+%F %T')] $*"; }

# ---------- 1. 应用 ----------
log "安装应用到 ${APP_DIR}"
mkdir -p "$APP_DIR/data"
if [ -d "$(dirname "$0")/../api-server" ]; then
  cp -a "$(dirname "$0")/../api-server/." "$APP_DIR/"
  rm -rf "$APP_DIR/node_modules" "$APP_DIR/.git"
fi
chmod 700 "$APP_DIR/data"

# 下载页访问密码。没有 .env 时生成一个随机密码并打印出来（只打印这一次，
# 之后用 `cat $APP_DIR/.env` 查看；密码不进版本库）。
if [ ! -f "$APP_DIR/.env" ]; then
  DL_PW="$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)"
  cat > "$APP_DIR/.env" <<ENVEOF
# 下载页访问密码（仅内部使用）。会话签名密钥由密码派生，改密码即让旧会话失效。
DOWNLOAD_PASSWORD=${DL_PW}
# 会话有效期（秒），默认 12 小时
DOWNLOAD_SESSION_TTL=43200
ENVEOF
  chmod 600 "$APP_DIR/.env"
  log "已生成下载页访问密码：${DL_PW}"
fi

# 客户端下载目录（nginx /downloads/ 的 alias 目标；worker 用户需可读，755）
mkdir -p "$DOWNLOAD_DIR"
chmod 755 "$DOWNLOAD_DIR"

# ---------- 1b. 默认策略 ----------
# 客户端只在 strategy.modified_at 大于它本地记住的值时才收到策略（api-server/server.js 的
# /api/heartbeat），空策略 + modified_at=0 等于什么都没下发。这里保证至少带上
# allow-logon-screen-password（锁屏/登录界面自动输入密码），并把 modified_at 推到当前时间，
# 已上线的客户端下一次心跳就会拿到。
# 注意：重跑本脚本会把该键重新置为 Y，管理员用 POST /api/strategy 关掉后会被这里覆盖。
log "写入默认策略 ${APP_DIR}/data/strategy.json"
node -e '
const fs = require("fs");
const file = process.argv[1];
let s = {};
try { s = JSON.parse(fs.readFileSync(file, "utf8")) || {}; } catch (_) {}
if (!s.config_options || typeof s.config_options !== "object") s.config_options = {};
if (!s.extra || typeof s.extra !== "object") s.extra = {};
s.config_options["allow-logon-screen-password"] = "Y";
s.modified_at = Date.now();
const tmp = file + ".tmp";
fs.writeFileSync(tmp, JSON.stringify(s, null, 2));
fs.renameSync(tmp, file);
' "$APP_DIR/data/strategy.json"

# ---------- 2. PM2 ----------
if ! command -v pm2 >/dev/null 2>&1; then
  log "未找到 pm2，请先 npm i -g pm2"
  exit 1
fi
cd "$APP_DIR"
log "启动 pm2 应用"
pm2 start ecosystem.config.js --env production 2>&1 | tail -3 || pm2 restart hdmp-rustdesk-api
pm2 save 2>/dev/null || true

# ---------- 3. nginx ----------
log "写入 nginx 站点 ${NGINX_SITE}"
cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${CERT_NAME};

    # 不让搜索引擎收录下载页与下载目录
    add_header X-Robots-Tag "noindex, nofollow" always;

    location = /robots.txt {
        default_type text/plain;
        return 200 "User-agent: *\nDisallow: /\n";
    }

    # 下载页访问密码的校验后端（internal，外部无法直接请求）
    location = /_dl_auth {
        internal;
        proxy_pass http://127.0.0.1:21114/auth/download-check;
        proxy_pass_request_body off;
        proxy_set_header Content-Length "";
        proxy_set_header Cookie \$http_cookie;
        proxy_set_header X-Real-IP \$remote_addr;
    }

    # 没带有效会话时，把下载请求送回登录页
    location @dl_login {
        rewrite ^ /auth/download-login break;
        proxy_pass http://127.0.0.1:21114;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }

    location / {
        proxy_pass http://127.0.0.1:21114;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 120s;
        # 录制上传体积较大
        client_max_body_size 512m;
    }

    # 客户端安装包静态目录（/releases/latest 页面列出的下载链接指向这里）
    location /downloads/ {
        auth_request /_dl_auth;
        error_page 401 = @dl_login;
        alias ${DOWNLOAD_DIR}/;
        # 产物会被就地替换（文件名不变），强制每次回源校验，避免浏览器拿旧包
        add_header X-Robots-Tag "noindex, nofollow" always;
        add_header Cache-Control "no-cache" always;
    }
}
EOF
ln -sf "$NGINX_SITE" /etc/nginx/sites-enabled/hdmp-api
nginx -t
systemctl reload nginx

# ---------- 4. 证书 ----------
if certbot certificates 2>/dev/null | grep -q "$CERT_NAME"; then
  # 上面的 cat > 会把 certbot 之前写进同一文件的 443/证书段清掉；
  # 证书已存在时让 certbot 重新套用一次 nginx TLS 配置，否则 HTTPS 会断。
  log "证书已存在，让 certbot 重新套用 TLS 配置"
  certbot --nginx -d "$CERT_NAME" --non-interactive --agree-tos --register-unsafely-without-email \
    --redirect || log "certbot 重配置失败：手工执行 certbot --nginx -d $CERT_NAME --redirect"
else
  log "签发证书（需要 ${CERT_NAME} 已解析到本机）"
  certbot --nginx -d "$CERT_NAME" --non-interactive --agree-tos --register-unsafely-without-email \
    --redirect || log "certbot 失败：请检查 DNS 解析后重跑本脚本"
fi

# ---------- 5. 校验 ----------
log "本机自检"
curl -s -m 5 http://127.0.0.1:21114/ | head -c 400; echo
log "完成。管理员令牌请用：ADMIN_TOKEN='<随机串>' pm2 restart hdmp-rustdesk-api --update-env"
