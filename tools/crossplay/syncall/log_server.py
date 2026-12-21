#!/usr/bin/env python3
"""Stand-in for the sync server's PUT /inbox/log (reader-inbox), for run_update_e2e.sh.

    log_server.py OUT_DIR

Listens on 127.0.0.1 on a free port, written to OUT_DIR/port. Every body it is sent goes to OUT_DIR/bodies.jsonl,
one per line, as the reader sent it (JSON: dev, fw, boot, gen, from, up_ms, log). Answers as reader-inbox does.
"""
import http.server
import json
import os
import sys

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_PUT(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        ok = self.path == "/inbox/log"
        if ok:
            with open(os.path.join(OUT, "bodies.jsonl"), "ab") as fh:
                fh.write(body.replace(b"\n", b" ") + b"\n")
        reply = json.dumps({"ok": ok, "dup": False}).encode()
        self.send_response(200 if ok else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(OUT, "port.tmp"), "w") as fh:
    fh.write(str(server.server_address[1]))
os.replace(os.path.join(OUT, "port.tmp"), os.path.join(OUT, "port"))
server.serve_forever()
