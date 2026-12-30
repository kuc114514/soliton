import unittest
from unittest.mock import patch
import observer_lab as lab
import observer
import timemirror as tm


class LabTests(unittest.TestCase):
    def test_line_boundary(self):
        text = lab.snapshot(1200, 3, 0)
        self.assertEqual(list(observer._lines(text)), text.splitlines())
        self.assertEqual(len(observer.parse_ss(text.rstrip(), now=3)),1200)
        self.assertEqual(list(observer._lines(text.replace('\n','\r\n'))),text.splitlines())

    def test_reuse(self):
        obs = observer.ShadowObserver()
        with patch.object(observer, 'truncate_addr', wraps=observer.truncate_addr) as prefix:
            obs.sample(lab.snapshot(100,0,0),0,0)
            first = next(iter(obs.flows.values()))
            first.owned = True
            obs.sample(lab.snapshot(100,1,0),20000000,1)
            self.assertEqual(prefix.call_count,100)
            self.assertIs(first, obs.flows[first.fid])
            self.assertTrue(first.owned)
            self.assertEqual(first.rx_rate,700000)
            obs.sample(lab.snapshot(100,3,25),60000000,3)
            self.assertEqual(prefix.call_count,125)
            self.assertNotIn(first.fid,obs.flows)

    def test_equal_time_eviction(self):
        obs = observer.ShadowObserver()
        obs.sample(lab.snapshot(100,0,0),0,0)
        old = set(obs.flows)
        obs.sample(lab.snapshot(100,1,100),0,0)
        self.assertFalse(old.intersection(obs.flows))
        self.assertEqual(obs.sample('',0,0)['flows'],0)

    def test_missing_fields(self):
        obs = observer.ShadowObserver()
        text = lab.snapshot(1, 0, 0)
        obs.sample(text,0,0)
        out = obs.sample(text.splitlines()[0]+'\n', 0, 1)
        self.assertIsNone(out['q_delay_ms_max'])
        self.assertEqual(out['flows'],1)

    def test_evidence(self):
        cases = tm.demo()['cases']
        self.assertEqual([c['candidate']['evidence'] for c in cases],
                         [[], ['long_queue'], ['sample_loss','thin_delay'], ['short_peak'], []])

    def test_coincidence(self):
        rows = list(tm.scenario('micro'))
        rows[5]['sample_ms'] = 800
        self.assertNotIn('slow_at_peak', tm.analyze(rows,1800)['evidence'])
        rows[900]['sample_ms'] = 800
        self.assertIn('slow_at_peak', tm.analyze(rows,1800)['evidence'])


if __name__ == '__main__':
    unittest.main()
