#!/usr/bin/env bash
# HDMP RustDesk 自建部署存活监控（幂等、非交互、可被 cron 调用）。
#
# 检查项（阈值与第一响应步骤见 deploy/README.md「监控与告警」）：
#   systemd/<unit>   rustdesk-hbbs、rustdesk-hbbr 均 active        否则 FAIL
#   pm2/<name>       hdmp-rustdesk-api 为 online                   否则 FAIL
#   nginx            active 且 nginx -t 通过                       任一不满足 FAIL
#   ports            21115-21119 全部 LISTEN（ss -tln）            缺则 FAIL
#   api              127.0.0.1:21114/version/latest 返回 200       否则 FAIL
#   cert/<host>      api/docs/hdmp.cn 证书剩余 >= 30 天            <30 WARN
#   disk             根分区使用率 <= 85%                           超过 WARN
#   inode            根分区 inode 使用率 <= 85%                    超过 WARN
#   backup           最新备份包距今 <= 36 小时                     超过 WARN、没有 FAIL
#
# 行为约定：
#   * 全部 OK 时只写日志、一封邮件都不发（静默，避免噪音）。
#   * 出现 WARN/FAIL 才发邮件；主题带 [HDMP][告警]/[HDMP][恢复] 与 [严重]/[警告]。
#   * 防轰炸：$STATE_DIR/<check>.state 记录每项上次状态；同一故障在未恢复期间
#     只告警一次；恢复时发一封 [恢复]（也只一次）。状态迁移才触发邮件。
#   * 邮件走 Resend API；密钥在 $CONF（默认 /etc/hdmp-monitor.conf，600 root-only），
#     仓库里只有占位模板 deploy/monitor-server.conf.example。
#   * Resend 报发件域未验证一类错误时自动回退 onboarding@resend.dev，并在日志与
#     邮件正文注明；发信失败不改判检查项结果，只记日志（退出码仍反映检查异常）。
#   * 日志 $LOG 超过 $LOG_MAX 字节时截断保留后一半，防无限增长。
#
# 用法：
#   hdmp-rustdesk-monitor.sh                          常规检查（cron 调这个）
#   hdmp-rustdesk-monitor.sh --test                  额外发一封测试告警邮件
#   hdmp-rustdesk-monitor.sh --simulate-fail=pm2    注入假故障（演练告警/恢复链路）
#   hdmp-rustdesk-monitor.sh --simulate-warn=cert/api.hdmp.cn
set -uo pipefail

CONF="${HDMP_MONITOR_CONF:-/etc/hdmp-monitor.conf}"
STATE_DIR="${HDMP_MONITOR_STATE_DIR:-/var/lib/hdmp-monitor/state}"
LOG="${HDMP_MONITOR_LOG:-/var/log/hdmp-rustdesk-monitor.log}"
LOG_MAX="${HDMP_MONITOR_LOG_MAX:-524288}"
HOST_STR="$(hostname 2>/dev/null || echo unknown)"

TEST_MODE=0
SIM_FAIL=""
SIM_WARN=""
for a in "$@"; do
  case "$a" in
    --test) TEST_MODE=1 ;;
    --simulate-fail=*) SIM_FAIL="${a#--simulate-fail=}" ;;
    --simulate-warn=*) SIM_WARN="${a#--simulate-warn=}" ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

# 配置文件是 shell 可 source 的 KEY=value；密钥只存在于服务器上，不进仓库。
[ -r "$CONF" ] && . "$CONF"
RESEND_API_KEY="${RESEND_API_KEY:-}"
MAIL_TO="${MAIL_TO:-9600912@qq.com}"
MAIL_FROM="${MAIL_FROM:-HDMP <noreply@hdmp.cn>}"

# ---- 日志（先截断再 tee，保证本次运行全程留痕）----
if [ -f "$LOG" ]; then
  sz="$(stat -c %s "$LOG" 2>/dev/null || echo 0)"
  if [ "$sz" -gt "$LOG_MAX" ]; then
    tail -c $((LOG_MAX / 2)) "$LOG" > "$LOG.trunc" 2>/dev/null && mv "$LOG.trunc" "$LOG"
  fi
fi
mkdir -p "$(dirname "$LOG")" "$STATE_DIR"
exec > >(tee -a "$LOG") 2>&1

log() { echo "[$(date '+%F %T')] $*"; }

FAILS=0
WARNS=0
MAIL_FAIL=0
ALERT_ITEMS=()
RECOVER_ITEMS=()

state_prev() { awk '{print $1}' "$STATE_DIR/$1.state" 2>/dev/null; }
state_set() {
  # 检查名可含斜杠（如 cert/api.hdmp.cn），先建对应子目录
  mkdir -p "$STATE_DIR/$(dirname "$1")"
  printf '%s %s\n' "$2" "$(date +%s)" > "$STATE_DIR/$1.state.tmp"
  mv "$STATE_DIR/$1.state.tmp" "$STATE_DIR/$1.state"
}

# check <name> <OK|WARN|FAIL> <detail>
check() {
  local name="$1" level="$2" detail="$3"
  if [ "$SIM_FAIL" = "$name" ]; then
    level="FAIL"; detail="simulated: $detail"
  elif [ "$SIM_WARN" = "$name" ] && [ "$level" = "OK" ]; then
    level="WARN"; detail="simulated: $detail"
  fi
  local prev
  prev="$(state_prev "$name")"
  prev="${prev:-OK}"
  printf '%-4s %-24s %s\n' "$level" "$name" "$detail"
  case "$level" in
    WARN) WARNS=$((WARNS + 1)) ;;
    FAIL) FAILS=$((FAILS + 1)) ;;
  esac
  if [ "$level" != "OK" ] && [ "$level" != "$prev" ]; then
    # 状态迁移 -> 新告警（含升级/降级）
    ALERT_ITEMS+=("$level|$name|$detail")
    state_set "$name" "$level"
  elif [ "$level" = "OK" ] && [ "$prev" != "OK" ]; then
    RECOVER_ITEMS+=("$name|$prev")
    state_set "$name" "OK"
  elif [ "$level" != "OK" ]; then
    log "     (已就 $name 告警过且状态未变，本次不重发)"
  fi
}

log "monitor run start (host=$HOST_STR test=$TEST_MODE)"

# ---- systemd ----
for u in rustdesk-hbbs rustdesk-hbbr; do
  st="$(systemctl show -p ActiveState --value "$u" 2>/dev/null || echo missing)"
  if [ "$st" = "active" ]; then
    check "systemd/$u" OK "ActiveState=active"
  else
    check "systemd/$u" FAIL "ActiveState=$st"
  fi
done

# ---- pm2 ----
# jlist 是 pretty JSON：压成单行再按进程对象切行，便于 grep 单个进程的 status。
pm2j="$(pm2 jlist 2>/dev/null | tr '\n' ' ' | sed 's/},{/}\n{/g')"
if printf '%s\n' "$pm2j" | grep -q '"name": *"hdmp-rustdesk-api"'; then
  if printf '%s\n' "$pm2j" | grep '"name": *"hdmp-rustdesk-api"' | grep -q '"status": *"online"'; then
    check "pm2/hdmp-rustdesk-api" OK "status=online"
  else
    check "pm2/hdmp-rustdesk-api" FAIL "status!=online"
  fi
else
  check "pm2/hdmp-rustdesk-api" FAIL "not present in pm2 jlist"
fi

# ---- nginx ----
nst="$(systemctl show -p ActiveState --value nginx 2>/dev/null || echo missing)"
nout="$(nginx -t 2>&1)"
nrc=$?
if [ "$nst" != "active" ] && [ "$nrc" -eq 0 ]; then
  # The config is valid but nginx is down: a package upgrade or a transient DNS
  # failure during a restart left it stopped, and it serves the download page
  # and the client API. Bring it back and report what happened.
  log "     nginx is $nst with a valid config; starting it"
  if systemctl start nginx 2>&1; then
    sleep 2
    nst2="$(systemctl show -p ActiveState --value nginx 2>/dev/null || echo missing)"
    log "     nginx start -> $nst2"
  else
    log "     nginx start FAILED"
  fi
  nst="$nst2"
fi
if [ "$nst" = "active" ] && [ "$nrc" -eq 0 ]; then
  check "nginx" OK "active, nginx -t ok"
else
  check "nginx" FAIL "active=$nst nginx-t-rc=$nrc $(printf '%s' "$nout" | tail -1)"
fi

# ---- 监听端口 ----
listen="$(ss -tln 2>/dev/null | awk 'NR>1{print $4}')"
missing=""
for p in 21115 21116 21117 21118 21119; do
  printf '%s\n' "$listen" | grep -q ":${p}\$" || missing="$missing $p"
done
if [ -z "$missing" ]; then
  check "ports" OK "21115-21119 all LISTEN"
else
  check "ports" FAIL "missing LISTEN:$missing"
fi

# ---- API 本地回环存活 ----
code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:21114/version/latest 2>/dev/null || echo 000)"
if [ "$code" = "200" ]; then
  check "api" OK "http=200"
else
  check "api" FAIL "http=$code"
fi

# ---- 证书有效期 ----
# certbot 的证书名不一定等于目标域名（hdmp.cn 的证书名叫 www.hdmp.cn），
# 所以按 Domains 行逐字段精确匹配，而不是匹配 Certificate Name。
for h in api.hdmp.cn docs.hdmp.cn hdmp.cn; do
  d="$(certbot certificates 2>/dev/null | awk -v h="$h" '
    /^  Certificate Name:/ { cert=$3; hit=0 }
    /^    Domains:/ { hit=0; for(i=2;i<=NF;i++) if($i==h) hit=1 }
    /^    Expiry Date:/ { if (hit && match($0,/VALID: [0-9]+/)) { print substr($0,RSTART+7,RLENGTH-7); hit=0 } }
  ' | head -1)"
  if [ -z "$d" ]; then
    check "cert/$h" WARN "certbot 无该域名记录"
  elif [ "$d" -lt 30 ]; then
    check "cert/$h" WARN "剩余 ${d} 天 (<30)"
  else
    check "cert/$h" OK "剩余 ${d} 天"
  fi
done

# ---- 磁盘 / inode ----
use="$(df -P / | awk 'NR==2{print $5}' | tr -d '%')"
if [ "$use" -gt 85 ]; then
  check "disk" WARN "根分区已用 ${use}% (>85)"
else
  check "disk" OK "根分区已用 ${use}%"
fi
iuse="$(df -Pi / | awk 'NR==2{print $5}' | tr -d '%')"
if [ "$iuse" -gt 85 ]; then
  check "inode" WARN "根分区 inode 已用 ${iuse}% (>85)"
else
  check "inode" OK "根分区 inode 已用 ${iuse}%"
fi

# ---- 备份新鲜度 ----
newest="$(ls -1t /var/backups/hdmp/rustdesk/rustdesk-backup-*.tar.gz 2>/dev/null | head -1)"
if [ -z "$newest" ]; then
  check "backup" FAIL "没有备份包"
else
  ageh=$(( ($(date +%s) - $(stat -c %Y "$newest")) / 3600 ))
  if [ "$ageh" -gt 36 ]; then
    check "backup" WARN "最新备份包距今 ${ageh}h (>36h)"
  else
    check "backup" OK "最新备份包距今 ${ageh}h"
  fi
fi

# ---- 邮件 ----
# send_mail <subject> <body>：成功/失败只通过返回值表达，resend id 记在日志里
# （不在 stdout 输出，否则会被上面的 tee 再抄一份进日志）。
send_mail() {
  local subj="$1" body="$2" from="$MAIL_FROM"
  local payload resp code id
  payload="$(printf '%s' "$body" | python3 -c '
import json, sys
print(json.dumps({"from": sys.argv[1], "to": [sys.argv[2]],
                  "subject": sys.argv[3], "text": sys.stdin.read()}))' \
    "$from" "$MAIL_TO" "$subj")" || { log "MAIL: payload 构建失败（python3 不可用？）"; return 1; }
  resp="$(curl -s -m 20 -X POST https://api.resend.com/emails \
    -H "Authorization: Bearer ${RESEND_API_KEY}" -H 'Content-Type: application/json' \
    --data-binary "$payload" -w $'\n%{http_code}')"
  code="${resp##*$'\n'}"
  id="$(printf '%s' "$resp" | grep -o '"id": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')"
  if [ -n "$id" ]; then
    log "MAIL: sent (http=$code resend-id=$id)"
    return 0
  fi
  if printf '%s' "$resp" | grep -q 'missing_api_key'; then
    log "MAIL: FAILED http=$code missing_api_key —— 检查 $CONF 里的 RESEND_API_KEY"
    return 1
  fi
  # 发件域未验证一类错误：回退 Resend 测试发件人（只投递到账号本人邮箱）
  local body2="${body}
（注：Resend 主发件人未被接受，本封使用降级发件人 onboarding@resend.dev，仅投递到账号本人邮箱。）"
  payload="$(printf '%s' "$body2" | python3 -c '
import json, sys
print(json.dumps({"from": "onboarding@resend.dev", "to": [sys.argv[1]],
                  "subject": sys.argv[2], "text": sys.stdin.read()}))' \
    "$MAIL_TO" "$subj")" || return 1
  resp="$(curl -s -m 20 -X POST https://api.resend.com/emails \
    -H "Authorization: Bearer ${RESEND_API_KEY}" -H 'Content-Type: application/json' \
    --data-binary "$payload" -w $'\n%{http_code}')"
  code="${resp##*$'\n'}"
  id="$(printf '%s' "$resp" | grep -o '"id": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')"
  if [ -n "$id" ]; then
    log "MAIL: sent via DEGRADED sender onboarding@resend.dev (http=$code resend-id=$id)"
    return 0
  fi
  log "MAIL: FAILED http=$code $(printf '%s' "$resp" | tr '\n' ' ' | head -c 200)"
  return 1
}

now="$(date '+%F %T %Z')"
if [ ${#ALERT_ITEMS[@]} -gt 0 ] || [ ${#RECOVER_ITEMS[@]} -gt 0 ] || [ "$TEST_MODE" = 1 ]; then
  if [ "$TEST_MODE" = 1 ] && [ ${#ALERT_ITEMS[@]} -eq 0 ] && [ ${#RECOVER_ITEMS[@]} -eq 0 ]; then
    subj="[HDMP][测试] ${HOST_STR}: monitor 自检"
  elif [ ${#ALERT_ITEMS[@]} -eq 0 ]; then
    subj="[HDMP][恢复] ${HOST_STR}: ${#RECOVER_ITEMS[@]} 项已恢复"
  elif printf '%s\n' "${ALERT_ITEMS[@]}" | grep -q '^FAIL|'; then
    subj="[HDMP][告警][严重] ${HOST_STR}: ${#ALERT_ITEMS[@]} 项异常"
  else
    subj="[HDMP][告警][警告] ${HOST_STR}: ${#ALERT_ITEMS[@]} 项异常"
  fi
  log "MAIL: subject=${subj}"
  body="主机: ${HOST_STR}
时间: ${now}
监控: hdmp-rustdesk-monitor.sh"
  if [ ${#ALERT_ITEMS[@]} -gt 0 ]; then
    body="${body}

异常项:"
    for it in "${ALERT_ITEMS[@]}"; do
      IFS='|' read -r lvl nm dt <<< "$it"
      body="${body}
  [${lvl}] ${nm}: ${dt}"
    done
  fi
  if [ ${#RECOVER_ITEMS[@]} -gt 0 ]; then
    body="${body}

已恢复项:"
    for it in "${RECOVER_ITEMS[@]}"; do
      IFS='|' read -r nm pv <<< "$it"
      body="${body}
  [恢复] ${nm} (此前 ${pv})"
    done
  fi
  body="${body}

汇总: FAIL=${FAILS} WARN=${WARNS}
收件人: ${MAIL_TO}"
  if [ "$TEST_MODE" = 1 ] && [ ${#ALERT_ITEMS[@]} -gt 0 ]; then
    body="${body}
（本封为 --test 自检邮件，同时携带真实异常项。）"
  fi
  if send_mail "$subj" "$body"; then
    :
  else
    MAIL_FAIL=1
  fi
fi

rc=0
if [ "$FAILS" -gt 0 ] || [ "$WARNS" -gt 0 ] || [ "$MAIL_FAIL" -gt 0 ]; then
  rc=1
fi
log "monitor run end: exit=$rc (FAIL=$FAILS WARN=$WARNS mail_fail=$MAIL_FAIL alerts=${#ALERT_ITEMS[@]} recovers=${#RECOVER_ITEMS[@]})"
exit "$rc"