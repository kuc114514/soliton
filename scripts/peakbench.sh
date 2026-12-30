#!/usr/bin/env bash
# Soliton peakbench: peak-hour measurement (v3.6.4). Honest stats:
# n_ok<100 -> p99 null, failures in error_rate+penalized pct, noise-level
# baseline diffs -> INCONCLUSIVE (no pseudo-gate), hard FAIL only collapse.
# Paired mode (--proxy-b): ABBA alternating blocks, penalized block p50,
# order-bias check; verdict CANDIDATE_IMPROVED/REGRESSED/INCONCLUSIVE/FAIL.
# It measures whether a change helps; it does not speed anything up, and a
# single run is not the 3-evening phone protocol (see docs/peakbench-paired.md).
# Usage:
#   peakbench.sh [--url URL] [--proxy PROXY] [--runs N] [--download URL]
#                [--save FILE] [--baseline FILE] [--json]
#   peakbench.sh --proxy A --proxy-b B [--rounds 10] [--runs 10]
#                [--gap 2] [--warmup 1] [--save FILE] [--json]
# Gate: error_rate>2%/all-fail/severe collapse -> FAIL exit 3; noise -> INCONCLUSIVE.
# Bad usage -> exit 64. Proxy credentials never enter reports or errors.
set -uo pipefail
URL="https://www.google.com/generate_204"; PROXY=""; PROXY_B=""; DL=""; SAVE=""; BASE=""; JSON=0
RUNS=""; ROUNDS=""; GAP=""; WARMUP=""
need_arg() { [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 64; }; }
while [ $# -gt 0 ]; do case "$1" in
  --url) need_arg "$@"; URL="$2"; shift 2;;
  --proxy) need_arg "$@"; PROXY="$2"; shift 2;;
  --proxy-b) need_arg "$@"; PROXY_B="$2"; shift 2;;
  --runs) need_arg "$@"; RUNS="$2"; shift 2;;
  --rounds) need_arg "$@"; ROUNDS="$2"; shift 2;;
  --gap) need_arg "$@"; GAP="$2"; shift 2;;
  --warmup) need_arg "$@"; WARMUP="$2"; shift 2;;
  --download) need_arg "$@"; DL="$2"; shift 2;;
  --save) need_arg "$@"; SAVE="$2"; shift 2;;
  --baseline) need_arg "$@"; BASE="$2"; shift 2;;
  --json) JSON=1; shift;; --help|-h) sed -n '2,16p' "$0"; exit 0;;
  *) echo "unknown arg" >&2; exit 64;; esac; done

PAIRED=0; [ -n "$PROXY_B" ] && PAIRED=1
# Defaults: single-arm unchanged (runs 30); paired runs = per-block requests.
[ -n "$RUNS" ] || { if [ "$PAIRED" = 1 ]; then RUNS=10; else RUNS=30; fi; }
[ -n "$ROUNDS" ] || { if [ "$PAIRED" = 1 ]; then ROUNDS=10; else ROUNDS=1; fi; }
[ -n "$GAP" ] || { if [ "$PAIRED" = 1 ]; then GAP=2; else GAP=0; fi; }
[ -n "$WARMUP" ] || { if [ "$PAIRED" = 1 ]; then WARMUP=1; else WARMUP=0; fi; }
case "$RUNS" in ''|*[!0-9]*|0) echo "--runs must be positive int" >&2; exit 64;; esac
case "$ROUNDS" in ''|*[!0-9]*|0) echo "--rounds must be positive int" >&2; exit 64;; esac
case "$WARMUP" in ''|*[!0-9]*) echo "--warmup must be non-negative int" >&2; exit 64;; esac
case "$GAP" in ''|*[!0-9.]*|.*|*.*.*|*.) echo "--gap must be non-negative number" >&2; exit 64;; esac
if [ "$PAIRED" = 1 ]; then
  [ -n "$PROXY" ] || { echo "--proxy-b requires --proxy (arm A)" >&2; exit 64; }
  [ -z "$BASE" ] || { echo "--proxy-b and --baseline are mutually exclusive" >&2; exit 64; }
  [ -z "$DL" ] || { echo "--proxy-b and --download are mutually exclusive; measure throughput separately" >&2; exit 64; }
  if [ "$ROUNDS" -lt 2 ] || [ $((ROUNDS % 2)) -ne 0 ]; then
    echo "--rounds must be an even int >= 2 in paired mode" >&2; exit 64; fi
  # Same-endpoint check on normalized form; never echo either endpoint.
  if PB_N1="$PROXY" PB_N2="$PROXY_B" python3 - <<'PY'
import os,sys
from urllib.parse import urlsplit
def norm(s):
    s=s.strip().rstrip("/")
    try:
        u=urlsplit(s)
        if u.scheme and u.hostname:
            auth=u.netloc.rsplit("@",1)[-1].lower()
            userinfo=u.netloc.rsplit("@",1)[0]+"@" if "@" in u.netloc else ""
            return u.scheme.lower()+"://"+userinfo+auth+u.path.rstrip("/")
    except Exception: pass
    return s.lower()
sys.exit(0 if norm(os.environ["PB_N1"])==norm(os.environ["PB_N2"]) else 1)
PY
  then echo "--proxy and --proxy-b must be different endpoints" >&2; exit 64; fi
elif [ "$ROUNDS" != 1 ]; then
  echo "--rounds > 1 requires --proxy-b (paired mode)" >&2; exit 64
fi

CURL_BIN="${CURL_BIN:-curl}"
retrans() { python3 - <<'PY' 2>/dev/null || echo 0
try:
    lines=open('/proc/net/snmp').read().splitlines()
    for i,l in enumerate(lines):
        if l.startswith('Tcp:') and 'RetransSegs' in l:
            h=l.split(); v=lines[i+1].split()
            print(v[h.index('RetransSegs')]); break
    else: print(0)
except Exception: print(0)
PY
}
# probe <proxy-or-empty>: echo TTFB seconds, or FAIL. Any non-zero curl exit
# is a failure even if a 2xx header was already received. In paired mode the
# caller always passes an arm proxy, so a failed arm never falls back direct.
probe() {
  local out rc=0 code t
  if [ -n "$1" ]; then
    out="$("$CURL_BIN" -o /dev/null -s -w '%{time_starttransfer} %{http_code}' --max-time 10 -x "$1" "$URL" 2>/dev/null)" || rc=$?
  else
    out="$("$CURL_BIN" -o /dev/null -s -w '%{time_starttransfer} %{http_code}' --max-time 10 "$URL" 2>/dev/null)" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then echo FAIL; return; fi
  code="${out##* }"; t="${out%% *}"
  case "$code" in 2*|3*) : ;; *) echo FAIL; return;; esac
  case "$t" in ''|*[!0-9.]*|0|0.000000) echo FAIL;; *) echo "$t";; esac
}
gap_sleep() { case "$GAP" in 0|0.0|0.00) : ;; *) sleep "$GAP";; esac; }

R0="$(retrans)"
if [ "$PAIRED" = 0 ]; then
  for _ in $(seq 1 "$WARMUP" 2>/dev/null); do probe "$PROXY" >/dev/null; done
  samples=""; fails=0
  for i in $(seq 1 "$RUNS"); do
    [ "$i" -gt 1 ] && gap_sleep
    t="$(probe "$PROXY")"
    if [ "$t" = "FAIL" ]; then fails=$((fails+1)); else samples="$samples $t"; fi
  done
  mbps="null"
  if [ -n "$DL" ]; then
    dl_args=(); [ -n "$PROXY" ] && dl_args=(-x "$PROXY")
    bps="$("$CURL_BIN" -o /dev/null -s -w '%{speed_download}' --max-time 30 "${dl_args[@]}" "$DL" 2>/dev/null)" || bps=0
    mbps="$(python3 -c "print(round(float('${bps:-0}')*8/1e6,2))" 2>/dev/null || echo null)"
  fi
  R1="$(retrans)"
  PB_URL="$URL" PB_PROXY="$PROXY" python3 - "$samples" "$fails" "$RUNS" "$mbps" "$((R1-R0))" "$SAVE" "$BASE" "$JSON" <<'PY'
import json,sys,math,os,platform,subprocess,datetime,re
samples=[float(x)*1000 for x in sys.argv[1].split()]
fails,runs=int(sys.argv[2]),int(sys.argv[3]); n_ok=len(samples)
mbps=None if sys.argv[4]=="null" else float(sys.argv[4])
retrans=int(sys.argv[5]); save,base,js=sys.argv[6],sys.argv[7],sys.argv[8]=="1"
TIMEOUT_MS=10000.0
def redact(s):
    if not s: return s
    m=re.match(r'^([A-Za-z][A-Za-z0-9+.-]*://)([^/?#]*)(.*)$',s,re.S)
    if m and "@" in m.group(2):
        return m.group(1)+m.group(2).rsplit("@",1)[1]+m.group(3)
    return s
def pct(vals,p):
    if not vals: return None
    if p>=99 and len(vals)<100: return None
    s=sorted(vals); k=min(len(s)-1,max(0,math.ceil(p/100*len(s))-1)); return round(s[k],2)
penalized=samples+[TIMEOUT_MS]*fails
def lat(vals): return {"p50":pct(vals,50),"p95":pct(vals,95),"p99":pct(vals,99),"max":(round(max(vals),2) if vals else None)}
ok_lat,pen_lat=lat(samples),lat(penalized)
error_rate=round(fails/runs,4) if runs else None
def git(*a):
    try: return subprocess.check_output(["git"]+list(a),stderr=subprocess.DEVNULL,text=True).strip()
    except Exception: return None
meta={"schema_version":"1","timestamp_utc":datetime.datetime.now(datetime.timezone.utc).isoformat(),
 "git_commit":git("rev-parse","--short","HEAD"),"git_dirty":bool(git("status","--porcelain")),
 "host":platform.system()+" "+platform.release()+" "+platform.machine(),
 "mode":os.environ.get("SOLITON_MODE","unknown"),"client_mux":os.environ.get("CLIENT_MUX","unknown"),
 "remote_mux":os.environ.get("REMOTE_MUX","unknown"),
 "params":{"runs":runs,"url":redact(os.environ.get("PB_URL")),"proxy":bool(os.environ.get("PB_PROXY")),
  "proxy_redacted":redact(os.environ.get("PB_PROXY")) or None,
  "timeout_ms":TIMEOUT_MS,"quantile_method":"nearest-rank","rounds":1,"interleaved":False}}
rep={"kind":"soliton-peakbench","meta":meta,"runs":runs,"n_total":runs,"n_ok":n_ok,"n_fail":fails,
 "fails":fails,"fail_rate":error_rate,"error_rate":error_rate,
 "latency_ok_ms":ok_lat,"latency_penalized_ms":pen_lat,
 "ttfb_ms":{**ok_lat,"jitter_p95_p50":(round(ok_lat["p95"]-ok_lat["p50"],2) if n_ok else None)},
 "throughput_mbps":mbps,"retrans_delta":retrans,
 "retrans_note":"host-global counter, not per-link attribution","verdict":"measured"}
gate_fail=[];inconclusive=[]
if n_ok==0: gate_fail.append("all_failed")
elif error_rate is not None and error_rate>0.02: gate_fail.append("error_rate>2%")
if base:
    try: b=json.load(open(base))
    except Exception as e: print(f"baseline unreadable: {e}",file=sys.stderr); sys.exit(64)
    bmeta=b.get("meta") or {}
    if b.get("paired") is True or (bmeta.get("schema_version") not in (None,"1")):
        print("baseline is a paired-mode report; use a single-arm baseline",file=sys.stderr); sys.exit(64)
    if mbps is not None and b.get("throughput_mbps"):
        r=mbps/b["throughput_mbps"]
        if r<0.70: gate_fail.append("throughput_severe_collapse<-30%")
        elif r<0.95: inconclusive.append("throughput_drop_within_noise")
    bp=(b.get("ttfb_ms") or {}).get("p95"); cp=ok_lat["p95"]
    if bp and cp:
        if cp>bp*1.50: gate_fail.append("p95_severe_collapse>+50%")
        elif cp>bp*1.10: inconclusive.append("p95_rise_within_noise")
    rep["gate"]={"baseline":base,"failures":gate_fail,"inconclusive":inconclusive,"note":"single round; noise-level diffs inconclusive, use paired --proxy-b A/B"}
    rep["verdict"]="FAIL" if gate_fail else ("INCONCLUSIVE" if inconclusive else "PASS")
elif gate_fail: rep["verdict"]="FAIL"
if save: json.dump(rep,open(save,"w"),ensure_ascii=False,indent=2)
if js: print(json.dumps(rep,ensure_ascii=False,indent=2))
else:
    t=rep["ttfb_ms"]; p99=t["p99"] if t["p99"] is not None else "N/A(n<100)"
    print(f"peakbench runs={runs} n_ok={n_ok} fails={fails} error_rate={error_rate} TTFB(ok-only) p50={t['p50']}ms p95={t['p95']}ms p99={p99} penalized_p95={pen_lat['p95']}ms throughput={mbps}Mbps verdict={rep['verdict']}")
    if gate_fail: print("gate failures:",",".join(gate_fail))
    if inconclusive: print("inconclusive (within noise):",",".join(inconclusive))
sys.exit(3 if gate_fail else 0)
PY
  exit $?
fi

# ---- paired mode: warmup (discarded), then AB / BA alternating blocks ----
TMPF="$(mktemp)"; trap 'rm -f "$TMPF"' EXIT
for _ in $(seq 1 "$WARMUP" 2>/dev/null); do probe "$PROXY" >/dev/null; done
for _ in $(seq 1 "$WARMUP" 2>/dev/null); do probe "$PROXY_B" >/dev/null; done
[ "$WARMUP" -gt 0 ] && gap_sleep
block=0
for round in $(seq 1 "$ROUNDS"); do
  if [ $((round % 2)) -eq 1 ]; then order="AB"; else order="BA"; fi
  for arm in $(echo "$order" | sed 's/./& /g'); do
    block=$((block+1)); [ "$block" -gt 1 ] && gap_sleep
    if [ "$arm" = "A" ]; then px="$PROXY"; else px="$PROXY_B"; fi
    for _ in $(seq 1 "$RUNS"); do
      t="$(probe "$px")"
      if [ "$t" = "FAIL" ]; then echo "$round $order $arm 0 0" >> "$TMPF"
      else echo "$round $order $arm 1 $t" >> "$TMPF"; fi
    done
  done
done
R1="$(retrans)"
PB_URL="$URL" PB_PROXY="$PROXY" PB_PROXY_B="$PROXY_B" python3 - \
  "$TMPF" "$RUNS" "$ROUNDS" "$GAP" "$WARMUP" "$((R1-R0))" "$SAVE" "$JSON" <<'PY'
import json,sys,math,os,platform,subprocess,datetime,re,statistics
tmpf,runs,rounds=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
gap,warmup,retrans=sys.argv[4],int(sys.argv[5]),int(sys.argv[6])
save,js=sys.argv[7],sys.argv[8]=="1"
TIMEOUT_MS=10000.0
def redact(s):
    if not s: return s
    m=re.match(r'^([A-Za-z][A-Za-z0-9+.-]*://)([^/?#]*)(.*)$',s,re.S)
    if m and "@" in m.group(2):
        return m.group(1)+m.group(2).rsplit("@",1)[1]+m.group(3)
    return s
def pct(vals,p):
    if not vals: return None
    if p>=99 and len(vals)<100: return None
    s=sorted(vals); k=min(len(s)-1,max(0,math.ceil(p/100*len(s))-1)); return round(s[k],2)
def lat(vals): return {"p50":pct(vals,50),"p95":pct(vals,95),"p99":pct(vals,99),
                       "max":(round(max(vals),2) if vals else None)}
# rows: round order arm ok seconds
blocks={}
for line in open(tmpf):
    r,order,arm,ok,sec=line.split()
    b=blocks.setdefault((int(r),arm),{"order":order,"ok":[],"fail":0})
    if ok=="1": b["ok"].append(float(sec)*1000)
    else: b["fail"]+=1
def block_stats(b):
    pen=b["ok"]+[TIMEOUT_MS]*b["fail"]
    return {"n_ok":len(b["ok"]),"n_fail":b["fail"],
            "ok_p50":pct(b["ok"],50),"penalized_p50":pct(pen,50)}
rounds_data=[]; rels=[]; deltas=[]; ab_rels=[]; ba_rels=[]
improved=regressed=ties=0
arm_ok={"A":[],"B":[]}; arm_fail={"A":0,"B":0}
for r in range(1,rounds+1):
    order="AB" if r%2==1 else "BA"
    a=block_stats(blocks[(r,"A")]); b=block_stats(blocks[(r,"B")])
    for arm in "AB":
        arm_ok[arm]+=blocks[(r,arm)]["ok"]; arm_fail[arm]+=blocks[(r,arm)]["fail"]
    valid=(a["n_ok"]>0 and b["n_ok"]>0 and a["penalized_p50"] and a["penalized_p50"]>0)
    delta=rel=None
    if valid:
        delta=round(b["penalized_p50"]-a["penalized_p50"],2)
        rel=round(delta/a["penalized_p50"],4)
        rels.append(rel); deltas.append(delta)
        (ab_rels if order=="AB" else ba_rels).append(rel)
        if delta<0: improved+=1
        elif delta>0: regressed+=1
        else: ties+=1
    rounds_data.append({"round":r,"order":order,"a":a,"b":b,"valid":bool(valid),
                        "delta_p50_ms":delta,"rel_change_p50":rel})
def arm_rep(arm):
    ok,f=arm_ok[arm],arm_fail[arm]; total=rounds*runs
    pen=ok+[TIMEOUT_MS]*f
    return {"n_total":total,"n_ok":len(ok),"n_fail":f,
            "error_rate":round(f/total,4) if total else None,
            "latency_ok_ms":lat(ok),"latency_penalized_ms":lat(pen)}
arms={"a":arm_rep("A"),"b":arm_rep("B")}
pairs_valid=len(rels); ab_valid=len(ab_rels); ba_valid=len(ba_rels)
def med(v): return round(statistics.median(v),4) if v else None
median_rel=med(rels); median_delta=med(deltas)
ab_med,ba_med=med(ab_rels),med(ba_rels)
pa,pb=arms["a"]["latency_penalized_ms"]["p95"],arms["b"]["latency_penalized_ms"]["p95"]
pooled_p95_rel=round((pb-pa)/pa,4) if pa and pb else None
min_valid=max(8,math.ceil(0.8*rounds))
order_conflict=not ((ab_med is not None and ba_med is not None) and
                    ((ab_med<0 and ba_med<0) or (ab_med>0 and ba_med>0)))
summary={"rounds":rounds,"interleaved":True,"order":"ABBA","pairs_valid":pairs_valid,
 "ab_valid":ab_valid,"ba_valid":ba_valid,"min_valid_pairs":min_valid,
 "median_rel_change":median_rel,"median_delta_p50_ms":median_delta,
 "ab_median_rel_change":ab_med,"ba_median_rel_change":ba_med,
 "improved_pairs":improved,"regressed_pairs":regressed,"tie_pairs":ties,
 "pooled_p95_rel_change":pooled_p95_rel,"order_conflict":bool(order_conflict),
 "note":"rel_change=(B-A)/A on penalized block p50; negative=B faster. "
        "10% threshold suits high-latency peak links; on low-latency links "
        "percentages amplify noise, read median_delta_p50_ms too."}
gate_fail=[]
if arms["a"]["n_ok"]==0: gate_fail.append("arm_a_all_failed")
if arms["b"]["n_ok"]==0: gate_fail.append("arm_b_all_failed")
if arms["a"]["error_rate"] is not None and arms["a"]["error_rate"]>0.02: gate_fail.append("arm_a_error_rate>2%")
if arms["b"]["error_rate"] is not None and arms["b"]["error_rate"]>0.02: gate_fail.append("arm_b_error_rate>2%")
reasons=[]
if gate_fail:
    verdict="FAIL"
elif pairs_valid<min_valid:
    verdict="INCONCLUSIVE"; reasons.append("insufficient_valid_pairs")
elif ab_valid<3 or ba_valid<3:
    verdict="INCONCLUSIVE"; reasons.append("unbalanced_order_pairs")
elif (median_rel<=-0.10 and improved*5>=pairs_valid*4
      and ab_med<0 and ba_med<0
      and pooled_p95_rel is not None and pooled_p95_rel<=0.05):
    verdict="CANDIDATE_IMPROVED"
elif (median_rel>=0.10 and regressed*5>=pairs_valid*4
      and ab_med>0 and ba_med>0):
    verdict="CANDIDATE_REGRESSED"
else:
    verdict="INCONCLUSIVE"
    if abs(median_rel)<0.10: reasons.append("within_10pct_noise")
    if median_rel<0 and improved*5<pairs_valid*4: reasons.append("direction_consistency<80%")
    if median_rel>0 and regressed*5<pairs_valid*4: reasons.append("direction_consistency<80%")
    if order_conflict: reasons.append("order_bias_conflict")
    if median_rel<=-0.10 and (pooled_p95_rel is None or pooled_p95_rel>0.05):
        reasons.append("tail_p95_regressed>5%")
    if not reasons: reasons.append("within_10pct_noise")
def git(*a):
    try: return subprocess.check_output(["git"]+list(a),stderr=subprocess.DEVNULL,text=True).strip()
    except Exception: return None
meta={"schema_version":"2","timestamp_utc":datetime.datetime.now(datetime.timezone.utc).isoformat(),
 "git_commit":git("rev-parse","--short","HEAD"),"git_dirty":bool(git("status","--porcelain")),
 "host":platform.system()+" "+platform.release()+" "+platform.machine(),
 "mode":os.environ.get("SOLITON_MODE","unknown"),"client_mux":os.environ.get("CLIENT_MUX","unknown"),
 "remote_mux":os.environ.get("REMOTE_MUX","unknown"),
 "params":{"runs_per_block":runs,"rounds":rounds,"gap_s":float(gap),"warmup":warmup,
  "url":redact(os.environ.get("PB_URL")),
  "proxy_a":bool(os.environ.get("PB_PROXY")),"proxy_b":bool(os.environ.get("PB_PROXY_B")),
  "proxy_a_redacted":redact(os.environ.get("PB_PROXY")) or None,
  "proxy_b_redacted":redact(os.environ.get("PB_PROXY_B")) or None,
  "timeout_ms":TIMEOUT_MS,"quantile_method":"nearest-rank","interleaved":True,"order":"ABBA"}}
rep={"kind":"soliton-peakbench","paired":True,"meta":meta,"arms":arms,
 "rounds_data":rounds_data,"summary":summary,
 "gate":{"failures":gate_fail,"inconclusive":reasons,
         "note":"single run only; candidate benefit needs 3 evenings all CANDIDATE_IMPROVED (docs/peakbench-paired.md)"},
 "retrans_delta":retrans,"retrans_note":"host-global counter, not per-link attribution",
 "verdict":verdict}
if save: json.dump(rep,open(save,"w"),ensure_ascii=False,indent=2)
if js: print(json.dumps(rep,ensure_ascii=False,indent=2))
else:
    print(f"peakbench paired ABBA rounds={rounds} runs/block={runs} pairs_valid={pairs_valid} "
          f"A p50={arms['a']['latency_penalized_ms']['p50']}ms err={arms['a']['error_rate']} "
          f"B p50={arms['b']['latency_penalized_ms']['p50']}ms err={arms['b']['error_rate']} "
          f"median_rel_change={median_rel} median_delta_p50_ms={median_delta} "
          f"pooled_p95_rel_change={pooled_p95_rel} verdict={verdict}")
    if gate_fail:
        print("gate failures:",",".join(gate_fail))
        if any(f.startswith("arm_a") for f in gate_fail) and not any(f.startswith("arm_b") for f in gate_fail):
            print("note: only arm A (baseline) breached; baseline unstable, comparison invalid, retest - not evidence B regressed")
        if any(f.startswith("arm_b") for f in gate_fail):
            print("note: arm B (experiment) breached stability gate")
    if reasons: print("inconclusive:",",".join(reasons))
sys.exit(3 if gate_fail else 0)
PY
