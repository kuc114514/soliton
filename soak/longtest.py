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
from array import array
from collections import Counter
from math import isfinite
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

def percentiles(hist):
    """Nearest ranks on the observer's 0.1 ms grid, without expanding counts."""
    n = sum(hist.values())
    ranks = {f'p{p}': (n*p + 99)//100 for p in (50, 95, 99)}
    result = dict.fromkeys(ranks)
    seen = 0
    for value in sorted(hist):
        seen += hist[value]
        for key, rank in ranks.items():
            if result[key] is None and seen >= rank:
                result[key] = value / 10
    return {'n': n, **result}


class RatioMedian:
    """Upper median at the report precision. Rounding preserves order.

    Observations inside [0,1] use 1001 fixed counters. Rates from different
    accounting sources can exceed 1 or be negative; never clamp these.
    """
    def __init__(self):
        self.counts = array('Q', [0]) * 1001
        self.extra = Counter()
        self.size = 0

    def add(self, value):
        if not isfinite(value):
            return
        bucket = round(value, 3)
        if 0 <= bucket <= 1:
            self.counts[round(bucket * 1000)] += 1
        else:
            self.extra[bucket] += 1
        self.size += 1

    def median(self):
        if not self.size:
            return None
        rank = self.size // 2
        for value in sorted(k for k in self.extra if k < 0):
            rank -= self.extra[value]
            if rank < 0:
                return value
        for i, n in enumerate(self.counts):
            rank -= n
            if rank < 0:
                return i / 1000
        for value in sorted(k for k in self.extra if k > 1):
            rank -= self.extra[value]
            if rank < 0:
                return value


def summarize(rows, total_s):
    samples = valid = flows = queued = 0
    prev = gap = peak = None
    ctrl, blind = RatioMedian(), RatioMedian()
    delays, changes = Counter(), Counter()
    last_q = last_slot = None
    for row in rows:
        samples += 1
        now = row['mono_s']
        if prev is not None:
            delta = now - prev
            gap = delta if gap is None else max(gap, delta)
        prev = now
        if not row.get('sample_ok'):
            last_q = None
            continue
        valid += 1
        flows = max(flows, row['flows'])
        q = row.get('q_delay_ms_max')
        if q is None or not isfinite(q) or q < 0:
            last_q = None
            continue
        slot = row.get('slot_s', int(now))
        tenths = round(q * 10)
        delays[tenths] += 1
        if last_q is not None and slot == last_slot + 1:
            changes[abs(tenths - last_q)] += 1
        last_q, last_slot = tenths, slot
        peak = q if peak is None else max(peak, q)
        if q > 15:
            queued += 1
            for key, values in (('R_ctrl_tcp', ctrl), ('R_blind', blind)):
                if row.get(key) is not None:
                    values.add(row[key])

    return {
        "label": "[REAL-DEVICE-SHADOW]" ,
        "control_applied": False,
        "note": "observe-only; A/B are schedule labels, no treatment effect claimed",
        "samples": samples, "valid": valid,
        "valid_rate": round(valid/max(total_s,1), 4),
        "max_gap_s": gap,
        "flows_max": flows,
        "q_delay_ms": percentiles(delays),
        "q_delay_abs_delta_ms": percentiles(changes),
        "q_coverage": round(sum(delays.values()) / max(total_s, 1), 4),
        "failed_samples": samples - valid,
        "missed_slots": max(0, total_s - samples),
        "q_delay_ms_max_overall": peak,
        "queueing_windows_q_gt_15ms": queued,
        "R_ctrl_tcp_median_queueing": ctrl.median(),
        "R_blind_median_queueing": blind.median(),
        "gates": {
            "valid_rate>=0.98": valid/max(total_s,1) >= 0.98,
            "privacy_leaks==0": None,  # filled by caller
        },
    }

def ticks(start, duration, clock=time.monotonic, sleep=time.sleep):
    """One sample per second; skip missed slots rather than catching up."""
    slot = 1
    while slot <= duration:
        remaining = start + slot - clock()
        if remaining > 0:
            sleep(remaining)
        elapsed = clock() - start
        if elapsed >= duration + 1:
            break
        yield elapsed
        slot = max(slot + 1, int(clock() - start) + 1)


def digest(path):
    sha = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(65536), b''):
            sha.update(chunk)
    return sha.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--minutes", type=float, default=120)
    ap.add_argument("--out", default="soak/runs/run")
    ap.add_argument("--device-tag", default="real-device")
    ap.add_argument("--plan-only", action="store_true")
    ap.add_argument("--blackbox", action="store_true")
    ap.add_argument('--resources', action='store_true', help='collector CPU/RSS and sample wall time')
    a = ap.parse_args()
    box = None
    if a.blackbox:
        from timemirror import Blackbox
        box = Blackbox()
    if not isfinite(a.minutes * 60) or a.minutes * 60 < 1:
        ap.error("--minutes must specify at least one second")
    total_s = int(a.minutes * 60)
    blocks = schedule(total_s)
    if a.plan_only:
        for s, e, lab in blocks: print(f"{s:5d}-{e:5d}s  {lab}")
        return 0
    os.makedirs(a.out, exist_ok=True)
    path = os.path.join(a.out, "samples.jsonl")
    obs = ShadowObserver()
    try:
        obs.sample()  # prime rates before starting the measurement window
    except Exception as e:
        ap.error(f"observer startup failed ({type(e).__name__}); check ss and /proc/net/dev")
    t0 = time.monotonic(); wall0 = time.time()

    meter = None
    if a.resources:
        from lens import Meter
        meter = Meter()

    def collect(f):
        for el in ticks(t0, total_s):
            if meter:
                started = time.monotonic()
            try:
                s = obs.sample(); s["sample_ok"] = True
            except Exception as e:
                s = {"flows": 0, "q_delay_ms_max": None, "R_ctrl_tcp": None,
                     "R_blind": None, "sample_ok": False, "error": type(e).__name__}
            if meter:
                s.update(meter.read(started))
            s.update(mono_s=round(el, 2), ts_unix_ms=int(time.time()*1000),
                     device_tag=a.device_tag, slot_s=int(el),
                     block=label_at(blocks, int(el) - 1))
            f.write(json.dumps(s) + "\n"); f.flush()
            if box is not None:
                box.push(s)
            yield s

    with open(path, "w") as f:
        summ = summarize(collect(f), total_s)
    summ["gates"]["privacy_leaks==0"] = privacy_audit(path) == 0
    sha = digest(path)
    if box is not None:
        with open(os.path.join(a.out, "blackbox.json"), "w") as bf:
            json.dump(dict(events=box.finish(total_s), sha256=sha), bf, indent=1)
    manifest = {"started_unix": wall0, "minutes": a.minutes, "samples_file": "samples.jsonl",
                "sha256": sha, "summary": summ}
    with open(os.path.join(a.out, "manifest.json"), "w") as mf:
        json.dump(manifest, mf, indent=1)
    print(json.dumps(manifest, indent=1))
    return 0 if all(v for v in summ["gates"].values()) else 1

if __name__ == "__main__":
    sys.exit(main())
