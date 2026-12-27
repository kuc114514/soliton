#!/usr/bin/env bash
# 风驰 WindRush installer: kernel tuning + sing-box SS2022/h2mux + 204 probe
# Modes: relay (transit+loopback+probe) | direct (single entry) | kernel-only
set -euo pipefail

MODE="${WINDRUSH_MODE:-${ACCEL_MODE:-relay}}"
BASE_PORT="${WINDRUSH_BASE_PORT:-${ACCEL_BASE_PORT:-9080}}"
COUNT="${WINDRUSH_COUNT:-${ACCEL_COUNT:-}}"
TARGET_BASE="${WINDRUSH_TARGET_BASE:-${ACCEL_TARGET_BASE:-8080}}"
TARGET_METHOD="${WINDRUSH_TARGET_METHOD:-${ACCEL_TARGET_METHOD:-aes-256-gcm}}"
TARGET_PASSWORD="${WINDRUSH_TARGET_PASSWORD:-${ACCEL_TARGET_PASSWORD:-}}"
PROBE_PORT="${WINDRUSH_PROBE_PORT:-${PROBE_PORT:-}}"
PUBLIC_IP="${WINDRUSH_PUBLIC_IP:-}"
DRY_RUN=0; INTERACTIVE=0; KEEP=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo dev)"

usage() {
  cat <<EOF
风驰 WindRush v$VERSION installer
Usage: sudo bash server/install.sh [--mode relay|direct|kernel-only] [options]
  --mode MODE            relay|direct|kernel-only (default relay)
  --port N               base port (default 9080)
  --count N              entries (relay default 8, direct default 1)
  --target-base N        loopback target base port (default 8080)
  --target-method M      loopback cipher (default aes-256-gcm)
  --target-password P    loopback password (relay count>1)
  --probe-port N         204 probe port (relay default 18080, 0=off)
  --public-ip IP         address written into client scripts (auto-detect)
  --interactive          wizard (ask mode/port/count)
  --keep-credentials     reuse existing passwords (upgrade)
  --dry-run              generate samples in ./out only
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; shift 2;;
    --port) BASE_PORT="$2"; shift 2;;
    --count) COUNT="$2"; shift 2;;
    --target-base) TARGET_BASE="$2"; shift 2;;
    --target-method) TARGET_METHOD="$2"; shift 2;;
    --target-password) TARGET_PASSWORD="$2"; shift 2;;
    --probe-port) PROBE_PORT="$2"; shift 2;;
    --public-ip) PUBLIC_IP="$2"; shift 2;;
    --interactive) INTERACTIVE=1; shift;;
    --keep-credentials) KEEP=1; shift;;
    --dry-run) DRY_RUN=1; shift;;
    -h|--help) usage; exit 0;;
    *) echo "unknown arg: $1"; usage; exit 1;;
  esac
done

if [ "$INTERACTIVE" = "1" ]; then
  echo "== 风驰 WindRush v$VERSION 接入向导 =="
  echo "模式: 1)中转加速 relay  2)直连加速 direct  3)仅内核调优 kernel-only"
  read -r -p "选择 [1]: " _m; case "${_m:-1}" in 2) MODE=direct;; 3) MODE=kernel-only;; *) MODE=relay;; esac
  if [ "$MODE" != "kernel-only" ]; then
    read -r -p "起始端口 [$BASE_PORT]: " _p; BASE_PORT="${_p:-$BASE_PORT}"
    _dc=8; [ "$MODE" = "direct" ] && _dc=1
    read -r -p "入口数量 [$_dc]: " _c; COUNT="${_c:-$_dc}"
    if [ "$MODE" = "relay" ] && [ "$COUNT" -gt 1 ] && [ -z "$TARGET_PASSWORD" ]; then
      read -r -s -p "原出口(8081+)密码: " TARGET_PASSWORD; echo
    fi
  fi
fi

case "$MODE" in relay|direct|kernel-only) ;; *) echo "bad mode: $MODE"; exit 1;; esac
[ -z "$COUNT" ] && { [ "$MODE" = "direct" ] && COUNT=1 || COUNT=8; }
[ -z "$PROBE_PORT" ] && { [ "$MODE" = "relay" ] && PROBE_PORT=18080 || PROBE_PORT=0; }
[ "$MODE" = "direct" ] && [ "$COUNT" -gt 1 ] && COUNT=1

gen_password() { head -c 16 /dev/urandom | base64; }

# reuse passwords on upgrade
declare -A OLD_PW=()
if [ "$KEEP" = "1" ] && [ -f /etc/windrush/credentials.txt ]; then
  while IFS= read -r line; do
    case "$line" in port=*password=*)
      _port="${line#port=}"; _port="${_port%% *}"
      OLD_PW["$_port"]="${line##*password=}";; esac
  done < /etc/windrush/credentials.txt
fi

write_sysctl() {
  cat > "$1" <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_notsent_lowat = 16384
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
EOF
}

build_config() {
  local cfg="$1" creds="$2" i port target pw first=1
  : > "$creds"
  {
    echo '{'
    echo '  "log": { "level": "warn" },'
    echo '  "inbounds": ['
    for i in $(seq 0 $((COUNT - 1))); do
      port=$((BASE_PORT + i))
      pw="${OLD_PW[$port]:-$(gen_password)}"
      echo "port=${port} password=${pw}" >> "$creds"
      [ $first -eq 1 ] && first=0 || echo ','
      printf '    { "type": "shadowsocks", "tag": "windrush-%s", "listen": "::", "listen_port": %s, "method": "2022-blake3-aes-128-gcm", "password": "%s", "multiplex": { "enabled": true } }' "$port" "$port" "$pw"
    done
    echo ''
    echo '  ],'
    echo '  "outbounds": ['
    printf '    { "type": "direct", "tag": "direct" }'
    if [ "$MODE" = "relay" ]; then
      for i in $(seq 1 $((COUNT - 1))); do
        port=$((BASE_PORT + i)); target=$((TARGET_BASE + i))
        printf ',\n    { "type": "shadowsocks", "tag": "loop-%s", "server": "127.0.0.1", "server_port": %s, "method": "%s", "password": "%s" }' "$port" "$target" "$TARGET_METHOD" "${TARGET_PASSWORD:-CHANGE_ME_TARGET_PASSWORD}"
      done
    fi
    echo ''
    echo '  ],'
    echo '  "route": { "rules": ['
    first=1
    if [ "$MODE" = "relay" ]; then
      for i in $(seq 1 $((COUNT - 1))); do
        port=$((BASE_PORT + i))
        [ $first -eq 1 ] && first=0 || echo ','
        printf '    { "inbound": "windrush-%s", "outbound": "loop-%s" }' "$port" "$port"
      done
      [ $first -eq 0 ] && echo ','
    fi
    printf '    { "inbound": "windrush-%s", "outbound": "direct" }\n' "$BASE_PORT"
    echo '  ], "final": "direct" }'
    echo '}'
  } > "$cfg"
}

gen_client() {
  # $1 template, $2 output, $3 creds
  local tpl="$1" out="$2" creds="$3" ip="$PUBLIC_IP"
  [ -z "$ip" ] && ip="__VPS_IP__"
  sed -e "s|__VPS_IP__|$ip|g" -e "s|var MODE = \"relay\"|var MODE = \"$MODE\"|" \
      -e "s|var PROBE_PORT = 18080|var PROBE_PORT = ${PROBE_PORT:-18080}|" "$tpl" > "$out"
  while IFS= read -r line; do
    case "$line" in port=*password=*)
      local _port="${line#port=}"; _port="${_port%% *}"
      local _pw="${line##*password=}"
      # escape sed replacement specials in base64 password
      local _esc; _esc="$(printf '%s' "$_pw" | sed -e 's/[\/&|]/\\&/g')"
      sed -i "s|__PASSWORD_${_port}__|$_esc|g" "$out";; esac
  done < "$creds"
  # expand extra loopback nodes into NODES if template only has first
  if [ "$COUNT" -gt 1 ]; then
    local extra="" i port pw esc
    for i in $(seq 1 $((COUNT - 1))); do
      port=$((BASE_PORT + i))
      pw="$(grep "^port=${port} " "$creds" | sed 's/.*password=//')"
      extra="${extra}  { name: \"⚡ 风驰出口$((i + 1))\", port: ${port}, password: \"${pw}\" },\n"
    done
    # insert before closing ]; of NODES (first occurrence)
    awk -v extra="$extra" 'BEGIN{done=0} /^\];/ && !done {printf "%s", extra; done=1} {print}' "$out" > "$out.tmp" && mv "$out.tmp" "$out"
  fi
}

if [ "$DRY_RUN" = "1" ]; then
  mkdir -p out/client
  write_sysctl out/99-windrush.conf
  if [ "$MODE" != "kernel-only" ]; then
    build_config out/sing-box.json out/credentials.txt
    gen_client "$REPO_DIR/client/flclash-override.js" out/client/flclash-override.js out/credentials.txt
    gen_client "$REPO_DIR/client/clash-verge-override.js" out/client/clash-verge-override.js out/credentials.txt
  fi
  echo "dry-run done (mode=$MODE): out/"
  exit 0
fi

[ "$(id -u)" = "0" ] || { echo "run as root: sudo bash server/install.sh"; exit 1; }

BACKUP="/root/backup-windrush-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP"
sysctl -a > "$BACKUP/sysctl-before.txt" 2>/dev/null || true
cp /etc/sysctl.d/99-windrush.conf "$BACKUP/" 2>/dev/null || true
cp -r /etc/windrush "$BACKUP/windrush-etc" 2>/dev/null || true
echo "backup: $BACKUP"

write_sysctl /etc/sysctl.d/99-windrush.conf
sysctl --system >/dev/null
echo "kernel tuning applied: $(sysctl -n net.ipv4.tcp_congestion_control)"

if [ "$MODE" = "kernel-only" ]; then
  echo "done (kernel-only). rollback: sudo bash server/uninstall.sh"
  exit 0
fi

command -v sing-box >/dev/null || curl -fsSL https://sing-box.app/install.sh | sh
mkdir -p /etc/windrush/client
build_config /etc/windrush/sing-box.json /etc/windrush/credentials.txt
chmod 600 /etc/windrush/credentials.txt
sing-box check -c /etc/windrush/sing-box.json

if [ -z "$PUBLIC_IP" ]; then
  PUBLIC_IP="$(curl -fsS4 --max-time 5 https://ifconfig.me 2>/dev/null || echo __VPS_IP__)"
fi
gen_client "$REPO_DIR/client/flclash-override.js" /etc/windrush/client/flclash-override.js /etc/windrush/credentials.txt
gen_client "$REPO_DIR/client/clash-verge-override.js" /etc/windrush/client/clash-verge-override.js /etc/windrush/credentials.txt
chmod 600 /etc/windrush/client/*.js
echo "$VERSION" > /etc/windrush/VERSION
printf 'mode=%s\nbase_port=%s\ncount=%s\ntarget_base=%s\nprobe_port=%s\n' "$MODE" "$BASE_PORT" "$COUNT" "$TARGET_BASE" "$PROBE_PORT" > /etc/windrush/config.env

cat > /etc/systemd/system/windrush.service <<'EOF'
[Unit]
Description=WindRush sing-box SS2022/h2mux
After=network.target
[Service]
ExecStart=/usr/bin/sing-box run -c /etc/windrush/sing-box.json
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now windrush
if [ "$PROBE_PORT" != "0" ]; then
  cp "$SCRIPT_DIR/probe204.py" /etc/windrush/probe204.py
  cat > /etc/systemd/system/windrush-probe.service <<EOF
[Unit]
Description=WindRush 204 probe
After=network.target
[Service]
ExecStart=/usr/bin/python3 /etc/windrush/probe204.py $PROBE_PORT
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now windrush-probe
fi
systemctl is-active windrush

echo
echo "== 风驰 WindRush v$VERSION 安装完成 (mode=$MODE) =="
echo "凭据(勿外发): /etc/windrush/credentials.txt"
echo "客户端脚本(已填好IP密码, 直接复制导入):"
echo "  FlClash:     cat /etc/windrush/client/flclash-override.js"
echo "  Clash Verge: cat /etc/windrush/client/clash-verge-override.js"
echo "安全组放行: ${BASE_PORT}-$((BASE_PORT + COUNT - 1))/tcp$([ "$PROBE_PORT" != "0" ] && echo ", ${PROBE_PORT}/tcp 探针")"
echo "回滚: sudo bash server/uninstall.sh"
