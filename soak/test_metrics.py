"""Offline tests; --bench compares two observer modules from local files."""
import contextlib
import importlib.util
import io
import json
import statistics
import subprocess
import sys
import tempfile
import time
import tracemalloc
from pathlib import Path
from unittest.mock import patch

import longtest as lt
import observer


def record(t, q):
    return dict(mono_s=t, sample_ok=True, flows=1, q_delay_ms_max=q)


def test_median():
    import random
    rng = random.Random(137)
    values = []
    med = lt.RatioMedian()
    assert med.median() is None
    for i in range(1000):
        v = rng.choice([0, 1, -1.11, 0.0015, 0.9935, 1.137, rng.uniform(-1, 2)])
        values.append(v)
        med.add(v)
        assert med.median() == round(sorted(values)[len(values)//2], 3)
    for seed in (-2, 3):
        med = lt.RatioMedian()
        for v in (seed, seed + .1, seed + .2):
            med.add(v)
        assert med.median() == seed + .1


def test_ranks():
    s = lt.summarize((record(i, i / 10) for i in range(1, 101)), 100)
    assert s['q_delay_ms'] == {'n': 100, 'p50': 5, 'p95': 9.5, 'p99': 9.9}
    assert s['q_delay_abs_delta_ms'] == {'n': 99, 'p50': .1, 'p95': .1, 'p99': .1}
    assert s['q_coverage'] == 1
    assert lt.summarize([], 1)['q_delay_ms']['p99'] is None


def test_gaps():
    data = [record(1, 0), record(2, None), record(3, 30), record(5, 10),
            dict(mono_s=6, sample_ok=False), record(7, 1.5), record(8, 0)]
    s = lt.summarize(data, 8)
    assert s['q_delay_abs_delta_ms'] == {'n': 1, 'p50': 1.5, 'p95': 1.5, 'p99': 1.5}
    assert s['failed_samples'] == s['missed_slots'] == 1
    assert s['q_coverage'] == 5 / 8


def test_failure():
    def fail(*args, **kwargs):
        assert kwargs['check']
        raise subprocess.CalledProcessError(1, 'ss')
    obs = observer.ShadowObserver()
    obs.sample(snapshot(3), 50, 1)
    with patch.object(subprocess, 'run', fail):
        try:
            obs.sample(nic_rx=60, now=2)
        except subprocess.CalledProcessError:
            pass
        else:
            raise AssertionError('ss failure was not propagated')
    assert len(obs.flows) == 3 and obs.nic_prev == 50


def test_manifest():
    with tempfile.TemporaryDirectory() as out, patch.object(lt, 'ShadowObserver') as obs, \
            patch.object(lt, 'ticks', return_value=range(1, 1201)), \
            patch.object(sys, 'argv', ['longtest.py', '--minutes', '20', '--out', out]), \
            contextlib.redirect_stdout(io.StringIO()):
        obs.return_value.sample.side_effect = lambda: record(0, 20)
        assert lt.main() == 0
        m = json.loads((Path(out)/'manifest.json').read_text())
        path = Path(out)/'samples.jsonl'
        assert lt.digest(path) == m['sha256']
        assert m['summary']['q_delay_ms']['n'] == 1200
        labels = [json.loads(line)['block'] for line in path.read_text().splitlines()]
        assert labels == ['transition']*30 + ['A']*570 + ['transition']*30 + ['B']*570


def snapshot(count):
    return ''.join(f'ESTAB 0 0 192.0.2.1:{i+1000} 203.0.113.9:443\n'
                   '\t cubic rtt:51.3/5 minrtt:30.2 bytes_sent:500 bytes_received:40000\n'
                   for i in range(count))


def bench(baseline_path):
    spec = importlib.util.spec_from_file_location('baseline', baseline_path)
    old = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(old)
    data = snapshot(5000)
    observers = [m.ShadowObserver() for m in (old, observer)]
    elapsed = [[], []]
    for t in range(16):
        pair = []
        for i in (t % 2, 1 - t % 2):
            start = time.perf_counter()
            pair.append(observers[i].sample(data, 1000*t, t))
            if t >= 3:
                elapsed[i].append((time.perf_counter() - start)*1000)
        assert pair[0] == pair[1]
    for obs, timings in zip(observers, elapsed):
        tracemalloc.start()
        obs.sample(data, 16000, 16)
        peak = tracemalloc.get_traced_memory()[1]
        tracemalloc.stop()
        print(type(obs).__module__, 'median_ms', round(statistics.median(timings), 2),
              'peak_bytes', peak)


if __name__ == '__main__':
    test_ranks(); test_gaps(); test_failure(); test_manifest()
    test_median()
    print('5/5 PASS')
    if len(sys.argv) == 3 and sys.argv[1] == '--bench':
        bench(sys.argv[2])
