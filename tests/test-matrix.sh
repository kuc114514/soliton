#!/usr/bin/env bash
# WindRush multi-environment mock + dry-run acceptance matrix (v1.2.0)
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
check "py_compile probe+gen+windrush" python3 -m py_compile server/probe204.py server/lib/gen_clients.py server/windrush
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
assert nodes["schema_version"] == "1.2" and nodes["chain"]["enabled"] is False
assert nodes["endpoints"] and nodes["endpoints"][0]["target"].startswith("http://")
PY

O="$TMP/r1"
run_case "r1 single ss2022 remote" "$O" "${MOCK_ENV[@]}" -- --mode relay --count 2 \
  --remote-target "ss2022://2022-blake3-aes-128-gcm:REMOTESECRET1@198.51.100.7:443#jp-1"
pycheck "single ss2022 + h2mux + final" "$O/sing-box.json" "$O/nodes.json" <<'PY'
import json, sys
cfg, nodes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
ob = [o for o in cfg["outbounds"] if o["tag"] == "jp-1"][0]
assert ob["type"] == "shadowsocks" and ob["multiplex"]["protocol"] == "h2mux"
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
check "v1.2 multi mihomo url-test group" grep_q "风驰自动优选" "$TMP/r3/client/mihomo-proxies.yaml"
pycheck "v1.2 multi singbox urltest group" "$TMP/r3/client/sing-box-client.json" <<'PY'
import json, sys
obs = json.load(open(sys.argv[1]))["outbounds"]
ut = [o for o in obs if o["type"] == "urltest"]
assert ut and ut[0]["tag"] == "windrush-auto" and len(ut[0]["outbounds"]) == 3
PY
O="$TMP/r6"
run_case "r6 single node direct" "$O" "${MOCK_ENV[@]}" -- --mode direct --count 1
check "single node: no url-test group" not_grep_q "风驰自动优选" "$O/client/mihomo-proxies.yaml"

echo "== v1.2 windrush status/check =="
P=$((21000 + $$ % 8000))
SCONF="$TMP/sconf"; mkdir -p "$SCONF" "$TMP/fakebin" "$TMP/procbin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/fakebin/sing-box"; chmod +x "$TMP/fakebin/sing-box"
cp "$(command -v sleep)" "$TMP/procbin/sing-box"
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
"$TMP/procbin/sing-box" 120 & FAKE_PID=$!
sleep 1
STATUS_ENV=(PATH="$TMP/fakebin:$PATH" WR_MOCK_VIRT=kvm WR_MOCK_INIT=systemd
            WR_MOCK_IS_ROOT=1 WR_MOCK_TCP_CC=bbr WR_MOCK_QDISC=fq)

env "${STATUS_ENV[@]}" ./server/windrush status --conf-dir "$SCONF" --json > "$TMP/status.json" 2>&1
rc=$?
[ "$rc" = "0" ] && ok "status healthy exit 0" || bad "status healthy exit 0 (got $rc)"
pycheck "status json seven checks healthy" "$TMP/status.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["overall"] == "healthy" and d["exit_code"] == 0
assert set(d["checks"]) == {"runtime", "service", "listen", "probe_204",
                            "kernel", "outbounds", "security"}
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

echo
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
