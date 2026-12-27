#!/usr/bin/env python3
"""WindRush 204 probe: lets url-test measure real RTT through transit to this VPS."""
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else int(os.environ.get("WINDRUSH_PROBE_PORT", "18080"))
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
