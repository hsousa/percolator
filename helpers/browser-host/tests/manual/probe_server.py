#!/usr/bin/env python3
"""Serves input-probe.html and appends posted log lines to logs/<client>.log (client = ?c= query value)."""
import os, sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HERE = os.path.dirname(os.path.abspath(__file__))
LOGS = os.path.join(HERE, "logs")
os.makedirs(LOGS, exist_ok=True)

class H(SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=HERE, **k)

    def do_POST(self):
        q = parse_qs(urlparse(self.path).query)
        name = "".join(ch for ch in q.get("c", ["unknown"])[0] if ch.isalnum() or ch in "-_")[:32] or "unknown"
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        with open(os.path.join(LOGS, name + ".log"), "a") as f:
            f.write(body if body.endswith("\n") else body + "\n")
        self.send_response(204); self.end_headers()

    def log_message(self, *a): pass

port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
