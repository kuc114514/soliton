import random
import unittest
from observer_lab import observer, snapshot


def lines(i, t):
    return (f'ESTAB 0 0 192.0.2.1:{10000+i} 203.0.113.1:443\n'
            f'\t cubic minrtt:33 rtt:50/2 bytes_sent:{t} bytes_received:{t*100+i}\n')


class ChurnTests(unittest.TestCase):
    def test_survivors(self):
        for kept in (0,1,49,50,51,99,100):
            o=observer.ShadowObserver()
            ref=o.flows
            o.sample(''.join(lines(i,1) for i in range(100)),10000,1)
            old=list(o.flows.values())
            old[0].owned=True
            o.sample(''.join(lines(i,2) for i in reversed(range(kept)))+lines(110,2),20000,2)
            self.assertIs(o.flows,ref)
            self.assertEqual(len(ref),kept+1)
            for i in range(kept):
                self.assertIs(old[i],ref[old[i].fid])
                self.assertEqual(old[i].rx_rate,100)
            self.assertEqual(sum(f.owned for f in ref.values()),int(kept>0))

    def test_empty_and_non_established(self):
        o=observer.ShadowObserver()
        for text in ('', 'TIME-WAIT 0 0 192.0.2.4:55 203.0.113.1:80\n'):
            o.sample(snapshot(300,1,0),1000,1)
            self.assertEqual(o.sample(text,1100,2)['flows'],0)
            self.assertEqual(o.flows,{})

    def test_duplicate_ids(self):
        o=observer.ShadowObserver()
        o.sample(lines(0,1)+lines(1,1),100,1)
        o.sample(lines(1,2)*3+lines(3,2)*3,200,2)
        self.assertEqual(len(o.flows),2)
        self.assertEqual([f.first_seen for f in o.flows.values()],[1,2])

    def test_field_boundaries(self):
        header=lines(0,0).splitlines()[0]
        f=observer.parse_ss(header+'\n\t prev_rtt:1/1 foo_bytes_received:100 xbytes_sent:80 minrtt:7 rtt:45/1 bytes_sent:8 bytes_received:90\n')[0]
        self.assertEqual((f.rtt_ms,f.min_rtt_ms,f.rx_bytes,f.tx_bytes),(45,7,90,8))

    def test_random_churn(self):
        rng=random.Random(22)
        o=observer.ShadowObserver()
        for t in range(100):
            ids=rng.sample(range(150),rng.randint(0,125))
            s=''.join(lines(i,t) for i in ids)
            old=o.flows.copy()
            o.sample(s,t*40000,t)
            expected={f.fid for f in observer.parse_ss(s,t)}
            self.assertEqual(expected,o.flows.keys())
            for fid in expected & old.keys():
                self.assertIs(old[fid],o.flows[fid])
                self.assertEqual(o.flows[fid].rx_rate,100)


if __name__=='__main__':
    unittest.main()
