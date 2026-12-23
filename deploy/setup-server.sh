#!/usr/bin/env bash
# 一键部署 RustDesk 自建 ID/中继服务器（hbbs + hbbr）。
#
# 设计约束：
#   * 不使用 Docker。目标机通常只有 2 GiB 内存，而 dockerd 本身要吃掉几百 MB，
#     与同机运行的业务站点抢内存。原生二进制 + systemd 的常驻开销约 10 MB。
#   * hbbs 不做 TLS，由客户端用 RS_PUB_KEY（服务器 Ed25519 公钥）验证服务器身份。
#   * 中继只转发不转码，CPU 开销可忽略，真正的成本是带宽。
#
# 用法：
#   SERVER_IP=101.132.103.209 bash setup-server.sh
#
# 前置条件：阿里云安全组需放行 21115-21119/tcp 与 21116/udp（脚本只处理主机层 ufw）。

set -euo pipefail

SERVER_IP="${SERVER_IP:?需要设置 SERVER_IP，例如 SERVER_IP=101.132.103.209}"
SERVER_NAME="${SERVER_NAME:-rs.hdmp.cn}"
API_URL="${API_URL:-https://api.hdmp.cn}"
BIN_VERSION="${BIN_VERSION:-1.1.16}"
BIN_DIR="${BIN_DIR:-/opt/rustdesk-server}"
WORK_DIR="${WORK_DIR:-/root/.rustdesk}"
KEY_PUB_URL="${KEY_PUB_URL:-https://gh-proxy.com/https://github.com/rustdesk/rustdesk-server/releases/download/${BIN_VERSION}/rustdesk-server-linux-amd64.zip}"

log() { echo "[$(date '+%F %T')] $*"; }

# ---------- 1. 依赖 ----------
log "检查依赖"
if command -v ufw >/dev/null 2>&1; then
  log "放行 RustDesk 端口（ufw）"
  ufw allow 21115:21119/tcp comment 'RustDesk' || true
  ufw allow 21116/udp     comment 'RustDesk UDP' || true
else
  log "未安装 ufw，跳过（请自行确认防火墙放行 21115-21119/tcp 与 21116/udp）"
fi

# ---------- 2. 二进制 ----------
mkdir -p "$BIN_DIR" "$WORK_DIR"
chmod 700 "$WORK_DIR"
if [ ! -x "$BIN_DIR/hbbs" ]; then
  log "下载 rustdesk-server ${BIN_VERSION}（linux-amd64）"
  tmp="$(mktemp -d)"
  curl -fsSL --retry 3 -o "$tmp/srv.zip" "$KEY_PUB_URL"
  unzip -q "$tmp/srv.zip" -d "$tmp/x"
  find "$tmp/x" -name hbbs   -exec install -m 0755 {} "$BIN_DIR/hbbs"   \;
  find "$tmp/x" -name hbbr   -exec install -m 0755 {} "$BIN_DIR/hbbr"   \;
  find "$tmp/x" -name rustdesk-utils -exec install -m 0755 {} "$BIN_DIR/rustdesk-utils" \;
  rm -rf "$tmp"
fi
log "二进制就绪: $(ls "$BIN_DIR" | tr '\n' ' ')"

# ---------- 3. 密钥 ----------
# hbbs 首次启动时会在 $WORK_DIR 下自动生成 id_ed25519 / id_ed25519.pub。
# 这把公钥必须回填到客户端的 RS_PUB_KEY，否则握手必然失败。
if [ ! -f "$WORK_DIR/id_ed25519.pub" ]; then
  log "预生成密钥"
  ( cd "$WORK_DIR" && "$BIN_DIR/hbbs" hbbs-keygen 2>/dev/null || true )
  if [ ! -f "$WORK_DIR/id_ed25519.pub" ]; then
    log "密钥将在 hbbs 首次启动时生成，稍后用下方命令回填客户端"
  fi
fi

# ---------- 4. systemd ----------
log "写入 systemd unit"
cat > /etc/systemd/system/rustdesk-hbbs.service <<EOF
[Unit]
Description=RustDesk ID/Rendezvous Server (hbbs)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$WORK_DIR
ExecStart=$BIN_DIR/hbbs -r ${SERVER_IP}:21117 -u ${API_URL}/releases/latest
Restart=always
RestartSec=5
LimitNOFILE=65536
PrivateTmp=true
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=$WORK_DIR

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/rustdesk-hbbr.service <<EOF
[Unit]
Description=RustDesk Relay Server (hbbr)
After=network-online.target rustdesk-hbbs.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$WORK_DIR
ExecStart=$BIN_DIR/hbbr
Restart=always
RestartSec=5
LimitNOFILE=65536
PrivateTmp=true
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=$WORK_DIR

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now rustdesk-hbbs.service rustdesk-hbbr.service
sleep 3

# ---------- 5. 校验 ----------
log "服务状态"
systemctl is-active rustdesk-hbbs.service rustdesk-hbbr.service

log "监听端口"
ss -tulnp | grep -E '2111[5-9]' || true

log "内存占用"
ps -o pid,rss,comm -C hbbs,hbbr || true

log "服务器公钥（回填到客户端 libs/hbb_common/src/config.rs 的 RS_PUB_KEY）"
if [ -f "$WORK_DIR/id_ed25519.pub" ]; then
  # id_ed25519.pub 的内容本身就是公钥的 base64（解码后正好 32 字节），原样回填即可。
  # 不要再 base64 一次：客户端 get_rs_pk() 要求解码后正好 32 字节，二次 base64 解出
  # 44 字节会让每次密钥交换都报 invalid public key from rendezvous server，
  # 而设备注册却照常成功，极难察觉。
  KEY="$(tr -d '\r\n' < "$WORK_DIR/id_ed25519.pub")"
  echo "$KEY"
  BYTES="$(printf '%s' "$KEY" | base64 -d 2>/dev/null | wc -c)"
  log "公钥 base64 解码后字节数 = ${BYTES}（必须为 32）"
else
  echo "尚未生成，查看 journalctl -u rustdesk-hbbs.service"
fi

log "完成。剩余事项：阿里云安全组放行端口；备份 $WORK_DIR/id_ed25519"
