#!/usr/bin/env bash
# Soliton 孤波 installer（原风驰 WindRush） v3.1: modular orchestrator (direct-first, read-only detect, non-destructive)
#   L0 detect -> L0.5 planner -> L1 pkg/kernel/service -> L2 sing-box -> L3 all-client generation
# Modes: auto (direct-first) | direct | relay | egress | router | kernel-only
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo dev)"

MODE="${WINDRUSH_MODE:-${ACCEL_MODE:-relay}}"
MODE_EXPLICIT=0
[ -n "${WINDRUSH_MODE:-}${ACCEL_MODE:-}" ] && MODE_EXPLICIT=1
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
REMOTE_MUX="${WINDRUSH_REMOTE_MUX:-off}"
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
CLIENT_MUX="${WINDRUSH_CLIENT_MUX:-auto}"
EGRESS_MODE="${WINDRUSH_EGRESS_MODE:-split}"
NO_TOUCH_EXISTING=1
EXPERIMENTAL_V2_EGRESS="${WINDRUSH_EXPERIMENTAL_V2_EGRESS:-0}"
FIXTURE_FILE="${WINDRUSH_FIXTURE:-}"
DETECT_ONLY=0; DETECT_JSON=0
PLAN_SCENARIO=""
DRY_RUN=0; INTERACTIVE=0; KEEP=0; ASSUME_YES=0; PROFILE_FILE=""; SAVE_PROFILE=""

usage() {
  cat <<EOF
Soliton 孤波 v$VERSION installer
Usage: bash server/install.sh [--mode auto|direct|relay|egress|router|kernel-only] [options]
  --detect-only          read-only environment & existing-node audit (zero credentials, touches nothing)
  --json                 with --detect-only, emit sanitized JSON EnvironmentProfile
  --fixture FILE         mock detector fixture JSON (for offline testing / dry-run)
  --mode MODE            auto|direct|relay|egress|router|kernel-only
                         (auto = direct-first adaptive; v2.0.1 CLI default remains relay)
  --egress-mode M        split (default, AI/streaming via residential) | global (with --mode egress)
  --no-touch-existing    never modify existing node configs (default: on)
  --experimental-v2-egress  opt-in experimental v2 egress (default: off)
  --port N               base listen port (default 9080)
  --count N              entries (relay default 8, direct default 1)
  --target-base N        loopback target base port (default 8080)
  --target-proto P       loopback protocol: ss|socks|http (default ss)
  --target-method M      loopback ss cipher (default aes-256-gcm)
  --target-user U        loopback socks/http username
  --target-password P    loopback password (relay count>1)
  --probe-port N         204 probe port (relay default 18080, 0=off)
  --probe-path PATH      probe path (default fixed /generate_204; upgrade keeps old)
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
  --remote-mux on|off    h2mux to ss2022 remotes (default off; socks5 ignores)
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
  --client-mux auto|on|off client-side smux/h2mux (default auto: direct on,
                         relay off — relay mux measured negative at peak).
                         on forces mux both modes; off disables (high loss)
  --interactive          wizard (environment summary + 2-3 questions)
  --yes, -y              non-interactive: planner recommendation + safe defaults
                         (no mode given = auto direct-first; never prompts)
  --config FILE          load desensitized profile.json (mode/port/count/protocols/
                         egress/mux/srs; passwords are never stored in profiles)
  --save-config FILE     save desensitized profile.json for reuse/migration
  --keep-credentials     reuse existing passwords (upgrade)
  --dry-run              generate into --out-dir only, touch nothing
  --out-dir DIR          dry-run output dir (default ./out)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; MODE_EXPLICIT=1; shift 2;;
    --detect-only) DETECT_ONLY=1; shift;;
    --json) DETECT_JSON=1; shift;;
    --fixture) FIXTURE_FILE="$2"; shift 2;;
    --egress-mode) EGRESS_MODE="$2"; shift 2;;
    --no-touch-existing) NO_TOUCH_EXISTING=1; shift;;
    --experimental-v2-egress) EXPERIMENTAL_V2_EGRESS=1; shift;;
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
    --yes|-y) ASSUME_YES=1; INTERACTIVE=0; shift;;
    --config) PROFILE_FILE="$2"; shift 2;;
    --save-config) SAVE_PROFILE="$2"; shift 2;;
    --keep-credentials) KEEP=1; shift;;
    --dry-run) DRY_RUN=1; shift;;
    -h|--help) usage; exit 0;;
    *) echo "unknown arg: $1"; usage; exit 1;;
  esac
done

if [ -n "$PROFILE_FILE" ]; then
  [ -f "$PROFILE_FILE" ] || { echo "[ERR] --config not found: $PROFILE_FILE"; exit 1; }
  _prof_exports="$(python3 - "$PROFILE_FILE" <<'PYEOF'
import json, shlex, sys
allowed = {"mode":"MODE","base_port":"BASE_PORT","count":"COUNT","protocols":"PROTOCOLS",
  "egress_mode":"EGRESS_MODE","client_mux":"CLIENT_MUX","srs_routing":"SRS_ROUTING",
  "reality_port":"REALITY_PORT","hy2_port":"HY2_PORT","probe_port":"PROBE_PORT"}
try:
    prof = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(f"echo '[ERR] bad profile json: {type(e).__name__}'; exit 1"); sys.exit(0)
for k, var in allowed.items():
    if k in prof and prof[k] not in (None, ""):
        print(f"{var}={shlex.quote(str(prof[k]))}")
if "mode" in prof:
    print("MODE_EXPLICIT=1")
PYEOF
)"
  eval "$_prof_exports"
fi
if [ "$ASSUME_YES" = "1" ] && [ "$MODE_EXPLICIT" != "1" ]; then
  MODE="auto"; MODE_EXPLICIT=1
fi

case "$MODE" in auto|relay|direct|egress|router|kernel-only) ;; *) echo "bad mode: $MODE"; exit 1;; esac
case "$EGRESS_MODE" in split|global) ;; *) echo "bad egress-mode: $EGRESS_MODE (split|global)"; exit 1;; esac
if [ -n "$FIXTURE_FILE" ] && [ ! -f "$FIXTURE_FILE" ]; then
  echo "[ERR] --fixture not found: $FIXTURE_FILE"; exit 1
fi

# --detect-only: pure read-only audit, zero credentials, touches nothing.
if [ "$DETECT_ONLY" = "1" ]; then
  _det_args=(--detect-only)
  [ "$DETECT_JSON" = "1" ] && _det_args+=(--json)
  [ -n "$FIXTURE_FILE" ] && _det_args+=(--fixture "$FIXTURE_FILE")
  python3 "$SCRIPT_DIR/lib/detector.py" "${_det_args[@]}"
  if [ "$DETECT_JSON" != "1" ]; then
    _plan_goal="auto"
    [ "$MODE_EXPLICIT" = "1" ] && _plan_goal="$MODE"
    _plan_args=(--goal "$_plan_goal" --base-port "$BASE_PORT" --reality-port "$REALITY_PORT" --hy2-port "$HY2_PORT" --protocols "$PROTOCOLS" --egress-mode "$EGRESS_MODE")
    [ -n "$COUNT" ] && _plan_args+=(--count "$COUNT")
    [ -n "$PROBE_PORT" ] && _plan_args+=(--probe-port "$PROBE_PORT")
    [ -n "$FIXTURE_FILE" ] && _plan_args+=(--fixture "$FIXTURE_FILE")
    [ "$EXPERIMENTAL_V2_EGRESS" = "1" ] && _plan_args+=(--experimental-v2-egress)
    python3 "$SCRIPT_DIR/lib/planner.py" "${_plan_args[@]}"
  fi
  exit 0
fi
case "$TARGET_PROTO" in ss|socks|http) ;; *) echo "bad target-proto: $TARGET_PROTO"; exit 1;; esac
case "$OUTBOUND_STRATEGY" in urltest|selector) ;; *) echo "bad outbound-strategy: $OUTBOUND_STRATEGY (urltest|selector)"; exit 1;; esac
case "$REMOTE_MUX" in on|off) ;; *) echo "bad remote-mux: $REMOTE_MUX (on|off)"; exit 1;; esac
case "$SRS_ROUTING" in on|off) ;; *) echo "bad srs-routing: $SRS_ROUTING (on|off)"; exit 1;; esac
CLIENT_MUX="$(printf %s "$CLIENT_MUX" | tr A-Z a-z)"; case "$CLIENT_MUX" in auto|on|off) ;; *) echo "bad client-mux: $CLIENT_MUX (auto|on|off)"; exit 1;; esac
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
    [ "$MODE" = "kernel-only" ] || [ "$MODE" = "router" ] && { echo "[ERR] --protocols reality/hy2 needs auto/direct/relay/egress mode (kernel-only/router has no public sing-box)"; exit 1; } ;;
esac
if { [ -n "$TLS_CERT" ] && [ -z "$TLS_KEY" ]; } || { [ -z "$TLS_CERT" ] && [ -n "$TLS_KEY" ]; }; then
  echo "[ERR] --tls-cert and --tls-key must be given together"; exit 1
fi
if [ -n "$REMOTE_TARGETS_FILE" ] && [ ! -f "$REMOTE_TARGETS_FILE" ]; then
  echo "[ERR] --remote-targets-file not found: $REMOTE_TARGETS_FILE"; exit 1
fi
if { [ -n "$REMOTE_TARGETS" ] || [ -n "$REMOTE_TARGETS_FILE" ]; } && { [ "$MODE" = "kernel-only" ] || [ "$MODE" = "router" ]; }; then
  echo "[ERR] --remote-target needs auto/direct/relay/egress mode (kernel-only/router has no public sing-box)"; exit 1
fi

# Resolve auto / egress / router via read-only detector + planner (non-destructive, port avoidance).
wr_run_planner() {
  local _goal="$1"
  local _plan_args=(--goal "$_goal" --base-port "$BASE_PORT" --reality-port "$REALITY_PORT" --hy2-port "$HY2_PORT" --protocols "$PROTOCOLS" --egress-mode "$EGRESS_MODE" --shell)
  [ -n "$COUNT" ] && _plan_args+=(--count "$COUNT")
  [ -n "$PROBE_PORT" ] && _plan_args+=(--probe-port "$PROBE_PORT")
  [ -n "$FIXTURE_FILE" ] && _plan_args+=(--fixture "$FIXTURE_FILE")
  [ "$EXPERIMENTAL_V2_EGRESS" = "1" ] && _plan_args+=(--experimental-v2-egress)
  local _exports
  _exports="$(python3 "$SCRIPT_DIR/lib/planner.py" "${_plan_args[@]}")"
  eval "$_exports"
  if [ "$_goal" = "auto" ]; then
    MODE="$PLAN_MODE"
  fi
  if [ "${PLAN_PORT_ADJUSTMENTS:-0}" -gt 0 ]; then
    echo "[PLAN] 检测到端口占用，自动避让: base=$BASE_PORT->$PLAN_BASE_PORT reality=$REALITY_PORT->$PLAN_REALITY_PORT hy2=$HY2_PORT->$PLAN_HY2_PORT probe=${PROBE_PORT:-0}->$PLAN_PROBE_PORT"
    BASE_PORT="$PLAN_BASE_PORT"
    REALITY_PORT="$PLAN_REALITY_PORT"
    HY2_PORT="$PLAN_HY2_PORT"
    [ -n "$PROBE_PORT" ] || [ "$MODE" = "relay" ] && PROBE_PORT="$PLAN_PROBE_PORT"
  fi
  echo "[PLAN] 场景=[$PLAN_SCENARIO] $PLAN_SCENARIO_NAME | 模式=$MODE | 原配置修改=绝不修改 | 实验出口=$PLAN_EXP_V2_EGRESS"
}

if [ "$MODE" = "auto" ] || [ "$MODE" = "egress" ] || [ "$MODE" = "router" ]; then
  wr_run_planner "$MODE"
fi

[ -z "$COUNT" ] && { [ "$MODE" = "relay" ] && COUNT=8 || COUNT=1; }
[ -z "$PROBE_PORT" ] && { [ "$MODE" = "relay" ] && PROBE_PORT=18080 || PROBE_PORT=0; }
if [ -n "$SAVE_PROFILE" ]; then
  python3 - "$SAVE_PROFILE" "$MODE" "$BASE_PORT" "$COUNT" "$PROTOCOLS" "$EGRESS_MODE" "$CLIENT_MUX" "$SRS_ROUTING" "$REALITY_PORT" "$HY2_PORT" "$PROBE_PORT" <<'PYEOF'
import json, sys
keys = ["mode","base_port","count","protocols","egress_mode","client_mux",
        "srs_routing","reality_port","hy2_port","probe_port"]
prof = dict(zip(keys, sys.argv[2:]))
for k in ("base_port","count","reality_port","hy2_port","probe_port"):
    prof[k] = int(prof[k])
prof["_note"] = "Soliton desensitized profile: no credentials, safe to copy for migration"
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(prof, f, ensure_ascii=False, indent=2)
PYEOF
  echo "[OK] 脱敏配置已保存: $SAVE_PROFILE（不含密码，迁移复用: --config $SAVE_PROFILE --yes）"
fi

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
  echo "== Soliton 孤波 v$VERSION 接入向导（直连优先 · 无损并行） =="
  wr_print_env_summary
  python3 "$SCRIPT_DIR/lib/detector.py" --detect-only ${FIXTURE_FILE:+--fixture "$FIXTURE_FILE"} || true
  echo "模式（直连优先，绝不修改已有节点配置）:"
  echo "  1) 自动推荐 / 直连加速 auto (默认：直连优先，已有节点无损并行)"
  echo "  2) 直连加速 direct"
  echo "  3) 中转提速 relay (原加速层 SS2022+h2mux，实验出口默认关)"
  echo "  4) 指定 IP / 住宅出口 egress (默认按需分流)"
  echo "  5) 仅内核调优 kernel-only"
  echo "  6) 软路由优化 router (不启公网服务)"
  read -r -p "选择 [1]: " _m
  case "${_m:-1}" in
    2) MODE=direct;;
    3) MODE=relay;;
    4) MODE=egress;;
    5) MODE=kernel-only;;
    6) MODE=router;;
    *) MODE=auto; wr_run_planner auto;;
  esac
  if [ "$MODE" = "kernel-only" ] && [ "$WR_CAN_SYSCTL" != "1" ]; then
    echo "[ERR] 当前环境无内核调优权限，kernel-only 无事可做。请选择 direct/relay/egress（应用层加速仍可用）。"
    exit 1
  fi
  if [ "$MODE" != "kernel-only" ] && [ "$MODE" != "router" ]; then
    # suggest a free base port
    while command -v ss >/dev/null 2>&1 && ss -tln 2>/dev/null | grep -q ":${BASE_PORT} "; do
      BASE_PORT=$((BASE_PORT + 100))
    done
    read -r -p "起始端口 [$BASE_PORT]: " _p; BASE_PORT="${_p:-$BASE_PORT}"
    _dc=1; [ "$MODE" = "relay" ] && _dc=8
    read -r -p "入口数量 [$_dc]: " _c; COUNT="${_c:-$_dc}"
    if [ "$MODE" = "relay" ] && [ "$COUNT" -gt 1 ]; then
      read -r -p "回环出口协议 ss/socks/http [$TARGET_PROTO]: " _tp; TARGET_PROTO="${_tp:-$TARGET_PROTO}"
      if [ -z "$TARGET_PASSWORD" ]; then
        read -r -s -p "原出口密码 (无密码回车): " TARGET_PASSWORD; echo
      fi
    fi
    if [ "$MODE" = "egress" ]; then
      read -r -p "住宅出口路由 split(按需分流)/global(全局) [$EGRESS_MODE]: " _em; EGRESS_MODE="${_em:-$EGRESS_MODE}"
    fi
    [ "$MODE" != "relay" ] && PROBE_PORT=0
  fi
fi

# P0 fail-closed entry validation (outside review): never silently generate
# broken loopback exits or a fake residential egress that actually goes direct.
if [ "$MODE" = "egress" ] && [ -z "$REMOTE_TARGETS" ] && [ -z "$REMOTE_TARGETS_FILE" ]; then
  echo "[ERR] --mode egress requires a residential remote target; without it traffic would silently go direct via this VPS IP." >&2
  echo "      Provide --remote-targets-file <file> (preferred) or --remote-target <uri>, or use --mode direct." >&2
  exit 1
fi
# Newline in a password/username cannot round-trip through secret/config
# files without silent mangling: reject explicitly instead of corrupting auth.
case "$TARGET_PASSWORD" in
  *$'\n'*|*$'\r'*)
    echo "[ERR] target password contains a newline; refusing (newline passwords cannot be stored losslessly). Use a password without newline." >&2
    exit 1 ;;
esac
case "$TARGET_USER" in
  *$'\n'*|*$'\r'*)
    echo "[ERR] target user contains a newline; refusing." >&2
    exit 1 ;;
esac
# Config transaction (R8 rebase): lock the config directory and recover any
# interrupted publication BEFORE reading prior settings (relay secret,
# probe_path, old credentials), so reads never see a half-published tree.
# Directory flock survives the short-lived Python helper because fd 9 belongs
# to this shell's open file description. dry-run touches nothing and
# kernel-only never reads the config directory: neither takes the lock.
wr_tx() { python3 "$SCRIPT_DIR/lib/config_tx.py" "$1" "$WR_CONF_DIR"; }
if [ "$DRY_RUN" = 1 ] && [ -e "$WR_CONF_DIR/.soliton-config-tx" ]; then
  echo "[WARN] interrupted config transaction present in $WR_CONF_DIR; dry-run reads may reflect a half-published tree. Run a real install/upgrade to recover first." >&2
fi
if [ "$DRY_RUN" != 1 ]; then
  wr_ensure_deps
  if [ "$MODE" != kernel-only ]; then
    mkdir -p "$WR_CONF_DIR"
    if [ "${WR_INHERIT_INSTALL_LOCK:-0}" != 1 ]; then exec 9<"$WR_CONF_DIR"; fi
    wr_tx lock
    wr_tx recover
  fi
fi

# upgrade recovery: relay target password lives in a 0600 secret file (never config.env/profile)
if [ -z "$TARGET_PASSWORD" ] && [ "$KEEP" = "1" ] && [ -s "$WR_CONF_DIR/relay-target.secret" ]; then
  TARGET_PASSWORD="$(cat "$WR_CONF_DIR/relay-target.secret")"
fi
case "$TARGET_PASSWORD" in
  *$'\n'*|*$'\r'*)
    echo "[ERR] recovered target password contains a newline; refusing rather than silently mangling it." >&2
    exit 1 ;;
esac
if [ "$MODE" = "relay" ] && [ "$COUNT" -gt 1 ] && [ "$TARGET_PROTO" = "ss" ] \
   && [ -z "$REMOTE_TARGETS" ] && [ -z "$REMOTE_TARGETS_FILE" ] \
   && { [ -z "$TARGET_PASSWORD" ] || [ "$TARGET_PASSWORD" = "CHANGE_ME_TARGET_PASSWORD" ]; }; then
  echo "[ERR] relay count>1 loopback ss exits need the original exit password; refusing to write placeholder-password exits that silently fail." >&2
  echo "      Provide WINDRUSH_TARGET_PASSWORD env (preferred) or --target-password, or --count 1, or a --remote-targets-file chain." >&2
  exit 1
fi

# probe path: keep old on upgrade (v1 clients); fresh install fixed /generate_204
# (v2.0.1: random path removed - it added an unverified variable to transit selection)
OLD_CONFIG="$WR_CONF_DIR/config.env"
if [ -z "$PROBE_PATH" ] && [ -f "$OLD_CONFIG" ]; then
  # config.env values are %q-quoted; decode without sourcing the file.
  PROBE_PATH="$(python3 - "$OLD_CONFIG" <<'PY'
import re, sys
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    if line.startswith("probe_path="):
        raw = line[len("probe_path="):].rstrip("\n")
        if raw == "''":
            print("")
        elif len(raw) >= 2 and raw[0] == "'" and raw[-1] == "'":
            print(raw[1:-1].replace("'\\''", "'"))
        else:
            print(re.sub(r"\\(.)", r"\1", raw))
        break
PY
)"
fi
if [ -z "$PROBE_PATH" ]; then
  if [ "$KEEP" = "1" ]; then PROBE_PATH="/generate_204"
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
  HY2_UP_MBPS HY2_DOWN_MBPS HY2_PORT_HOP SRS_ROUTING CLIENT_MUX \
  EGRESS_MODE NO_TOUCH_EXISTING EXPERIMENTAL_V2_EGRESS
OLD_CREDS_FILE=""
[ "$KEEP" = "1" ] && [ -f "$WR_CONF_DIR/credentials.txt" ] && OLD_CREDS_FILE="$WR_CONF_DIR/credentials.txt"
export OLD_CREDS_FILE

write_config_env() {
  # config.env is sourced by upgrade.sh: quote every value with %q so a
  # user-controlled field (target_user, paths, URLs) can never inject shell.
  local remote_enabled=0
  { [ -n "$REMOTE_TARGETS" ] || [ -n "$REMOTE_TARGETS_FILE" ]; } && remote_enabled=1
  {
    printf 'mode=%q\n' "$MODE"
    printf 'base_port=%q\n' "$BASE_PORT"
    printf 'count=%q\n' "$COUNT"
    printf 'target_base=%q\n' "$TARGET_BASE"
    printf 'target_proto=%q\n' "$TARGET_PROTO"
    printf 'target_method=%q\n' "$TARGET_METHOD"
    printf 'target_user=%q\n' "$TARGET_USER"
    printf 'probe_port=%q\n' "$PROBE_PORT"
    printf 'probe_path=%q\n' "$PROBE_PATH"
    printf 'public_host=%q\n' "$PUBLIC_HOST"
    printf 'public_port=%q\n' "$PUBLIC_PORT"
    printf 'no_udp=%q\n' "$NO_UDP"
    printf 'outbound_strategy=%q\n' "$OUTBOUND_STRATEGY"
    printf 'remote_mux=%q\n' "$REMOTE_MUX"
    printf 'urltest_url=%q\n' "$URLTEST_URL"
    printf 'keep_local_direct=%q\n' "$KEEP_LOCAL_DIRECT"
    printf 'protocols=%q\n' "$PROTOCOLS"
    printf 'reality_port=%q\n' "$REALITY_PORT"
    printf 'reality_sni=%q\n' "$REALITY_SNI"
    printf 'hy2_port=%q\n' "$HY2_PORT"
    printf 'tls_cert=%q\n' "$TLS_CERT"
    printf 'tls_key=%q\n' "$TLS_KEY"
    printf 'hy2_up_mbps=%q\n' "$HY2_UP_MBPS"
    printf 'hy2_down_mbps=%q\n' "$HY2_DOWN_MBPS"
    printf 'hy2_port_hop=%q\n' "$HY2_PORT_HOP"
    printf 'srs_routing=%q\n' "$SRS_ROUTING"
    printf 'client_mux=%q\n' "$CLIENT_MUX"
    printf 'egress_mode=%q\n' "$EGRESS_MODE"
    printf 'no_touch_existing=%q\n' "$NO_TOUCH_EXISTING"
    printf 'experimental_v2_egress=%q\n' "$EXPERIMENTAL_V2_EGRESS"
    printf 'detected_scenario=%q\n' "$PLAN_SCENARIO"
    printf 'remote_enabled=%q\n' "$remote_enabled"
    printf 'version=%q\n' "$VERSION"
  } > "$1"
  chmod 600 "$1"
}

write_router_guide() {
  cat > "$1" <<EOF
# WindRush v$VERSION 软路由/旁路由优化指引
# 模式: router (绝不启动公网服务端；原路由器/代理配置未做任何修改)
# 1. 内核调优已生成: 99-windrush.conf (BBR + fq + conntrack + MTU probing)
# 2. Mihomo / OpenClash / PassWall / sing-box 网关建议:
#    - 保持现有 TPROXY / TUN 入站配置不变
#    - 启用 TCP 并发与低延迟 DNS 缓存，避免递归 DNS 拖累首包
#    - 弱网/晚高峰场景在客户端优先选用 Reality (TCP) + Hysteria2 (UDP) 双栈自动优选
EOF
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

write_relay_secret() {
  # $1 = conf/out dir. 0600 atomic write; password never goes to config.env/profile/logs.
  [ "$MODE" = "relay" ] && [ "$COUNT" -gt 1 ] && [ -n "$TARGET_PASSWORD" ] || return 0
  mkdir -p "$1"
  ( umask 077; printf %s "$TARGET_PASSWORD" > "$1/.relay-target.secret.tmp" )
  chmod 600 "$1/.relay-target.secret.tmp"
  mv "$1/.relay-target.secret.tmp" "$1/relay-target.secret"
  chmod 600 "$1/relay-target.secret"
}

deploy_gen_clients() {
  # $1 = conf/out dir. windrush share delegates to this single renderer.
  mkdir -p "$1/lib"
  install -m 644 "$SCRIPT_DIR/lib/gen_clients.py" "$1/lib/gen_clients.py" 2>/dev/null \
    || cp "$SCRIPT_DIR/lib/gen_clients.py" "$1/lib/gen_clients.py"
}

gen_all_clients() {
  # $1 = nodes.json, $2 = client out dir
  python3 "$SCRIPT_DIR/lib/gen_clients.py" "$1" "$2" "--clients=$CLIENTS"
}

if [ "$DRY_RUN" = "1" ]; then
  wr_print_env_summary
  mkdir -p "$OUT_DIR/client" "$OUT_DIR/service"
  wr_write_sysctl "$OUT_DIR/99-windrush.conf"
  if [ "$MODE" = "router" ]; then
    write_router_guide "$OUT_DIR/router-guide.txt"
  elif [ "$MODE" != "kernel-only" ]; then
    wr_build_singbox "$OUT_DIR/sing-box.json" "$OUT_DIR/credentials.txt" "$OUT_DIR/nodes.json"
    wr_apply_port_hop "$OUT_DIR"
    gen_all_clients "$OUT_DIR/nodes.json" "$OUT_DIR/client"
    wr_write_service_files "$OUT_DIR/service" "${WR_BIN_DIR}/sing-box" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH"
  fi
  write_config_env "$OUT_DIR/config.env"
  write_relay_secret "$OUT_DIR"
  deploy_gen_clients "$OUT_DIR"
  install -m 755 "$SCRIPT_DIR/windrush" "$OUT_DIR/windrush" 2>/dev/null || cp "$SCRIPT_DIR/windrush" "$OUT_DIR/windrush"
  echo "dry-run done (mode=$MODE init=$WR_INIT): $OUT_DIR/"
  exit 0
fi

wr_print_env_summary

BACKUP_BASE="/root"; [ "$WR_IS_ROOT" = "1" ] || BACKUP_BASE="$HOME/.windrush-backups"
BACKUP="$BACKUP_BASE/backup-windrush-$(date +%Y%m%d%H%M%S)-$$"
mkdir -p -m 700 "$BACKUP"
sysctl -a > "$BACKUP/sysctl-before.txt" 2>/dev/null || true
cp /etc/sysctl.d/99-windrush.conf "$BACKUP/" 2>/dev/null || true
if [ -d "$WR_CONF_DIR" ]; then cp -a "$WR_CONF_DIR" "$BACKUP/windrush-etc"; fi
echo "backup: $BACKUP"

if [ "$MODE" = "kernel-only" ]; then
  wr_apply_sysctl
  echo "done (kernel-only). rollback: bash server/uninstall.sh"
  exit 0
fi

if [ "$MODE" = "router" ]; then
  wr_apply_sysctl
  mkdir -p "$WR_CONF_DIR"
  write_router_guide "$WR_CONF_DIR/router-guide.txt"
  write_config_env "$WR_CONF_DIR/config.env"
  echo "done (router: no public server started; guide: $WR_CONF_DIR/router-guide.txt). rollback: bash server/uninstall.sh"
  exit 0
fi

wr_ensure_singbox
export WR_SINGBOX_BIN
wr_tx begin
wr_abort_install() {
  local rc=$?
  trap - EXIT INT TERM HUP
  wr_tx recover || { echo 'Configuration recovery incomplete; preserve transaction directory.' >&2; exit 1; }
  exit "$rc"
}
trap wr_abort_install EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
stage="$WR_CONF_DIR/.soliton-config-tx/new"
wr_build_singbox "$stage/sing-box.json" "$stage/credentials.txt" "$stage/nodes.json"
"$WR_SINGBOX_BIN" check -c "$stage/sing-box.json"
gen_all_clients "$stage/nodes.json" "$stage/client"
cp "$SCRIPT_DIR/probe204.py" "$stage/probe204.py"
echo "$VERSION" > "$stage/VERSION"
write_config_env "$stage/config.env"
write_relay_secret "$stage"
deploy_gen_clients "$stage"
wr_tx publish
# Re-check with final TLS paths before any service restart or system tuning.
"$WR_SINGBOX_BIN" check -c "$WR_CONF_DIR/sing-box.json"
wr_apply_sysctl
mkdir -p "$WR_BIN_DIR"
install -m 755 "$SCRIPT_DIR/windrush" "$WR_BIN_DIR/windrush"
ln -sf windrush "$WR_BIN_DIR/soliton" 2>/dev/null || cp "$SCRIPT_DIR/windrush" "$WR_BIN_DIR/soliton"
# Do not pass the install lock to long-lived ctl children.
wr_install_services "$WR_SINGBOX_BIN" "$WR_CONF_DIR/sing-box.json" "$PROBE_PORT" "$PROBE_PATH" 9<&-
wr_tx commit
trap - EXIT INT TERM HUP
wr_apply_port_hop "$WR_CONF_DIR"

echo
echo "== Soliton 孤波 v$VERSION 安装完成 (mode=$MODE init=$WR_INIT) =="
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
echo "体检: soliton status（windrush 旧命令兼容）   多入口: windrush check   一次性扫码导入: windrush share"
echo "回滚: bash server/uninstall.sh   恢复备份: bash server/uninstall.sh --restore $BACKUP"
