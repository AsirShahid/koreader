#!/bin/sh
# Recently read lists books only, Before you go's X after a finished book, and the page buttons at the end of a
# book (headless KOReader at the Verta's size, Kinda installed): tools/crossplay/headless/books_test.lua, three
# starts on one KO_HOME.
#   tools/crossplay/books/run_e2e.sh [SHOTS_DIR]
# BOOKS_OLD_PLUGINS="<dir>/crossplay.koplugin <dir>/shelf.koplugin": use those instead (0.3.10's: the test
# then expects the old behaviour, so a passing run with them shows the checks can tell old from new).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/books.XXXXXX")
H=$(cd "$H" && pwd -P)
mkdir -p "$H/books" "$H/news/xkcd.com" "$H/news/HOOPS Feed"
python3 - "$H" <<'PY'
import sys, zipfile, os, time
h = sys.argv[1]
def epub(path, title, ident, paras=200):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("c.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>CrossPlay Tests</dc:creator><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="t" href="t.html" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
        z.writestr("t.html", '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "".join(f"<p>Paragraph {i} of {title}, long enough to wrap across a few lines of text on the page.</p>" for i in range(paras)) + "</body></html>")
books = [os.path.join(h, "books", f"Book {n}.epub") for n in "ABC"]
for n, p in zip("ABC", books):
    epub(p, f"Book {n}", f"books-{n}")
xkcd = os.path.join(h, "news", "xkcd.com", "24-12-12_10-00_Holes.epub")
hoops = os.path.join(h, "news", "HOOPS Feed", "24-12-12_09-00_Desk notes.epub")
epub(xkcd, "Holes", "post-xkcd", 6)
epub(hoops, "Desk notes", "post-hoops", 6)
now = int(time.time())
# newest first: the xkcd post, a HOOPS post, then Book B, Book A (C has never been opened)
rows = [(now - 600, xkcd), (now - 900, hoops), (now - 3000, books[1]), (now - 9000, books[0])]
with open(os.path.join(h, "history.lua"), "w") as f:
    f.write("return {\n" + "".join(f'    {{ ["time"] = {t}, ["file"] = "{p}" }},\n' for t, p in rows) + "}\n")
with open(os.path.join(h, "settings.reader.lua"), "w") as f:
    f.write(f'return {{ ["home_dir"] = "{h}/books", ["lastfile"] = "{xkcd}" }}\n')
PY
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin ${BOOKS_OLD_PLUGINS:-}"
OLD=0; [ -n "${BOOKS_OLD_PLUGINS:-}" ] && OLD=1
D0=${BOOKS_DISPLAY:-$(( 600 + $$ % 300 ))}
rc=0
for ph in history byg keys; do
    KO_EXTRA_PLUGINS="$EXTRA" BOOKS_PHASE=$ph BOOKS_OLD=$OLD BOOKS_DIR="$H/books" BOOKS_NEWS="$H/news" \
        KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/books_test.lua" "$SHOTS" 150 > "$SHOTS/phase-$ph.log" 2>&1
    grep -E '^(CHECK|BOOKS )' "$SHOTS/phase-$ph.log"
    grep -h "CrossPlay BOOKS" "$SHOTS/phase-$ph.log" | sed "s/^/phase $ph LOG: /"
    grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/phase-$ph.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/phase $ph ERR: /"
    grep -q "^BOOKS $ph PASS" "$SHOTS/phase-$ph.log" || rc=1
    sleep 1
done
rm -rf "$H"
[ $rc -eq 0 ] && echo "BOOKS E2E PASS" || echo "BOOKS E2E FAIL"
exit $rc
