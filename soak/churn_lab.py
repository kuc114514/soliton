#!/usr/bin/env python3
"""Compare trusted R6/R7 observer modules and the local observer offline."""
import argparse
import importlib.util
import itertools
import json
import math
import random
import statistics
import sys
import time
from pathlib import Path
from observer_lab import snapshot, observer


def load(tag, path):
    spec = importlib.util.spec_from_file_location(tag, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[tag] = mod
    spec.loader.exec_module(mod)
    mod.SALT = observer.SALT
    return mod


def compare(modules, cycles, n):
    subjects = {k: m.ShadowObserver() for k, m in modules.items()}
    rows = []
    orders = list(itertools.permutations(modules))
    rng = random.Random(741)
    tick = nic = 0
    matched = 0

    def step(name, data, count, record):
        nonlocal tick, nic, matched
        tick += 1
        nic += count*200000
        samples = {}
        row = dict(scenario=name, step=tick)
        for tag in order:
            subj = subjects[tag]
            c0 = time.process_time_ns()
            t0 = time.perf_counter_ns()
            samples[tag] = subj.sample(data, nic, tick)
            wall = (time.perf_counter_ns()-t0)/1e6
            cpu = (time.process_time_ns()-c0)/1e6
            row[tag] = dict(ms=round(wall,4),cpu_ms=round(cpu,4))
        ref = subjects['r6'].flows.keys()
        if len(ref)!=count or any(samples[k]!=samples['r6'] or subjects[k].flows.keys()!=ref for k in modules):
            raise AssertionError((tick, name))
        matched += 1
        if record:
            rows.append(row)

    # Each cycle begins empty; the input series and timing order are independent.
    for i in range(cycles+6):
        if not i%6:
            rng.shuffle(orders)
        order = orders[i%6]
        record = i >= 6
        for name, churn in [('rebuild',0),('stable',0),('quarter',n//4),('full',n),('empty',0)]:
            count = 0 if name=='empty' else n
            if name in ('quarter','full'):
                step('prime', snapshot(n,0,churn),n,False)
            data = snapshot(count, 2*i+1, churn)
            step(name, data, count, record)
    summary={}
    for mode in ('stable','quarter','full','empty','rebuild'):
        summary[mode]={}
        for k in modules:
            sub = [r[k] for r in rows if r['scenario']==mode]
            values=sorted(o['ms'] for o in sub)
            summary[mode][k]=dict(median=round(statistics.median(values),3),
                p95=values[math.ceil(.95*cycles)-1],p99=values[math.ceil(.99*cycles)-1],
                cpu_median=round(statistics.median(o['cpu_ms'] for o in sub),3))
    return dict(synthetic=True, flows=n, cycles=cycles, matches=matched,
                python=sys.version.split()[0],summary_ms=summary, samples=rows)


if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('r6',type=Path)
    ap.add_argument('r7',type=Path)
    ap.add_argument('--cycles',type=int,default=240)
    ap.add_argument('--flows',type=int,default=5000)
    args=ap.parse_args()
    if not 6 <= args.cycles <= 3000 or args.cycles%6 or not 4<=args.flows<=25000:
        ap.error('cycles must be a multiple of six in 6..3000; flows in 4..25000')
    versions=dict(r6=load('r6',args.r6),r7=load('r7',args.r7),r8=observer)
    print(json.dumps(compare(versions,args.cycles,args.flows)))
