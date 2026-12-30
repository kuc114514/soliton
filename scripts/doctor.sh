#!/usr/bin/env bash
# Soliton doctor: strictly read-only actual-state audit (v3.6.4).
# Compares configured values vs kernel/NIC reality; detects fq drift
# (default_qdisc=fq written but existing NIC never switched).
# Zero writes, zero credentials. Exit 0 ok / 1 drift-or-warn.
set -uo pipefail
JSON=0; [ "${1:-}" = "--json" ] && JSON=1

dev="${WR_MOCK_DEV:-$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')}"
qdisc_cfg="${WR_MOCK_QDISC_CFG:-$(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown)}"
if [ -n "${WR_MOCK_QDISC_ACTUAL:-}" ]; then qdisc_act="$WR_MOCK_QDISC_ACTUAL"
elif [ -n "$dev" ] && command -v tc >/dev/null 2>&1; then
  qdisc_act="$(tc qdisc show dev "$dev" 2>/dev/null | awk 'NR==1{print $2}')"
else qdisc_act="unknown"; fi
cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
cc_avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || echo unknown)"
tcp_rmem="$(sysctl -n net.ipv4.tcp_rmem 2>/dev/null || echo unknown)"
tcp_wmem="$(sysctl -n net.ipv4.tcp_wmem 2>/dev/null || echo unknown)"
ram_mb="${WR_MOCK_RAM_MB:-$(awk '/^MemTotal:/{printf "%d",$2/1024;exit}' /proc/meminfo 2>/dev/null || echo 0)}"
aes="unknown"
grep -qw aes /proc/cpuinfo 2>/dev/null && aes="yes" || aes="no-or-unknown"
steal="$(awk '/^cpu /{t=0;for(i=2;i<=NF;i++)t+=$i; if(t>0)printf "%.2f",$9*100/t; exit}' /proc/stat 2>/dev/null || echo unknown)"
conns="$(ss -tn state established 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"

drift=0; verdict="ok"
if [ "$qdisc_act" = "noqueue" ] || [ "$qdisc_act" = "mq" ]; then verdict="warn-qdisc-uncontrollable"
elif [ "$qdisc_act" != "unknown" ] && [ "$qdisc_cfg" != "unknown" ] && [ "$qdisc_act" != "$qdisc_cfg" ]; then
  drift=1; verdict="drift-qdisc-not-applied"
elif [ "$qdisc_act" = "unknown" ]; then verdict="warn-qdisc-unknown"
elif [ "$qdisc_act" != "fq" ] && [ "$qdisc_act" != "fq_codel" ]; then verdict="warn-qdisc-not-fq"; fi

if [ "$JSON" = "1" ]; then
  python3 - "$dev" "$qdisc_cfg" "$qdisc_act" "$cc" "$cc_avail" "$tcp_rmem" "$tcp_wmem" "$ram_mb" "$aes" "$steal" "$conns" "$drift" "$verdict" <<'PY'
import json,sys
k=["dev","qdisc_config","qdisc_actual","cc","cc_available","tcp_rmem","tcp_wmem","ram_mb","aes_hw","cpu_steal_pct_snapshot","established_conns","qdisc_drift","verdict"]
v=sys.argv[1:]; d=dict(zip(k,v))
for n in ("ram_mb","established_conns","qdisc_drift"):
    try: d[n]=int(d[n])
    except Exception: pass
d["kind"]="soliton-doctor"; d["read_only"]=True
print(json.dumps(d,ensure_ascii=False,indent=2))
PY
else
  echo "Soliton doctor (read-only)"
  echo "  dev=$dev qdisc_config=$qdisc_cfg qdisc_actual=$qdisc_act drift=$drift"
  echo "  cc=$cc available=$cc_avail"
  echo "  tcp_rmem=$tcp_rmem tcp_wmem=$tcp_wmem ram_mb=$ram_mb"
  echo "  aes_hw=$aes cpu_steal_pct_snapshot=$steal established_conns=$conns"
  echo "  verdict=$verdict"
  [ "$drift" = "1" ] && echo "  [WARN] 配置写了 $qdisc_cfg 但网卡实况 $qdisc_act: fq 未真下发 (default_qdisc 只影响新接口)"
fi
[ "$verdict" = "ok" ] && exit 0 || exit 1
