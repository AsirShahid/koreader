#!/usr/bin/env python3
"""A tiny stand-in for the CrossPlay read-later bridge (https://read.ma-r-s.com), for UI tests only.

Speaks the device protocol of server/read-bridge (pair/start, pair/poll, pair/abandon, sync,
sync/status, article) with fixture articles, no Instapaper account and no network. Standard library only.

    python3 fake_bridge.py <port>

Test controls (not part of the real protocol):
    GET /test/claim?username=NAME   a human "signed in and typed the code": the next poll delivers a token
    GET /test/state                 JSON of what the device sent (have, archive, progress, abandons)
    GET /test/quit                  stop
"""
import json
import hashlib
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN = "devtok-fixture-0123456789"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18117

PARA = (
    "The quick brown fox jumps over the lazy dog while the afternoon light moves slowly across the "
    "kitchen table, and somebody in the next room is reading the newspaper aloud to nobody at all. "
    "It is the kind of ordinary scene that a long essay can hang a whole argument on."
)


def article_text(n, paragraphs):
    out = ["Article %d. This is the opening line of a fixture article." % n]
    for i in range(paragraphs):
        out.append("Paragraph %d of article %d. %s" % (i + 1, n, PARA))
    out.append("- A list item that closes article %d" % n)
    return "\n\n".join(out)


# id, title, domain, savedAt, paragraphs, renderable
ARTICLES = [
    (9001, "A long read about kitchen tables and afternoon light", "example.com", 1790000500, 14, True),
    (9002, "Short note", "notes.example.org", 1790000400, 2, True),
    (9003, "Another medium-sized essay on newspapers read aloud in empty rooms", "essays.example.net", 1790000300, 7, True),
    (9004, "A page in another script", "intl.example.jp", 1790000200, 3, False),
    (9005, "Fifth article", "example.com", 1790000100, 4, True),
]
FAILED = [{"id": 9999, "why": "Instapaper has no text version of that page."}]

state = {
    "paired": False, "claimed": None, "polls": 0, "abandons": [], "syncs": [], "archived": [],
    "progress": {}, "pair_starts": 0, "downloads": [], "code": "K7QP2XWM",
}
archived_ids = set()
jobs = {}
lock = threading.Lock()


def sha_of(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def texts():
    return {a[0]: article_text(a[0] % 100, a[4]) for a in ARTICLES}


TEXTS = texts()


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):  # noqa: A002
        sys.stderr.write("fake_bridge: " + format % args + "\n")

    def send(self, status, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else (body if isinstance(body, str) else json.dumps(body)).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authed(self):
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            self.send(401, {"error": "This reader is not paired."})
            return False
        return True

    def body_json(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            return json.loads(raw or b"{}")
        except ValueError:
            return None

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        with lock:
            if u.path == "/healthz":
                return self.send(200, {"ok": True})
            if u.path == "/test/claim":
                state["claimed"] = q.get("username", ["reader@example.com"])[0]
                return self.send(200, {"ok": True})
            if u.path == "/test/state":
                return self.send(200, state)
            if u.path == "/test/quit":
                self.send(200, {"ok": True})
                threading.Thread(target=lambda: (time.sleep(0.2), os._exit(0)), daemon=True).start()
                return
            if u.path == "/api/pair/poll":
                state["polls"] += 1
                if q.get("pollToken", [""])[0] != "poll-fixture":
                    return self.send(410, {"error": "That code expired. Ask for a fresh one."})
                if state["claimed"] is None:
                    return self.send(200, {"pending": True})
                state["paired"] = True
                return self.send(200, {"pending": False, "deviceToken": TOKEN, "username": state["claimed"]})
            if u.path == "/api/sync/status":
                if not self.authed():
                    return
                job = jobs.get(q.get("job", [""])[0])
                if job is None:
                    return self.send(200, {"status": "error", "message": "The bridge restarted mid-sync. Nothing was lost; sync again."})
                job["polls"] += 1
                if job["polls"] < 2:
                    return self.send(200, {"status": "running"})
                return self.send(200, {"status": "done", "summary": job["summary"]})
            if u.path.startswith("/api/article/"):
                if not self.authed():
                    return
                parts = u.path.split("/")
                try:
                    aid = int(parts[3])
                except (ValueError, IndexError):
                    return self.send(404, {"error": "That article is not on the bridge."})
                state["downloads"].append(aid)
                if aid not in TEXTS:
                    return self.send(404, {"error": "That article is not on the bridge."})
                return self.send(200, TEXTS[aid].encode(), "text/plain; charset=utf-8")
        self.send(404, {"error": "not found"})

    def do_POST(self):
        u = urlparse(self.path)
        body = self.body_json()
        with lock:
            if u.path == "/api/pair/start":
                state["pair_starts"] += 1
                state["claimed"] = None
                return self.send(200, {"code": state["code"], "pollToken": "poll-fixture"})
            if u.path == "/api/pair/abandon":
                state["abandons"].append(body)
                return self.send(200, {"ok": True})
            if u.path == "/api/sync":
                if not self.authed():
                    return
                if not isinstance(body, dict):
                    return self.send(400, {"error": "Malformed sync payload."})
                have = {h["id"]: h for h in body.get("have", [])}
                state["syncs"].append(body)
                confirmed = []
                for aid in body.get("archive", []):
                    archived_ids.add(aid)
                    confirmed.append(aid)
                    state["archived"].append(aid)
                for h in body.get("have", []):
                    if "progress" in h:
                        state["progress"][str(h["id"])] = {"progress": h["progress"], "at": h.get("progressAt")}
                arts = []
                delete_ids = [aid for aid in have if aid in archived_ids]
                for (aid, title, domain, saved, paras, renderable) in ARTICLES:
                    if aid in archived_ids or aid in have:
                        continue
                    text = TEXTS[aid]
                    arts.append({
                        "id": aid, "hash": "H%dabcdef" % aid, "sha": sha_of(text), "title": title,
                        "url": "https://%s/%d" % (domain, aid), "domain": domain, "savedAt": saved,
                        "progress": 0.0, "progressAt": 0, "bytes": len(text.encode()),
                        "words": len(text.split()), "minutes": max(1, len(text.split()) // 220),
                        "renderable": renderable,
                    })
                summary = {
                    "articles": arts, "deleteIds": [d for d in delete_ids if d not in confirmed],
                    "archived": confirmed, "failed": FAILED if not have else [],
                    "unread": len(ARTICLES), "withheld": 0,
                }
                jid = "job-%d" % (len(jobs) + 1)
                jobs[jid] = {"polls": 0, "summary": summary}
                return self.send(200, {"job": jid})
        self.send(404, {"error": "not found"})


def main():
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    watchdog = threading.Timer(290, lambda: os._exit(0))   # never outlive a test run
    watchdog.daemon = True
    watchdog.start()
    srv.serve_forever()


if __name__ == "__main__":
    main()
