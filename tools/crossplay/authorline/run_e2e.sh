#!/bin/sh
# The home screen's book card has the author the first time it is drawn after a book KOReader had never read into
# its library (item 149; CrossPlay:reindexOpened in plugins/crossplay.koplugin/main.lua).
#   tools/crossplay/authorline/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test sets
# "Bookshelf + Kinda's reading menus", then tools/crossplay/headless/author_line_test.lua starts on the same KO_HOME
# with an article under AMBOSS/ (author AMBOSS; public-domain text, never a real AMBOSS book) and a novel.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/authorline.XXXXXX")
mkdir -p "$H/books/xkcd/img" "$H/books/AMBOSS"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks "Where are your books?" unless a home folder is set
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
# The hybrid test's fixture books (its python block, verbatim).
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
python3 - "$H/books" <<'EOF' || { rm -rf "$H"; exit 1; }
import sys, zipfile, pathlib
root = pathlib.Path(sys.argv[1])
import struct, zlib
def png(w, h):  # a plain cover
    raw = b"".join(b"\0" + bytes((40, 90 + y * 100 // h, 60)) * w for y in range(h))
    part = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(raw)) + part(b"IEND", b"")
def epub(path, title, author, paragraph):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language><dc:identifier id="id">authorline-{title}</dc:identifier><meta name="cover" content="cov"/></metadata><manifest><item id="cov" href="cover.png" media-type="image/png"/><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>')
        z.writestr("OEBPS/cover.png", png(1000, 1500))
        z.writestr("OEBPS/c.xhtml", f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1>{("<p>" + paragraph + "</p>") * 30}</body></html>')
# Gray's Anatomy (1918) and Pride and Prejudice (1813), both public domain.
epub(root / "AMBOSS" / "The Heart.epub", "The Heart", "AMBOSS", "The heart is a hollow muscular organ of a somewhat conical form; it lies between the lungs in the middle mediastinum and is enclosed in the pericardium.")
epub(root / "AMBOSS" / "The Lungs.epub", "The Lungs", "AMBOSS", "The lungs are the essential organs of respiration; they are two in number, placed one on either side within the thorax.")
epub(root / "Pride and Prejudice.epub", "Pride and Prejudice", "Jane Austen", "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.")
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${AUTHORLINE_DISPLAY:-161}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "AUTHOR LINE FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" AUTHORLINE_ARTICLE="$H/books/AMBOSS/The Heart.epub" AUTHORLINE_SYNCED="$H/books/AMBOSS/The Lungs.epub" AUTHORLINE_NOVEL="$H/books/Pride and Prejudice.epub" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/author_line_test.lua" "$SHOTS" 200 > "$SHOTS/authorline.log" 2>&1
grep -E '^CHECK' "$SHOTS/authorline.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/authorline.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "CrossPlay REINDEX: the open book has no book info yet" "$SHOTS/authorline.log" && echo "CHECK the log says the open book was queued                                             PASS" \
    || { echo "CHECK the log says the open book was queued                                             FAIL"; rc=1; }
grep -q "^AUTHOR LINE PASS" "$SHOTS/authorline.log" || { rc=1; grep -E '^AUTHOR LINE' "$SHOTS/authorline.log" || echo "AUTHOR LINE FAIL no verdict"; }
[ $rc -eq 0 ] && echo "AUTHOR LINE E2E PASS"
rm -rf "$H"
exit $rc
