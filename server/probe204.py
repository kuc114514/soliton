#!/usr/bin/env python3
"""WindRush 204 probe: dual-stack IPv4/IPv6 + configurable path to resist active probing.

Usage: probe204.py [--port 18080] [--path /generate_204]   (legacy positional port still accepted)
Only the configured path returns 204; everything else 404.
"""
import argparse
import math
import os
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer



class ProbeServer(ThreadingHTTPServer):
    """Keep the legacy dispatch path but limit in-flight request threads."""
    request_queue_size = 64

    def __init__(self, address, handler, limit=64, timeout=5.0):
        if limit < 1 or not math.isfinite(timeout) or timeout <= 0:
            raise ValueError('limit and timeout must be positive and finite')
        self._slots = threading.BoundedSemaphore(limit)
        self.idle_timeout = timeout
        super().__init__(address, handler)

    def process_request(self, request, client_address):
        if not self._slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            request.settimeout(self.idle_timeout)
            super().process_request(request, client_address)
        except Exception:
            self._slots.release()
            raise  # BaseServer handles closing the accepted socket

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()


class DualStackMixin:
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


class DualStackServer(DualStackMixin, ThreadingHTTPServer):
    pass


class BoundedDualStackServer(DualStackMixin, ProbeServer):
    pass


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
    p.add_argument("--bounded", action="store_true", help="enable connection limits and idle timeout")
    p.add_argument("--max-connections", type=int, default=None, help="concurrent request limit")
    p.add_argument("--idle-timeout", type=float, default=None, help="socket inactivity timeout in seconds")
    args = p.parse_args()
    if args.max_connections is not None or args.idle_timeout is not None:
        args.bounded = True
    if args.max_connections is None:
        args.max_connections = 64
    if args.idle_timeout is None:
        args.idle_timeout = 5.0
    if args.max_connections < 1 or not math.isfinite(args.idle_timeout) or args.idle_timeout <= 0:
        p.error("max-connections and idle-timeout must be positive and finite")
    port = args.legacy_port or args.port
    path = args.path if args.path.startswith("/") else "/" + args.path
    dual, ipv4 = (BoundedDualStackServer, ProbeServer) if args.bounded else (DualStackServer, ThreadingHTTPServer)
    options = (make_handler(path), args.max_connections, args.idle_timeout) if args.bounded else (make_handler(path),)
    try:
        srv = dual(("::", port), *options)
    except OSError:
        srv = ipv4(("0.0.0.0", port), *options)
    with srv:
        try:
            # Standalone process: signals interrupt the wait; new requests wake
            # the selector immediately. No periodic half-second work is needed.
            srv.serve_forever(poll_interval=5.0)
        except KeyboardInterrupt:
            pass
