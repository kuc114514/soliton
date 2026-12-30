import hashlib, tempfile, tracemalloc, sys, subprocess, random
from pathlib import Path
import longtest as lt


def test_ticks():
    t = [100.0]
    def advance(dt):
        t[0] += dt
    times = []
    for elapsed in lt.ticks(t[0], 7200, lambda: t[0], advance):
        times.append(elapsed)
        advance(0.05)
    assert times == list(range(1, 7201))
    times = []
    for elapsed in lt.ticks(t[0], 5, lambda: t[0], advance):
        times.append(elapsed)
        advance(2.2)
    assert times == [1, 4]


def test_digest():
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)/'log'
        data = b'12345' * 30000
        p.write_bytes(data)
        assert lt.digest(p) == hashlib.sha256(data).hexdigest()


def rows(n):
    r = random.Random(42)
    for i in range(n):
        yield dict(sample_ok=i%11 != 0, mono_s=i, flows=i%100,
                   q_delay_ms_max=r.choice([None, 0, 15, 16, 25]),
                   R_ctrl_tcp=r.random(), R_blind=None if i%3 else r.random())


def test_stream():
    result = lt.summarize(rows(100), 100)
    assert result == lt.summarize(list(rows(100)), 100)
    assert result['valid'] == 90 and result['max_gap_s'] == 1


def compare(r3=False):
    rev = 'b95e29d' if r3 else '8b2bcb3'
    old = {'__file__': lt.__file__, '__name__': 'baseline'}
    exec(subprocess.check_output(['git','show',rev + ':soak/longtest.py']), old)
    for n in [0, 1, 2, 10, 100, 7200, 86400]:
        results = []
        for fn, materialize in [(old['summarize'], iter if r3 else list), (lt.summarize, iter)]:
            tracemalloc.start()
            results.append(fn(materialize(rows(n)), n))
            peak = tracemalloc.get_traced_memory()[1]
            tracemalloc.stop()
            if n >= 7200:
                print(n, rev if len(results)==1 else 'current', materialize.__name__, peak, 'bytes')
        if r3:
            assert results[0] == results[1]
        assert all(results[1][k] == v for k, v in results[0].items())
    print('7 summary comparisons PASS')


if __name__ == '__main__':
    test_ticks(); test_digest(); test_stream(); print('3/3 PASS')
    if '--compare' in sys.argv:
        compare()
    if '--compare-r3' in sys.argv:
        compare(r3=True)
