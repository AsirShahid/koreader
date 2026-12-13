#!/usr/bin/env python3
"""Local stateful EPUB server for tools/crossplay/headless/booksync_test.lua.

Generates real, valid EPUBs on the fly with configurable calibre:series metadata so the headless
KOReader test can exercise BookInfoManager + Bookshelf series stacks, in-place replacement with
progress preservation, checksum-mismatch rejection, and background Wi-Fi sync.

Control routes (POST/GET):
  /ctl/phase?name=v1|v2_corrupt|v2|v3
  /ctl/counts   -> JSON { downloads: { book_id: count }, manifests: count }
"""
import hashlib
import io
import json
import sys
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ZIP_TIME = (2020, 1, 1, 0, 0, 0)


def make_epub(title, author, series, series_index, body_text, pad=""):
    uid = f"urn:test:{title.lower().replace(' ', '-')}"
    meta_series = ""
    if series:
        meta_series = (
            f'<meta name="calibre:series" content="{series}"/>'
            f'<meta name="calibre:series_index" content="{series_index}"/>'
        )
    opf = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        f'<dc:identifier id="uid">{uid}</dc:identifier>'
        f'<dc:title>{title}</dc:title>'
        f'<dc:creator>{author}</dc:creator>'
        '<dc:language>en</dc:language>'
        f'{meta_series}'
        '</metadata>'
        '<manifest>'
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
        '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest>'
        '<spine toc="ncx"><itemref idref="ch1"/></spine>'
        '</package>'
    )
    ncx = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        f'<head><meta name="dtb:uid" content="{uid}"/></head>'
        f'<docTitle><text>{title}</text></docTitle>'
        '<navMap><navPoint id="n1" playOrder="1">'
        '<navLabel><text>Chapter 1</text></navLabel><content src="ch1.xhtml"/>'
        '</navPoint></navMap></ncx>'
    )
    ch1 = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
        f'<title>{title}</title></head><body>'
        f'<h1>{title}</h1>'
        + "".join(f"<p>Paragraph {i}: {body_text}</p>" for i in range(1, 25))
        + (f"<!-- {pad} -->" if pad else "")
        + '</body></html>'
    )
    container = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
        '</rootfiles></container>'
    )
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        def put(name, data, method=zipfile.ZIP_DEFLATED):
            info = zipfile.ZipInfo(name, ZIP_TIME)
            info.compress_type = method
            z.writestr(info, data.encode("utf-8"))
        put("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        put("META-INF/container.xml", container)
        put("OEBPS/content.opf", opf)
        put("OEBPS/toc.ncx", ncx)
        put("OEBPS/ch1.xhtml", ch1)
    return buf.getvalue()


COLOUR_V1 = make_epub(
    "The Colour of Magic", "Terry Pratchett", "Discworld", "1",
    "In a distant and second-hand set of dimensions, the Great A'Tuin swims.",
)
COLOUR_V2 = make_epub(
    "The Colour of Magic", "Terry Pratchett", "Discworld", "1",
    "In a distant and second-hand set of dimensions, the Great A'Tuin swims.",
    pad="retagged-edition-v2",
)
HERO_V1 = make_epub(
    "The Last Hero", "Terry Pratchett", "Discworld (Rincewind Series)", "7",
    "Cohen the Barbarian climbs Cori Celesti to return fire to the gods.",
)
HERO_V2 = make_epub(
    "The Last Hero", "Terry Pratchett", "Discworld", "27",
    "Cohen the Barbarian climbs Cori Celesti to return fire to the gods.",
)
EQUAL_V1 = make_epub(
    "Equal Rites", "Terry Pratchett", "Discworld", "3",
    "Drum Billet passes his wizard staff to Eskarina Smith.",
)

CURRENT_PHASE = "v1"
MANIFEST_COUNT = 0
DOWNLOAD_COUNTS: dict[str, int] = {}


def current_books():
    ph = CURRENT_PHASE
    colour = COLOUR_V2 if ph == "v3" else COLOUR_V1
    hero = HERO_V1 if ph == "v1" else HERO_V2
    books = [
        {
            "id": "colour",
            "path": "Terry Pratchett/The Colour of Magic.epub",
            "url": "/inbox/book/colour",
            "title": "The Colour of Magic",
            "author": "Terry Pratchett",
            "data": colour,
            "corrupt": False,
        },
        {
            "id": "hero",
            "path": "Terry Pratchett/The Last Hero.epub",
            "url": "/inbox/book/hero",
            "title": "The Last Hero",
            "author": "Terry Pratchett",
            "data": hero,
            "corrupt": ph == "v2_corrupt",
        },
    ]
    if ph == "v3":
        books.append({
            "id": "equal",
            "path": "Terry Pratchett/Equal Rites.epub",
            "url": "/inbox/book/equal",
            "title": "Equal Rites",
            "author": "Terry Pratchett",
            "data": EQUAL_V1,
            "corrupt": False,
        })
    return books


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        sys.stderr.write("BS_SERVER " + (format % args) + "\n")

    def send_bytes(self, code, data, ctype="application/octet-stream"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        global CURRENT_PHASE, MANIFEST_COUNT
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path == "/ctl/phase":
            CURRENT_PHASE = (q.get("name") or ["v1"])[0]
            self.send_bytes(200, json.dumps({"phase": CURRENT_PHASE}).encode(), "application/json")
            return
        if u.path == "/ctl/counts":
            self.send_bytes(
                200,
                json.dumps({"manifests": MANIFEST_COUNT, "downloads": DOWNLOAD_COUNTS}).encode(),
                "application/json",
            )
            return
        if u.path == "/inbox/manifest":
            MANIFEST_COUNT += 1
            out = []
            for b in current_books():
                out.append({
                    "id": b["id"],
                    "path": b["path"],
                    "url": b["url"],
                    "bytes": len(b["data"]),
                    "sha256": hashlib.sha256(b["data"]).hexdigest(),
                    "title": b["title"],
                    "author": b["author"],
                })
            body = json.dumps({"v": 1, "books": out}, separators=(",", ":")).encode()
            self.send_bytes(200, body, "application/json")
            return
        if u.path.startswith("/inbox/book/"):
            bid = u.path[len("/inbox/book/"):]
            for b in current_books():
                if b["id"] == bid:
                    DOWNLOAD_COUNTS[bid] = DOWNLOAD_COUNTS.get(bid, 0) + 1
                    data = b["data"]
                    if b["corrupt"]:
                        # Same byte length as advertised, different bytes -> must fail sha256 check!
                        data = bytes([(x ^ 0xFF) if i == len(data) // 2 else x for i, x in enumerate(data)])
                    self.send_bytes(200, data, "application/epub+zip")
                    return
            self.send_bytes(404, b"not found")
            return
        self.send_bytes(404, b"not found")


if __name__ == "__main__":
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
