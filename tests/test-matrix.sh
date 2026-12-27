#!/usr/bin/env bash
# WindRush multi-environment mock + dry-run acceptance matrix (v1.1.0)
set -uo pipefail
cd "$(dirname "$0")/.."
PASS=0; FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
bad()  { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }
check() { # check <desc> <cmd...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
grep_q() { grep -q "$1" "$2"; }
not_grep_q() { ! grep -q "$1" "$2"; }

run_case() { # run_case <name> <outdir> <env assignments...> -- <install args...>
  local name="$1" out="$2"; shift 2
  local envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  echo "== $name =="
  env DRY_RUN=1 "${envs[@]}" bash server/install.sh --dry-run --out-dir "$out" "$@" > "$out.log" 2>&1
}

# syntax
echo "== syntax =="
for f in get.sh server/install.sh server/upgrade.sh server/uninstall.sh server/lib/*.sh scripts/bench.sh; do
  check "bash -n $f" bash -n "$f"
done
check "py_compile probe+gen" python3 -m py_compile server/probe204.py server/lib/gen_clients.py

# 1 Debian KVM root standard
O="$TMP/c1"
run_case "1 Debian12 KVM root" "$O" WR_MOCK_OS_ID=debian WR_MOCK_VIRT=kvm WR_MOCK_KERNEL=6.1.0 \
  WR_MOCK_IS_ROOT=1 WR_MOCK_CAN_SYSCTL=1 WR_MOCK_HAS_BBR=1 WR_MOCK_INIT=systemd \
  WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= -- --mode relay --count 3
check "sysctl bbr+fq" grep_q "tcp_congestion_control = bbr" "$O/99-windrush.conf"
check "sing-box.json valid" python3 -m json.tool "$O/sing-box.json"
for f in flclash-override.js clash-verge-override.js mihomo-proxies.yaml sing-box-client.json \
         surge.conf shadowrocket.conf loon.conf qx.conf uris.txt sub-base64.txt; do
  check "client $f exists" test -f "$O/client/$f"
done
check "sing-box-client valid" python3 -m json.tool "$O/client/sing-box-client.json"
check "sub decodes to uris" bash -c "base64 -d '$O/client/sub-base64.txt' | diff - '$O/client/uris.txt'"
check "probe random path" grep_q "probe_path=/p/" "$O/config.env"
check "credentials 600" bash -c "[ \"\$(stat -c %a '$O/credentials.txt')\" = 600 ]"
check "nodes.json 600" bash -c "[ \"\$(stat -c %a '$O/nodes.json')\" = 600 ]"
if command -v node >/dev/null 2>&1; then
  check "flclash node --check" node --check "$O/client/flclash-override.js"
  check "verge node --check" node --check "$O/client/clash-verge-override.js"
fi

# 2 OpenVZ no sysctl
O="$TMP/c2"
run_case "2 OpenVZ no-sysctl" "$O" WR_MOCK_VIRT=openvz WR_MOCK_CAN_SYSCTL=0 WR_MOCK_IS_ROOT=1 \
  WR_MOCK_INIT=ctl WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= -- --mode relay --count 2
check "config still generated" test -f "$O/sing-box.json"
check "ctl script generated" test -x "$O/service/windrush-ctl.sh"

# 3 old kernel no BBR
O="$TMP/c3"
run_case "3 old kernel 4.4" "$O" WR_MOCK_KERNEL=4.4.0 WR_MOCK_HAS_BBR=0 WR_MOCK_QDISC=fq_codel \
  WR_MOCK_CAN_SYSCTL=1 WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= \
  -- --mode kernel-only
check "cubic fallback" grep_q "tcp_congestion_control = cubic" "$O/99-windrush.conf"
check "fq_codel fallback" grep_q "default_qdisc = fq_codel" "$O/99-windrush.conf"
check "no bbr" not_grep_q "= bbr" "$O/99-windrush.conf"

# 4 Alpine OpenRC
O="$TMP/c4"
run_case "4 Alpine OpenRC" "$O" WR_MOCK_OS_ID=alpine WR_MOCK_PKG=apk WR_MOCK_INIT=openrc \
  WR_MOCK_IS_ROOT=1 WR_MOCK_CAN_SYSCTL=1 WR_MOCK_HAS_BBR=1 WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= \
  -- --mode direct --count 2
check "openrc unit generated" test -x "$O/service/windrush.openrc"
check "direct multi-entry" bash -c "[ \$(grep -c 'windrush-' '$O/sing-box.json') -ge 2 ]"

# 5 non-root
O="$TMP/c5"
run_case "5 non-root ctl" "$O" WR_MOCK_IS_ROOT=0 WR_MOCK_INIT=ctl WR_MOCK_CAN_SYSCTL=0 \
  HOME="$TMP/home5" WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= -- --mode direct
check "ctl generated" test -x "$O/service/windrush-ctl.sh"
check "client generated" test -f "$O/client/uris.txt"

# 6 IPv6-only
O="$TMP/c6"
run_case "6 IPv6-only" "$O" WR_MOCK_IPV4= WR_MOCK_IPV6=2001:db8::1 WR_MOCK_IS_ROOT=1 \
  WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 WR_MOCK_HAS_BBR=1 -- --mode relay --count 2
check "uri ipv6 brackets" grep_q "@\[2001:db8::1\]:" "$O/client/uris.txt"
check "probe url brackets" grep_q "http://\[2001:db8::1\]:" "$O/client/flclash-override.js"

# 7 NAT public port
O="$TMP/c7"
run_case "7 NAT mapping" "$O" WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 \
  WR_MOCK_HAS_BBR=1 WR_MOCK_IPV4=203.0.113.20 WR_MOCK_IPV6= \
  -- --mode direct --port 9080 --public-host 203.0.113.20 --public-port 20080
check "listen 9080" grep_q '"listen_port": 9080' "$O/sing-box.json"
check "client 20080" grep_q "203.0.113.20:20080" "$O/client/uris.txt"

# 8 no-udp
O="$TMP/c8"
run_case "8 no-udp" "$O" WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 \
  WR_MOCK_HAS_BBR=1 WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= -- --mode relay --count 2 --no-udp
check "js udp false" grep_q "var UDP = false" "$O/client/flclash-override.js"
check "yaml udp false" grep_q "udp: false" "$O/client/mihomo-proxies.yaml"
check "singbox network tcp" grep_q '"network": "tcp"' "$O/client/sing-box-client.json"
check "surge udp-relay false" grep_q "udp-relay=false" "$O/client/surge.conf"

# 9 socks loopback (residential)
O="$TMP/c9"
run_case "9 socks loopback" "$O" WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 \
  WR_MOCK_HAS_BBR=1 WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= \
  -- --mode relay --count 3 --target-proto socks --target-base 1080 --target-user u1 --target-password p1
check "socks outbound" grep_q '"type": "socks"' "$O/sing-box.json"
check "socks target port" grep_q '"server_port": 1081' "$O/sing-box.json"

# probe behavior: configured path 204, others 404
echo "== probe204 =="
python3 server/probe204.py --port 18099 --path /p/test1234 &
PROBE_PID=$!
sleep 1
code_ok="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18099/p/test1234 || echo 000)"
code_bad="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18099/generate_204 || echo 000)"
kill "$PROBE_PID" 2>/dev/null || true
[ "$code_ok" = "204" ] && ok "probe path 204" || bad "probe path 204 (got $code_ok)"
[ "$code_bad" = "404" ] && ok "probe other 404" || bad "probe other 404 (got $code_bad)"

# v1 upgrade compat: keep credentials + probe path
echo "== v1 upgrade compat =="
CONF="$TMP/v1conf"; mkdir -p "$CONF"
printf 'mode=relay\nbase_port=9080\ncount=2\ntarget_base=8080\nprobe_port=18080\n' > "$CONF/config.env"
printf 'port=9080 password=AAAAAAAAAAAAAAAAAAAAAA==\nport=9081 password=BBBBBBBBBBBBBBBBBBBBBB==\n' > "$CONF/credentials.txt"
O="$TMP/c10"
run_case "10 v1 keep" "$O" WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 \
  WR_MOCK_HAS_BBR=1 WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6= WINDRUSH_CONF_DIR="$CONF" \
  -- --mode relay --count 2 --keep-credentials
check "password kept" grep_q "AAAAAAAAAAAAAAAAAAAAAA==" "$O/credentials.txt"
check "probe path kept /generate_204" grep_q "probe_path=/generate_204" "$O/config.env"
check "all clients regenerated" test -f "$O/client/surge.conf"

# desensitization: no placeholders left in generated clients, no real-looking IPs in repo sources
echo "== hygiene =="
check "no placeholder in clients" bash -c "! grep -rq '__VPS_IP__\\|__PASSWORD_' '$TMP/c1/client'"
check "qx honest note" grep_q "不支持 Shadowsocks-2022" "$TMP/c1/client/qx.conf"

echo
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
