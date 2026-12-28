#!/usr/bin/env python3
"""A tiny pack host for the Wikipedia UI test: serves a folder laid out like https://packs.ma-r-s.com/wikipedia/
with HTTP Range support, and test controls.

    python3 pack_server.py <port> <folder>

    GET /<path>                 the file (Range honoured); each request is logged as "<path> bytes=<a>-<b>"
    GET /test/log               the log, as a JSON list
    GET /test/corrupt?path=P&times=N   flip one byte in the first N answers for P (a part arriving damaged)
    GET /test/delay?prefix=P&seconds=S  answer every request for a path containing P S seconds late (0: no more)
    GET /test/drop?prefix=P&times=N     close the connection without an answer to the next N requests for a path containing P
    GET /test/quit              stop
Exits by itself after 10 minutes.
"""
import json
import os
import re
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1])
ROOT = os.path.abspath(sys.argv[2])
LOG = []
CORRUPT = {}
DELAY = {}
DROP = {}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def reply(self, code, body=b"", ctype="application/octet-stream", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Accept-Ranges", "bytes")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        u = urlparse(self.path)
        path = u.path.lstrip("/")
        q = parse_qs(u.query)
        if path == "test/log":
            return self.reply(200, json.dumps(LOG).encode(), "application/json")
        if path == "test/corrupt":
            CORRUPT[q["path"][0]] = int(q.get("times", ["1"])[0])
            return self.reply(200, b"ok")
        if path == "test/delay":
            DELAY[q["prefix"][0]] = float(q.get("seconds", ["0"])[0])
            return self.reply(200, b"ok")
        if path == "test/drop":
            DROP[q["prefix"][0]] = int(q.get("times", ["1"])[0])
            return self.reply(200, b"ok")
        if path == "test/quit":
            self.reply(200, b"bye")
            threading.Thread(target=lambda: os._exit(0)).start()
            return
        full = os.path.normpath(os.path.join(ROOT, path))
        if not full.startswith(ROOT + os.sep) or not os.path.isfile(full):
            LOG.append("%s 404" % path)
            return self.reply(404, b"not found", "text/plain")
        for p in [p for p, n in DROP.items() if p in path and n > 0]:
            # A connection that dies without an answer, as a Wi-Fi that dropped does.
            DROP[p] -= 1
            LOG.append("%s dropped" % path)
            self.close_connection = True
            try:
                self.request.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            return
        with open(full, "rb") as f:
            data = f.read()
        late = max([s for p, s in DELAY.items() if p in path] or [0])
        if late > 0:
            time.sleep(late)
        rng = self.headers.get("Range")
        ctype = "application/json" if path.endswith(".json") else "application/octet-stream"
        if rng and "," in rng:
            # A list of ranges: one multipart/byteranges body, as the real pack host answers it.
            ranges = [(int(a), int(b)) for a, b in re.findall(r"(\d+)-(\d+)", rng)]
            LOG.append("%s %s" % (path, rng))
            if any(a >= len(data) for a, _b in ranges):
                return self.reply(416, b"", "text/plain", {"Content-Range": "bytes */%d" % len(data)})
            parts = []
            for a, b in ranges:
                b = min(b, len(data) - 1)
                parts.append(b"--BOUND0001\r\nContent-Type: application/octet-stream\r\nContent-Range: bytes %d-%d/%d\r\n\r\n" % (a, b, len(data))
                             + data[a:b + 1] + b"\r\n")
            body = b"".join(parts) + b"--BOUND0001--\r\n"
            return self.reply(206, body, "multipart/byteranges; boundary=BOUND0001")
        if rng:
            m = re.match(r"bytes=(\d+)-(\d*)", rng)
            a = int(m.group(1))
            b = int(m.group(2)) if m.group(2) else len(data) - 1
            LOG.append("%s bytes=%d-%d" % (path, a, b))
            if a >= len(data):
                return self.reply(416, b"", "text/plain", {"Content-Range": "bytes */%d" % len(data)})
            b = min(b, len(data) - 1)
            body = bytearray(data[a:b + 1])
            if CORRUPT.get(path, 0) > 0 and a == 0:
                CORRUPT[path] -= 1
                body[len(body) // 2] ^= 0x55
            return self.reply(206, bytes(body), ctype, {"Content-Range": "bytes %d-%d/%d" % (a, b, len(data))})
        LOG.append("%s whole" % path)
        self.reply(200, data, ctype)


srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
threading.Timer(600, lambda: os._exit(0)).start()
srv.serve_forever()
