#!/usr/bin/env python3
"""Stand-in server for the limits of a JSON request (tools/crossplay/nettime/nettime_core_test.lua).

    slow_server.py HTTP_PORT TLS_PORT HOLD_PORT FULL_PORT CERT KEY

HTTP_PORT and TLS_PORT, the same answers, the second behind TLS:
    /fast               answers at once
    /slow?s=N           answers after N seconds
    /never              takes the request and never answers
    /first-hang/<key>   the first request for <key> is never answered, every later one at once
    /hits               how often each path was asked for (query strings left off)
HOLD_PORT   takes a connection and never says anything: a TLS handshake that never finishes.
FULL_PORT   never takes a connection. Its queue is kept full, so a connect gets no answer: a network that is down.
"""
import json, socket, ssl, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HTTP_PORT, TLS_PORT, HOLD_PORT, FULL_PORT = (int(a) for a in sys.argv[1:5])
CERT, KEY = sys.argv[5:7]
HITS = {}
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def answer(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def do_GET(self):
        u = urlparse(self.path)
        with LOCK:
            n = HITS[u.path] = HITS.get(u.path, 0) + 1
            hits = dict(HITS)
        if u.path == "/hits":
            return self.answer(hits)
        if u.path == "/fast":
            return self.answer({"ok": True, "books": []})
        if u.path == "/slow":
            time.sleep(float(parse_qs(u.query).get("s", ["1"])[0]))
            return self.answer({"ok": True, "books": [], "slow": True})
        if u.path == "/never" or u.path.startswith("/never/") or (u.path.startswith("/first-hang/") and n == 1):
            time.sleep(600)
            return
        if u.path.startswith("/first-hang/"):
            return self.answer({"ok": True, "books": [], "try": n})
        self.send_error(404)


def serve(port, tls):
    httpd = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    httpd.daemon_threads = True
    if tls:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(CERT, KEY)
        httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()


def hold(port):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(16)
    kept = []

    def loop():
        while True:
            c, _addr = s.accept()
            kept.append(c)

    threading.Thread(target=loop, daemon=True).start()


def full(port):
    """A listening socket nobody accepts from, with its queue filled: Linux then drops every new SYN."""
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(0)
    fillers = []
    for _ in range(16):
        c = socket.socket()
        c.settimeout(0.4)
        try:
            c.connect(("127.0.0.1", port))
            fillers.append(c)
        except OSError:
            c.close()
            break
    return s, fillers


serve(HTTP_PORT, False)
serve(TLS_PORT, True)
hold(HOLD_PORT)
keep = full(FULL_PORT)
print("READY fillers=%d" % len(keep[1]), flush=True)
while True:
    time.sleep(3600)
