import json
import random
import unittest
import contextlib
import io
import tempfile
import sys
from unittest.mock import patch
from pathlib import Path
from lens import Window, FIELDS
from repeat import sign_test, evaluate
import longtest as lt
import timemirror as tm


def record(mode, n=1800):
    return tm.analyze(tm.scenario(mode, n), n, True)


class Tests(unittest.TestCase):
    def test_reference(self):
        rng = random.Random(3)
        x = [rng.randrange(5000) for _ in range(4100)]
        for n in (5,60,3600):
            w = Window(n)
            for i, v in enumerate(x,1):
                w.push(i,v)
            sums = [sum(x[i:i+n]) for i in range(len(x)-n+1)]
            self.assertEqual(w.summary(), dict(n=len(sums),end=n+sums.index(max(sums)),
                                                mean_ms=round(max(sums)/(10*n),3)))

    def test_gaps(self):
        data = [r for r in tm.scenario('clean',9) if r['slot_s']!=5]
        result = tm.analyze(data,9)
        self.assertEqual(result['lens']['windows']['5']['n'],0)
        self.assertIsNone(result['lens']['windows']['5']['mean_ms'])

    def test_micro(self):
        a,b = record('clean'),record('micro')
        self.assertLess(b['q_ms']['99']-a['q_ms']['99'], 1)
        self.assertEqual(b['lens']['spike_seconds'],3)
        self.assertEqual(b['lens']['spike_episodes'],1)
        self.assertIn('window_5',tm.compare(a,b)['reasons'])

    def test_budget(self):
        a,b = record('clean'),record('cpu')
        self.assertEqual(a['q_ms'], b['q_ms'])
        self.assertEqual(tm.compare(a,b)['reasons'],['cpu_mean_ms'])
        self.assertEqual(tm.compare(a,b)['budget'],'exceeded')

    def test_legacy(self):
        rows = ({k:v for k,v in r.items() if k not in FIELDS} for r in tm.scenario('clean'))
        a = tm.analyze(rows,1800,True)
        self.assertEqual(tm.compare(a,a)['budget'],'unavailable')
        self.assertEqual(tm.compare(a,a,True)['verdict'],'INSUFFICIENT')

    def test_meter_end_to_end(self):
        with tempfile.TemporaryDirectory() as d, patch.object(lt,'ticks',return_value=range(1,61)), \
                patch.object(lt,'ShadowObserver') as obs, contextlib.redirect_stdout(io.StringIO()), \
                patch.object(sys,'argv',['lt','--resources','--minutes','1','--out',d]):
            obs.return_value.sample.side_effect = lambda: dict(flows=1, q_delay_ms_max=12, nic_rx_Bps=40)
            self.assertEqual(lt.main(),0)
            lens = tm.replay(Path(d)/'manifest.json')['lens']
            self.assertEqual(lens['counts']['collector_cpu_ms'],60)
            self.assertGreaterEqual(lens['cpu_mean_ms'],0)
            self.assertEqual(lens['windows']['60']['mean_ms'],12)

    def test_exact(self):
        self.assertEqual(sign_test(6,0),.03125)
        self.assertEqual(sign_test(0,6),.03125)
        self.assertEqual(sign_test(5,1),.21875)
        self.assertEqual(sign_test(4,4),1)

    def test_repeats(self):
        a,b = record('clean'),record('micro')
        with self.assertRaises(ValueError):
            evaluate([(a,b)])
        def pair(i):
            return (dict(a,synthetic=False,trace=str(2*i)),dict(b,synthetic=False,trace=str(2*i+1)))
        with self.assertRaises(ValueError):
            evaluate([pair(0),pair(0)])
        self.assertEqual(evaluate([pair(0)])['verdict'],'INSUFFICIENT')
        self.assertEqual(evaluate(map(pair,range(6)))['verdict'],'WORSE')


if __name__=='__main__':
    unittest.main()
