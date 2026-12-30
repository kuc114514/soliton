#!/usr/bin/env python3
"""Paired independent trial evidence for a preselected metric, not causal inference."""
import argparse
import json
import math
import sys
from timemirror import compare, replay


def sign_test(up, down):
    n = up + down
    if n == 0:
        return 1.0
    return min(1.0, 2 * sum(math.comb(n, k) for k in range(min(up,down)+1)) / 2**n)


def evaluate(pairs, metric='5', resources=False):
    used = set()
    up = down = ties = alarms = total = 0
    for a, b in pairs:
        total += 1
        result = compare(a, b, resources)
        if result['verdict'] == 'INSUFFICIENT':
            raise ValueError('insufficient coverage or mismatched pair')
        alarms += result['verdict'] == 'REGRESSION'
        for r in (a, b):
            if r['trace'] in used:
                raise ValueError('duplicate trace: reruns must be independent')
            if r['synthetic']:
                raise ValueError('synthetic trials cannot establish field evidence')
            used.add(r['trace'])
        def value(r):
            return r['q_ms']['99'] if metric == 'p99' else r['lens']['windows'][metric]['mean_ms']
        x, y = value(a), value(b)
        if x is None or y is None:
            raise ValueError('no complete window for chosen metric')
        up += y > x
        down += y < x
        ties += y == x
    p = sign_test(up, down)
    return dict(metric=metric, pairs=total, worse=up, better=down, tied=ties,
                flagged_pairs=alarms, two_sided_p=p,
                verdict='INSUFFICIENT' if up+down < 6 else
                        'INCONCLUSIVE' if p >= .05 else 'WORSE' if up > down else 'BETTER')


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--pair', nargs=2, action='append', required=True, metavar=('A', 'B'))
    ap.add_argument('--metric', choices=['5','60','3600','p99'], default='5')
    ap.add_argument('--require-resources', action='store_true')
    args = ap.parse_args()
    try:
        out = evaluate(((replay(a), replay(b)) for a,b in args.pair), args.metric, args.require_resources)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError) as exc:
        print('Trial rejected:', exc, file=sys.stderr)
        return 3
    print(json.dumps(out, indent=2))
    if out['flagged_pairs']:
        return 1
    return 0 if out['verdict']=='BETTER' else 1 if out['verdict']=='WORSE' else 2


if __name__ == '__main__':
    sys.exit(main())
