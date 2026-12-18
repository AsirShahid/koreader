#!/bin/sh
# Headless check that a book Sync Books replaces in place keeps a full-size cover in Bookshelf (hero card and shelf),
# with the pinned Kinda and Bookshelf. Builds two EPUBs with large covers (v1, and a v2 with a new title and a
# description), then runs tools/crossplay/headless/booksync_cover_test.lua four times (phases a-d).
#   tools/crossplay/booksync/run_cover_e2e.sh [SHOTS]
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/bookshelf.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
SHOTS=$(cd "$SHOTS" && pwd)
H=$(mktemp -d "$CACHE/bookcovers.XXXXXX")
mkdir -p "$H/books/Cover Author" "$H/books/Second Author" "$H/v2"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H" <<'EOF'
import io, struct, sys, zipfile, zlib
H = sys.argv[1]

def png(w, h, seed):
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    rows = b"".join(b"\0" + bytes(((y // 90 * 41 + seed) % 256, (y // 45 * 13 + seed) % 256, 200)) * w for y in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b""))

def epub(path, title, author, cover, description=""):
    opf = ('<?xml version="1.0" encoding="utf-8"?>'
           '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
           f'<dc:identifier id="uid">urn:test:{title.lower().replace(" ", "-")}</dc:identifier>'
           f'<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language>'
           + (f'<dc:description>{description}</dc:description>' if description else '')
           + '<meta name="cover" content="cover-img"/></metadata><manifest>'
           '<item id="cover-img" href="cover.png" media-type="image/png"/>'
           '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
           '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
           '</manifest><spine toc="ncx"><itemref idref="ch1"/></spine></package>')
    ncx = ('<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
           f'<head/><docTitle><text>{title}</text></docTitle><navMap><navPoint id="n1" playOrder="1">'
           '<navLabel><text>One</text></navLabel><content src="ch1.xhtml"/></navPoint></navMap></ncx>')
    ch1 = ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head>'
           f'<title>{title}</title></head><body><h1>{title}</h1>'
           + "".join(f"<p>Paragraph {i} of {title}.</p>" for i in range(40)) + '</body></html>')
    container = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
                 '</rootfiles></container>')
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        for name, data in (("META-INF/container.xml", container), ("OEBPS/content.opf", opf),
                           ("OEBPS/toc.ncx", ncx), ("OEBPS/ch1.xhtml", ch1), ("OEBPS/cover.png", cover)):
            z.writestr(name, data, zipfile.ZIP_DEFLATED)

hero, shelf = png(1600, 2100, 17), png(1160, 1800, 99)
epub(f"{H}/books/Cover Author/Cover Test Hero.epub", "Cover Test Hero (9780000000001)", "Cover Author", hero)
epub(f"{H}/v2/hero.epub", "Cover Test Hero v2", "Cover Author", hero, "<p>A description added in v2.</p>")
epub(f"{H}/books/Second Author/Cover Test Shelf.epub", "Cover Test Shelf", "Second Author", shelf)
epub(f"{H}/v2/shelf.epub", "Cover Test Shelf", "Second Author", shelf, "<p>Also described in v2.</p>")
EOF
rc=0
for ph in a b c d; do
  COVER_PHASE=$ph BOOK_A="$H/books/Cover Author/Cover Test Hero.epub" BOOK_B="$H/books/Second Author/Cover Test Shelf.epub" \
  NEW_A="$H/v2/hero.epub" NEW_B="$H/v2/shelf.epub" \
  KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_HOME_DIR="$H" \
  KO_DISPLAY="${KO_DISPLAY:-:$(( 520 + $$ % 400 ))}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/booksync_cover_test.lua" "$SHOTS" 200 \
    > "$SHOTS/ko-$ph.log" 2>&1
  grep -E '^(CHECK|BOOKSYNC COVERS )' "$SHOTS/ko-$ph.log"
  grep -q "^BOOKSYNC COVERS $ph PASS" "$SHOTS/ko-$ph.log" || { rc=1; break; }
done
if [ $rc = 0 ]; then
  echo "BOOKSYNC COVERS PASS"
  rm -rf "$H"
else
  echo "BOOKSYNC COVERS FAIL"
  echo "KO_HOME kept at $H; logs at $SHOTS/ko-*.log"
fi
exit $rc
