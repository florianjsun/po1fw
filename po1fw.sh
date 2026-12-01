#!/bin/sh
# po1fw - 咕咕云腾讯大带宽（po1）防火墙自动加白（OpenWrt / Linux / macOS / Termux 通用版）
# https://github.com/florianjsun/po1fw
#
# 用法:
#   PO1FW_TOKENS="ctecsfw_xxx" ./po1fw.sh           # 环境变量方式
#   ./po1fw.sh ctecsfw_xxx,ctecsfw_yyy              # 参数方式（多 token 逗号/| 分割，可选 @N 槽位）
#   ./po1fw.sh uninstall                            # 卸载定时任务、hotplug、配置文件与已安装脚本
#   ./po1fw.sh --help                               # 查看帮助
#
# 配置文件（可选，优先级低于命令行参数与环境变量）:
#   /etc/po1fw.conf 或 ~/.config/po1fw/po1fw.conf
#   内容示例: PO1FW_TOKENS="ctecsfw_xxx,ctecsfw_yyy"
#
# API 说明:
#   GET https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=<token>[&slot=N]
# 注意:
#   - 咕咕云接口仅支持 GET（POST 返回 404）
#   - 加白粒度为 /32 单 IP（entry_policy=single_ip），同段重拨换 IP 亦需重新加白
#   - 代理环境下请确保 www.guguyun.com 走 DIRECT 直连

set -u

PATH="${PATH:+$PATH:}/usr/local/sbin:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

API_URL="${PO1FW_API:-https://www.guguyun.com/cany_tencentecs/firewall/whitelist}"
EXPLICIT_CONF="${PO1FW_CONF:-}"
CURL_BIN="${PO1FW_CURL:-curl}"
CURL_BASE_OPTS="-4sS --connect-timeout 10 -m 20"
HTTP_RETRY="${PO1FW_RETRY:-3}"
RETRY_DELAY="${PO1FW_RETRY_DELAY:-3}"

usage() {
  cat <<'EOF'
用法:
  po1fw                             读取配置并执行加白
  po1fw <tokens>                    使用指定 token 加白（多个用 , 或 | 分隔，可选 @槽位）
  po1fw uninstall                   卸载定时任务、hotplug、配置文件与已安装的 po1fw
  po1fw -h | --help                 显示此帮助信息

环境变量:
  PO1FW_TOKENS                      token 列表（如 "ctecsfw_aaa,ctecsfw_bbb"）
  PO1FW_CONF                        指定配置文件路径
  PO1FW_API                         覆盖默认加白 API 地址

示例:
  po1fw ctecsfw_xxx
  po1fw ctecsfw_aaa,ctecsfw_bbb
  PO1FW_TOKENS="ctecsfw_xxx" po1fw
EOF
}

log() {
  ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)
  if [ -n "$ts" ]; then
    printf '[po1fw %s] %s\n' "$ts" "$*"
  else
    printf '[po1fw] %s\n' "$*"
  fi
}

run_uninstall() {
  is_root=0
  [ "$(id -u 2>/dev/null || printf 1)" = "0" ] && is_root=1

  if [ "$is_root" = "1" ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    if [ -f /etc/systemd/system/po1fw.timer ] || [ -f /etc/systemd/system/po1fw.service ]; then
      systemctl disable --now po1fw.timer >/dev/null 2>&1 || true
      rm -f /etc/systemd/system/po1fw.timer /etc/systemd/system/po1fw.service
      systemctl daemon-reload >/dev/null 2>&1 || true
      log "已移除 systemd 定时任务 (po1fw.timer)"
    fi
  fi

  if [ "$is_root" = "1" ] && [ -f /etc/crontabs/root ]; then
    if grep -q 'po1fw' /etc/crontabs/root 2>/dev/null; then
      sed -i '\#po1fw#d' /etc/crontabs/root
      /etc/init.d/cron restart >/dev/null 2>&1 || true
      log "已清理 OpenWrt crontab 条目"
    fi
  fi

  if command -v crontab >/dev/null 2>&1; then
    if crontab -l 2>/dev/null | grep -q 'po1fw'; then
      ( crontab -l 2>/dev/null | grep -v 'po1fw' || true ) | crontab -
      log "已清理当前用户 crontab 条目"
    fi
  fi

  if [ "$is_root" = "1" ] && [ -f /etc/hotplug.d/iface/99-po1fw ]; then
    rm -f /etc/hotplug.d/iface/99-po1fw
    log "已移除 OpenWrt hotplug 触发器 (/etc/hotplug.d/iface/99-po1fw)"
  fi

  user_conf="${XDG_CONFIG_HOME:-${HOME:-}/.config}/po1fw/po1fw.conf"
  for cf in "$EXPLICIT_CONF" "$user_conf" "${PREFIX:-/data/data/com.termux/files/usr}/etc/po1fw.conf"; do
    if [ -n "$cf" ] && [ -f "$cf" ]; then
      rm -f "$cf"
      rmdir "$(dirname "$cf")" 2>/dev/null || true
      log "已删除配置文件 $cf"
    fi
  done
  if [ "$is_root" = "1" ] && [ -f /etc/po1fw.conf ]; then
    rm -f /etc/po1fw.conf
    log "已删除配置文件 /etc/po1fw.conf"
  fi

  for bp in \
    "${XDG_BIN_HOME:-${HOME:-}/.local/bin}/po1fw" \
    "${PREFIX:-/data/data/com.termux/files/usr}/bin/po1fw"; do
    if [ -n "$bp" ] && [ -f "$bp" ]; then
      rm -f "$bp"
      log "已删除主程序 $bp"
    fi
  done
  if [ "$is_root" = "1" ]; then
    for sbp in /usr/local/bin/po1fw /usr/bin/po1fw; do
      if [ -f "$sbp" ]; then
        rm -f "$sbp"
        log "已删除主程序 $sbp"
      fi
    done
    rm -f /tmp/po1fw.log 2>/dev/null || true
  fi

  log "✅ po1fw 已完成卸载"
  exit 0
}

# 安全解析配置文件（纯文本解析，不执行任意 shell 命令）
read_conf_tokens() {
  cf="$1"
  [ -f "$cf" ] || return 1
  out=""
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$line" in
      ""|\#*) continue ;;
      PO1FW_TOKENS=*)
        val=${line#PO1FW_TOKENS=}
        val=$(printf '%s' "$val" | sed 's/^["'\'']//; s/["'\'']$//')
        if [ -n "$val" ]; then
          out="${out:+${out},}${val}"
        fi
        ;;
      ctecsfw_*)
        out="${out:+${out},}${line}"
        ;;
    esac
  done < "$cf"
  printf '%s' "$out"
}

normalize_tokens() {
  printf '%s' "$1" \
    | sed 's/，/,/g; s/、/,/g' \
    | tr '|;\r\n\t ' ',,,,,,' \
    | sed 's/,,*/,/g; s/^,//; s/,$//'
}

validate_entry() {
  item="$1"
  tok_part=${item%%@*}
  slot_part=""
  case "$item" in *@*) slot_part=${item#*@} ;; esac

  case "$tok_part" in
    ctecsfw_?*)
      case "$tok_part" in
        *[!A-Za-z0-9_-]*)
          log "❌ token 含非法字符（请确认已替换占位符）: $item"
          return 1
          ;;
      esac
      ;;
    *)
      log "❌ 无效 token（须以 ctecsfw_ 开头）: $item"
      return 1
      ;;
  esac

  if [ -n "$slot_part" ]; then
    case "$slot_part" in
      *[!0-9]*)
        log "❌ 槽位号必须为非负整数（如 @0）: $item"
        return 1
        ;;
    esac
  else
    case "$item" in
      *@)
        log "❌ @ 后缺少槽位号: $item"
        return 1
        ;;
    esac
  fi
  return 0
}

extract_json_str() {
  # 从扁平或嵌套 JSON 中提取指定 key 的字符串值，并反转义 \/
  json="$1"
  key="$2"
  printf '%s' "$json" \
    | sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" \
    | head -n 1 \
    | sed 's/\\\//\//g'
}

extract_json_num() {
  json="$1"
  key="$2"
  printf '%s' "$json" \
    | sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p" \
    | head -n 1
}

is_retryable() {
  rc="$1"
  http_code="$2"
  body="$3"
  [ "$rc" -ne 0 ] && return 0
  case "$http_code" in
    429|5??|000|"") return 0 ;;
    200)
      # 非 JSON 或网关瞬时错误页允许重试
      printf '%s' "$body" | grep -q '"status"' && return 1
      return 0
      ;;
    *) return 1 ;;
  esac
}

call_one() {
  idx="$1"
  entry="$2"
  validate_entry "$entry" || return 1

  tok="${entry%%@*}"
  slot=""
  case "$entry" in *@*) slot="${entry#*@}" ;; esac

  url="${API_URL}?token=${tok}"
  pin_tag=""
  if [ -n "$slot" ]; then
    url="${url}&slot=${slot}"
    pin_tag=" @${slot}"
  fi

  attempt=1
  while [ "$attempt" -le "$HTTP_RETRY" ]; do
    # shellcheck disable=SC2086
    resp=$("$CURL_BIN" $CURL_BASE_OPTS -w '\n%{http_code}' "$url" 2>&1)
    rc=$?
    http_code=$(printf '%s\n' "$resp" | tail -n 1)
    body=$(printf '%s\n' "$resp" | sed '$d')

    if [ "$rc" -eq 0 ] && [ "$http_code" = "200" ]; then
      api_status=$(extract_json_num "$body" "status")
      if [ "$api_status" = "200" ]; then
        cidr=$(extract_json_str "$body" "cidr")
        action=$(extract_json_str "$body" "action")
        mode=$(extract_json_str "$body" "mode")
        changed=$(extract_json_num "$body" "changed")
        removed=$(extract_json_str "$body" "removed_cidr")
        msg=$(extract_json_str "$body" "msg")

        extra=""
        [ -n "$removed" ] && extra=" removed=${removed}"
        log "#${idx}${pin_tag} ✅ IP=${cidr:-unknown} action=${action:-ok} mode=${mode:-fifo} changed=${changed:-0}${extra}${msg:+ · $msg}"
        return 0
      fi
      api_msg=$(extract_json_str "$body" "msg")
      if [ -n "$api_status" ]; then
        log "#${idx}${pin_tag} ❌ 接口返回错误 (status=${api_status}): ${api_msg:-$body}"
        return 1
      fi
    fi

    if [ "$attempt" -lt "$HTTP_RETRY" ] && is_retryable "$rc" "$http_code" "$body"; then
      log "#${idx}${pin_tag} ⚠️ 第 ${attempt}/${HTTP_RETRY} 次请求失败 (rc=${rc}, http=${http_code})，${RETRY_DELAY}s 后重试..."
      sleep "$RETRY_DELAY"
      attempt=$((attempt + 1))
      continue
    fi

    log "#${idx}${pin_tag} ❌ 请求失败 (rc=${rc}, http=${http_code}): ${body}"
    return 1
  done
  return 1
}

ARG_TOKENS=""
case "${1:-}" in
  -h|--help|help)
    usage
    exit 0
    ;;
  uninstall|remove)
    run_uninstall
    ;;
  -*)
    printf 'po1fw: 未知选项: %s\n' "$1" >&2
    usage >&2
    exit 2
    ;;
  "") ;;
  *) ARG_TOKENS="$1" ;;
esac

if ! command -v "$CURL_BIN" >/dev/null 2>&1; then
  log "❌ 未找到 curl，请先安装 curl"
  exit 1
fi

RAW_TOKENS=""
if [ -n "$ARG_TOKENS" ]; then
  RAW_TOKENS="$ARG_TOKENS"
elif [ -n "${PO1FW_TOKENS:-}" ]; then
  RAW_TOKENS="$PO1FW_TOKENS"
else
  user_conf="${XDG_CONFIG_HOME:-${HOME:-}/.config}/po1fw/po1fw.conf"
  termux_conf="${PREFIX:-/data/data/com.termux/files/usr}/etc/po1fw.conf"
  for cf in "$EXPLICIT_CONF" "/etc/po1fw.conf" "$user_conf" "$termux_conf"; do
    if [ -n "$cf" ] && [ -f "$cf" ]; then
      RAW_TOKENS=$(read_conf_tokens "$cf")
      [ -n "$RAW_TOKENS" ] && break
    fi
  done
fi

NORM_TOKENS=$(normalize_tokens "$RAW_TOKENS")
if [ -z "$NORM_TOKENS" ]; then
  log "❌ 未配置 token。请通过参数、PO1FW_TOKENS 环境变量或配置文件设置 ctecsfw_ token"
  exit 1
fi

fail=0
idx=0
OLDIFS=$IFS
IFS=','
for item in $NORM_TOKENS; do
  IFS=$OLDIFS
  [ -n "$item" ] || { IFS=','; continue; }
  idx=$((idx + 1))
  call_one "$idx" "$item" || fail=1
  IFS=','
done
IFS=$OLDIFS

exit "$fail"
