#!/usr/bin/env bash
# 风驰 WindRush installer v2.0: modular orchestrator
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
REMOTE_TARGETS="${WINDRUSH_REMOTE_TARGETS:-}"
REMOTE_TARGETS_FILE="${WINDRUSH_REMOTE_TARGETS_FILE:-}"
OUTBOUND_STRATEGY="${WINDRUSH_OUTBOUND_STRATEGY:-urltest}"
REMOTE_MUX="${WINDRUSH_REMOTE_MUX:-on}"
URLTEST_URL="${WINDRUSH_URLTEST_URL:-http://www.gstatic.com/generate_204}"
KEEP_LOCAL_DIRECT="${WINDRUSH_KEEP_LOCAL_DIRECT:-0}"
PROTOCOLS="${WINDRUSH_PROTOCOLS:-ss2022}"
REALITY_PORT="${WINDRUSH_REALITY_PORT:-443}"
REALITY_SNI="${WINDRUSH_REALITY_SNI:-www.microsoft.com}"
HY2_PORT="${WINDRUSH_HY2_PORT:-443}"
TLS_CERT="${WINDRUSH_TLS_CERT:-}"
TLS_KEY="${WINDRUSH_TLS_KEY:-}"
HY2_UP_MBPS="${WINDRUSH_HY2_UP_MBPS:-}"
HY2_DOWN_MBPS="${WINDRUSH_HY2_DOWN_MBPS:-}"
HY2_PORT_HOP="${WINDRUSH_HY2_PORT_HOP:-}"
SRS_ROUTING="${WINDRUSH_SRS_ROUTING:-off}"
CLIENT_MUX="${WINDRUSH_CLIENT_MUX:-on}"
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
  --remote-target URI    remote landing (repeatable): ss2022://method:pass@host:port#tag
                         or socks5://[user:pass@]host:port#tag (IPv6: [addr]:port)
  --remote-targets-file F  one remote URI per line (# comments); preferred: keeps
                         passwords out of the process list (ps aux)
  --outbound-strategy S  urltest (auto fastest+failover, default) | selector (fixed first)
  --remote-mux on|off    h2mux to ss2022 remotes (default on; socks5 ignores)
  --urltest-url URL      urltest probe URL (default gstatic generate_204)
  --keep-local-direct    first entry stays local-direct; rest chain to remotes
  --protocols LIST       ss2022,reality,hy2 any combo (default ss2022, v1.2-compatible)
  --reality-port N       VLESS-Reality TCP port (default 443)
  --reality-sni DOMAIN   Reality dest/SNI (default www.microsoft.com, a candidate
                         TLS1.3+H2 site; replace with any such domain you prefer)
  --hy2-port N           Hysteria2 UDP port (default 443; may equal reality TCP port)
  --tls-cert F --tls-key F  existing cert for hy2 (default: openssl self-signed,
                         SHA256 pin printed; clients pin it / skip verify)
  --hy2-up-mbps N        hy2 brutal bandwidth, CLIENT uplink Mbps (needs hy2).
                         Fill 80-90% of your real bandwidth: inflated values
                         make brutal over-send and SLOW you down. Unset = BBR auto
  --hy2-down-mbps N      hy2 brutal bandwidth, CLIENT downlink Mbps (same warning)
  --hy2-port-hop S-E     hy2 UDP port hopping range e.g. 20000-30000 (needs hy2):
                         clients hop ports in range; server adds iptables/nft
                         REDIRECT to --hy2-port when root+iptables/nft available,
                         else prints the script to run manually (never fakes it)
  --srs-routing on|off   client CN-direct routing (default off): sing-box client
                         gets geosite-cn/geoip-cn SRS rule-sets + fakeip/DoH dns,
                         mihomo gets a GEOSITE/GEOIP snippet to merge
  --client-mux on|off    client-side smux/h2mux (default on). High packet loss:
                         off avoids one lost packet stalling every multiplexed
                         stream (head-of-line blocking); pair with --remote-mux off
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
    --remote-target)
      echo "[WARN] --remote-target puts the remote password in the process list; prefer --remote-targets-file" >&2
      REMOTE_TARGETS="${REMOTE_TARGETS:+$REMOTE_TARGETS
}$2"; shift 2;;
    --remote-targets-file) REMOTE_TARGETS_FILE="$2"; shift 2;;
    --outbound-strategy) OUTBOUND_STRATEGY="$2"; shift 2;;
    --remote-mux) REMOTE_MUX="$2"; shift 2;;
    --urltest-url) URLTEST_URL="$2"; shift 2;;
    --keep-local-direct) KEEP_LOCAL_DIRECT=1; shift;;
    --protocols) PROTOCOLS="$2"; shift 2;;
    --reality-port) REALITY_PORT="$2"; shift 2;;
    --reality-sni) REALITY_SNI="$2"; shift 2;;
    --hy2-port) HY2_PORT="$2"; shift 2;;
    --tls-cert) TLS_CERT="$2"; shift 2;;
    --tls-key) TLS_KEY="$2"; shift 2;;
    --hy2-up-mbps) HY2_UP_MBPS="$2"; shift 2;;
    --hy2-down-mbps) HY2_DOWN_MBPS="$2"; shift 2;;
    --hy2-port-hop) HY2_PORT_HOP="$2"; shift 2;;
    --srs-routing) SRS_ROUTING="$2"; shift 2;;
    --client-mux) CLIENT_MUX="$2"; shift 2;;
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
case "$OUTBOUND_STRATEGY" in urltest|selector) ;; *) echo "bad outbound-strategy: $OUTBOUND_STRATEGY (urltest|selector)"; exit 1;; esac
case "$REMOTE_MUX" in on|off) ;; *) echo "bad remote-mux: $REMOTE_MUX (on|off)"; exit 1;; esac
case "$SRS_ROUTING" in on|off) ;; *) echo "bad srs-routing: $SRS_ROUTING (on|off)"; exit 1;; esac
case "$CLIENT_MUX" in on|off) ;; *) echo "bad client-mux: $CLIENT_MUX (on|off)"; exit 1;; esac
for _v in "$HY2_UP_MBPS" "$HY2_DOWN_MBPS"; do
  case "$_v" in ''|*[!0-9]*) [ -z "$_v" ] || { echo "bad hy2 mbps: $_v (positive integer Mbps; fill 80-90% of real bandwidth)"; exit 1; };; esac
done
if [ -n "$HY2_PORT_HOP" ]; then
  case "$HY2_PORT_HOP" in
    [0-9]*-[0-9]*) ;;
    *) echo "bad hy2-port-hop: $HY2_PORT_HOP (expected START-END like 20000-30000)"; exit 1;;
  esac
fi
case ",$PROTOCOLS," in
  *",reality,"*|*",hy2,"*|*",hysteria2,"*)
    [ "$MODE" = "kernel-only" ] && { echo "[ERR] --protocols reality/hy2 needs relay/direct mode (kernel-only has no sing-box)"; exit 1; } ;;
esac
if { [ -n "$TLS_CERT" ] && [ -z "$TLS_KEY" ]; } || { [ -z "$TLS_CERT" ] && [ -n "$TLS_KEY" ]; }; then
  echo "[ERR] --tls-cert and --tls-key must be given together"; exit 1
fi
if [ -n "$REMOTE_TARGETS_FILE" ] && [ ! -f "$REMOTE_TARGETS_FILE" ]; then
  echo "[ERR] --remote-targets-file not found: $REMOTE_TARGETS_FILE"; exit 1
fi
if { [ -n "$REMOTE_TARGETS" ] || [ -n "$REMOTE_TARGETS_FILE" ]; } && [ "$MODE" = "kernel-only" ]; then
  echo "[ERR] --remote-target needs relay/direct mode (kernel-only has no sing-box)"; exit 1
fi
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
  PUBLIC_HOST PUBLIC_PORT PROBE_PORT PROBE_PATH NO_UDP VERSION \
  REMOTE_TARGETS REMOTE_TARGETS_FILE OUTBOUND_STRATEGY REMOTE_MUX URLTEST_URL KEEP_LOCAL_DIRECT \
  PROTOCOLS REALITY_PORT REALITY_SNI HY2_PORT TLS_CERT TLS_KEY \
  HY2_UP_MBPS HY2_DOWN_MBPS HY2_PORT_HOP SRS_ROUTING CLIENT_MUX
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
outbound_strategy=$OUTBOUND_STRATEGY
remote_mux=$REMOTE_MUX
urltest_url=$URLTEST_URL
keep_local_direct=$KEEP_LOCAL_DIRECT
protocols=$PROTOCOLS
reality_port=$REALITY_PORT
reality_sni=$REALITY_SNI
hy2_port=$HY2_PORT
tls_cert=$TLS_CERT
tls_key=$TLS_KEY
hy2_up_mbps=$HY2_UP_MBPS
hy2_down_mbps=$HY2_DOWN_MBPS
hy2_port_hop=$HY2_PORT_HOP
srs_routing=$SRS_ROUTING
client_mux=$CLIENT_MUX
remote_enabled=$([ -n "$REMOTE_TARGETS" ] || [ -n "$REMOTE_TARGETS_FILE" ] && echo 1 || echo 0)
version=$VERSION
EOF
  chmod 600 "$1"
}

wr_apply_port_hop() {
  # $1 = conf/out dir containing hy2-port-hop.sh (generated by singbox.sh)
  [ -n "$HY2_PORT_HOP" ] || return 0
  case ",$PROTOCOLS," in *",hy2,"*|*",hysteria2,"*) ;; *) return 0;; esac
  local script="$1/hy2-port-hop.sh"
  if [ "$DRY_RUN" = "1" ]; then
    echo "[dry-run] port hopping: would apply REDIRECT udp/$HY2_PORT_HOP -> udp/$HY2_PORT via $script"
    echo "[dry-run] rollback would be: sudo bash $script rollback (rules are not persistent across reboot)"
    return 0
  fi
  if [ "$WR_IS_ROOT" = "1" ] && { command -v iptables >/dev/null 2>&1 || command -v nft >/dev/null 2>&1; }; then
    if bash "$script" apply; then
      echo "port hopping active: udp/$HY2_PORT_HOP -> udp/$HY2_PORT"
      echo "rollback: sudo bash $script rollback (re-run apply after reboot; rules are not persistent)"
    else
      echo "[WARN] port-hop REDIRECT apply failed; clients will hop ports but nothing redirects them." >&2
      echo "[WARN] fix manually: sudo bash $script apply   (or reinstall without --hy2-port-hop)" >&2
    fi
  else
    echo "[WARN] port hopping requested but not applied: needs root + iptables/nft (root=$WR_IS_ROOT)." >&2
    echo "[WARN] client configs already hop udp/$HY2_PORT_HOP; run as root to enable: sudo bash $script apply" >&2
    echo "[WARN] rollback after applying: sudo bash $script rollback" >&2
  fi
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
    wr_apply_port_hop "$OUT_DIR"
    gen_all_clients "$OUT_DIR/nodes.json" "$OUT_DIR/client"
    wr_write_service_files "$OUT_DIR/service" "${WR_BIN_DIR}/sing-box" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH"
  fi
  write_config_env "$OUT_DIR/config.env"
  install -m 755 "$SCRIPT_DIR/windrush" "$OUT_DIR/windrush" 2>/dev/null || cp "$SCRIPT_DIR/windrush" "$OUT_DIR/windrush"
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
export WR_SINGBOX_BIN
mkdir -p "$WR_CONF_DIR/client"
wr_build_singbox "$WR_CONF_DIR/sing-box.json" "$WR_CONF_DIR/credentials.txt" "$WR_CONF_DIR/nodes.json"
wr_apply_port_hop "$WR_CONF_DIR"
"$WR_SINGBOX_BIN" check -c "$WR_CONF_DIR/sing-box.json"
gen_all_clients "$WR_CONF_DIR/nodes.json" "$WR_CONF_DIR/client"
cp "$SCRIPT_DIR/probe204.py" "$WR_CONF_DIR/probe204.py"
echo "$VERSION" > "$WR_CONF_DIR/VERSION"
write_config_env "$WR_CONF_DIR/config.env"
mkdir -p "$WR_BIN_DIR"
install -m 755 "$SCRIPT_DIR/windrush" "$WR_BIN_DIR/windrush"
wr_install_services "$WR_SINGBOX_BIN" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH"

echo
echo "== 风驰 WindRush v$VERSION 安装完成 (mode=$MODE init=$WR_INIT) =="
echo "凭据(勿外发): $WR_CONF_DIR/credentials.txt"
echo "客户端配置(已填好地址密码, 按你的客户端拿): $WR_CONF_DIR/client/"
ls "$WR_CONF_DIR/client" | sed 's/^/  /'
wr_firewall_hint "${BASE_PORT}:$((BASE_PORT + COUNT - 1))" "$PROBE_PORT"
case ",$PROTOCOLS," in *",reality,"*) echo "防火墙/安全组另放行: ${REALITY_PORT}/tcp (Reality)";; esac
case ",$PROTOCOLS," in *",hy2,"*|*",hysteria2,"*) echo "防火墙/安全组另放行: ${HY2_PORT}/udp (Hysteria2)";; esac
[ -n "$HY2_PORT_HOP" ] && echo "防火墙/安全组另放行: ${HY2_PORT_HOP}/udp (Hysteria2 端口跳跃全段)"
[ "$SRS_ROUTING" = "on" ] && echo "SRS 分流已开: sing-box 客户端含 geosite-cn/geoip-cn + fakeip DNS; mihomo 文件内有 GEOSITE/GEOIP 片段待合并"
[ "$CLIENT_MUX" = "off" ] && echo "客户端 mux 已关 (高丢包模式): smux/multiplex enabled=false"
if command -v qrencode >/dev/null 2>&1 && [ -f "$WR_CONF_DIR/client/uris.txt" ]; then
  echo "首节点二维码(手机扫码导入):"
  head -n1 "$WR_CONF_DIR/client/uris.txt" | qrencode -t ANSIUTF8 || true
fi
echo "体检: windrush status   多入口: windrush check   一次性扫码导入: windrush share"
echo "回滚: bash server/uninstall.sh   恢复备份: bash server/uninstall.sh --restore $BACKUP"
