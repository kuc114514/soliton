import contextlib
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import timemirror as tm
import longtest as lt


class MirrorTests(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root = Path(d.name)

    def make(self, name):
        d = self.root/name
        d.mkdir()
        f = d/'samples.jsonl'
        with f.open('w') as out:
            for row in tm.scenario(name):
                row.update(device_tag='PRIVATE_DEVICE', remote='192.0.2.4', trace_label='INTERNAL')
                print(json.dumps(row), file=out)
        manifest = d/'manifest.json'
        manifest.write_text(json.dumps(dict(samples_file=f.name, sha256=hashlib.sha256(f.read_bytes()).hexdigest(),
                                            minutes=30, synthetic=True)))
        return manifest

    def test_same_input(self):
        for name in ['clean','tail','missing']:
            result = tm.replay(self.make(name))
            data = (dict(row, mono_s=row['slot_s']) for row in tm.scenario(name))
            ref = lt.summarize(data, 1800)
            self.assertEqual(ref['missed_slots'], result['missed'])
            for p in ('50','95','99'):
                self.assertEqual(result['q_ms'][p], ref['q_delay_ms']['p'+p])
            self.assertEqual(result, tm.analyze(tm.scenario(name), 1800, True))

    def test_tail_even_if_typical_faster(self):
        r = tm.demo()
        base = r['baseline']['q_ms']
        case = r['cases'][1]
        self.assertLess(case['candidate']['q_ms']['50'], base['50'])
        self.assertIn('q_p99', case['reasons'])
        self.assertEqual(case['verdict'], 'REGRESSION')
        self.assertEqual(case['candidate']['longest_q_gt15_s'], 36)

    def test_cli(self):
        a = self.make('clean')
        out = self.root/'index.html'
        with contextlib.redirect_stdout(io.StringIO()):
            for b, code in ((a,0), (self.make('tail'),1), (self.make('missing'),2)):
                self.assertEqual(tm.main([str(a),str(b),'--html',str(out)]), code)
                html = out.read_text()
                for label in ('PRIVATE_DEVICE','192.0.2.4','INTERNAL','/*DATA*/null'):
                    self.assertNotIn(label, html)

    def test_fail_closed(self):
        m = self.make('clean')
        f = m.parent/'samples.jsonl'
        f.write_bytes(f.read_bytes().replace(b'PRIVATE_DEVICE',b'different'))
        with self.assertRaisesRegex(ValueError, 'SHA256'):
            tm.replay(m)
        with self.assertRaises(ValueError):
            tm.analyze([{'slot_s':1, 'sample_ok':True}]*2, 1000)
        for x in (-1, float('inf'), float('nan'), 'data'):
            with self.assertRaises(ValueError):
                tm.analyze([{'slot_s':1, 'sample_ok':True, 'nic_rx_Bps':x}], 1)

    def test_short_or_empty(self):
        for r in (tm.analyze([],1800), tm.analyze(tm.scenario('clean',10),10)):
            self.assertEqual(tm.compare(r,r)['verdict'], 'INSUFFICIENT')

    def test_window(self):
        box = tm.Blackbox()
        for s in range(1,5001):
            box.push({'slot_s':s, 'sample_ok':s!=2001, 'q_delay_ms_max':300 if s==3000 else 60})
        self.assertEqual(len(box.ring),10)
        self.assertEqual(box.events['peak']['s'],3000)
        self.assertEqual(box.events['failure']['s'],2001)
        for e in box.events.values():
            self.assertEqual(len(e['window']),21)

    def test_live_box(self):
        rows = iter(tm.scenario('tail'))
        with patch.object(lt, 'ShadowObserver') as obs, patch.object(lt, 'ticks', return_value=range(1,1801)), \
                patch.object(sys,'argv',['longtest','--minutes','30','--blackbox','--out',str(self.root)]), \
                contextlib.redirect_stdout(io.StringIO()):
            obs.return_value.sample.side_effect = lambda: next(rows, {'flows':0})
            self.assertEqual(lt.main(),0)
        self.assertEqual(json.loads((self.root/'blackbox.json').read_text())['events'],
                         tm.replay(self.root/'manifest.json')['events'])

    def test_gaps(self):
        data = [dict(slot_s=i, sample_ok=True, q_delay_ms_max=24) for i in (1,2,5,6)]
        r = tm.analyze(data,11)
        self.assertEqual((r['longest_q_gt15_s'],r['missed'],r['max_gap_s']), (2,7,5))


if __name__ == '__main__':
    unittest.main()
