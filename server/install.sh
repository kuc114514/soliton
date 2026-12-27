#!/usr/bin/env bash
# 风驰 WindRush installer v1.1: modular orchestrator
#   L0 detect -> L1 pkg/kernel/service -> L2 sing-box -> L3 all-client generation
# Modes: relay (transit+loopback+probe) | direct | kernel-only
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo dev)"

MODE="${WINDRUSH_MODE:-${ACCEL_MODE:-relay}}"
BASE_PORT="${WINDRUSH_BASE_PORT:-${ACCEL_BASE_PORT:-9080}}"
COUNT="${WINDRUSH_COUNT:-${ACCEL_COUNT:-}}"
TARGET_BASE="${WINDRUSH_TARGET_BASE:-${ACCEL_TARGET_BASE:-8080}}"
TARGET_PROTO="${WINDRUSH_TARGET_PROTO:-ss}"
TARGET_METHOD="${WINDRUSH_TARGET_METHOD:-${ACCEL_TARGET_METHOD:-aes-256-gcm}}"
TARGET_PASSWORD="${WINDRUSH_TARGET_PASSWORD:-${ACCEL_TARGET_PASSWORD:-}}"
TARGET_USER="${WINDRUSH_TARGET_USER:-}"
PROBE_PORT="${WINDRUSH_PROBE_PORT:-${PROBE_PORT:-}}"
PROBE_PATH="${WINDRUSH_PROBE_PATH:-}"
PUBLIC_HOST="${WINDRUSH_PUBLIC_HOST:-${WINDRUSH_PUBLIC_IP:-}}"
PUBLIC_PORT="${WINDRUSH_PUBLIC_PORT:-}"
NO_UDP="${WINDRUSH_NO_UDP:-0}"
CLIENTS="${WINDRUSH_CLIENTS:-all}"
OUT_DIR="${WINDRUSH_OUT_DIR:-out}"
DRY_RUN=0; INTERACTIVE=0; KEEP=0

usage() {
  cat <<EOF
风驰 WindRush v$VERSION installer
Usage: bash server/install.sh [--mode relay|direct|kernel-only] [options]
  --mode MODE            relay|direct|kernel-only (default relay)
  --port N               base listen port (default 9080)
  --count N              entries (relay default 8, direct default 1)
  --target-base N        loopback target base port (default 8080)
  --target-proto P       loopback protocol: ss|socks|http (default ss)
  --target-method M      loopback ss cipher (default aes-256-gcm)
  --target-user U        loopback socks/http username
  --target-password P    loopback password (relay count>1)
  --probe-port N         204 probe port (relay default 18080, 0=off)
  --probe-path PATH      probe path (fresh install: random /p/xxxx; upgrade keeps old)
  --public-host HOST     address written into client configs (auto-detect v4/v6)
  --public-ip IP         alias of --public-host (v1 compat)
  --public-port N        NAT mapped public base port (client configs use this)
  --no-udp               clients write udp:false (UDP blocked/QoS networks)
  --clients LIST         all|flclash,verge,mihomo,singbox,surge,shadowrocket,loon,qx,uris,sub
  --interactive          wizard (environment summary + 2-3 questions)
  --keep-credentials     reuse existing passwords (upgrade)
  --dry-run              generate into --out-dir only, touch nothing
  --out-dir DIR          dry-run output dir (default ./out)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; shift 2;;
    --port) BASE_PORT="$2"; shift 2;;
    --count) COUNT="$2"; shift 2;;
    --target-base) TARGET_BASE="$2"; shift 2;;
    --target-proto) TARGET_PROTO="$2"; shift 2;;
    --target-method) TARGET_METHOD="$2"; shift 2;;
    --target-user) TARGET_USER="$2"; shift 2;;
    --target-password) TARGET_PASSWORD="$2"; shift 2;;
    --probe-port) PROBE_PORT="$2"; shift 2;;
    --probe-path) PROBE_PATH="$2"; shift 2;;
    --public-host|--public-ip) PUBLIC_HOST="$2"; shift 2;;
    --public-port) PUBLIC_PORT="$2"; shift 2;;
    --no-udp) NO_UDP=1; shift;;
    --clients) CLIENTS="$2"; shift 2;;
    --out-dir) OUT_DIR="$2"; shift 2;;
    --interactive) INTERACTIVE=1; shift;;
    --keep-credentials) KEEP=1; shift;;
    --dry-run) DRY_RUN=1; shift;;
    -h|--help) usage; exit 0;;
    *) echo "unknown arg: $1"; usage; exit 1;;
  esac
done

case "$MODE" in relay|direct|kernel-only) ;; *) echo "bad mode: $MODE"; exit 1;; esac
case "$TARGET_PROTO" in ss|socks|http) ;; *) echo "bad target-proto: $TARGET_PROTO"; exit 1;; esac
[ -z "$COUNT" ] && { [ "$MODE" = "direct" ] && COUNT=1 || COUNT=8; }
[ -z "$PROBE_PORT" ] && { [ "$MODE" = "relay" ] && PROBE_PORT=18080 || PROBE_PORT=0; }

# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/detect.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/kernel.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/pkg.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/service.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/singbox.sh"

export DRY_RUN
wr_detect_env

if [ "$INTERACTIVE" = "1" ]; then
  echo "== 风驰 WindRush v$VERSION 接入向导 =="
  wr_print_env_summary
  echo "模式: 1)中转加速 relay  2)直连加速 direct  3)仅内核调优 kernel-only"
  read -r -p "选择 [1]: " _m; case "${_m:-1}" in 2) MODE=direct;; 3) MODE=kernel-only;; *) MODE=relay;; esac
  if [ "$MODE" = "kernel-only" ] && [ "$WR_CAN_SYSCTL" != "1" ]; then
    echo "[ERR] 当前环境无内核调优权限，kernel-only 无事可做。请选择 relay/direct（应用层加速仍可用）。"
    exit 1
  fi
  if [ "$MODE" != "kernel-only" ]; then
    # suggest a free base port
    while command -v ss >/dev/null 2>&1 && ss -tln 2>/dev/null | grep -q ":${BASE_PORT} "; do
      BASE_PORT=$((BASE_PORT + 100))
    done
    read -r -p "起始端口 [$BASE_PORT]: " _p; BASE_PORT="${_p:-$BASE_PORT}"
    _dc=8; [ "$MODE" = "direct" ] && _dc=1
    read -r -p "入口数量 [$_dc]: " _c; COUNT="${_c:-$_dc}"
    if [ "$MODE" = "relay" ] && [ "$COUNT" -gt 1 ]; then
      read -r -p "回环出口协议 ss/socks/http [$TARGET_PROTO]: " _tp; TARGET_PROTO="${_tp:-$TARGET_PROTO}"
      if [ -z "$TARGET_PASSWORD" ]; then
        read -r -s -p "原出口密码 (无密码回车): " TARGET_PASSWORD; echo
      fi
    fi
    [ "$MODE" = "direct" ] && PROBE_PORT=0
  fi
fi

# probe path: keep old on upgrade (v1 clients), random on fresh relay install
OLD_CONFIG="$WR_CONF_DIR/config.env"
if [ -z "$PROBE_PATH" ] && [ -f "$OLD_CONFIG" ]; then
  PROBE_PATH="$(sed -n 's/^probe_path=//p' "$OLD_CONFIG" | head -n1)"
fi
if [ -z "$PROBE_PATH" ]; then
  if [ "$KEEP" = "1" ]; then PROBE_PATH="/generate_204"
  elif [ "$PROBE_PORT" != "0" ]; then PROBE_PATH="/p/$(head -c 4 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  else PROBE_PATH="/generate_204"; fi
fi
case "$PROBE_PATH" in /*) ;; *) PROBE_PATH="/$PROBE_PATH";; esac

# public host: explicit > IPv4 > IPv6 > placeholder
if [ -z "$PUBLIC_HOST" ]; then
  if [ -n "$WR_IPV4" ]; then PUBLIC_HOST="$WR_IPV4"
  elif [ -n "$WR_IPV6" ]; then PUBLIC_HOST="$WR_IPV6"
  else PUBLIC_HOST="__VPS_IP__"; fi
fi
if [ "$WR_IS_NAT" = "1" ] && [ -z "$PUBLIC_PORT" ] && [ "$DRY_RUN" != "1" ]; then
  echo "[WARN] 疑似 NAT 环境：如端口经映射对外，请用 --public-host/--public-port 指定客户端写入地址"
fi

export MODE BASE_PORT COUNT TARGET_BASE TARGET_PROTO TARGET_METHOD TARGET_PASSWORD TARGET_USER \
  PUBLIC_HOST PUBLIC_PORT PROBE_PORT PROBE_PATH NO_UDP VERSION
OLD_CREDS_FILE=""
[ "$KEEP" = "1" ] && [ -f "$WR_CONF_DIR/credentials.txt" ] && OLD_CREDS_FILE="$WR_CONF_DIR/credentials.txt"
export OLD_CREDS_FILE

write_config_env() {
  cat > "$1" <<EOF
mode=$MODE
base_port=$BASE_PORT
count=$COUNT
target_base=$TARGET_BASE
target_proto=$TARGET_PROTO
probe_port=$PROBE_PORT
probe_path=$PROBE_PATH
public_host=$PUBLIC_HOST
public_port=$PUBLIC_PORT
no_udp=$NO_UDP
version=$VERSION
EOF
  chmod 600 "$1"
}

gen_all_clients() {
  # $1 = nodes.json, $2 = client out dir
  python3 "$SCRIPT_DIR/lib/gen_clients.py" "$1" "$2" "--clients=$CLIENTS"
}

if [ "$DRY_RUN" = "1" ]; then
  wr_print_env_summary
  mkdir -p "$OUT_DIR/client" "$OUT_DIR/service"
  wr_write_sysctl "$OUT_DIR/99-windrush.conf"
  if [ "$MODE" != "kernel-only" ]; then
    wr_build_singbox "$OUT_DIR/sing-box.json" "$OUT_DIR/credentials.txt" "$OUT_DIR/nodes.json"
    gen_all_clients "$OUT_DIR/nodes.json" "$OUT_DIR/client"
    wr_write_service_files "$OUT_DIR/service" "${WR_BIN_DIR}/sing-box" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH"
  fi
  write_config_env "$OUT_DIR/config.env"
  echo "dry-run done (mode=$MODE init=$WR_INIT): $OUT_DIR/"
  exit 0
fi

wr_print_env_summary
wr_ensure_deps

BACKUP_BASE="/root"; [ "$WR_IS_ROOT" = "1" ] || BACKUP_BASE="$HOME/.windrush-backups"
BACKUP="$BACKUP_BASE/backup-windrush-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP"
sysctl -a > "$BACKUP/sysctl-before.txt" 2>/dev/null || true
cp /etc/sysctl.d/99-windrush.conf "$BACKUP/" 2>/dev/null || true
cp -r "$WR_CONF_DIR" "$BACKUP/windrush-etc" 2>/dev/null || true
echo "backup: $BACKUP"

wr_apply_sysctl

if [ "$MODE" = "kernel-only" ]; then
  echo "done (kernel-only). rollback: bash server/uninstall.sh"
  exit 0
fi

wr_ensure_singbox
mkdir -p "$WR_CONF_DIR/client"
wr_build_singbox "$WR_CONF_DIR/sing-box.json" "$WR_CONF_DIR/credentials.txt" "$WR_CONF_DIR/nodes.json"
"$WR_SINGBOX_BIN" check -c "$WR_CONF_DIR/sing-box.json"
gen_all_clients "$WR_CONF_DIR/nodes.json" "$WR_CONF_DIR/client"
cp "$SCRIPT_DIR/probe204.py" "$WR_CONF_DIR/probe204.py"
echo "$VERSION" > "$WR_CONF_DIR/VERSION"
write_config_env "$WR_CONF_DIR/config.env"
wr_install_services "$WR_SINGBOX_BIN" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH"

echo
echo "== 风驰 WindRush v$VERSION 安装完成 (mode=$MODE init=$WR_INIT) =="
echo "凭据(勿外发): $WR_CONF_DIR/credentials.txt"
echo "客户端配置(已填好地址密码, 按你的客户端拿): $WR_CONF_DIR/client/"
ls "$WR_CONF_DIR/client" | sed 's/^/  /'
wr_firewall_hint "${BASE_PORT}:$((BASE_PORT + COUNT - 1))" "$PROBE_PORT"
if command -v qrencode >/dev/null 2>&1 && [ -f "$WR_CONF_DIR/client/uris.txt" ]; then
  echo "首节点二维码(手机扫码导入):"
  head -n1 "$WR_CONF_DIR/client/uris.txt" | qrencode -t ANSIUTF8 || true
fi
echo "回滚: bash server/uninstall.sh   恢复备份: bash server/uninstall.sh --restore $BACKUP"
