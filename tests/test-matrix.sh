#!/usr/bin/env bash
# WindRush multi-environment mock + dry-run acceptance matrix (v2.0.0)
set -uo pipefail
cd "$(dirname "$0")/.."
PASS=0; FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export WINDRUSH_TARGET_PASSWORD="test-target-pw"  # relay loopback fixture (P0: no placeholder exits)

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
check "py_compile probe+gen+windrush+v3" python3 -m py_compile server/probe204.py server/lib/gen_clients.py server/lib/detector.py server/lib/planner.py server/windrush
check "windrush CLI executable" test -x server/windrush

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
check "probe fixed path" grep_q "probe_path=/generate_204" "$O/config.env"
check "server mux padding false" grep_q '"padding": false' "$O/sing-box.json"
check "client tolerance 40 laminar" grep_q "tolerance: 40" "$O/client/flclash-override.js"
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
# Wait for a listening service, not a machine-dependent startup delay.
# The status assertions below remain independent of this readiness check.
wait_http() {
  local url="$1" pid="$2" i
  for i in $(seq 1 40); do
    kill -0 "$pid" 2>/dev/null || return 1
    curl --max-time 1 -s -o /dev/null "$url" && return 0
    sleep 0.1
  done
  return 1
}
wait_http http://127.0.0.1:18099/p/test1234 "$PROBE_PID" || bad 'probe startup'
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


# ================= v1.2.0: remote chain / status / check / share =================
pycheck() { # pycheck <desc> <args...> ; python script on stdin, exit 0 = pass
  local desc="$1"; shift
  if python3 - "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
MOCK_ENV=(WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_CAN_SYSCTL=1 WR_MOCK_HAS_BBR=1
          WR_MOCK_IPV4=203.0.113.10 WR_MOCK_IPV6=)

echo "== v1.2 remote chain =="
# no-remote regression: v1.1 semantics (loopback + direct final, chain off)
pycheck "no-remote v1.1 regression" "$TMP/c1/sing-box.json" "$TMP/c1/nodes.json" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
assert cfg["route"]["final"] == "direct"
assert any(o["tag"].startswith("loop-") for o in cfg["outbounds"])
assert nodes["schema_version"] == "2.0" and nodes["chain"]["enabled"] is False
assert nodes["client_mux"] == "auto" and nodes["srs_routing"] is False  # P0: default auto (relay off/direct on), string not bool
assert nodes["protocols"] == {"ss2022": {"enabled": True, "count": 3}}  # default ss2022 only
assert nodes["endpoints"] and nodes["endpoints"][0]["target"].startswith("http://")
PY

O="$TMP/r1"
run_case "r1 single ss2022 remote" "$O" "${MOCK_ENV[@]}" -- --mode relay --count 2 \
  --remote-target "ss2022://2022-blake3-aes-128-gcm:REMOTESECRET1@198.51.100.7:443#jp-1"
pycheck "single ss2022 remote-mux default off + final" "$O/sing-box.json" "$O/nodes.json" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
ob = [o for o in cfg["outbounds"] if o["tag"] == "jp-1"][0]
assert ob["type"] == "shadowsocks" and "multiplex" not in ob  # P0 REMOTE_MUX default off
assert cfg["route"]["final"] == "jp-1"
assert nodes["chain"]["enabled"] and nodes["chain"]["strategy"] == "single"
assert "password" not in json.dumps(nodes["chain"])
PY
check "remote secret absent from nodes.json" not_grep_q "REMOTESECRET1" "$O/nodes.json"
check "remote secret absent from config.env" not_grep_q "REMOTESECRET1" "$O/config.env"

O="$TMP/r2"
run_case "r2 single socks5 remote, mux off n/a" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 1 \
  --remote-target "socks5://user2:REMOTESECRET2@198.51.100.8:1080"
pycheck "single socks5 no mux, auth kept" "$O/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
ob = [o for o in cfg["outbounds"] if o["tag"] == "remote-1"][0]
assert ob["type"] == "socks" and ob["version"] == "5"
assert ob["username"] == "user2" and "multiplex" not in ob
assert cfg["route"]["final"] == "remote-1"
PY

printf '# landings\nss2022://2022-blake3-aes-128-gcm:REMOTESECRET1@198.51.100.7:443#jp-1\n\nsocks5://u2:REMOTESECRET2@[2001:db8::9]:1080\nss2022://2022-blake3-aes-256-gcm:REMOTESECRET3@landing.example.com:8443#hk\n' > "$TMP/targets.txt"
O="$TMP/r3"
run_case "r3 multi urltest via file + keep-local" "$O" "${MOCK_ENV[@]}" -- --mode relay --count 3 \
  --remote-targets-file "$TMP/targets.txt" --keep-local-direct
pycheck "multi urltest + anti-loop rules + ipv6" "$O/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
agg = cfg["outbounds"][0]
assert agg["type"] == "urltest" and agg["tag"] == "remote-auto"
assert agg["outbounds"] == ["jp-1", "remote-2", "hk"]  # direct never in urltest
assert cfg["route"]["final"] == "remote-auto"
rules = cfg["route"]["rules"]
assert {"ip_is_private": True, "outbound": "direct"} in rules
cidr = [r for r in rules if "ip_cidr" in r][0]["ip_cidr"]
assert "198.51.100.7/32" in cidr and "2001:db8::9/128" in cidr
assert [r for r in rules if "domain" in r][0]["domain"] == ["landing.example.com"]
assert {"inbound": "windrush-9080", "outbound": "direct"} in rules  # keep-local
v6 = [o for o in cfg["outbounds"] if o["tag"] == "remote-2"][0]
assert v6["server"] == "2001:db8::9" and v6["server_port"] == 1080
assert not any(o["tag"].startswith("loop-") for o in cfg["outbounds"])
PY

O="$TMP/r4"
run_case "r4 selector + keep-local + mux off" "$O" "${MOCK_ENV[@]}" -- --mode relay --count 2 \
  --remote-target "ss2022://2022-blake3-aes-128-gcm:REMOTESECRET1@198.51.100.7:443#jp-1" \
  --remote-target "socks5://198.51.100.8:1080#us-1" \
  --outbound-strategy selector --remote-mux off --keep-local-direct \
  --urltest-url "http://example.com/generate_204"
pycheck "selector default + direct fallback + mux off" "$O/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
agg = cfg["outbounds"][0]
assert agg["type"] == "selector" and agg["tag"] == "remote-select"
assert agg["default"] == "jp-1" and agg["outbounds"] == ["jp-1", "us-1", "direct"]
assert cfg["route"]["final"] == "remote-select"
jp = [o for o in cfg["outbounds"] if o["tag"] == "jp-1"][0]
assert "multiplex" not in jp
PY

O="$TMP/r5"
run_case "r5 shorthand remote" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 1 \
  --remote-target "198.51.100.9:443:ss2022:SHORTHANDSECRET"
pycheck "shorthand ss2022 default method" "$O/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
ob = [o for o in cfg["outbounds"] if o["tag"] == "remote-1"][0]
assert ob["method"] == "2022-blake3-aes-128-gcm" and ob["server"] == "198.51.100.9"
PY

check "illegal remote URI rejected, no secret in error" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/rbad' \
     --remote-target 'ss2022://2022-blake3-aes-128-gcm:LEAKME@198.51.100.7:notaport' \
     >'$TMP/rbad.log' 2>&1 && ! grep -q LEAKME '$TMP/rbad.log'"
check "reserved remote tag rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/rbad2' \
     --remote-target 'socks5://198.51.100.8:1080#direct' >'$TMP/rbad2.log' 2>&1"
check "bad outbound-strategy rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/rbad3' \
     --outbound-strategy random >'$TMP/rbad3.log' 2>&1"

echo "== v1.2 gen_clients compat =="
# v1.1 nodes.json (no schema/chain/endpoints) must render fine
python3 - "$TMP/c1/nodes.json" "$TMP/nodes-v11.json" <<'PY'
import json, sys
n = json.load(open(sys.argv[1]))
for k in ("schema_version", "chain", "endpoints"):
    n.pop(k, None)
json.dump(n, open(sys.argv[2], "w"))
PY
check "v1.1 nodes.json renders" python3 server/lib/gen_clients.py "$TMP/nodes-v11.json" "$TMP/client-v11"
check "v1.2 multi mihomo url-test group" grep_q "🚀 节点选择" "$TMP/r3/client/mihomo-proxies.yaml"
pycheck "v1.2 multi singbox urltest group" "$TMP/r3/client/sing-box-client.json" <<'PY'
import json, sys
obs = json.load(open(sys.argv[1]))["outbounds"]
ut = [o for o in obs if o["type"] == "urltest"]
assert ut and ut[0]["tag"] == "windrush-auto" and len(ut[0]["outbounds"]) == 3
PY
O="$TMP/r6"
run_case "r6 single node direct" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 1
check "single node: main group only, no keepwarm/auto" bash -c "grep -q '🚀 节点选择' '$O/client/mihomo-proxies.yaml' && ! grep -q 'WindRush-KeepWarm' '$O/client/mihomo-proxies.yaml' && ! grep -q '⚡ 自动' '$O/client/mihomo-proxies.yaml'"

echo "== v1.2 windrush status/check =="
P=$((21000 + $$ % 8000))
SCONF="$TMP/sconf"; mkdir -p "$SCONF" "$TMP/fakebin" "$TMP/procbin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/fakebin/sing-box"; chmod +x "$TMP/fakebin/sing-box"
# Fake daemon process: exec -a sets argv[0]=sing-box without copying a binary
# into $TMP (copied binaries may not execute on some CI runners, which made
# every status check fail there while passing locally).
python3 - "$SCONF" "$P" <<'PY'
import json, os, sys
conf, p = sys.argv[1], int(sys.argv[2])
cfg = {"log": {"level": "warn"},
       "inbounds": [{"type": "shadowsocks", "tag": f"windrush-{p}", "listen": "::",
                     "listen_port": p, "method": "2022-blake3-aes-128-gcm",
                     "password": "INBOUNDSECRET", "multiplex": {"enabled": True}}],
       "outbounds": [{"type": "shadowsocks", "tag": "remote-1", "server": "127.0.0.1",
                      "server_port": p + 2, "method": "2022-blake3-aes-128-gcm",
                      "password": "REMOTESECRET1"},
                     {"type": "direct", "tag": "direct"}],
       "route": {"rules": [], "final": "remote-1"}}
nodes = {"schema_version": "1.2", "version": "1.2.0", "mode": "relay", "host": "127.0.0.1",
         "probe_port": p + 1, "probe_path": "/p/test1234", "udp": True,
         "nodes": [{"name": "node1", "port": p, "method": "2022-blake3-aes-128-gcm",
                    "password": "INBOUNDSECRET"}],
         "chain": {"enabled": True, "strategy": "single",
                   "remotes": [{"tag": "remote-1", "type": "shadowsocks",
                                "server": "127.0.0.1", "port": p + 2}]},
         "endpoints": [{"name": "probe-204", "target": f"http://127.0.0.1:{p+1}/p/test1234"},
                       {"name": "node1", "target": f"tcp://127.0.0.1:{p}"}]}
for name, doc in (("sing-box.json", cfg), ("nodes.json", nodes)):
    path = os.path.join(conf, name)
    json.dump(doc, open(path, "w"))
    os.chmod(path, 0o600)
PY
python3 -c "
import socket, time, sys
socks = []
for port in (int(sys.argv[1]), int(sys.argv[1]) + 2):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('127.0.0.1', port)); s.listen(5); socks.append(s)
time.sleep(120)
" "$P" & LISTEN_PID=$!
python3 server/probe204.py --port $((P + 1)) --path /p/test1234 & PROBE2_PID=$!
# Alpine's multicall sleep rejects a custom argv[0]. Use a real Python
# process with the same mock argv[0] and the same bounded lifetime.
bash -c 'exec -a sing-box python3 -c "import time; time.sleep(120)"' & FAKE_PID=$!
wait_http "http://127.0.0.1:$((P + 1))/p/test1234" "$PROBE2_PID" || bad 'status probe startup'
sleep 1
STATUS_ENV=(PATH="$TMP/fakebin:$PATH" WR_MOCK_VIRT=kvm WR_MOCK_INIT=systemd
            WR_MOCK_IS_ROOT=1 WR_MOCK_TCP_CC=bbr WR_MOCK_QDISC=fq)

env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" --json > "$TMP/status.json" 2>&1
rc=$?
[ "$rc" = "0" ] && ok "status healthy exit 0" || { bad "status healthy exit 0 (got $rc)"; echo "--- status.json (diagnostic) ---"; cat "$TMP/status.json"; }
pycheck "status json eight checks healthy" "$TMP/status.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["overall"] == "healthy" and d["exit_code"] == 0
assert set(d["checks"]) == {"runtime", "service", "listen", "probe_204",
                            "kernel", "outbounds", "protocols", "security"}
assert d["checks"]["protocols"]["status"] == "skip"  # v1.2 config, no v1.3 protocols
assert d["checks"]["probe_204"]["http_status"] == 204
assert d["checks"]["outbounds"]["targets"][0]["reachable"] is True
PY
env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" > "$TMP/status.txt" 2>&1
check "status never prints passwords" bash -c \
  "! grep -q 'INBOUNDSECRET\\|REMOTESECRET1' '$TMP/status.txt' '$TMP/status.json'"
NO_COLOR=1 env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" > "$TMP/nocolor.txt" 2>&1
check "status NO_COLOR has no ANSI" python3 -c \
  "import sys; sys.exit(1 if b'\\x1b' in open(sys.argv[1],'rb').read() else 0)" "$TMP/nocolor.txt"

# degraded: one remote up, one down
python3 - "$SCONF/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
cfg["outbounds"].insert(0, {"type": "urltest", "tag": "remote-auto",
                            "outbounds": ["remote-1", "remote-2"],
                            "url": "http://www.gstatic.com/generate_204", "interval": "3m"})
cfg["outbounds"].insert(2, {"type": "socks", "tag": "remote-2", "server": "127.0.0.1",
                            "server_port": 9, "version": "5", "password": "REMOTESECRET2"})
cfg["route"]["final"] = "remote-auto"
json.dump(cfg, open(sys.argv[1], "w"))
PY
env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" --json > "$TMP/status2.json" 2>&1
rc=$?
[ "$rc" = "2" ] && ok "status degraded (1/2 remotes) exit 2" || bad "status degraded exit 2 (got $rc)"
# restore single-remote config
python3 - "$SCONF/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
cfg["outbounds"] = [o for o in cfg["outbounds"] if o["tag"] not in ("remote-auto", "remote-2")]
cfg["route"]["final"] = "remote-1"
json.dump(cfg, open(sys.argv[1], "w"))
PY
chmod 644 "$SCONF/nodes.json"
env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" >/dev/null 2>&1
rc=$?
[ "$rc" = "2" ] && ok "status degraded (wide perms) exit 2" || bad "status wide-perms exit 2 (got $rc)"
chmod 600 "$SCONF/nodes.json"
# OpenVZ / non-root: kernel check must skip, never fail the whole status
env PATH="$TMP/fakebin:$PATH" WR_MOCK_VIRT=openvz WR_MOCK_INIT=ctl WR_MOCK_IS_ROOT=0 \
  WR_MOCK_TCP_CC=cubic ./server/windrush status --conf-dir "$SCONF" --json > "$TMP/status3.json" 2>&1
rc=$?
[ "$rc" = "0" ] && ok "status OpenVZ kernel skip, exit 0" || bad "status OpenVZ exit 0 (got $rc)"
kill "$FAKE_PID" 2>/dev/null; sleep 0.3
env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" >/dev/null 2>&1
rc=$?
[ "$rc" = "1" ] && ok "status service down exit 1" || bad "status service down exit 1 (got $rc)"
./server/windrush status --bogus >/dev/null 2>&1
rc=$?
[ "$rc" = "64" ] && ok "status bad arg exit 64" || bad "status bad arg exit 64 (got $rc)"

./server/windrush check --json --endpoint "http://127.0.0.1:$((P + 1))/p/test1234" \
  --endpoint "tcp://127.0.0.1:$P" --endpoint "tcp://127.0.0.1:9" > "$TMP/check.json" 2>&1
rc=$?
[ "$rc" = "2" ] && ok "check partial exit 2" || bad "check partial exit 2 (got $rc)"
pycheck "check json 2/3 with rtt" "$TMP/check.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["up_count"] == 2 and d["total_count"] == 3
assert all(r["rtt_ms"] is not None for r in d["results"] if r["status"] == "up")
PY
printf 'http://127.0.0.1:%s/p/test1234\ntcp://127.0.0.1:%s\n' "$((P + 1))" "$P" > "$TMP/endpoints.txt"
check "check endpoints-file all up exit 0" \
  ./server/windrush check --endpoints-file "$TMP/endpoints.txt"
check "check default from nodes.json endpoints" \
  ./server/windrush check --conf-dir "$SCONF"

echo "== v1.2 windrush share =="
start_share() { # start_share <log> <extra args...>
  local log="$1"; shift
  ./server/windrush share --conf-dir "$SCONF" --local-only --port 0 "$@" > "$log" 2>&1 &
  SHARE_PID=$!
  SHARE_URL=""
  for _ in $(seq 1 50); do
    SHARE_URL="$(grep -o 'http://[^ ]*/s/[^ ]*' "$log" 2>/dev/null | head -n1 || true)"
    [ -n "$SHARE_URL" ] && break
    sleep 0.1
  done
}
wait_exit() { # wait_exit <pid> -> sets WAIT_RC (must run in current shell for wait)
  local pid="$1" i
  for i in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; WAIT_RC=timeout; return; fi
  wait "$pid" 2>/dev/null; WAIT_RC=$?
}

start_share "$TMP/share1.log" --ttl 30
head_code="$(curl -s -o /dev/null -w '%{http_code}' -I "$SHARE_URL" || echo 000)"
[ "$head_code" = "405" ] && ok "share HEAD 405 (no burn)" || bad "share HEAD 405 (got $head_code)"
curl -s -D "$TMP/share1.hdr" -o "$TMP/share1.body" "$SHARE_URL"
check "share GET clash body" grep_q "proxies:" "$TMP/share1.body"
check "share no-store header" grep -qi "cache-control: no-store" "$TMP/share1.hdr"
wait_exit "$SHARE_PID"; rc="$WAIT_RC"
[ "$rc" = "0" ] && ok "share exits 0 after delivery" || bad "share exits 0 after delivery (got $rc)"
check "share burned: second GET fails" bash -c "! curl -s --max-time 2 '$SHARE_URL' >/dev/null 2>&1"
if command -v qrencode >/dev/null 2>&1; then
  ok "share QR via qrencode present"
else
  check "share QR honest note without qrencode" grep_q "未检测到 qrencode" "$TMP/share1.log"
fi

start_share "$TMP/share2.log" --ttl 30
base_url="${SHARE_URL%/s/*}"
wrong_code="$(curl -s -o /dev/null -w '%{http_code}' "$base_url/s/wrongtoken" || echo 000)"
[ "$wrong_code" = "404" ] && ok "share wrong token 404" || bad "share wrong token 404 (got $wrong_code)"
for _ in $(seq 1 9); do curl -s -o /dev/null "$base_url/s/wrongtoken" || true; done
wait_exit "$SHARE_PID"; rc="$WAIT_RC"
[ "$rc" = "3" ] && ok "share 10 bad requests self-destruct exit 3" || bad "share self-destruct exit 3 (got $rc)"

start_share "$TMP/share3.log" --ttl 2 --no-qr
wait_exit "$SHARE_PID"; rc="$WAIT_RC"
[ "$rc" = "0" ] && ok "share TTL expiry auto-exit" || bad "share TTL expiry auto-exit (got $rc)"

start_share "$TMP/share4.log" --ttl 9999 --no-qr
check "share TTL capped at 600" grep_q "600s 内有效" "$TMP/share4.log"
kill "$SHARE_PID" 2>/dev/null; wait "$SHARE_PID" 2>/dev/null || true

start_share "$TMP/share5.log" --ttl 30 --no-qr --format uri --max-uses 2
curl -s "$SHARE_URL" > "$TMP/share5.body"
curl -s "$SHARE_URL" >> "$TMP/share5.body"
wait_exit "$SHARE_PID"; rc="$WAIT_RC"
check "share uri format + max-uses 2" bash -c \
  "[ '$rc' = 0 ] && [ \$(grep -c '^ss://' '$TMP/share5.body') = 2 ]"

kill "$LISTEN_PID" "$PROBE2_PID" 2>/dev/null || true

# ================= v1.3.0: ss2022 + reality + hy2 coexistence =================
echo "== v1.3 multi-protocol =="
O="$TMP/p1"
run_case "p1 ss2022+reality+hy2" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 2 \
  --protocols ss2022,reality,hy2
pycheck "three inbounds coexist (tcp443 reality + udp443 hy2)" "$O/sing-box.json" "$O/nodes.json" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
types = [(i["type"], i["listen_port"]) for i in cfg["inbounds"]]
assert types == [("shadowsocks", 9080), ("shadowsocks", 9081),
                 ("vless", 443), ("hysteria2", 443)], types
v = cfg["inbounds"][2]
assert v["users"][0]["flow"] == "xtls-rprx-vision"
assert v["tls"]["reality"]["handshake"]["server"] == "www.microsoft.com"
h = cfg["inbounds"][3]
assert h["tls"]["alpn"] == ["h3"] and h["tls"]["certificate_path"].endswith("hy2-cert.pem")
assert nodes["schema_version"] == "2.0"
r, hy = nodes["protocols"]["reality"], nodes["protocols"]["hysteria2"]
assert r["enabled"] and hy["enabled"] and nodes["protocols"]["ss2022"]["count"] == 2
assert "private_key" not in json.dumps(nodes)  # private key never in nodes.json
assert r["placeholder"] is False and len(r["public_key"]) == 43
assert len(r["short_id"]) == 16 and all(c in "0123456789abcdef" for c in r["short_id"])
assert hy["self_signed"] is True and len(hy["cert_sha256"]) == 64
PY
check "hy2 cert+key generated 600" bash -c \
  "[ -f '$O/hy2-cert.pem' ] && [ \"\$(stat -c %a '$O/hy2-key.pem')\" = 600 ]"
check "hy2 pin matches openssl fingerprint" bash -c \
  "pin=\$(python3 -c \"import json;print(json.load(open('$O/nodes.json'))['protocols']['hysteria2']['cert_sha256'])\"); \
   fp=\$(openssl x509 -in '$O/hy2-cert.pem' -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f'); \
   [ \"\$pin\" = \"\$fp\" ]"
check "reality pubkey + hy2 pin printed at install" bash -c \
  "grep -q 'public_key=' '$O.log' && grep -q 'cert_sha256_pin=' '$O.log'"
check "mihomo reality-opts + hy2 fingerprint" bash -c \
  "grep -q 'reality-opts:' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'type: hysteria2' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'fingerprint:' '$O/client/mihomo-proxies.yaml'"
pycheck "singbox client vless-reality + hy2" "$O/client/sing-box-client.json" <<'PY'
import json, sys
obs = json.load(open(sys.argv[1]))["outbounds"]
v = [o for o in obs if o["type"] == "vless"][0]
assert v["flow"] == "xtls-rprx-vision" and v["tls"]["reality"]["enabled"]
assert v["tls"]["utls"]["fingerprint"] == "chrome"
h = [o for o in obs if o["type"] == "hysteria2"][0]
assert h["tls"]["insecure"] is True and h["tls"]["alpn"] == ["h3"]
ut = [o for o in obs if o["type"] == "urltest"][0]
assert len(ut["outbounds"]) == 4  # 2 ss + reality + hy2 in auto group
PY
check "vless + hysteria2 URIs" bash -c \
  "grep -q '^vless://.*security=reality.*pbk=.*sid=' '$O/client/uris.txt' && \
   grep -q '^hysteria2://.*insecure=1.*pinSHA256=' '$O/client/uris.txt'"
check "surge/loon honestly skip reality+hy2" bash -c \
  "grep -q '不导出' '$O/client/surge.conf' && grep -q '不导出' '$O/client/loon.conf'"
check "flclash JS carries reality+hy2 proxies" bash -c \
  "grep -q 'reality-opts' '$O/client/flclash-override.js' && \
   grep -q 'hysteria2' '$O/client/flclash-override.js'"
if command -v node >/dev/null 2>&1; then
  check "flclash multi-protocol node --check" node --check "$O/client/flclash-override.js"
fi

# custom ports/sni + reality/hy2 only (no ss2022)
O="$TMP/p2"
run_case "p2 reality+hy2 only, custom sni/ports" "$O" "${MOCK_ENV[@]}" -- --mode direct \
  --protocols reality,hy2 --reality-port 8443 --reality-sni www.apple.com --hy2-port 9443
pycheck "no ss inbound, custom reality/hy2" "$O/sing-box.json" "$O/nodes.json" "$O/client/uris.txt" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
assert [i["type"] for i in cfg["inbounds"]] == ["vless", "hysteria2"]
assert cfg["inbounds"][0]["listen_port"] == 8443
assert nodes["nodes"] == [] and nodes["protocols"]["ss2022"]["enabled"] is False
assert nodes["protocols"]["reality"]["server_name"] == "www.apple.com"
uris = open(sys.argv[3]).read().strip().splitlines()
assert len(uris) == 2 and uris[0].startswith("vless://") and uris[1].startswith("hysteria2://")
assert any(e["target"].endswith(":8443") for e in nodes["endpoints"])  # reality tcp endpoint
assert not any(":9443" in e["target"] for e in nodes["endpoints"])    # hy2 udp: no fake probe
PY

# placeholder keys: dry-run only, clearly labelled
O="$TMP/p3"
run_case "p3 placeholder keypair (no keygen available)" "$O" "${MOCK_ENV[@]}" WR_MOCK_NO_KEYGEN=1 \
  -- --mode direct --count 1 --protocols ss2022,reality
check "placeholder labelled in nodes + log + yaml" bash -c \
  "grep -q '\"placeholder\": true' '$O/nodes.json' && grep -q PLACEHOLDER '$O.log' && \
   grep -q '占位密钥' '$O/client/mihomo-proxies.yaml'"
check "hy2 without openssl or cert: honest error" bash -c \
  "! env ${MOCK_ENV[*]} WR_MOCK_NO_OPENSSL=1 bash server/install.sh --dry-run \
     --out-dir '$TMP/pbad0' --mode direct --protocols hy2 >'$TMP/pbad0.log' 2>&1 && \
   grep -q 'openssl not found' '$TMP/pbad0.log'"

# user-provided TLS cert for hy2
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
  -subj "/CN=example.com" -keyout "$TMP/user-key.pem" -out "$TMP/user-cert.pem" >/dev/null 2>&1
O="$TMP/p4"
run_case "p4 hy2 with user cert" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 1 \
  --protocols ss2022,hy2 --tls-cert "$TMP/user-cert.pem" --tls-key "$TMP/user-key.pem"
pycheck "user cert used, not self-signed" "$O/sing-box.json" "$O/nodes.json" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
h = [i for i in cfg["inbounds"] if i["type"] == "hysteria2"][0]
assert h["tls"]["certificate_path"].endswith("user-cert.pem")
hy = nodes["protocols"]["hysteria2"]
assert hy["self_signed"] is False and hy["insecure"] is False and len(hy["cert_sha256"]) == 64
PY
check "no self-signed files when user cert given" bash -c "[ ! -f '$O/hy2-cert.pem' ]"

# port conflicts + bad inputs
check "reality port = ss port rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/pbad1' \
     --mode direct --count 2 --protocols ss2022,reality --reality-port 9081 \
     >'$TMP/pbad1.log' 2>&1 && grep -q 'port conflict' '$TMP/pbad1.log'"
check "hy2 udp port = ss udp port rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/pbad2' \
     --mode direct --count 1 --protocols ss2022,hy2 --hy2-port 9080 \
     >'$TMP/pbad2.log' 2>&1 && grep -q 'port conflict' '$TMP/pbad2.log'"
check "bad protocol rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/pbad3' \
     --mode direct --protocols ss2022,trojan >'$TMP/pbad3.log' 2>&1 && \
   grep -q 'bad --protocols' '$TMP/pbad3.log'"
check "bad reality sni rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/pbad4' \
     --mode direct --protocols reality --reality-sni 'not a domain' \
     >'$TMP/pbad4.log' 2>&1 && grep -q 'bad --reality-sni' '$TMP/pbad4.log'"
check "tls-cert without tls-key rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/pbad5' \
     --mode direct --protocols hy2 --tls-cert '$TMP/user-cert.pem' \
     >'$TMP/pbad5.log' 2>&1 && grep -q 'must be given together' '$TMP/pbad5.log'"

# chain coexistence: reality/hy2 traffic also chains to remotes
O="$TMP/p5"
run_case "p5 multi-protocol + remote chain" "$O" "${MOCK_ENV[@]}" -- --mode relay --count 2 \
  --protocols ss2022,reality,hy2 \
  --remote-target "ss2022://2022-blake3-aes-128-gcm:REMOTESECRET1@198.51.100.7:443#jp-1" \
  --keep-local-direct
pycheck "chain final + keep-local ss only" "$O/sing-box.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg["route"]["final"] == "jp-1"
assert {"inbound": "windrush-9080", "outbound": "direct"} in cfg["route"]["rules"]
assert [i["type"] for i in cfg["inbounds"]] == ["shadowsocks", "shadowsocks", "vless", "hysteria2"]
PY

# keep-credentials reuses reality identity + hy2 password/cert
PCONF="$TMP/pconf"; mkdir -p "$PCONF"
cp "$TMP/p1/credentials.txt" "$TMP/p1/hy2-cert.pem" "$TMP/p1/hy2-key.pem" "$PCONF/"
O="$TMP/p6"
run_case "p6 keep credentials" "$O" "${MOCK_ENV[@]}" WINDRUSH_CONF_DIR="$PCONF" \
  -- --mode direct --count 2 --protocols ss2022,reality,hy2 --keep-credentials
check "hy2 cert+pin reused on upgrade" bash -c \
  "cmp -s '$TMP/p1/hy2-cert.pem' '$O/hy2-cert.pem'"
check "reality uuid + hy2 password kept on upgrade" bash -c \
  "diff <(grep -E '^(reality_uuid|reality_public_key|hy2_password)=' '$TMP/p1/credentials.txt') \
        <(grep -E '^(reality_uuid|reality_public_key|hy2_password)=' '$O/credentials.txt')"

# gen_clients compat: v1.2 nodes.json (no protocols) still renders ss-only
python3 - "$TMP/p1/nodes.json" "$TMP/nodes-v12.json" <<'PY'
import json, sys
n = json.load(open(sys.argv[1]))
n.pop("protocols", None); n["schema_version"] = "1.2"
json.dump(n, open(sys.argv[2], "w"))
PY
check "v1.2 nodes.json renders ss-only" bash -c \
  "python3 server/lib/gen_clients.py '$TMP/nodes-v12.json' '$TMP/client-v12' >/dev/null && \
   ! grep -q 'vless://' '$TMP/client-v12/uris.txt'"

echo "== v1.3 status/share protocols =="
# status: hy2 UDP listen + reality completeness, desensitized
Q=$((29000 + $$ % 5000))
QCONF="$TMP/qconf"; mkdir -p "$QCONF"
cp "$TMP/p1/hy2-cert.pem" "$TMP/p1/hy2-key.pem" "$QCONF/"
python3 - "$QCONF" "$Q" <<'PY'
import json, os, sys
conf, q = sys.argv[1], int(sys.argv[2])
cfg = {"log": {"level": "warn"},
       "inbounds": [
           {"type": "vless", "tag": "windrush-reality", "listen": "::", "listen_port": q,
            "users": [{"uuid": "11111111-2222-3333-4444-555555555555", "flow": "xtls-rprx-vision"}],
            "tls": {"enabled": True, "server_name": "www.microsoft.com",
                    "reality": {"enabled": True, "private_key": "REALITYPRIVSECRET",
                                "short_id": ["abcd1234"],
                                "handshake": {"server": "www.microsoft.com", "server_port": 443}}}},
           {"type": "hysteria2", "tag": "windrush-hy2", "listen": "::", "listen_port": q + 1,
            "users": [{"password": "HY2SECRET"}],
            "tls": {"enabled": True, "server_name": "windrush.local", "alpn": ["h3"],
                    "certificate_path": os.path.join(conf, "hy2-cert.pem"),
                    "key_path": os.path.join(conf, "hy2-key.pem")}}],
       "outbounds": [{"type": "direct", "tag": "direct"}],
       "route": {"rules": [], "final": "direct"}}
nodes = {"schema_version": "1.3", "version": "1.3.0", "mode": "direct", "host": "127.0.0.1",
         "probe_port": 0, "probe_path": "/generate_204", "udp": True, "nodes": [],
         "protocols": {"ss2022": {"enabled": False, "count": 0},
                       "reality": {"enabled": True, "name": "reality", "port": q,
                                   "uuid": "11111111-2222-3333-4444-555555555555",
                                   "public_key": "PUBKEY", "short_id": "abcd1234",
                                   "server_name": "www.microsoft.com", "placeholder": False},
                       "hysteria2": {"enabled": True, "name": "hy2", "port": q + 1,
                                     "password": "HY2SECRET", "server_name": "windrush.local",
                                     "cert_sha256": "ab" * 32, "self_signed": True,
                                     "insecure": True}},
         "chain": {"enabled": False, "remotes": []}, "endpoints": []}
for name, doc in (("sing-box.json", cfg), ("nodes.json", nodes)):
    path = os.path.join(conf, name)
    json.dump(doc, open(path, "w")); os.chmod(path, 0o600)
PY
python3 -c "
import socket, time, sys
q = int(sys.argv[1])
t = socket.socket(); t.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
t.bind(('127.0.0.1', q)); t.listen(5)
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('127.0.0.1', q + 1))
time.sleep(60)
" "$Q" & QLISTEN_PID=$!
bash -c 'exec -a sing-box python3 -c "import time; time.sleep(60)"' & QFAKE_PID=$!
sleep 1
env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$QCONF" --json > "$TMP/qstatus.json" 2>&1
rc=$?
[ "$rc" = "0" ] && ok "status v1.3 healthy exit 0" || { bad "status v1.3 healthy exit 0 (got $rc)"; echo "--- qstatus.json (diagnostic) ---"; cat "$TMP/qstatus.json"; }
pycheck "status udp listen + protocols complete" "$TMP/qstatus.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ports = {(p["proto"], p["listening"]) for p in d["checks"]["listen"]["ports"]}
assert ("tcp", True) in ports and ("udp", True) in ports, ports
pr = d["checks"]["protocols"]
assert pr["status"] == "ok" and pr["reality"]["private_key_present"] is True
assert pr["hysteria2"]["cert_present"] and pr["hysteria2"]["cert_sha256_pin"]
PY
check "status never prints reality/hy2 secrets" bash -c \
  "! grep -q 'REALITYPRIVSECRET\\|HY2SECRET' '$TMP/qstatus.json'"
kill "$QFAKE_PID" "$QLISTEN_PID" 2>/dev/null || true

# share carries reality+hy2 in uri and clash formats
start_share_q() {
  ./server/windrush share --conf-dir "$QCONF" --local-only --port 0 --ttl 30 --no-qr "$@" \
    > "$TMP/qshare.log" 2>&1 &
  SHARE_PID=$!; SHARE_URL=""
  for _ in $(seq 1 50); do
    SHARE_URL="$(grep -o 'http://[^ ]*/s/[^ ]*' "$TMP/qshare.log" 2>/dev/null | head -n1 || true)"
    [ -n "$SHARE_URL" ] && break; sleep 0.1
  done
}
start_share_q --format uri
curl -s "$SHARE_URL" > "$TMP/qshare.body"
wait_exit "$SHARE_PID"
check "share uri has vless + hysteria2 (protocols-only ok)" bash -c \
  "grep -q '^vless://' '$TMP/qshare.body' && grep -q '^hysteria2://.*pinSHA256=' '$TMP/qshare.body'"
start_share_q --format clash
curl -s "$SHARE_URL" > "$TMP/qshare2.body"
wait_exit "$SHARE_PID"
check "share clash has vless + hysteria2" bash -c \
  "grep -q 'type: vless' '$TMP/qshare2.body' && grep -q 'type: hysteria2' '$TMP/qshare2.body'"


# ================= v2.0.0: hy2 tuning / SRS routing / client mux =================
echo "== v2.0 speed tuning =="
# defaults: no brutal, no hop, no SRS/dns, mux on (v1.3 behavior)
pycheck "v2 defaults keep v1.3 behavior" "$TMP/p1/sing-box.json" "$TMP/p1/nodes.json" "$TMP/p1/client/sing-box-client.json" <<'PYEOF'
import json, sys
cfg, nodes, client = (json.load(open(f)) for f in sys.argv[1:4])
h = [i for i in cfg["inbounds"] if i["type"] == "hysteria2"][0]
assert "up_mbps" not in h and "down_mbps" not in h
assert nodes["protocols"]["hysteria2"]["port_hop"] is None
assert "dns" not in client and "route" not in client
assert all("multiplex" in o for o in client["outbounds"] if o["type"] == "shadowsocks")
PYEOF
check "v2 default: no hop script, no GEOSITE snippet" bash -c \
  "[ ! -f '$TMP/p1/hy2-port-hop.sh' ] && ! grep -q GEOSITE '$TMP/p1/client/mihomo-proxies.yaml'"

O="$TMP/v1"
run_case "v1 hy2 brutal+hop, SRS on, client-mux off" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 2 \
  --protocols ss2022,reality,hy2 --hy2-up-mbps 80 --hy2-down-mbps 180 \
  --hy2-port-hop 20000-30000 --srs-routing on --client-mux off
pycheck "server inbound swaps brutal (client perspective)" "$O/sing-box.json" "$O/nodes.json" <<'PYEOF'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
h = [i for i in cfg["inbounds"] if i["type"] == "hysteria2"][0]
assert h["up_mbps"] == 180 and h["down_mbps"] == 80  # server up = client down
hy = nodes["protocols"]["hysteria2"]
assert hy["up_mbps"] == 80 and hy["down_mbps"] == 180 and hy["port_hop"] == "20000-30000"
assert nodes["client_mux"] == "off" and nodes["srs_routing"] is True
PYEOF
check "hop script generated, syntax ok, has apply+rollback" bash -c \
  "bash -n '$O/hy2-port-hop.sh' && grep -q 'REDIRECT --to-ports' '$O/hy2-port-hop.sh' && \
   grep -q 'rollback' '$O/hy2-port-hop.sh' && grep -q '20000' '$O/hy2-port-hop.sh'"
check "dry-run honestly reports would-apply + rollback" bash -c \
  "grep -q 'would apply REDIRECT' '$O.log' && grep -q 'rollback would be' '$O.log'"
check "config.env records v2 switches (upgrade restore)" bash -c \
  "grep -q '^hy2_up_mbps=80' '$O/config.env' && grep -q '^hy2_port_hop=20000-30000' '$O/config.env' && \
   grep -q '^srs_routing=on' '$O/config.env' && grep -q '^client_mux=off' '$O/config.env'"
pycheck "singbox client: brutal+server_ports, mux off, SRS+fakeip dns" "$O/client/sing-box-client.json" <<'PYEOF'
import json, sys
doc = json.load(open(sys.argv[1]))
h = [o for o in doc["outbounds"] if o["type"] == "hysteria2"][0]
assert h["up_mbps"] == 80 and h["down_mbps"] == 180
assert h["server_ports"] == ["20000:30000"] and h["hop_interval"] == "30s"
assert all("multiplex" not in o for o in doc["outbounds"] if o["type"] == "shadowsocks")
tags = {r["tag"] for r in doc["route"]["rule_set"]}
assert tags == {"geosite-cn", "geoip-cn"}
assert all(r["url"].endswith(".srs") for r in doc["route"]["rule_set"])
assert {"rule_set": ["geosite-cn", "geoip-cn"], "outbound": "direct"} in doc["route"]["rules"]
assert doc["route"]["final"] == "windrush-select"
assert any(o["type"] == "direct" for o in doc["outbounds"])
dns_types = {srv["type"] for srv in doc["dns"]["servers"]}
assert dns_types == {"https", "local", "fakeip"}
assert doc["dns"]["final"] == "remote-doh"
PYEOF
check "mihomo brutal/ports + smux off + GEOSITE snippet" bash -c \
  "grep -q 'up: \"80 Mbps\"' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'down: \"180 Mbps\"' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'ports: \"20000-30000\"' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'smux: { enabled: false }' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'GEOSITE,cn,DIRECT' '$O/client/mihomo-proxies.yaml' && \
   grep -q 'GEOIP,cn,DIRECT' '$O/client/mihomo-proxies.yaml'"
check "URI carries port hop in authority" grep_q ":443,20000-30000/" "$O/client/uris.txt"
check "flclash JS CLIENT_MUX=off + hy2 ports" bash -c \
  "grep -q 'var CLIENT_MUX = \"off\"' '$O/client/flclash-override.js' && \
   grep -q '\"ports\": \"20000-30000\"' '$O/client/flclash-override.js'"
if command -v node >/dev/null 2>&1; then
  check "flclash v2 node --check" node --check "$O/client/flclash-override.js"
fi
check "qx note: trojan explicitly not planned" grep_q "Trojan 兼容入口已明确不做" "$O/client/qx.conf"

O="$TMP/v2"
run_case "v2 hy2 only, up-only brutal" "$O" "${MOCK_ENV[@]}" -- --mode direct \
  --protocols hy2 --hy2-up-mbps 50 --srs-routing on
pycheck "up-only brutal, SRS final = hy2 node" "$O/sing-box.json" "$O/client/sing-box-client.json" <<'PYEOF'
import json, sys
cfg, client = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
h = cfg["inbounds"][0]
assert h["down_mbps"] == 50 and "up_mbps" not in h
assert client["route"]["final"].endswith("Hysteria2")
PYEOF

check "hy2 mbps zero rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad1' \
     --mode direct --protocols hy2 --hy2-up-mbps 0 >'$TMP/vbad1.log' 2>&1"
check "hy2 mbps non-numeric rejected with warning text" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad2' \
     --mode direct --protocols hy2 --hy2-down-mbps fast >'$TMP/vbad2.log' 2>&1 && \
   grep -q '80-90%' '$TMP/vbad2.log'"
check "port-hop bad format rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad3' \
     --mode direct --protocols hy2 --hy2-port-hop 20000 >'$TMP/vbad3.log' 2>&1"
check "port-hop reversed range rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad4' \
     --mode direct --protocols hy2 --hy2-port-hop 30000-20000 >'$TMP/vbad4.log' 2>&1 && \
   grep -q 'START < END' '$TMP/vbad4.log'"
check "port-hop overlapping ss2022 UDP rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad5' \
     --mode direct --count 2 --protocols ss2022,hy2 --hy2-port-hop 9000-9100 \
     >'$TMP/vbad5.log' 2>&1 && grep -q 'overlaps the ss2022 UDP' '$TMP/vbad5.log'"
check "bad srs-routing / client-mux rejected" bash -c \
  "! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad6' \
     --srs-routing maybe >'$TMP/vbad6.log' 2>&1 && \
   ! env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/vbad7' \
     --client-mux maybe >'$TMP/vbad7.log' 2>&1"
check "hy2 tuning without hy2 protocol: warn + ignore" bash -c \
  "env ${MOCK_ENV[*]} bash server/install.sh --dry-run --out-dir '$TMP/v3' \
     --mode direct --count 1 --hy2-up-mbps 80 --hy2-port-hop 20000-30000 \
     >'$TMP/v3.log' 2>&1 && grep -q 'hy2 not in' '$TMP/v3.log' && [ ! -f '$TMP/v3/hy2-port-hop.sh' ]"

python3 - "$TMP/v1/nodes.json" "$TMP/nodes-v13.json" <<'PYEOF'
import json, sys
n = json.load(open(sys.argv[1]))
for k in ("client_mux", "srs_routing"):
    n.pop(k, None)
for k in ("up_mbps", "down_mbps", "port_hop", "hop_interval"):
    n["protocols"]["hysteria2"].pop(k, None)
n["schema_version"] = "1.3"
json.dump(n, open(sys.argv[2], "w"))
PYEOF
check "v1.3 nodes.json renders (mux on, no SRS)" bash -c \
  "python3 server/lib/gen_clients.py '$TMP/nodes-v13.json' '$TMP/client-v13' >/dev/null && \
   grep -q 'smux: { enabled: true' '$TMP/client-v13/mihomo-proxies.yaml' && \
   ! grep -q GEOSITE '$TMP/client-v13/mihomo-proxies.yaml'"

python3 - "$QCONF/nodes.json" <<'PYEOF'
import json, sys
n = json.load(open(sys.argv[1]))
n["client_mux"] = False; n["srs_routing"] = True
n["protocols"]["hysteria2"].update({"up_mbps": 80, "down_mbps": 180,
                                    "port_hop": "20000-30000", "hop_interval": "30s"})
json.dump(n, open(sys.argv[1], "w"))
PYEOF
start_share_q --format singbox
curl -s "$SHARE_URL" > "$TMP/vshare.body"
wait_exit "$SHARE_PID"
pycheck "share singbox: brutal+hop+SRS route/dns" "$TMP/vshare.body" <<'PYEOF'
import json, sys
doc = json.load(open(sys.argv[1]))
h = [o for o in doc["outbounds"] if o["type"] == "hysteria2"][0]
assert h["up_mbps"] == 80 and h["server_ports"] == ["20000:30000"]
assert {r["tag"] for r in doc["route"]["rule_set"]} == {"geosite-cn", "geoip-cn"}
assert doc["dns"]["final"] == "remote-doh"
PYEOF
start_share_q --format uri
curl -s "$SHARE_URL" > "$TMP/vshare2.body"
wait_exit "$SHARE_PID"
check "share uri carries port hop" grep_q ":$((Q + 1)),20000-30000/" "$TMP/vshare2.body"
check "soliton --version is 3.6.5" bash -c "./server/windrush --version | grep -Fxq 'soliton 3.6.5'"

# ================= v3.0.0: detector / planner / zero-leak / modes =================
echo "== v3.0 detector, zero-leakage & planner =="

# Build a rich mock fixture with high-realism secrets, panels, docker, and occupied ports
V3FIX="$TMP/v3-fixture-secrets.json"
LEGACY_CFG="$TMP/existing-xray.json"
cat > "$LEGACY_CFG" <<'EOF'
{
  // comment in jsonc
  "inbounds": [
    {
      "protocol": "vmess",
      "port": 9080,
      "listen": "0.0.0.0",
      "settings": {
        "clients": [
          { "id": "11111111-2222-3333-4444-555555555555", "alterId": 0 }
        ]
      },
      "streamSettings": { "network": "ws", "security": "tls" }
    }
  ]
}
EOF
LEGACY_SHA_BEFORE="$(sha256sum "$LEGACY_CFG" | awk '{print $1}')"

python3 - "$V3FIX" "$LEGACY_CFG" <<'PYEOF'
import json, sys
out_path, legacy_cfg = sys.argv[1], sys.argv[2]
fixture = {
    "processes": [
        {
            "pid": 1001,
            "comm": "xray",
            "argv": ["/usr/local/bin/xray", "run", "-c", "/etc/xray/config.json", "-k", "INLINE_CLI_SECRET_777"]
        },
        {
            "pid": 1002,
            "comm": "hysteria",
            "argv": ["/usr/local/bin/hysteria", "server", "--config", "/etc/hysteria/config.yaml", "--auth=AUTH_TOKEN_888"]
        },
        {
            "pid": 1003,
            "comm": "x-ui",
            "argv": ["/usr/local/x-ui/x-ui", "--db", "/etc/x-ui/x-ui.db"]
        }
    ],
    "systemd_units": [
        "xray.service loaded active running Xray Service",
        "3x-ui.service loaded active running 3x-ui Panel"
    ],
    "docker_ps": [
        "sb-node\tghcr.io/sagernet/sing-box:latest\t0.0.0.0:8443->8443/tcp, [::]:8443->8443/udp"
    ],
    "ss_output": "\n".join([
        "tcp LISTEN 0 4096 0.0.0.0:22 0.0.0.0:* users:((\"sshd\",pid=500,fd=3))",
        "tcp LISTEN 0 4096 0.0.0.0:443 0.0.0.0:* users:((\"xray\",pid=1001,fd=4))",
        "udp UNCONN 0 0 0.0.0.0:443 0.0.0.0:* users:((\"hysteria\",pid=1002,fd=5))",
        "tcp LISTEN 0 4096 0.0.0.0:9080 0.0.0.0:* users:((\"xray\",pid=1001,fd=6))",
        "tcp LISTEN 0 4096 127.0.0.1:18080 0.0.0.0:* users:((\"probe\",pid=600,fd=3))"
    ]),
    "config_files": {
        "/etc/xray/config.json": json.dumps({
            "inbounds": [{
                "protocol": "vless",
                "port": 443,
                "listen": "0.0.0.0",
                "settings": {"clients": [{"id": "11111111-2222-3333-4444-555555555555"}]},
                "streamSettings": {
                    "network": "tcp",
                    "security": "reality",
                    "realitySettings": {
                        "privateKey": "PRIVKEY_DO_NOT_LEAK_XYZ",
                        "shortIds": ["deadbeefcafebabe"]
                    }
                }
            }]
        }),
        "/etc/hysteria/config.yaml": "listen: :443\nauth:\n  type: password\n  password: SUPER_SECRET_PASS_999\nobfs:\n  type: salamander\n  salamander:\n    password: HY2_OBFS_SECRET_555\n"
    },
    "host_info": {
        "kernel": "6.1.0",
        "virt": "kvm",
        "can_sysctl": True,
        "has_bbr": True,
        "has_fq": True,
        "ram_mb": 2048,
        "ipv4": True,
        "ipv6": True,
        "mtu": 1500
    }
}
json.dump(fixture, open(out_path, "w"), indent=2)
PYEOF

python3 server/lib/detector.py --detect-only --json --fixture "$V3FIX" > "$TMP/v3-det.json"
python3 server/lib/detector.py --detect-only --fixture "$V3FIX" > "$TMP/v3-det.txt"
bash server/install.sh --detect-only --json --fixture "$V3FIX" > "$TMP/v3-inst-det.json"
bash server/install.sh --detect-only --fixture "$V3FIX" > "$TMP/v3-inst-det.txt"

pycheck "detector detects xray reality + hy2 + docker + 3x-ui panel" "$TMP/v3-det.json" <<'PYEOF'
import json, sys
p = json.load(open(sys.argv[1]))
assert p["host_role"] == "vps"
assert "3x-ui" in p["panels"]
nodes = p["detected_nodes"]
assert any(n["engine"] == "xray" and n["protocol"] == "vless" and n["security"] == "reality" and n["port"] == 443 for n in nodes)
assert any(n["engine"] == "hysteria2" and n["l4"] == "udp" and n["port"] == 443 for n in nodes)
assert any(n["engine"] == "sing-box" and n["port"] == 8443 for n in nodes)
assert all(n["managed_by_panel"] is True for n in nodes if n["engine"] in ("xray", "hysteria2"))
assert 443 in p["occupied_ports"]["tcp"] and 8443 in p["occupied_ports"]["tcp"]
assert 443 in p["occupied_ports"]["udp"] and 8443 in p["occupied_ports"]["udp"]
PYEOF

check "install.sh --detect-only --json matches detector schema" python3 -m json.tool "$TMP/v3-inst-det.json"
check "zero credential leakage across detector + install --detect-only" bash -c \
  "! grep -E '11111111-2222-3333-4444-555555555555|SUPER_SECRET_PASS_999|PRIVKEY_DO_NOT_LEAK_XYZ|deadbeefcafebabe|INLINE_CLI_SECRET_777|AUTH_TOKEN_888|HY2_OBFS_SECRET_555' \
     '$TMP/v3-det.json' '$TMP/v3-det.txt' '$TMP/v3-inst-det.json' '$TMP/v3-inst-det.txt'"

# Corrupted JSON + restricted container + router fixtures
python3 - "$TMP" <<'PYEOF'
import json, os, sys
tmp = sys.argv[1]
json.dump({
    "processes": [{"pid": 2001, "comm": "xray", "argv": ["xray", "-c", "/bad/corrupt.json"]}],
    "config_files": {"/bad/corrupt.json": "{not valid json!!! password: SECRET_CORRUPT_123"},
    "host_info": {"virt": "openvz", "can_sysctl": False, "has_bbr": False, "ram_mb": 512}
}, open(os.path.join(tmp, "fix-openvz.json"), "w"))
json.dump({
    "processes": [{"pid": 3001, "comm": "mihomo", "argv": ["mihomo", "-c", "/etc/mihomo/config.yaml"]}],
    "config_files": {"/etc/mihomo/config.yaml": "tproxy-port: 7893\nsecret: MIHOMO_SECRET_999\n"},
    "host_info": {"virt": "none", "can_sysctl": True, "is_openwrt": True, "has_tproxy_or_tun": True, "rfc1918_only": True}
}, open(os.path.join(tmp, "fix-router.json"), "w"))
json.dump({
    "processes": [],
    "ss_output": "tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*",
    "host_info": {"virt": "kvm", "can_sysctl": True, "has_bbr": True, "ram_mb": 1024}
}, open(os.path.join(tmp, "fix-clean.json"), "w"))
json.dump({
    "processes": [{"pid": 4001, "comm": "xray", "argv": ["xray", "-c", os.path.join(tmp, "existing-xray.json")]}],
    "ss_output": "tcp LISTEN 0 128 0.0.0.0:9080 0.0.0.0:* users:((\"xray\",pid=4001,fd=3))",
    "host_info": {"virt": "kvm", "can_sysctl": True, "has_bbr": True, "ram_mb": 1024}
}, open(os.path.join(tmp, "fix-legacy.json"), "w"))
PYEOF

python3 server/lib/detector.py --json --fixture "$TMP/fix-openvz.json" > "$TMP/det-openvz.json"
pycheck "corrupt JSON degrades gracefully & OpenVZ detected & zero leak" "$TMP/det-openvz.json" <<'PYEOF'
import json, sys
raw = open(sys.argv[1]).read()
assert "SECRET_CORRUPT_123" not in raw
p = json.loads(raw)
assert p["host_role"] == "restricted_container"
PYEOF

python3 server/lib/detector.py --json --fixture "$TMP/fix-router.json" > "$TMP/det-router.json"
pycheck "OpenWrt router detected & mihomo secret not leaked" "$TMP/det-router.json" <<'PYEOF'
import json, sys
raw = open(sys.argv[1]).read()
assert "MIHOMO_SECRET_999" not in raw
p = json.loads(raw)
assert p["host_role"] == "router"
PYEOF

# Planner decision tree: S1-A / S1-B / S1-C / S2-A / S2-B / S3-A / S3-B / R + port avoidance
pycheck "planner decision tree & port conflict avoidance" "$TMP" <<'PYEOF'
import json, os, subprocess, sys
tmp = sys.argv[1]
def run_plan(fix, *extra):
    out = subprocess.check_output(
        ["python3", "server/lib/planner.py", "--json", "--fixture", os.path.join(tmp, fix), *extra],
        text=True
    )
    return json.loads(out)

# S1-A: clean VPS + auto -> direct-first
p_clean = run_plan("fix-clean.json", "--goal", "auto")
assert p_clean["priority_order"] == ["direct", "relay", "egress"]
assert p_clean["scenario"] == "S1-A" and p_clean["resolved_mode"] == "direct"
assert p_clean["touch_existing"] is False and p_clean["experimental_v2_egress"] is False

# S1-B: existing modern node + auto -> kernel-only (L0 non-destructive)
p_mod = run_plan("v3-fixture-secrets.json", "--goal", "auto")
assert p_mod["scenario"] == "S1-B" and p_mod["resolved_mode"] == "kernel-only"
assert p_mod["touch_existing"] is False and p_mod["start_public_server"] is False

# S1-C: existing legacy node on 9080 + auto -> direct parallel with port avoidance
p_leg = run_plan("fix-legacy.json", "--goal", "auto")
assert p_leg["scenario"] == "S1-C" and p_leg["resolved_mode"] == "direct"
assert p_leg["touch_existing"] is False
assert p_leg["ports"]["base_port"] != 9080 and len(p_leg["ports"]["adjustments"]) >= 1

# Port avoidance across ss2022 + reality + hy2 + probe when 443/8443/9080/18080 occupied
p_ports = run_plan("v3-fixture-secrets.json", "--goal", "relay",
                   "--protocols", "ss2022,reality,hy2", "--count", "2")
assert p_ports["scenario"] == "S2-B" and p_ports["experimental_v2_egress"] is False
pts = p_ports["ports"]
assert pts["base_port"] != 9080
assert pts["reality_port"] not in (443, 8443)
assert pts["hy2_port"] not in (443, 8443)
assert pts["probe_port"] != 18080

# S2-A clean relay, S2-C upstream sub
p_r_clean = run_plan("fix-clean.json", "--goal", "relay")
assert p_r_clean["scenario"] == "S2-A" and p_r_clean["experimental_v2_egress"] is False
p_r_sub = run_plan("fix-clean.json", "--goal", "relay", "--has-upstream-sub")
assert p_r_sub["scenario"] == "S2-C"

# S3-A residential split (default) & S3-B chained
p_eg = run_plan("fix-clean.json", "--goal", "egress")
assert p_eg["scenario"] == "S3-A" and p_eg["egress_routing"] == "split"
p_eg_chain = run_plan("fix-clean.json", "--goal", "egress", "--has-chain", "--egress-mode", "global")
assert p_eg_chain["scenario"] == "S3-B" and p_eg_chain["egress_routing"] == "global"

# R: router auto-detected -> no public server
p_rt = run_plan("fix-router.json", "--goal", "auto")
assert p_rt["scenario"] == "R" and p_rt["resolved_mode"] == "router"
assert p_rt["start_public_server"] is False
PYEOF

echo "== v3.0 install.sh modes & non-destructive parallel =="
# auto on clean VPS -> direct
O="$TMP/v3-auto-clean"
run_case "v3 auto clean VPS (direct-first)" "$O" "${MOCK_ENV[@]}" -- \
  --mode auto --fixture "$TMP/fix-clean.json"
check "auto clean -> mode=direct" grep_q "^mode=direct$" "$O/config.env"
check "auto clean -> experimental_v2_egress=0" grep_q "^experimental_v2_egress=0$" "$O/config.env"
check "auto clean -> sing-box.json generated" test -f "$O/sing-box.json"

# auto on existing modern node -> kernel-only (no duplicate server, untouched existing)
O="$TMP/v3-auto-modern"
run_case "v3 auto existing modern node" "$O" "${MOCK_ENV[@]}" -- \
  --mode auto --fixture "$V3FIX"
check "auto modern -> mode=kernel-only" grep_q "^mode=kernel-only$" "$O/config.env"
check "auto modern -> no duplicate sing-box.json" bash -c "[ ! -f '$O/sing-box.json' ]"

# auto on existing legacy node (port 9080 occupied) -> direct parallel on shifted port, original config SHA256 unchanged
O="$TMP/v3-auto-legacy"
run_case "v3 auto legacy parallel + port avoidance" "$O" "${MOCK_ENV[@]}" -- \
  --mode auto --fixture "$TMP/fix-legacy.json"
check "auto legacy -> mode=direct" grep_q "^mode=direct$" "$O/config.env"
check "auto legacy -> base_port shifted off 9080" not_grep_q "^base_port=9080$" "$O/config.env"
LEGACY_SHA_AFTER="$(sha256sum "$LEGACY_CFG" | awk '{print $1}')"
[ "$LEGACY_SHA_BEFORE" = "$LEGACY_SHA_AFTER" ] && ok "existing node config SHA256 100% unchanged" || bad "existing node config modified!"

# egress mode: split (default) vs global
O="$TMP/v3-egress-split"
run_case "v3 egress split routing" "$O" "${MOCK_ENV[@]}" -- \
  --mode egress --fixture "$TMP/fix-clean.json" \
  --remote-target "socks5://resuser:RESSECRET@198.51.100.55:1080#res-1"
pycheck "egress split: AI/streaming via residential, final=direct, no secret leak" "$O/sing-box.json" "$O/nodes.json" <<'PYEOF'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg["route"]["final"] == "direct"
split_rules = [r for r in cfg["route"]["rules"] if "domain_suffix" in r and r["outbound"] == "res-1"]
assert split_rules and "openai.com" in split_rules[0]["domain_suffix"]
assert "RESSECRET" not in open(sys.argv[2]).read()
PYEOF
check "egress split recorded in config.env" grep_q "^egress_mode=split$" "$O/config.env"

O="$TMP/v3-egress-global"
run_case "v3 egress global routing" "$O" "${MOCK_ENV[@]}" -- \
  --mode egress --egress-mode global --fixture "$TMP/fix-clean.json" \
  --remote-target "socks5://198.51.100.55:1080#res-1"
pycheck "egress global: final=res-1" "$O/sing-box.json" <<'PYEOF'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg["route"]["final"] == "res-1"
PYEOF

# router mode: never starts public server, writes router sysctl + guide
O="$TMP/v3-router"
run_case "v3 router mode (no public server)" "$O" "${MOCK_ENV[@]}" -- \
  --mode router --fixture "$TMP/fix-router.json"
check "router mode -> mode=router" grep_q "^mode=router$" "$O/config.env"
check "router mode -> no sing-box.json" bash -c "[ ! -f '$O/sing-box.json' ]"
check "router mode -> router-guide.txt generated" test -f "$O/router-guide.txt"
check "router mode -> conntrack tuning in sysctl" grep_q "nf_conntrack_max" "$O/99-windrush.conf"

# get.sh direct-first wizard order check
check "get.sh defaults to direct-first --mode auto" grep -q -- "--mode auto" get.sh
check "install.sh wizard puts direct-first as option 1" grep_q "1) 自动推荐 / 直连加速" server/install.sh

# ---- v3.1: bench / detector expansion / --yes --config / doc assets ----
echo "== v3.1 bench =="
check "bench help" bash -c "python3 server/windrush bench --help | grep -q compare"
python3 -m http.server 18199 --bind 127.0.0.1 >/dev/null 2>&1 &
BENCH_HTTP_PID=$!
sleep 1
check "bench local save" python3 server/windrush bench --target http://127.0.0.1:18199/ --runs 2 --save "$TMP/bench-before.json"
check "bench compare json verdict" bash -c "python3 server/windrush bench --target http://127.0.0.1:18199/ --runs 2 --compare '$TMP/bench-before.json' --json | grep -q verdict"
kill "$BENCH_HTTP_PID" 2>/dev/null || true
python3 - "$TMP/bench-before.json" <<'PYEOF'
import json, sys
rep = json.load(open(sys.argv[1]))
assert rep["kind"] == "windrush-bench" and rep["targets"][0]["cold_ttfb_ms"]["n"] == 2
# fabricate a much faster "before" -> compare must honestly say slower
rep["targets"][0]["cold_ttfb_ms"]["p50"] = 0.01
json.dump(rep, open(sys.argv[1].replace("before", "fast-before"), "w"))
PYEOF
python3 -m http.server 18199 --bind 127.0.0.1 >/dev/null 2>&1 &
BENCH_HTTP_PID=$!
sleep 1
check "bench honest negative verdict" bash -c "python3 server/windrush bench --target http://127.0.0.1:18199/ --runs 2 --compare '$TMP/bench-fast-before.json' | grep -q 负优化"
kill "$BENCH_HTTP_PID" 2>/dev/null || true
check "bench bad runs usage exit" bash -c "python3 server/windrush bench --runs 0; [ \$? = 64 ]"

echo "== v3.1 detector expansion =="
cat > "$TMP/fix-v31.json" <<'EOF'
{"processes":[{"pid":11,"argv":["/etc/v2ray-agent/xray","-config","/etc/v2ray-agent/conf.json"]},{"pid":12,"argv":["bt-panel"]},{"pid":13,"argv":["1panel"]}],"host_info":{"has_warp":true,"kernel":"6.1.0","virt":"kvm","can_sysctl":true,"has_bbr":true,"has_fq":true,"ram_mb":1024,"ipv4":true,"ipv6":false}}
EOF
check "detector v2ray-agent panel" bash -c "python3 server/lib/detector.py --detect-only --json --fixture '$TMP/fix-v31.json' | grep -q v2ray-agent"
check "detector baota panel" bash -c "python3 server/lib/detector.py --detect-only --json --fixture '$TMP/fix-v31.json' | grep -q baota"
check "detector 1panel" bash -c "python3 server/lib/detector.py --detect-only --json --fixture '$TMP/fix-v31.json' | grep -q 1panel"
check "detector has_warp" bash -c "python3 server/lib/detector.py --detect-only --json --fixture '$TMP/fix-v31.json' | grep -q '\"has_warp\": true'"
check "detector schema 3.1" bash -c "python3 server/lib/detector.py --detect-only --json --fixture '$TMP/fix-v31.json' | grep -q '\"schema_version\": \"3.1\"'"

echo "== v3.1 --yes / --config / --save-config =="
O="$TMP/v31-yes"
run_case "v3.1 --yes auto non-interactive" "$O" "${MOCK_ENV[@]}" -- \
  --yes --fixture "$TMP/fix-clean.json" --save-config "$TMP/profile.json"
check "--yes generated config" test -f "$O/sing-box.json"
check "profile saved" test -f "$TMP/profile.json"
check "profile has no password" bash -c "! grep -qi password '$TMP/profile.json'"
O="$TMP/v31-config"
run_case "v3.1 --config reuse" "$O" "${MOCK_ENV[@]}" -- \
  --config "$TMP/profile.json" --yes --fixture "$TMP/fix-clean.json"
check "--config reuse generated" test -f "$O/sing-box.json"
check "install help lists --yes" bash -c "bash server/install.sh --help | grep -q -- '--yes'"

echo "== v3.1 doc assets =="
check "gen_docs_assets --check" python3 scripts/gen_docs_assets.py --check
check "wizard svg exists" test -f docs/assets/wizard-demo.svg
check "bench svg exists" test -f docs/assets/bench-compare.svg
check "architecture svg exists" test -f docs/assets/architecture.svg
check "README embeds wizard svg" grep_q "docs/assets/wizard-demo.svg" README.md
check "README roadmap v3.1" grep_q "v3.1.0" README.md
check "v3.3 two-group template" grep_q "🚀 节点选择" client/flclash-override.js
check "v3.3 front auto hidden" grep_q "hidden: true" client/flclash-override.js
check "VERSION is 3.6.5" bash -c "[ \"\$(cat VERSION)\" = 3.6.5 ]"
echo "== v3.3.1 nested groups / pool / mihomo dedupe =="
check "nested resolve in templates+gen" bash -c "grep -q resolveTarget client/flclash-override.js && grep -q resolveTarget client/clash-verge-override.js && grep -q resolveTarget server/lib/gen_clients.py"
check "asia pool keeps single HK" grep_q "asiaNear" client/flclash-override.js
check "no tfo in gen_clients" not_grep_q "tfo" server/lib/gen_clients.py
check "no tolerance 50 in gen_clients" bash -c "! grep -Eq 'tolerance.: 50|tolerance=50' server/lib/gen_clients.py"
pycheck "mihomo 4 quadrants no dup groups" <<'PYEOF'
import sys
sys.path.insert(0, "server/lib")
import gen_clients as g
for mode in ("direct", "relay"):
    for n in (1, 2):
        m = {"version": "3.3.1", "mode": mode, "host": "203.0.113.10",
             "probe_port": 18080 if mode == "relay" else 0, "probe_path": "/generate_204",
             "udp": True, "client_mux": True, "srs_routing": False,
             "chain": {"enabled": False, "remotes": []}, "endpoints": [], "protocols": {},
             "nodes": [{"name": "node%d" % i, "port": 9080 + i, "password": "x",
                        "method": "2022-blake3-aes-128-gcm"} for i in range(n)]}
        y = g.render_mihomo_yaml(g.normalize(m))
        names = [l.split('"')[1] for l in y.splitlines()
                 if l.startswith('  - name: "') and ("选择" in l or "中转" in l or "自动" in l)]
        assert len(names) == len(set(names)), (mode, n, names)
        assert "tfo" not in y
PYEOF
if command -v node >/dev/null 2>&1; then
  check "nested group mapping node test" node -e '
const fs=require("fs"),assert=require("assert");
for(const f of ["client/flclash-override.js","client/clash-verge-override.js"]){
  const fn=(function(){return eval(fs.readFileSync(f,"utf8").replace("__VPS_IP__","203.0.113.10").replace("__PASSWORD_9080__","x")+";main");})();
  const out=fn({proxies:[{name:"香港 01",type:"ss",server:"a",port:1},{name:"日本 01",type:"ss",server:"b",port:2},{name:"日本 02",type:"ss",server:"c",port:3},{name:"美国 01",type:"ss",server:"d",port:4}],
    "proxy-groups":[{name:"广告拦截",type:"select",proxies:["拦截组"]},{name:"拦截组",type:"select",proxies:["REJECT"]},
      {name:"国内直连",type:"select",proxies:["直连组"]},{name:"直连组",type:"select",proxies:["DIRECT"]},
      {name:"漏网之鱼",type:"select",proxies:["代理组","DIRECT"]},{name:"代理组",type:"select",proxies:["香港 01"]}],
    rules:["DOMAIN,ads.example,广告拦截","GEOIP,CN,国内直连,no-resolve","MATCH,漏网之鱼"]});
  assert.deepStrictEqual(out.rules,["DOMAIN,ads.example,REJECT","GEOIP,CN,DIRECT,no-resolve","MATCH,🚀 节点选择"]);
  assert.deepStrictEqual(out["proxy-groups"].find(g=>g.name==="⚡ 自动").proxies,["香港 01","日本 01","日本 02"]);
}'
fi

echo "== v3.4.0 proxy-providers subscription =="
check "provider use in templates+gen" bash -c "grep -q providerNames client/flclash-override.js && grep -q providerNames client/clash-verge-override.js && grep -q providerNames server/lib/gen_clients.py"
if command -v node >/dev/null 2>&1; then
  check "proxy-providers node test" node -e '
const fs=require("fs"),assert=require("assert");
for(const f of ["client/flclash-override.js","client/clash-verge-override.js"]){
  const fn=(function(){return eval(fs.readFileSync(f,"utf8").replace("__VPS_IP__","203.0.113.10").replace("__PASSWORD_9080__","x")+";main");})();
  const grp=(out,n)=>out["proxy-groups"].find(g=>g.name===n);
  let out=fn({proxies:[],"proxy-providers":{airportA:{type:"http"},unused:{type:"http"}},
    "proxy-groups":[{name:"手动",type:"select",use:["airportA","ghost"]}],rules:["MATCH,手动"]});
  assert.deepStrictEqual(grp(out,"🚀 节点选择").use,["airportA"]);
  assert.deepStrictEqual(grp(out,"🔗 前置中转").use,["airportA"]);
  assert.strictEqual(grp(out,"⚡ 自动").proxies,undefined);
  assert.deepStrictEqual(grp(out,"⚡ 自动").use,["airportA"]);
  assert.ok(grp(out,"⚡ 自动")["exclude-filter"].indexOf("(?i)")===0);
  out=fn({proxies:[],"proxy-providers":{a:{type:"http"},b:{type:"file"}},
    "proxy-groups":[{name:"全部",type:"select","include-all-providers":true}],rules:[]});
  assert.deepStrictEqual(grp(out,"🚀 节点选择").use,["a","b"]);
  out=fn({proxies:[{name:"香港 01",type:"ss",server:"a",port:1},{name:"香港 02",type:"ss",server:"b",port:2}],
    "proxy-providers":{a:{type:"http"}},"proxy-groups":[{name:"手动",type:"select",use:["a"]}],rules:[]});
  assert.deepStrictEqual(grp(out,"⚡ 自动").proxies,["香港 01","香港 02"]);
  assert.deepStrictEqual(grp(out,"⚡ 自动").use,["a"]);
  out=fn({proxies:[],"proxy-providers":null,"proxy-groups":[],"rules":[]});
  assert.deepStrictEqual(grp(out,"⚡ 自动").proxies,["DIRECT"]);
  assert.ok(out["proxy-groups"].every(g=>!("use" in g)));
}'
fi

echo "== Laminar conservative default (agy, phone peak falsified 18 slots) =="
check "no keepwarm group generated" bash -c "! grep -q 'WindRush-KeepWarm.*url-test' client/flclash-override.js"
check "laminar3 safe default no wide slots" bash -c "grep -q 'LAMINAR_MODE = \"safe\"' client/flclash-override.js && grep -q '鼠流实验' client/flclash-override.js && ! grep -q 'max-connections.: 6' client/flclash-override.js && ! grep -q 'max-streams.: 4' client/flclash-override.js"
check "kernel fast-fail" bash -c "grep -q 'tcp_retries2 = 6' server/lib/kernel.sh && grep -q 'initcwnd 16' server/lib/kernel.sh"
check "no quic reject injection" bash -c "! grep -q 'rules.unshift(quicRule)' client/flclash-override.js"
if command -v node >/dev/null 2>&1; then
  check "laminar node test" node -e '
const fs=require("fs"),assert=require("assert");
for(const f of ["client/flclash-override.js","client/clash-verge-override.js"]){
  const src=fs.readFileSync(f,"utf8").replace("__VPS_IP__","203.0.113.10").replace("__PASSWORD_9080__","x");
  const load=(txt)=>(function(){return eval(txt+";main");})();
  const grp=(out,n)=>out["proxy-groups"].find(g=>g.name===n);
  const base=()=>({proxies:[{name:"香港 01",type:"ss",server:"a",port:1},{name:"香港 02",type:"ss",server:"b",port:2}],
    "proxy-groups":[{name:"手动",type:"select",proxies:["香港 01"]}],rules:["MATCH,手动"]});
  let out=load(src)(base());
  assert.strictEqual(grp(out,"WindRush-KeepWarm"),undefined);
  // default safe: mouse pool OFF and not generated (no node/group/rules)
  assert.strictEqual(grp(out,"⚡ 鼠流实验"),undefined);
  assert.ok(!out.proxies.some(p=>p.name.includes("鼠流池")));
  assert.ok(!out.rules.some(r=>r.includes("鼠流")));
  const auto=grp(out,"⚡ 自动");
  assert.strictEqual(auto.tolerance,40); assert.strictEqual(auto.interval,180); assert.strictEqual(auto.lazy,false);
  // relay auto: smux off (170vs210 falsified), no clones
  assert.strictEqual(grp(out,"⚡ Soliton 落地"),undefined);
  assert.strictEqual(out.proxies.find(p=>p.name==="⚡ Soliton 落地").smux.enabled,false);
  assert.ok(!out.proxies.some(p=>p.name.includes("·")));
  const l3Src=src.replace("var LAMINAR_MODE = \"safe\"","var LAMINAR_MODE = \"laminar3\"");
  out=load(l3Src)(base());
  const sw=grp(out,"⚡ 鼠流实验");
  assert.strictEqual(sw.type,"select");
  assert.deepStrictEqual(sw.proxies,["🚀 节点选择","⚡ Soliton 落地 ·鼠流池"]);
  const pool=out.proxies.find(p=>p.name==="⚡ Soliton 落地 ·鼠流池");
  assert.strictEqual(pool.smux["max-connections"],4); assert.strictEqual(pool.smux["only-tcp"],true);
  assert.strictEqual(pool.udp,false); assert.ok(!("max-streams" in pool.smux));
  assert.ok(out.rules.some(r=>r.includes("DOMAIN,github.com")&&r.includes("⚡ 鼠流实验")));
  assert.ok(!out.rules.some(r=>r.includes("googlevideo")&&r.includes("鼠流")));
  assert.ok(!out.rules.some(r=>r.includes("DST-PORT,443")));
  const first=JSON.stringify(out);
  out=load(l3Src)(out);
  assert.strictEqual(JSON.stringify(out),first);
  const direct=load(l3Src.replace("var MODE = \"relay\"","var MODE = \"direct\""))(base());
  assert.strictEqual(grp(direct,"🔗 前置中转"),undefined);
  assert.ok(direct.proxies.filter(p=>p.name.includes("鼠流池")).every(p=>!("dialer-proxy" in p)));
}'
fi

echo "== v3.6.4 fq/doctor/peakbench =="
check "doctor syntax" bash -n scripts/doctor.sh
check "peakbench syntax" bash -n scripts/peakbench.sh
check "doctor detects fq drift" bash -c "WR_MOCK_DEV=eth0 WR_MOCK_QDISC_CFG=fq WR_MOCK_QDISC_ACTUAL=pfifo_fast bash scripts/doctor.sh | grep -q drift-qdisc-not-applied"
check "doctor json read-only" bash -c "WR_MOCK_DEV=eth0 WR_MOCK_QDISC_ACTUAL=fq bash scripts/doctor.sh --json | grep -q '\"read_only\": true'"
check "window cap locked without fq" bash -c ". server/lib/kernel.sh; [ \"\$(WR_MOCK_DEV=eth0 WR_MOCK_QDISC_ACTUAL=pfifo_fast WR_MOCK_RAM_MB=8192 WR_WINDOW_TIER=1 wr_window_cap)\" = 4194304 ]"
check "window cap tier with fq opt-in" bash -c ". server/lib/kernel.sh; [ \"\$(WR_MOCK_DEV=eth0 WR_MOCK_QDISC_ACTUAL=fq WR_MOCK_RAM_MB=8192 WR_WINDOW_TIER=1 wr_window_cap)\" = 33554432 ]"
check "window cap default conservative" bash -c ". server/lib/kernel.sh; [ \"\$(WR_MOCK_DEV=eth0 WR_MOCK_QDISC_ACTUAL=fq WR_MOCK_RAM_MB=8192 wr_window_cap)\" = 4194304 ]"
check "kernel tc qdisc replace present" grep_q "tc qdisc replace" server/lib/kernel.sh
check "uninstall qdisc restore present" grep_q "qdisc-orig" server/uninstall.sh
check "peakbench help" bash -c "bash scripts/peakbench.sh --help | grep -q peakbench"
check "peakbench bad runs exit" bash -c "bash scripts/peakbench.sh --runs 0; [ \$? = 64 ]"

check "peakbench gate exit3 negative" bash -c "printf '{\"throughput_mbps\":1000,\"ttfb_ms\":{\"p95\":0.01,\"p99\":0.01},\"fail_rate\":0,\"retrans_delta\":0}' > '$TMP/pb-fast.json'; python3 -m http.server 18197 --bind 127.0.0.1 >/dev/null 2>&1 & pid=\$!; sleep 1; bash scripts/peakbench.sh --url http://127.0.0.1:18197/ --runs 3 --baseline '$TMP/pb-fast.json' >/dev/null 2>&1; rc=\$?; kill \$pid 2>/dev/null; [ \$rc = 3 ]"
check "doctor mq not drift" bash -c "WR_MOCK_DEV=eth0 WR_MOCK_QDISC_CFG=fq WR_MOCK_QDISC_ACTUAL=mq bash scripts/doctor.sh | grep -q warn-qdisc-uncontrollable"

echo "== P0 align (outside review) =="
check "install defaults auto/off" bash -c "grep -q 'WINDRUSH_CLIENT_MUX:-auto' server/install.sh && grep -q 'WINDRUSH_REMOTE_MUX:-off' server/install.sh"
check "no max_streams in server gen" bash -c "! grep -rn '\"max_streams\": 4' server/ client/"
check "gen legacy bool true relay mux off" bash -c "python3 - <<'PY'
import sys; sys.path.insert(0,'server/lib')
import importlib.util
spec=importlib.util.spec_from_file_location('g','server/lib/gen_clients.py'); g=importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
for cm,mode,exp in [(True,'relay',False),(True,'direct',True),(False,'direct',False),('auto','relay',False),('auto','direct',True),('on','relay',True),('off','direct',False),(None,'relay',False)]:
    m=g.normalize({'client_mux':cm,'mode':mode,'nodes':[]}); assert g.effective_mux(m)==exp,(cm,mode)
try:
    g.normalize({'client_mux':'yes','nodes':[]}); raise AssertionError('bad accepted')
except SystemExit: pass
print('ok')
PY"
check "peakbench p99 null n<100 + meta" bash -c "python3 -m http.server 18198 --bind 127.0.0.1 >/dev/null 2>&1 & pid=\$!; sleep 1; bash scripts/peakbench.sh --url http://127.0.0.1:18198/ --runs 3 --json > '$TMP/pb.json'; kill \$pid 2>/dev/null; python3 -c \"import json;d=json.load(open('$TMP/pb.json'));assert d['ttfb_ms']['p99'] is None and d['n_ok']==3 and d['meta']['schema_version']=='1' and 'latency_penalized_ms' in d\""
# Live loopback collection above is independent of the classification threshold.
# Two separately timed three-sample runs do NOT impose a fixed 12% increase.
# Drive the real single-arm CLI through its existing CURL_BIN fixture hook.
cat > "$TMP/noise-curl" <<'NOISE'
#!/bin/sh
printf '%s 204' "$FIXED_TTFB"
NOISE
chmod +x "$TMP/noise-curl"
noise_gate() {
  local rc=0
  local CURL_BIN="$TMP/noise-curl" FIXED_TTFB=0.100
  export CURL_BIN FIXED_TTFB
  local -a args=(--url http://127.0.0.1:18199/ --runs 3 --json)
  bash scripts/peakbench.sh "${args[@]}" --save "$TMP/noise-base.json" >/dev/null || return 1
  FIXED_TTFB=0.112 bash scripts/peakbench.sh "${args[@]}" --baseline "$TMP/noise-base.json" > "$TMP/noise.json" || return 1
  FIXED_TTFB=0.151 bash scripts/peakbench.sh "${args[@]}" --baseline "$TMP/noise-base.json" > "$TMP/severe.json" || rc=$?
  [ "$rc" -eq 3 ] || return 1
  python3 - "$TMP/noise.json" "$TMP/severe.json" <<'NOISE_CHECK'
import json, sys
with open(sys.argv[1]) as f: a = json.load(f)
with open(sys.argv[2]) as f: b = json.load(f)
assert a['n_ok'] == b['n_ok'] == 3
assert a['ttfb_ms']['p95'] == 112 and b['ttfb_ms']['p95'] == 151
assert a['verdict'] == 'INCONCLUSIVE' and a['gate']['inconclusive'] == ['p95_rise_within_noise']
assert b['verdict'] == 'FAIL' and b['gate']['failures'] == ['p95_severe_collapse>+50%']
NOISE_CHECK
}
check "peakbench noise inconclusive not fail; severe rise still fails" noise_gate
check "README no cherry-pick claim" bash -c "! grep -q '140 vs 兜底 370' README.md && grep -q '未测出差异' README.md"


echo "== P0 new: share reuse / upgrade secret / egress hard-fail =="
check "share delegates gen_clients (no second renderer)" bash -c "grep -q '_load_gen_clients' server/windrush && ! grep -q 'client_mux = nodes.get' server/windrush && grep -q 'def render_share' server/lib/gen_clients.py"
check "share mux matrix relay-auto/off no mux, direct-auto mux" bash -c "python3 - <<'PY'
import importlib.util, json
def load(name,path):
    from importlib.machinery import SourceFileLoader
    spec=importlib.util.spec_from_loader(name,SourceFileLoader(name,path)); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); return m
w=load('w','server/windrush'); g=load('g','server/lib/gen_clients.py')
base={'host':'203.0.113.10','probe_port':18080,'nodes':[{'name':'n1','port':9080,'password':'pw','method':'2022-blake3-aes-128-gcm'}],'protocols':{}}
for mode,cm,exp in [('relay','auto',False),('relay','off',False),('direct','off',False),('direct','auto',True),('relay','on',True)]:
    nodes=dict(base,mode=mode,client_mux=cm)
    for fmt in ('clash','singbox','uri'):
        body,ct=w.render_share(nodes,fmt,'.')
        gbody,gct=g.render_share(nodes,fmt)
        assert body==gbody and ct==gct,(mode,cm,fmt)
    clash=w.render_share(nodes,'clash','.')[0].decode()
    sb=json.loads(w.render_share(nodes,'singbox','.')[0])
    assert ('smux: { enabled: true' in clash)==exp,(mode,cm,clash)
    assert any('multiplex' in o for o in sb['outbounds'])==exp,(mode,cm,sb)
print('ok')
PY"
check "relay secret 600 + target fields in config.env" bash -c "[ \$(stat -c %a '$TMP/c1/relay-target.secret') = 600 ] && grep -q '^target_method=aes-256-gcm$' '$TMP/c1/config.env' && grep -qF \"target_user=''\" '$TMP/c1/config.env' && ! grep -q 'test-target-pw' '$TMP/c1/config.env' && test -f '$TMP/c1/lib/gen_clients.py'"
check "relay no password hard-fail" bash -c "WINDRUSH_TARGET_PASSWORD= DRY_RUN=1 WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_IPV4=203.0.113.10 bash server/install.sh --dry-run --out-dir '$TMP/p0-relay-nopw' --mode relay --count 2 >'$TMP/p0-relay-nopw.log' 2>&1; [ \$? -ne 0 ] && grep -q 'placeholder' '$TMP/p0-relay-nopw.log'"
check "egress no remote hard-fail" bash -c "DRY_RUN=1 WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_IPV4=203.0.113.10 bash server/install.sh --dry-run --out-dir '$TMP/p0-egress' --mode egress >'$TMP/p0-egress.log' 2>&1; [ \$? -ne 0 ] && grep -q 'remote-targets-file' '$TMP/p0-egress.log'"
check "upgrade fail-closed guards present" bash -c "grep -q 'relay-target.secret' server/upgrade.sh && grep -q 'target_method' server/upgrade.sh && grep -q 'mode.*egress' server/upgrade.sh"
# keep-credentials recovery from secret file (upgrade path, no env password)
mkdir -p "$TMP/p0conf/lib"; cp server/lib/gen_clients.py "$TMP/p0conf/lib/"
printf 'mode=relay\nbase_port=9080\ncount=2\ntarget_base=8080\ntarget_proto=ss\ntarget_method=aes-256-gcm\nprobe_port=18080\n' > "$TMP/p0conf/config.env"
printf 'port=9080 password=<redacted>\nport=9081 password=<redacted>\n' > "$TMP/p0conf/credentials.txt"
printf %s 'recovered-target-pw' > "$TMP/p0conf/relay-target.secret"; chmod 600 "$TMP/p0conf/relay-target.secret"
check "keep-credentials recovers target password from secret" bash -c "WINDRUSH_TARGET_PASSWORD= DRY_RUN=1 WR_MOCK_IS_ROOT=1 WR_MOCK_INIT=systemd WR_MOCK_IPV4=203.0.113.10 WINDRUSH_CONF_DIR='$TMP/p0conf' bash server/install.sh --dry-run --out-dir '$TMP/p0-keep' --mode relay --count 2 --keep-credentials >'$TMP/p0-keep.log' 2>&1 && grep -q 'recovered-target-pw' '$TMP/p0-keep/sing-box.json' && ! grep -q 'CHANGE_ME_TARGET_PASSWORD' '$TMP/p0-keep/sing-box.json'"

echo "== v3.6.4 peakbench paired ABBA (fake curl, synthetic) =="
# CURL_BIN fake curl: queue file gives exact <sec> <code> <rc> per call and
# traces the -x proxy of every call, so ABBA order / never-direct / verdicts
# are tested end to end through the bash loop, not just the python stats.
cat > "$TMP/pbtest.py" <<'PYEOF'
import json,os,subprocess,sys,tempfile
PA,PB="socks5h://127.0.0.1:18080","socks5h://127.0.0.1:18081"
FAKE='''#!/usr/bin/env bash
proxy=DIRECT; prev=""
for a in "$@"; do [ "$prev" = "-x" ] && proxy="$a"; prev="$a"; done
echo "$proxy" >> "$PB_TRACE"
n=$(cat "$PB_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$PB_COUNT"
line=$(sed -n "${n}p" "$PB_QUEUE"); set -- $line
printf '%s %s' "${1:-0}" "${2:-000}"; exit "${3:-0}"
'''
def entry(v):
    if v is None: return "0.000000 000 28"
    if isinstance(v,tuple): return f"{v[0]/1000:.6f} {v[1]} {v[2]}"
    return f"{v/1000:.6f} 204 0"
def run(queue,args):
    d=tempfile.mkdtemp(dir=os.environ["PB_TMP"])
    fake=os.path.join(d,"fakecurl"); open(fake,"w").write(FAKE); os.chmod(fake,0o755)
    q=os.path.join(d,"queue"); open(q,"w").write("\n".join(entry(v) for v in queue)+"\n")
    env=dict(os.environ,CURL_BIN=fake,PB_QUEUE=q,PB_TRACE=os.path.join(d,"trace"),
             PB_COUNT=os.path.join(d,"count"))
    p=subprocess.run(["bash","scripts/peakbench.sh"]+args,capture_output=True,text=True,env=env)
    trace=open(env["PB_TRACE"]).read().splitlines() if os.path.exists(env["PB_TRACE"]) else []
    js=None
    try: js=json.loads(p.stdout)
    except Exception: pass
    return p.returncode,p.stdout,p.stderr,trace,js,d
def block(spec,r,runs):
    if callable(spec): return list(spec(r))
    if isinstance(spec,list) and spec and isinstance(spec[0],list): return list(spec[r-1])
    return [spec]*runs
def paired(a,b,rounds=10,runs=10,warmup=1,extra=(),pa=PA,pb=PB,url=None,defaults=False):
    queue=[100]*warmup+[100]*warmup
    for r in range(1,rounds+1):
        order="AB" if r%2==1 else "BA"
        for arm in order: queue+=block(a if arm=="A" else b,r,runs)
    args=["--proxy",pa,"--proxy-b",pb,"--gap","0","--json"]
    if not defaults: args+=["--rounds",str(rounds),"--runs",str(runs),"--warmup",str(warmup)]
    if url: args+=["--url",url]
    return run(queue,args+list(extra))
s=sys.argv[1]
if s=="improved":
    rc,out,err,trace,d,_=paired(100,80)
    exp=[PA,PB]
    for r in range(1,11):
        for arm in ("AB" if r%2==1 else "BA"): exp+=[PA if arm=="A" else PB]*10
    assert rc==0 and trace==exp,(rc,trace[:6])
    assert d["paired"] is True and d["meta"]["schema_version"]=="2"
    assert d["verdict"]=="CANDIDATE_IMPROVED" and d["summary"]["pairs_valid"]==10
    assert d["summary"]["median_rel_change"]==-0.2 and d["summary"]["order"]=="ABBA"
    assert d["arms"]["a"]["n_ok"]==100 and d["arms"]["b"]["n_ok"]==100
elif s=="regressed":
    rc,_,_,_,d,_=paired(100,120)
    assert rc==0 and d["verdict"]=="CANDIDATE_REGRESSED" and d["summary"]["median_rel_change"]==0.2
elif s=="noise":
    rc,_,_,_,d,_=paired(100,95)
    assert rc==0 and d["verdict"]=="INCONCLUSIVE" and "within_10pct_noise" in d["gate"]["inconclusive"]
elif s=="order-conflict":
    rc,_,_,_,d,_=paired(100,lambda r:[80]*10 if r%2==1 else [120]*10)
    assert rc==0 and d["verdict"]=="INCONCLUSIVE" and d["summary"]["order_conflict"] is True
    assert "order_bias_conflict" in d["gate"]["inconclusive"]
elif s=="tail-veto":
    rc,_,_,_,d,_=paired(100,lambda r:[85]*9+[200])
    assert rc==0 and d["verdict"]=="INCONCLUSIVE"
    assert "tail_p95_regressed>5%" in d["gate"]["inconclusive"],d["summary"]
elif s=="err2-boundary":
    rc,_,_,_,d,_=paired(100,lambda r:[None,None]+[80]*8 if r==1 else [80]*10)
    assert rc==0 and d["arms"]["b"]["error_rate"]==0.02 and d["verdict"]=="CANDIDATE_IMPROVED"
elif s=="errb3-fail":
    rc,_,_,_,d,_=paired(100,lambda r:[None]*3+[80]*7 if r==1 else [80]*10)
    assert rc==3 and d["verdict"]=="FAIL" and "arm_b_error_rate>2%" in d["gate"]["failures"]
elif s=="erra3-fail":
    rc,_,_,_,d,_=paired(lambda r:[None]*3+[100]*7 if r==1 else [100]*10,80)
    assert rc==3 and d["verdict"]=="FAIL" and "arm_a_error_rate>2%" in d["gate"]["failures"]
    assert "arm_b_error_rate>2%" not in d["gate"]["failures"]
elif s=="missing-round":
    rc,_,_,_,d,_=paired(100,lambda r:[None]*10 if r==1 else [80]*10)
    assert rc==3 and d["summary"]["pairs_valid"]==9
    r1=d["rounds_data"][0]
    assert r1["valid"] is False and r1["delta_p50_ms"] is None and r1["rel_change_p50"] is None
elif s=="survivor-penalized":
    rc,_,_,_,d,_=paired(100,lambda r:[50]*4+[None]*6 if r==1 else [80]*10)
    r1=d["rounds_data"][0]
    assert r1["b"]["ok_p50"]==50 and r1["b"]["penalized_p50"]==10000 and r1["delta_p50_ms"]>0
elif s=="low-rounds":
    rc,_,_,_,d,_=paired(100,70,rounds=4)
    assert rc==0 and d["verdict"]=="INCONCLUSIVE"
    assert "insufficient_valid_pairs" in d["gate"]["inconclusive"]
elif s=="invalid-args":
    cases=[["--proxy-b",PB],["--proxy",PA,"--proxy-b","SOCKS5H://127.0.0.1:18080/"],
     ["--proxy",PA,"--proxy-b",PB,"--rounds","3"],["--proxy",PA,"--proxy-b",PB,"--rounds","0"],
     ["--proxy",PA,"--proxy-b",PB,"--gap","-1"],["--proxy",PA,"--proxy-b",PB,"--warmup","-1"],
     ["--proxy",PA,"--proxy-b",PB,"--baseline","x.json"],
     ["--proxy",PA,"--proxy-b",PB,"--download","https://example.com/f"],
     ["--proxy",PA,"--proxy-b"],["--rounds","2"],["--runs","0"],["--bogus"]]
    for args in cases:
        rc,out,err,trace,_,_=run([],args)
        assert rc==64 and trace==[],(args,rc,trace)
elif s=="redact-save-baseline":
    save=os.path.join(os.environ["PB_TMP"],"pb-paired-save.json")
    rc,out,err,trace,d,_=paired(100,80,pa="socks5h://user:S3cr3tA@127.0.0.1:18080",
        pb="socks5h://user:S3cr3tB@127.0.0.1:18081",
        url="https://u:UrlSecret@example.com/generate_204",extra=["--save",save])
    saved=open(save).read()
    for secret in ("S3cr3tA","S3cr3tB","UrlSecret"):
        assert secret not in out and secret not in err and secret not in saved
    assert d["meta"]["params"]["proxy_a_redacted"]=="socks5h://127.0.0.1:18080"
    assert d["meta"]["params"]["url"]=="https://example.com/generate_204"
    rc,out,err,trace,_,_=run([100,100,100],["--runs","3","--baseline",save])
    assert rc==64 and "S3cr3t" not in err
elif s=="p99-threshold":
    rc,_,_,_,d,_=paired(100,80)
    assert d["arms"]["a"]["latency_ok_ms"]["p99"] is not None
    assert d["arms"]["b"]["latency_ok_ms"]["p99"] is not None
    rc,_,_,_,d,_=paired(100,lambda r:[None]+[80]*9 if r==1 else [80]*10)
    assert d["arms"]["b"]["n_ok"]==99 and d["arms"]["b"]["latency_ok_ms"]["p99"] is None
    assert d["arms"]["a"]["latency_ok_ms"]["p99"] is not None
elif s=="rc-nonzero-200":
    rc,out,err,trace,d,_=run([(100,200,28)]*3,["--runs","3","--json"])
    assert rc==3 and d["n_ok"]==0 and d["verdict"]=="FAIL"
elif s=="defaults":
    rc,_,_,trace,d,_=paired(100,80,defaults=True)
    p=d["meta"]["params"]
    assert p["runs_per_block"]==10 and p["rounds"]==10 and p["warmup"]==1 and len(trace)==202
    assert d["verdict"]=="CANDIDATE_IMPROVED"
elif s=="single-warmup":
    rc,_,_,trace,d,_=run([999,999,100,100,100],["--warmup","2","--runs","3","--json"])
    assert rc==0 and d["n_ok"]==3 and d["ttfb_ms"]["p50"]==100 and len(trace)==5
    assert d["meta"]["schema_version"]=="1"
else: raise SystemExit("unknown scenario "+s)
print("ok",s)
PYEOF
export PB_TMP="$TMP"
for pb_case in improved regressed noise order-conflict tail-veto err2-boundary \
    errb3-fail erra3-fail missing-round survivor-penalized low-rounds \
    invalid-args redact-save-baseline p99-threshold rc-nonzero-200 defaults \
    single-warmup; do
  check "peakbench paired $pb_case" python3 "$TMP/pbtest.py" "$pb_case"
done
check "peakbench read-only no side effects" bash -c "! grep -Eq 'systemctl|sysctl|tc qdisc|/etc/' scripts/peakbench.sh"

echo
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
