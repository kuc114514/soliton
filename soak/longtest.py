#!/usr/bin/env python3
"""Soliton real-link long-test kit (v3.6.2-exp, observe-only).

Honest scope: shadow sampling only. Alpha A/B labels follow an ABBA
schedule for pairing, but NO control is applied to real sockets yet --
this kit cannot and does not claim a treatment effect. It collects
R_ctrl/R_blind/q_delay ground truth on a real device, with privacy
truncation inherited from shadow/observer.py, a SHA256 manifest, and
gate checks.

Usage:
  python3 soak/longtest.py --minutes 120 --out soak/runs/peak-20261229
  python3 soak/longtest.py --minutes 2 --out /tmp/soak-now   # start now
  python3 soak/longtest.py --plan-only --minutes 120
"""
import argparse, hashlib, json, os, re, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "shadow"))
from observer import ShadowObserver  # noqa: E402

BLOCK_S = 600          # 10-min A/B blocks, ABBA across rounds
TRANSITION_S = 30      # labelled, excluded from main comparison
IPV4 = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")

def schedule(total_s):
    """ABBA blocks: round r even -> A,B ; odd -> B,A. Returns list of
    (start_s, end_s, label) with transition head of each block split out."""
    blocks, t, rnd = [], 0, 0
    while t < total_s:
        for label in (("A", "B") if rnd % 2 == 0 else ("B", "A")):
            if t >= total_s: break
            end = min(t + BLOCK_S, total_s)
            blocks.append((t, min(t + TRANSITION_S, end), "transition"))
            if t + TRANSITION_S < end:
                blocks.append((t + TRANSITION_S, end, label))
            t = end
        rnd += 1
    return blocks

def label_at(blocks, elapsed):
    for s, e, lab in blocks:
        if s <= elapsed < e: return lab
    return "transition"

def privacy_audit(path):
    """Full (non-truncated) IPv4 in output = leak. /24 prefixes end .0/24."""
    leaks = 0
    with open(path) as f:
        for line in f:
            for ip in IPV4.findall(line):
                if not ip.endswith(".0"): leaks += 1
    return leaks

def summarize(rows, total_s):
    ok = [r for r in rows if r.get("sample_ok")]
    q = [r["q_delay_ms_max"] for r in ok if r.get("q_delay_ms_max") is not None]
    queueing = [r for r in ok if (r.get("q_delay_ms_max") or 0) > 15]
    def med(v):
        v = sorted(v); return round(v[len(v)//2], 3) if v else None
    return {
        "label": "[REAL-DEVICE-SHADOW]" ,
        "control_applied": False,
        "note": "observe-only; A/B are schedule labels, no treatment effect claimed",
        "samples": len(rows), "valid": len(ok),
        "valid_rate": round(len(ok)/max(total_s,1), 4),
        "max_gap_s": max((b["mono_s"]-a["mono_s"] for a,b in zip(rows,rows[1:])), default=None),
        "flows_max": max((r["flows"] for r in ok), default=0),
        "q_delay_ms_max_overall": max(q) if q else None,
        "queueing_windows_q_gt_15ms": len(queueing),
        "R_ctrl_tcp_median_queueing": med([r["R_ctrl_tcp"] for r in queueing if r.get("R_ctrl_tcp") is not None]),
        "R_blind_median_queueing": med([r["R_blind"] for r in queueing if r.get("R_blind") is not None]),
        "gates": {
            "valid_rate>=0.98": len(ok)/max(total_s,1) >= 0.98,
            "privacy_leaks==0": None,  # filled by caller
        },
    }

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--minutes", type=float, default=120)
    ap.add_argument("--out", default="soak/runs/run")
    ap.add_argument("--device-tag", default="real-device")
    ap.add_argument("--plan-only", action="store_true")
    a = ap.parse_args()
    total_s = int(a.minutes * 60)
    blocks = schedule(total_s)
    if a.plan_only:
        for s, e, lab in blocks: print(f"{s:5d}-{e:5d}s  {lab}")
        return 0
    os.makedirs(a.out, exist_ok=True)
    path = os.path.join(a.out, "samples.jsonl")
    obs, rows = ShadowObserver(), []
    t0 = time.monotonic(); wall0 = time.time()
    obs.sample()  # prime rates
    with open(path, "w") as f:
        while time.monotonic() - t0 < total_s:
            time.sleep(1)
            el = time.monotonic() - t0
            try:
                s = obs.sample(); s["sample_ok"] = True
            except Exception as e:
                s = {"flows": 0, "q_delay_ms_max": None, "R_ctrl_tcp": None,
                     "R_blind": None, "sample_ok": False, "error": type(e).__name__}
            s.update(mono_s=round(el, 2), ts_unix_ms=int(time.time()*1000),
                     device_tag=a.device_tag, block=label_at(blocks, el))
            rows.append(s); f.write(json.dumps(s) + "\n"); f.flush()
    summ = summarize(rows, total_s)
    summ["gates"]["privacy_leaks==0"] = privacy_audit(path) == 0
    sha = hashlib.sha256(open(path, "rb").read()).hexdigest()
    manifest = {"started_unix": wall0, "minutes": a.minutes, "samples_file": "samples.jsonl",
                "sha256": sha, "summary": summ}
    json.dump(manifest, open(os.path.join(a.out, "manifest.json"), "w"), indent=1)
    print(json.dumps(manifest, indent=1))
    return 0 if all(v for v in summ["gates"].values()) else 1

if __name__ == "__main__":
    sys.exit(main())
