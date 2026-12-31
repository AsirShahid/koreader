#!/bin/sh
# The Kobo as the Verta's twin, end to end: a KOReader that says it is a Libra Colour, at its screen size, started
# five times on one KO_HOME (phases in tools/crossplay/headless/kobo_twin_test.lua).
#   a  as after the USB install: Kinda's home. The home screen is changed and a restart asked for.
#   b  Bookshelf: the Verta's shelves, grid and menu side; the other reader's history from a stub server; a book from
#      it opens at its place; a held page button and its note; the auto-rotate row and the accelerometer.
#   c  a book opens as the reader is held; the upper or right-hand page button is forward.
#   d  both page buttons together are the Home button the Libra does not have; held, they switch touch.
#   e  a stroke up from the bottom edge is that button too: a finger on the panel, in every orientation.
#   tools/crossplay/kobotwin/run_e2e.sh [SHOTS]
# KT_BOOKS=DIR KT_FEED=history.json: real books and a real answer instead of the fixtures.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(realpath -m "${1:-$(mktemp -d)}")
mkdir -p "$SHOTS"
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/kobotwin.XXXXXX")
mkdir -p "$H/books" "$H/plugins" "$H/patches" "$H/settings" "$H/srv"
cat > "$H/patches/2-a-fake-libra.lua" <<'LUA'
local Device = require("device")
Device.model = "Kobo_monza"
Device.hasGSensor = function() return true end
Device.toggleGSensor = function(_self, on) Device.test_gsensor = on end
LUA
PORT=${KT_PORT:-18131}
printf 'return { home_dir = "%s/books", crossplay = { books_dir = "%s/books", on_wifi = "off", on_wifi_news = false, send_log = false }, crossplay_core_note = true }\n' "$H" "$H" > "$H/settings.reader.lua"
printf 'return { settings = { custom_server = "http://127.0.0.1:%s", username = "t", userkey = "k", auto_sync = false } }\n' "$PORT" > "$H/settings/kosync.lua"
if [ -n "${KT_BOOKS:-}" ]; then
    cp -r "$KT_BOOKS/." "$H/books/"
    cp "$KT_FEED" "$H/srv/history.json"
else
    python3 - "$H" "$ROOT" <<'PY'
import hashlib, json, os, sys, time, zipfile
home = sys.argv[1]
def epub(path, title, author, n_ch):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(n_ch))
        spine = "".join(f'<itemref idref="c{i}"/>' for i in range(n_ch))
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:identifier id="id">{title}</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
        for i in range(n_ch):
            body = "".join(f"<p>Chapter {i+1}, paragraph {k}: the quick brown fox jumps over the lazy dog, again and again, until the page fills.</p>" for k in range(40))
            z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i+1}</h1>{body}</body></html>')
def pmd5(path):
    m = hashlib.md5()
    with open(path, "rb") as f:
        for i in range(-1, 11):
            f.seek(0 if i == -1 else 1024 << (2 * i)); s = f.read(1024)
            if not s: break
            m.update(s)
    return m.hexdigest()
now = int(time.time()); books = []
for n in range(8):
    rel = f"Author {n}/Fixture {n}.epub"; p = os.path.join(home, "books", rel); epub(p, f"Fixture {n}", f"Author {n}", 12)
    if n < 5:
        start = now - 86400 * (n + 1)
        books.append({"path": rel, "md5": pmd5(p), "keys": [pmd5(p)], "title": f"Server name {n}", "author": "x", "last": start + 600,
                      "pct": 0.44, "progress": "/body[1]/DocFragment[6]/body[1]/p[10]/text()[1].0", "status": "reading",
                      "pages": [[k + 1, 100, start + 20 * k, 20] for k in range(30)]})
books.append({"path": None, "md5": "d" * 32, "keys": ["d" * 32], "title": "News item", "author": "N/A", "last": now - 50, "pages": [[1, 1, now - 100, 50]]})
json.dump({"version": 1, "books": books}, open(os.path.join(home, "srv/history.json"), "w"))
PY
fi
python3 - "$PORT" "$H/srv/history.json" "$SHOTS/requests.log" > /dev/null 2>&1 <<'PY' &
import http.server, sys
class S(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, body, ctype="application/json"):
        self.send_response(200); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        open(sys.argv[3], "a").write("GET " + self.path.split("?")[0] + "\n")
        if self.path == "/inbox/history": return self.answer(open(sys.argv[2], "rb").read())
        if self.path.startswith("/api/v1/stats/sessions/export"): return self.answer(b"\n", "application/x-ndjson")
        if self.path.startswith("/api/v1/stats/activity/books"): return self.answer(b'{"books":[]}')
        self.send_response(404); self.end_headers()
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), S).serve_forever()
PY
SRV=$!
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
rc=0
for ph in ${KT_PHASES:-a b c d e}; do
    KO_EXTRA_PLUGINS="$EXTRA" KT_PHASE=$ph KT_REAL="${KT_BOOKS:+1}" KT_OPEN="${KT_OPEN:-Author 0/Fixture 0.epub}" KT_FEED_FILE="$H/srv/history.json" \
        KO_SCREEN_W=1264 KO_SCREEN_H=1680 KO_DISPLAY="${KO_DISPLAY:-:131}" KO_HOME_DIR="$H" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/kobo_twin_test.lua" "$SHOTS" 200 > "$SHOTS/phase-$ph.log" 2>&1
    grep -E '^CHECK' "$SHOTS/phase-$ph.log"
    grep -q "^KOBOTWIN $ph PASS" "$SHOTS/phase-$ph.log" || { rc=1; grep -E '^KOBOTWIN|lua:[0-9]+:' "$SHOTS/phase-$ph.log" | grep -v btmedia | head -8; }
    sleep 1
done
kill $SRV 2> /dev/null
cp "$H/settings/statistics.sqlite3" "$SHOTS/" 2> /dev/null
rm -rf "$H"
[ $rc -eq 0 ] && echo "KOBOTWIN E2E PASS" || echo "KOBOTWIN E2E FAIL"
exit $rc
