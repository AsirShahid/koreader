#!/usr/bin/env python3
"""Local test server for the download meter's headless test (meter_e2e_test.lua).

Serves, at a fixed slow rate so the meter has something to show:
  /inbox/manifest        a reader-inbox manifest with two books
  /book/<name>?kb=K      K KB with Content-Length at about 40 KB/s
  /slow.bin?kb=K         the same, for the shelf apps
  /feed/fast<N>.xml      an RSS feed with N posts, at once
  /feed/trickle.xml      chunked RSS, one post a second for 30 s (cut by the news budget)
  /stall                 headers, then nothing for 20 s
Run: slow_server.py PORT
"""
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

RATE_CHUNK = 4096
RATE_SLEEP = 0.1  # 4 KB every 100 ms, about 40 KB/s


def item(i):
    return (f"<item><title>Post {i}</title><link>http://127.0.0.1/post/{i}</link>"
            f"<guid>post-{i}</guid><pubDate>Thu, 10 Dec 2026 0{i % 10}:00:00 GMT</pubDate>"
            f"<description><![CDATA[<p>Body of post {i}. " + "Words words words. " * 40 + "</p>]]></description></item>")


def head(title):
    return f'<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>{title}</title><link>http://127.0.0.1/</link><description>d</description>'


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        sys.stderr.write("SERVER " + (format % args) + "\n")

    def slow_body(self, size, ctype="application/octet-stream"):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(size))
        self.end_headers()
        sent = 0
        while sent < size:
            n = min(RATE_CHUNK, size - sent)
            try:
                self.wfile.write(b"x" * n)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return
            sent += n
            time.sleep(RATE_SLEEP)

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        kb = int(q.get("kb", ["100"])[0])
        if u.path == "/inbox/manifest":
            body = ('{"v":1,"books":['
                    '{"id":"a","path":"Test/Slow One.epub","url":"/book/one?kb=200","bytes":204800,"title":"Slow One","author":"Tester"},'
                    '{"id":"b","path":"Test/Slow Two.epub","url":"/book/two?kb=120","bytes":122880,"title":"Slow Two"}'
                    ']}').encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif u.path.startswith("/book/") or u.path == "/slow.bin":
            self.slow_body(kb * 1024)
        elif u.path.startswith("/feed/fast"):
            n = int(u.path[len("/feed/fast"):].split(".")[0] or "3")
            body = (head(f"Fast {n}") + "".join(item(i) for i in range(n)) + "</channel></rss>").encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/rss+xml")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("ETag", f'"fast{n}"')
            self.end_headers()
            self.wfile.write(body)
        elif u.path == "/feed/trickle.xml":
            self.send_response(200)
            self.send_header("Content-Type", "application/rss+xml")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()

            def chunk(data):
                b = data.encode()
                self.wfile.write(b"%x\r\n%s\r\n" % (len(b), b))
                self.wfile.flush()
            try:
                chunk(head("Trickle"))
                for i in range(30):
                    chunk(item(100 + i))
                    time.sleep(1)
                chunk("</channel></rss>")
                self.wfile.write(b"0\r\n\r\n")
            except (BrokenPipeError, ConnectionResetError):
                return
        elif u.path == "/stall":
            self.send_response(200)
            self.send_header("Content-Length", "1000")
            self.end_headers()
            self.wfile.flush()
            time.sleep(20)
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()


if __name__ == "__main__":
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
