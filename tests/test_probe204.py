"""Localhost-only probe checks and reproducible HTTP dispatch benchmark."""
import contextlib
import http.client
import os
import socket
import statistics
import sys
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'server'))
from probe204 import DualStackServer, ProbeServer, make_handler


@contextlib.contextmanager
def running(cls=ProbeServer, host='127.0.0.1', **opts):
    with cls((host, 0), make_handler('/test'), **opts) as srv:
        t = threading.Thread(target=srv.serve_forever, args=(.02,))
        t.start()
        try:
            yield srv.server_address[:2]
        finally:
            srv.shutdown()
            t.join()


def get(addr, path='/test'):
    conn = http.client.HTTPConnection(*addr, timeout=3)
    try:
        conn.request('GET', path)
        resp = conn.getresponse()
        return resp.status, resp.read()
    finally:
        conn.close()


class ProbeTests(unittest.TestCase):
    def test_paths(self):
        with running() as addr:
            self.assertEqual(get(addr), (204, b''))
            self.assertEqual(get(addr, '/test?a=b'), (204, b''))
            self.assertEqual(get(addr, '/other'), (404, b''))

    def test_ipv6(self):
        try:
            with running(DualStackServer, host="::1") as addr:
                self.assertEqual(get(addr), (204, b''))
        except OSError as e:
            if e.errno not in (97, 99, 92):
                raise
            self.skipTest('IPv6 loopback unavailable')

    def test_limit_timeout_and_recovery(self):
        with running(limit=1, timeout=.5) as addr:
            with socket.create_connection(addr, timeout=2) as idle:
                idle.sendall(b"GET /test HTTP/1.0\r\n")
                with socket.create_connection(addr, timeout=1) as extra:
                    self.assertEqual(extra.recv(1), b'')
                self.assertEqual(idle.recv(1), b'')
            # EOF can slightly precede slot release.
            for _ in range(10):
                try:
                    if get(addr) == (204, b''):
                        break
                except ConnectionError:
                    pass
                time.sleep(.01)
            else:
                self.fail('slot did not recover')

    def test_partial_disconnect(self):
        with running(limit=2, timeout=.3) as addr:
            for _ in range(3):
                with socket.create_connection(addr, timeout=2) as conn:
                    conn.sendall(b'GET ')
                time.sleep(.05)
                self.assertEqual(get(addr), (204, b''))

    def test_bad_settings(self):
        for n, timeout in ((0, 1), (2, 0), (1, float('nan')), (1, float('inf'))):
            with self.assertRaises(ValueError):
                ProbeServer(('127.0.0.1', 0), make_handler('/test'), n, timeout)

    def test_cleanup(self):
        def count():
            return len(os.listdir('/proc/self/fd')) if os.path.isdir('/proc/self/fd') else None
        socket.getaddrinfo('127.0.0.1', 80)
        before = count()
        with running(limit=16) as addr, ThreadPoolExecutor(4) as clients:
            for resp in clients.map(get, [addr]*200):
                self.assertEqual(resp, (204, b''))
        self.assertEqual(count(), before)


def bench():
    # Original ThreadingHTTPServer versus bounded dispatch, identical handler and loopback workload.
    for parallel in (1, 4):
        results = {ThreadingHTTPServer: [], ProbeServer: []}
        for i in range(4):
            for cls in list(results)[::(-1 if i % 2 else 1)]:
                with running(cls) as addr, ThreadPoolExecutor(parallel) as clients:
                    def one(_):
                        start = time.perf_counter()
                        if get(addr) != (204, b''):
                            raise RuntimeError('unexpected HTTP result')
                        return (time.perf_counter()-start)*1000
                    list(clients.map(one, range(20)))
                    cpu = time.process_time()
                    start = time.perf_counter()
                    times = sorted(clients.map(one, range(250)))
                    results[cls].append((250/(time.perf_counter()-start),
                                         statistics.median(times), times[237],
                                         (time.process_time()-cpu)*4))
        for cls, runs in results.items():
            print(parallel, cls.__name__, 'req/s p50_ms p95_ms cpu_ms/request',
                  *(round(statistics.median(v), 3) for v in zip(*runs)))


if __name__ == '__main__':
    if sys.argv[1:] == ['--bench']:
        bench()
    else:
        unittest.main()
