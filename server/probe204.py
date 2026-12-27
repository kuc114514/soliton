#!/usr/bin/env python3
"""WindRush 204 probe: dual-stack IPv4/IPv6 + configurable path to resist active probing.

Usage: probe204.py [--port 18080] [--path /generate_204]   (legacy positional port still accepted)
Only the configured path returns 204; everything else 404.
"""
import argparse
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class DualStackServer(ThreadingHTTPServer):
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


def make_handler(valid_path):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            req_path = self.path.split("?", 1)[0]
            self.send_response(204 if req_path == valid_path else 404)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_message(self, *args):
            pass

    return Handler


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("legacy_port", nargs="?", type=int, help="v1 positional port compat")
    p.add_argument("--port", type=int, default=int(os.environ.get("WINDRUSH_PROBE_PORT", "18080")))
    p.add_argument("--path", default=os.environ.get("WINDRUSH_PROBE_PATH", "/generate_204"))
    args = p.parse_args()
    port = args.legacy_port or args.port
    path = args.path if args.path.startswith("/") else "/" + args.path
    try:
        srv = DualStackServer(("::", port), make_handler(path))
    except OSError:
        srv = ThreadingHTTPServer(("0.0.0.0", port), make_handler(path))
    srv.serve_forever()
