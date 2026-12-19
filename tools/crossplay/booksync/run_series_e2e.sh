#!/bin/sh
# Headless check that every book of a series Sync Books replaces comes back in its Bookshelf series stack, when the
# read after the swap is cut short, when KOReader restarts before it ends, and when an older version left books
# unread (the start sweep). Builds SAGA_N series-tagged EPUBs in three versions, then runs
# tools/crossplay/headless/booksync_series_test.lua seven times (phases a-g).
#   tools/crossplay/booksync/run_series_e2e.sh [SHOTS]
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
N=${SAGA_N:-24}
[ -d "$TP/bookshelf.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
SHOTS=$(cd "$SHOTS" && pwd)
H=$(mktemp -d "$CACHE/bookseries.XXXXXX")
mkdir -p "$H/books/Saga Author" "$H/versions"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H" "$N" <<'EOF'
import os, sys, zipfile
H, N = sys.argv[1], int(sys.argv[2])

def epub(path, i, version):
    title = f"Saga Book {i:02d}"
    desc = "" if version == "v1" else f"<dc:description>&lt;p&gt;Blurb {version} for book {i}.&lt;/p&gt;</dc:description>"
    opf = ('<?xml version="1.0" encoding="utf-8"?>'
           '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">'
           f'<dc:identifier id="uid">urn:test:saga-{i}</dc:identifier>'
           f'<dc:title>{title}</dc:title><dc:creator>Saga Author</dc:creator><dc:language>en</dc:language>{desc}'
           f'<meta name="calibre:series" content="Test Saga"/><meta name="calibre:series_index" content="{i}"/>'
           '</metadata><manifest>'
           '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
           '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
           '</manifest><spine toc="ncx"><itemref idref="ch1"/></spine></package>')
    ncx = ('<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
           f'<head/><docTitle><text>{title}</text></docTitle><navMap><navPoint id="n1" playOrder="1">'
           '<navLabel><text>One</text></navLabel><content src="ch1.xhtml"/></navPoint></navMap></ncx>')
    # Long enough that a read of all N takes a few seconds, so a kill 0.3 s in lands mid-run.
    ch1 = ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head>'
           f'<title>{title}</title></head><body><h1>{title}</h1>'
           + "".join(f"<p>Paragraph {k} of {title}, {version}. " + "Words to lay out. " * 30 + "</p>" for k in range(400))
           + '</body></html>')
    container = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
                 '</rootfiles></container>')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        for name, data in (("META-INF/container.xml", container), ("OEBPS/content.opf", opf),
                           ("OEBPS/toc.ncx", ncx), ("OEBPS/ch1.xhtml", ch1)):
            z.writestr(name, data, zipfile.ZIP_DEFLATED)

for i in range(1, N + 1):
    epub(f"{H}/books/Saga Author/Saga Book {i:02d}/Saga Book {i:02d} - Saga Author.epub", i, "v1")
    for v in ("v2", "v3"):
        epub(f"{H}/versions/{v}/{i:02d}.epub", i, v)
EOF
rc=0
for ph in a b c d e f g; do
  SERIES_PHASE=$ph SAGA_DIR="$H/books/Saga Author" SAGA_VERSIONS="$H/versions" SAGA_N=$N \
  KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_HOME_DIR="$H" \
  KO_DISPLAY="${KO_DISPLAY:-:$(( 520 + $$ % 400 ))}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/booksync_series_test.lua" "$SHOTS" 200 \
    > "$SHOTS/ko-$ph.log" 2>&1
  grep -E '^(CHECK|BOOKSYNC SERIES )' "$SHOTS/ko-$ph.log"
  grep -q "^BOOKSYNC SERIES $ph PASS" "$SHOTS/ko-$ph.log" || { rc=1; break; }
done
# The check line was logged by the run itself (not only by the test's own call): the server's watch reads it.
if [ $rc = 0 ]; then
  if grep -q "CrossPlay LIBRARY: $N book file(s) in the books folder, $N read, 0 unread, 0 unreadable; series: Test Saga=$N" \
      "$SHOTS/ko-e.log" "$SHOTS/ko-g.log"; then
    echo "CHECK the re-read runs logged the library check line                             PASS"
  else
    echo "CHECK the re-read runs logged the library check line                             FAIL"
    grep -h "CrossPlay LIBRARY" "$SHOTS"/ko-*.log | head -3
    rc=1
  fi
fi
if [ $rc = 0 ]; then
  echo "BOOKSYNC SERIES PASS"
  rm -rf "$H"
else
  echo "BOOKSYNC SERIES FAIL"
  echo "KO_HOME kept at $H; logs at $SHOTS/ko-*.log"
fi
exit $rc
