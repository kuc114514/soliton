#!/usr/bin/env python3
"""Offline A/B microbenchmark. Loads only an explicitly supplied trusted local baseline."""
import argparse
import importlib.util
import json
from pathlib import Path
import statistics
import sys
import time
import tracemalloc

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'shadow'))
import observer


def snapshot(n, t, churn):
    lines = []
    for i in range(n):
        port = 10000+i+(n*(t%2) if i < churn else 0)
        peer = '[2001:db8:2::2]:443' if i%3 else '203.0.113.1:443'
        lines.append(f'ESTAB 0 0 192.0.2.1:{port} {peer}\n'
                     f'\t cubic rtt:{44+(i+t)%19}.3/5 minrtt:30.2 bytes_sent:{t*10+i} bytes_received:{t*(700000 if i%5==0 else 900)+i}\n')
    return ''.join(lines)


def run(old, n, churn, rounds):
    pair = [old.ShadowObserver(), observer.ShadowObserver()]
    times = [[], []]
    cpu = [[], []]
    peak = [[], []]
    for t in range(rounds+6):
        data = snapshot(n,t,churn)
        outputs = [None,None]
        memory = t >= rounds+3
        for i in (t%2, 1-t%2):
            if memory:
                tracemalloc.start()
            start_cpu = time.process_time_ns()
            start = time.perf_counter_ns()
            outputs[i] = pair[i].sample(data, n*t*200000, t)
            ms = (time.perf_counter_ns()-start)/1e6
            cost = (time.process_time_ns()-start_cpu)/1e6
            if memory:
                peak[i].append(tracemalloc.get_traced_memory()[1])
                tracemalloc.stop()
            elif t>=3:
                times[i].append(ms)
                cpu[i].append(cost)
        if outputs[0]!=outputs[1]:
            raise AssertionError(f'summary mismatch: n={n} churn={churn} t={t}')
    def metrics(i):
        return dict(median_ms=round(statistics.median(times[i]),3),
                    cpu_ms=round(statistics.median(cpu[i]),3),
                    peak_bytes=statistics.median(peak[i]))
    return dict(flows=n, replaced_per_sample=churn, matched=rounds+6,
                baseline=metrics(0), current=metrics(1))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('trusted_baseline',type=Path)
    ap.add_argument('--rounds',type=int,default=16)
    args = ap.parse_args()
    if not 4 <= args.rounds <= 1000:
        ap.error('choose 4..1000 timed rounds')
    spec = importlib.util.spec_from_file_location('old_observer',args.trusted_baseline)
    old = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = old
    spec.loader.exec_module(old)
    # Match the per-process salt so both sides use the same IDs and hash layout.
    old.SALT = observer.SALT
    results = [run(old,n,c,args.rounds) for n,c in [(100,0),(5000,0),(5000,1250),(5000,5000)]]
    print(json.dumps(dict(synthetic=True, python=sys.version.split()[0],
                          timed_rounds=args.rounds, results=results), indent=2))


if __name__ == '__main__':
    main()
