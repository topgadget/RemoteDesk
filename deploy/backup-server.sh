#!/usr/bin/env bash
# HDMP RustDesk 自建部署备份（幂等、可被 cron 调用、失败非零退出）。
#
# 备份内容（均在 101.132.103.209 上）：
#   /root/.rustdesk/                          hbbs 身份密钥 + 设备库（命脉）
#   /opt/hdmp-api/data/                      devices.json / strategy.json / records/
#   /opt/hdmp-api/server.js                  API 服务代码
#   /opt/hdmp-api/ecosystem.config.js        pm2 进程定义
#   /opt/hdmp-api/.env                       下载页访问密码（私密文件）
#   /etc/nginx/sites-available/hdmp*         站点配置（含 certbot 的 443 段）
#   /etc/nginx/sites-enabled/hdmp*           符号链接（tar 保留链接属性）
#   /etc/systemd/system/rustdesk-hbbs.service、rustdesk-hbbr.service
#   /root/setup*.sh                          部署脚本
#   /root/.pm2/dump.pm2                      pm2 进程清单（含 ADMIN_TOKEN）
#
# 产物：$DEST/rustdesk-backup-<时间戳>.tar.gz + 同名 .sha256 校验文件
# 保留：最近 $KEEP（默认 14）份，更旧的连同 .sha256 一起删除。
# 权限：umask 077 → 备份目录 700、备份包 600（包内含私钥 id_ed25519）。
#
# 说明：
#   * db_v2.sqlite3 是 WAL 模式且机器上没有 sqlite3 CLI，db/-wal/-shm 三件
#     原样一起 tar；恢复时 sqlite 会自行回放 WAL。打包窗口内 hbbs 恰好写入的
#     风险极小，日备可接受。
#   * 本脚本只打印文件名/大小/条目数，绝不打印私钥内容。
#
# 用法：
#   /usr/local/sbin/hdmp-rustdesk-backup.sh        （cron 见 /etc/cron.d/hdmp-rustdesk-backup）
#   环境变量可覆盖：BACKUP_DEST / BACKUP_KEEP / BACKUP_LOG
set -euo pipefail

DEST="${BACKUP_DEST:-/var/backups/hdmp/rustdesk}"
KEEP="${BACKUP_KEEP:-14}"
LOG="${BACKUP_LOG:-/var/log/hdmp-rustdesk-backup.log}"
umask 077
exec > >(tee -a "$LOG") 2>&1

echo "[$(date '+%F %T')] backup start (keep=$KEEP)"

mkdir -p "$DEST" "$(dirname "$DEST")"
chmod 700 "$(dirname "$DEST")" "$DEST"

# 收集真实存在的路径；去掉开头的 / 让包内是相对路径，解包到 / 即原样归位。
items=()
add() { for p in "$@"; do [ -e "$p" ] && items+=("${p#/}"); done; }
add /root/.rustdesk
add /opt/hdmp-api/data
add /opt/hdmp-api/server.js
add /opt/hdmp-api/ecosystem.config.js
add /opt/hdmp-api/.env
add /etc/systemd/system/rustdesk-hbbs.service
add /etc/systemd/system/rustdesk-hbbr.service
add /root/.pm2/dump.pm2
add /root/setup*.sh
for g in /etc/nginx/sites-available/hdmp* /etc/nginx/sites-enabled/hdmp*; do
  add "$g"
done

if [ ${#items[@]} -eq 0 ]; then
  echo "[$(date '+%F %T')] ERROR: nothing to back up" >&2
  exit 1
fi

# 时间戳是秒级：连续手动跑会撞名并把上一份覆盖掉，撞名时等下一秒再试。
ts="$(date +%Y%m%d-%H%M%S)"
tar_name="rustdesk-backup-${ts}.tar.gz"
tries=0
while [ -e "$DEST/$tar_name" ] || [ -e "$DEST/$tar_name.sha256" ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 5 ]; then
    echo "[$(date '+%F %T')] ERROR: timestamp collision persists" >&2
    exit 1
  fi
  sleep 1
  ts="$(date +%Y%m%d-%H%M%S)"
  tar_name="rustdesk-backup-${ts}.tar.gz"
done
tar -C / -czf "$DEST/$tar_name" "${items[@]}"

# 自检：包可列出；写校验文件
entries="$(tar -tzf "$DEST/$tar_name" | wc -l)"
(cd "$DEST" && sha256sum "$tar_name" > "$tar_name.sha256")

size="$(du -h "$DEST/$tar_name" | cut -f1)"
echo "[$(date '+%F %T')] wrote $DEST/$tar_name ($size, $entries entries, sha256 recorded)"

# 保留策略：最新 $KEEP 份，旧的连 .sha256 删除
ls -1t "$DEST"/rustdesk-backup-*.tar.gz 2>/dev/null | tail -n +$((KEEP + 1)) |
  while IFS= read -r old; do
    rm -f "$old" "$old.sha256"
    echo "[$(date '+%F %T')] pruned $(basename "$old")"
  done

remain="$(ls -1 "$DEST"/rustdesk-backup-*.tar.gz 2>/dev/null | wc -l)"
echo "[$(date '+%F %T')] backup done ($remain packages retained)"