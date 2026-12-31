#!/usr/bin/env python3
"""Offline checks of the installed CLI's HTTP measurement semantics."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import runpy
import socket
import ssl
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch

CLI = Path(__file__).resolve().parents[1] / 'server' / 'windrush'
bench = runpy.run_path(str(CLI))


class Local(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.calls.append(self.client_address)
        if self.path == '/slow':
            # Split the status line itself. getresponse() alone is too late.
            self.wfile.write(b'H')
            time.sleep(.12)
            self.wfile.write(b'TTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n')
            time.sleep(.12)
            self.wfile.write(b'ok')
            return
        if self.path == '/chunks':
            self.send_response(200)
            self.send_header('Transfer-Encoding', 'chunked')
            self.end_headers()
            self.wfile.write(b'2\r\nok\r\n0\r\n\r\n')
            return
        code = {'/failed': 503, '/redirect': 302, '/empty': 204}.get(self.path, 200)
        self.send_response(code)
        if self.path in ('/close', '/short', '/failed', '/redirect'):
            self.send_header('Connection', 'close')
        if self.path == '/silent':
            self.close_connection = True
        if code != 204:
            self.send_header('Content-Length', '22' if self.path == '/short' else '2')
        self.end_headers()
        if code != 204:
            self.wfile.write(b'ok')


class Measurement(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(('127.0.0.1', 0), Local)
        cls.server.calls = []
        cls.url = 'http://127.0.0.1:%d' % cls.server.server_port
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(3)

    def setUp(self):
        self.server.calls.clear()

    def measure(self, path):
        return bench['bench_target'](self.url + path, 1, 3)

    def test_first_byte_not_body_or_headers(self):
        t = self.measure('/slow')
        for arm in ('cold', 'warm'):
            self.assertGreater(t[arm + '_total_ms']['p50'] - t[arm + '_ttfb_ms']['p50'], 160)

    def test_genuine_reuse(self):
        t = self.measure('/empty')
        self.assertEqual(t['warm_ttfb_ms']['n'], 1)
        self.assertEqual(len(self.server.calls), 2)
        self.assertEqual(len(set(self.server.calls)), 1)

    def test_explicit_close_does_not_reconnect(self):
        t = self.measure('/close')
        self.assertEqual(len(self.server.calls), 1)
        self.assertEqual(t['warm_skipped_closed'], 1)
        self.assertEqual(t['warm_ttfb_ms']['n'], 0)
        self.assertIsNone(t['warm_ttfb_ms']['p50'])

    def test_silent_close(self):
        t = self.measure('/silent')
        self.assertEqual((t['warm_errors'], t['errors'], len(self.server.calls)), (1, 1, 1))

    def test_reject_error_redirect_and_truncation(self):
        for path in ('/failed', '/redirect', '/short'):
            t = self.measure(path)
            self.assertEqual((t['cold_errors'], t['cold_ttfb_ms']['n']), (1, 0))

    def test_chunked_reuse(self):
        self.assertEqual(self.measure('/chunks')['warm_total_ms']['n'], 1)

    def test_address_fallback(self):
        with socket.socket() as unlistened:
            unlistened.bind(('127.0.0.1', 0))
            choices = [(socket.AF_INET, socket.SOCK_STREAM, 6, '', addr) for addr in
                       (unlistened.getsockname(), self.server.server_address)]
            with patch.object(socket, 'getaddrinfo', return_value=choices):
                self.assertEqual(self.measure('/')['cold_ttfb_ms']['n'], 1)

    def test_mismatch_rejected(self):
        for before in ([], {'kind': 'windrush-bench', 'schema_version': '3.1', 'targets': []}):
            self.assertEqual(bench['bench_compare'](before, {})['verdict'], 'insufficient_data')

    def test_comparison_guards(self):
        def report(ms, errors=0):
            return dict(kind='windrush-bench', timing=bench['BENCH_TIMING'],
                        targets=[dict(url=self.url, cold_ttfb_ms=dict(p50=ms, n=2),
                                      cold_errors=errors)])
        compare = bench['bench_compare']
        self.assertEqual(compare(report(20), report(10))['verdict'], 'faster')
        self.assertEqual(compare(report(20), report(10, 1))['verdict'], 'insufficient_data')
        other = report(20)
        other['targets'].append(dict(url='other'))
        self.assertEqual(compare(other, report(10))['verdict'], 'insufficient_data')

    def test_verified_https(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            key, crt = str(Path(d) / 'key'), str(Path(d) / 'crt')
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-nodes',
                            '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-days', '1',
                            '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1',
                            '-keyout', key, '-out', crt], check=True, capture_output=True)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(crt, key)
            with ThreadingHTTPServer(('127.0.0.1', 0), Local) as srv:
                srv.calls = []
                srv.socket = context.wrap_socket(srv.socket, server_side=True)
                thread = threading.Thread(target=srv.serve_forever, daemon=True)
                thread.start()
                url = 'https://127.0.0.1:%d/empty' % srv.server_port
                try:
                    measure = bench['bench_target']
                    self.assertEqual(measure(url, 1, 5)['cold_errors'], 1)
                    trusted = ssl.create_default_context(cafile=crt)
                    with patch.object(ssl, 'create_default_context', return_value=trusted):
                        r = measure(url, 1, 5)
                    self.assertEqual((r['tls_ms']['n'], r['warm_ttfb_ms']['n']), (1, 1))
                    self.assertEqual(len(set(srv.calls)), 1)
                finally:
                    srv.shutdown()
                    thread.join(5)

    def test_cli(self):
        proc = subprocess.run([sys.executable, str(CLI), 'bench', '--target', self.url + '/failed',
                               '--runs', '1', '--json'], capture_output=True, timeout=15)
        self.assertEqual(proc.returncode, 1)
        self.assertEqual(json.loads(proc.stdout)['timing'], 'http-first-byte-v1')

    def test_invalid_timeout(self):
        for value in ('nan', 'inf', '0'):
            proc = subprocess.run([sys.executable, str(CLI), 'bench', '--target', self.url,
                                   '--timeout', value], capture_output=True, timeout=15)
            self.assertEqual(proc.returncode, 64)
        self.assertFalse(self.server.calls)


if __name__ == '__main__':
    unittest.main()
