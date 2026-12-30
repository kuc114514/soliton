"""Streaming diagnostics for 1 Hz observer rows; no packet or system changes."""
from collections import deque
import math
import os
import time

FIELDS = ('collector_cpu_ms', 'collector_rss_mib', 'sample_ms')


def cpu_seconds():
    # Linux: charge reaped children (including ss) to the interval too.
    t = os.times()
    return time.process_time() + t.children_user + t.children_system


def rss_mib():
    try:
        with open('/proc/self/statm') as f:
            pages = int(f.read().split()[1])
        return round(pages * os.sysconf('SC_PAGE_SIZE') / 1048576, 3)
    except (OSError, IndexError, ValueError):
        return None


class Meter:
    def __init__(self):
        self.cpu = cpu_seconds()

    def read(self, started):
        elapsed = time.monotonic() - started
        cpu = cpu_seconds()
        used = max(0, cpu - self.cpu)
        self.cpu = cpu
        return dict(collector_cpu_ms=round(used * 1000, 3),
                    collector_rss_mib=rss_mib(), sample_ms=round(elapsed * 1000, 3))


class Window:
    """Maximum mean delay among all full contiguous windows, including overlaps."""
    def __init__(self, seconds):
        self.size = seconds
        self.values = deque()
        self.total = self.count = 0
        self.best = self.end = None

    def reset(self):
        self.values.clear()
        self.total = 0

    def push(self, slot, value):
        if len(self.values) == self.size:
            self.total -= self.values.popleft()
        self.values.append(value)
        self.total += value
        if len(self.values) == self.size:
            self.count += 1
            if self.best is None or self.total > self.best:
                self.end, self.best = slot, self.total

    def summary(self):
        return dict(n=self.count, end=self.end,
                    mean_ms=None if not self.count else round(self.best/(10*self.size), 3))


class Lens:
    def __init__(self):
        self.windows = [Window(n) for n in (5, 60, 3600)]
        self.spikes = self.episodes = self.last = 0
        self.peak = None
        self.hot = False
        self.run = self.longest_hot = 0
        self.n = dict.fromkeys(FIELDS, 0)
        self.cpu_sum = self.max_ms = self.max_rss = 0

    def observe(self, point):
        s, q = point['s'], point['q']
        if s != self.last + 1 or q is None:
            for w in self.windows:
                w.reset()
            self.hot = False
        self.last = s
        if q is not None:
            for w in self.windows:
                w.push(s, round(10*q))
            self.episodes += int(q >= 100 and not self.hot)
            self.run = (self.run + 1 if self.hot else 1) if q >= 100 else 0
            self.longest_hot = max(self.longest_hot, self.run)
            self.hot = q >= 100
            self.spikes += int(self.hot)
            self.peak = max(self.peak or 0, q)
        for key in FIELDS:
            v = point.get(key)
            if v is None:
                continue
            self.n[key] += 1
            if key == 'collector_cpu_ms':
                self.cpu_sum += v
            elif key == 'collector_rss_mib':
                self.max_rss = max(self.max_rss, v)
            else:
                self.max_ms = max(self.max_ms, v)

    def report(self):
        cpu, rss, elapsed = (self.n[k] for k in FIELDS)
        return {'max_spike_run_s':self.longest_hot, 'windows': {str(w.size):w.summary() for w in self.windows},
                'spike_seconds':self.spikes, 'spike_episodes':self.episodes,
                'peak_ms':self.peak, 'counts':self.n,
                'cpu_mean_ms':round(self.cpu_sum/cpu, 4) if cpu else None,
                'rss_max_mib':self.max_rss if rss else None,
                'sample_max_ms':self.max_ms if elapsed else None}


def checks(a, b, require_resources=False):
    old, new = a['lens'], b['lens']
    issues = []
    if new['spike_seconds'] >= old['spike_seconds'] + 3:
        issues.append('spike_burst')
    for span in ('5', '60', '3600'):
        x, y = (r['windows'][span]['mean_ms'] for r in (old, new))
        if x is not None and y is not None and y > x + max(5, x*.25):
            issues.append('window_'+span)
    covered = all(min(r['lens']['counts'].values()) >= .95*r['duration'] for r in (a,b))
    if not covered:
        return issues, 'unavailable', require_resources
    budgets = [('cpu_mean_ms', .25, 2), ('rss_max_mib', .20, 4), ('sample_max_ms', .50, 50)]
    bad = [k for k, fraction, floor in budgets if new[k] > old[k] + max(old[k]*fraction, floor)]
    return issues + bad, 'exceeded' if bad else 'within', False


def evidence(r):
    """Separate observation gaps, temporal shapes and coincident collector load."""
    facts = []
    if r['missed'] or r['failed']:
        facts.append('sample_loss')
    if r['q_n'] < .95*r['duration']:
        facts.append('thin_delay')
    if r['longest_q_gt15_s'] >= 30:
        facts.append('long_queue')
    if r['lens']['spike_seconds'] and r['lens']['max_spike_run_s'] < 5:
        facts.append('short_peak')
    event = r['events'].get('peak')
    if event:
        trigger = next(p for p in event['window'] if p['s'] == event['s'])
        elapsed = trigger.get('sample_ms')
        if elapsed is not None and elapsed >= 500:
            facts.append('slow_at_peak')
    return facts
