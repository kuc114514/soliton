#!/usr/bin/env python3
"""Offline, numeric-only replay of Soliton 1 Hz observations. No network I/O."""
import argparse
from collections import Counter, deque
import hashlib
import json
import math
from pathlib import Path
import sys
from lens import FIELDS, Lens, checks, evidence

SCHEMA = 'soliton-mirror-2'


def num(x):
    return type(x) in (int, float) and math.isfinite(x) and x >= 0


def project(row, prev=0):
    slot, ok = row.get('slot_s'), row.get('sample_ok')
    if type(slot) is not int or slot <= prev or type(ok) is not bool:
        raise ValueError('expected increasing integer slot_s and boolean sample_ok (R2+)')
    out = {'s': slot, 'ok': ok}
    for k, name in [('q','q_delay_ms_max'), ('rx','nic_rx_Bps'), ('flows','flows')]:
        v = row.get(name) if ok else None
        if v is not None and not num(v):
            raise ValueError('non-numeric or invalid ' + name)
        out[k] = v
    for key in FIELDS:
        if key in row:
            value = row[key]
            if value is not None and not num(value):
                raise ValueError('invalid collector metric')
            out[key] = value
    return out


class Blackbox:
    """Bounded record: keep the worst delay, largest gap and first failure windows."""
    def __init__(self, span=10, threshold=50):
        self.span, self.threshold = span, threshold
        self.ring = deque(maxlen=span)
        self.events = {}
        self.last = 0

    def push(self, row):
        point = project(row, self.last)
        s = point['s']
        for event in self.events.values():
            if s <= event['s'] + self.span:
                event['window'].append(point)
        def mark(kind, score):
            if kind in self.events and score <= self.events[kind]['score']:
                return
            pre = [p for p in self.ring if p['s'] >= s - self.span]
            self.events[kind] = {'s': s, 'score': score, 'window': pre + [point]}
        if not point['ok']:
            mark('failure', 1)
        if s > self.last + 1:
            mark('gap', s - self.last - 1)
        if point['q'] is not None and point['q'] >= self.threshold:
            mark('peak', point['q'])
        self.last = s
        self.ring.append(point)
        return point


    def finish(self, duration):
        if duration-self.last > self.events.get("gap", {}).get("score",0):
            self.events["gap"] = dict(s=self.last+1, score=duration-self.last, window=list(self.ring))
        return self.events


def pct(hist, p):
    rank = (sum(hist.values())*p + 99)//100
    for v in sorted(hist):
        rank -= hist[v]
        if rank <= 0:
            return v / 10
    return None


def analyze(rows, duration, synthetic=False):
    if type(duration) is not int or duration <= 0:
        raise ValueError('duration must be positive integer seconds')
    box = Blackbox()
    lens = Lens()
    hist = Counter()
    digest = hashlib.sha256()
    valid = failed = rx_n = rx_sum = gap = streak = longest = 0
    series = {}
    width = max(1, (duration + 599)//600)
    for row in rows:
        prev = box.last
        point = box.push(row)
        s, q, rx = point['s'], point['q'], point['rx']
        if s > duration:
            raise ValueError('slot outside declared duration')
        digest.update((json.dumps(point, separators=(',', ':'))+'\n').encode())
        lens.observe(point)
        gap = max(gap, s-prev-1)
        valid += int(point['ok'])
        failed += int(not point['ok'])
        if rx is not None:
            rx_n += 1
            rx_sum += rx
        if s != prev+1 or q is None or q <= 15:
            streak = 0
        if q is not None:
            hist[round(q*10)] += 1
            if q > 15:
                streak += 1
                longest = max(longest, streak)
            idx = (s-1)//width
            series[idx] = max(series.get(idx, 0), q)
    gap = max(gap, duration-box.last)
    result = {'schema': SCHEMA, 'lens': lens.report(), 'synthetic': synthetic, 'duration': duration,
            'trace': digest.hexdigest(), 'valid': valid, 'failed': failed,
            'missed': duration-valid-failed, 'max_gap_s': gap,
            'q_n': sum(hist.values()), 'rx_n': rx_n,
            'rx_mean_Bps': rx_sum/rx_n if rx_n else None,
            'q_ms': {str(p): pct(hist,p) for p in (50,95,99)},
            'longest_q_gt15_s': longest, 'events': box.finish(duration),
            'bin_s': width, 'max_q_bins': [series.get(i) for i in range((duration+width-1)//width)]}

    result['evidence'] = evidence(result)
    return result


def replay(path):
    path = Path(path)
    meta = json.loads(path.read_text(encoding='utf-8'))
    if meta['samples_file'] != 'samples.jsonl' or not num(meta['minutes']):
        raise ValueError('expected local samples.jsonl and valid minutes')
    sha = hashlib.sha256()
    def rows():
        with (path.parent/'samples.jsonl').open('rb') as f:
            for line in f:
                sha.update(line)
                yield json.loads(line)
    result = analyze(rows(), int(meta['minutes']*60), meta.get('synthetic') is True)
    if meta['sha256'] != sha.hexdigest():
        raise ValueError('samples.jsonl does not match manifest SHA256')
    return result


def compare(a, b, require_resources=False):
    issues = []
    for name, r in [('A',a), ('B',b)]:
        n = r['duration']
        if n < 1000:
            issues.append(name+':short')
        if r['valid']/n < .98:
            issues.append(name+':valid')
        if r['q_n']/n < .95 or r['q_n'] < 1000:
            issues.append(name+':q_coverage')
        if r['rx_n']/n < .95:
            issues.append(name+':rx_coverage')
    if a['duration'] != b['duration']:
        issues.append('duration_mismatch')
    if a['synthetic'] != b['synthetic']:
        issues.append('source_mismatch')
    extra, budget, missing = checks(a, b, require_resources)
    if missing:
        issues.append('resource_coverage')
    if issues:
        return {'verdict':'INSUFFICIENT', 'reasons':issues, 'budget':budget}
    issues.extend(extra)
    for p in ('50','95','99'):
        ref = a['q_ms'][p]
        if b['q_ms'][p] > ref + max(2, ref*.10):
            issues.append('q_p'+p)
    if b['longest_q_gt15_s'] > a['longest_q_gt15_s'] + 5:
        issues.append('sustained_queue')
    if b['max_gap_s'] > max(2, a['max_gap_s']+1):
        issues.append('sampling_gap')
    if b['rx_mean_Bps'] < a['rx_mean_Bps']*.90:
        issues.append('rx_decline')
    return {'verdict':'REGRESSION' if issues else 'PASS', 'reasons':issues, 'budget':budget}


def scenario(mode, duration=1800):
    # Synthetic 1 Hz observations only. No packets are sent or modified.
    for s in range(1, duration+1):
        q = 4 + (s*37 % 90)/10
        if s%113 in (0,1):
            q += 16
        if mode == 'tail':
            q = 110 + (s%9) if 900 <= s < 936 else q*.6
        if mode == 'micro' and 901 <= s <= 903:
            q = 230
        if mode == 'missing' and s%10 == 0:
            continue
        yield {'slot_s':s, 'sample_ok':True, 'flows':8 + s%13,
               'collector_cpu_ms': 9 if mode=='cpu' else 2,
               'collector_rss_mib': 22, 'sample_ms': 14,
               'nic_rx_Bps': 900000 + (s*1793%100000), 'q_delay_ms_max':round(q,1)}


def demo():
    a = analyze(scenario('clean'), 1800, True)
    cases = []
    for mode in ('clean', 'tail', 'missing', 'micro', 'cpu'):
        b = analyze(scenario(mode), 1800, True)
        cases.append({'case':mode, 'candidate':b, **compare(a,b)})
    return {'baseline':a, 'cases':cases}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('manifest', nargs='*', type=Path)
    ap.add_argument('--require-resources', action='store_true')
    ap.add_argument('--demo', action='store_true')
    ap.add_argument('--json', type=Path)
    ap.add_argument('--html', type=Path)
    args = ap.parse_args(argv)
    if (args.demo and args.manifest) or (not args.demo and len(args.manifest) not in (1,2)):
        ap.error('supply --demo, a manifest, or baseline and candidate manifests')
    try:
        code = 0
        if args.demo:
            report = demo()
        else:
            base = replay(args.manifest[0])
            report = {'baseline':base, 'cases':[]}
            if len(args.manifest) == 2:
                candidate = replay(args.manifest[1])
                result = compare(base, candidate, args.require_resources)
                report['cases'].append({'case':'observed', 'candidate':candidate, **result})
                code = {'PASS':0, 'REGRESSION':1, 'INSUFFICIENT':2}[result['verdict']]
        files = [p.resolve() for p in (args.json,args.html) if p]
        protected = {q.resolve() for p in args.manifest for q in (p,p.parent/'samples.jsonl')}
        if len(set(files)) != len(files) or protected.intersection(files):
            raise ValueError('output path conflicts with input or another output')
        if args.html:
            template = Path(__file__).with_name('mirror.html').read_text(encoding='utf-8')
            data = json.dumps(report, allow_nan=False).replace('<',r'\u003c')
            args.html.write_text(template.replace('/*DATA*/null', data), encoding='utf-8')
        text = json.dumps(report, indent=2, allow_nan=False)
        if args.json:
            args.json.write_text(text+'\n', encoding='utf-8')
        if not files:
            print(text)
        else:
            for item in report['cases']:
                print(item['case'], item['verdict'], *item['reasons'])
        return code
    except (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError) as e:
        print('Replay failed:', e, file=sys.stderr)
        return 3


if __name__ == '__main__':
    sys.exit(main())
