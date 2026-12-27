#!/usr/bin/env python3
"""Stand-in servers for the name and address tests (tools/crossplay/dns/dns_core_test.lua).

    standin.py HTTP_PORT TLS_PORT FULL4_PORT HOLD_PORT CERT KEY

127.0.0.1:HTTP_PORT and 127.0.0.1:TLS_PORT, the same answers, the second behind TLS:
    /fast    answers at once
    /hits    how often each path was asked for
[::1]:HTTP_PORT and [::1]:TLS_PORT   never take a connection (their queue is kept full, so a connect gets no answer):
                                     an IPv6 address that goes nowhere, on the same port as the IPv4 one that works.
127.0.0.1:FULL4_PORT                 the same for IPv4: an address that has stopped answering.
127.0.0.1:HOLD_PORT                  takes a connection and never says anything: a TLS handshake that never finishes.
"""
import json, socket, ssl, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

HTTP_PORT, TLS_PORT, FULL4_PORT, HOLD_PORT = (int(a) for a in sys.argv[1:5])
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
            HITS[u.path] = HITS.get(u.path, 0) + 1
            hits = dict(HITS)
        if u.path == "/hits":
            return self.answer(hits)
        if u.path == "/fast":
            return self.answer({"ok": True, "host": self.headers.get("Host", "")})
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


def full(family, host, port):
    """A listening socket nobody accepts from, with its queue filled: Linux then drops every new SYN."""
    s = socket.socket(family)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if family == socket.AF_INET6:
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((host, port))
    s.listen(0)
    fillers = []
    for _ in range(16):
        c = socket.socket(family)
        c.settimeout(0.4)
        try:
            c.connect((host, port))
            fillers.append(c)
        except OSError:
            c.close()
            break
    return s, fillers


serve(HTTP_PORT, False)
serve(TLS_PORT, True)
hold(HOLD_PORT)
keep = [full(socket.AF_INET6, "::1", HTTP_PORT), full(socket.AF_INET6, "::1", TLS_PORT),
        full(socket.AF_INET, "127.0.0.1", FULL4_PORT)]
print("READY fillers=%s" % ",".join(str(len(k[1])) for k in keep), flush=True)
while True:
    time.sleep(3600)
