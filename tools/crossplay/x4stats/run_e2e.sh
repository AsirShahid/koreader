#!/bin/sh
# X4 reading time into KOReader's statistics, end to end in headless KOReader.
#   tools/crossplay/x4stats/run_e2e.sh [SHOTS]            fixture book, stub server
#   X4_LIVE=1 X4_BOOKS="a.epub|b.epub" X4_SERVER=... X4_USER=... X4_KEY=<md5> tools/crossplay/x4stats/run_e2e.sh
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
# Absolute: the book path goes to KOReader, which runs from its own folder.
SHOTS=$(realpath -m "${1:-$(mktemp -d)}")
mkdir -p "$SHOTS"
# A rebuilt fixture has a new MD5; an old sidecar would keep the old one (KOReader caches it there).
rm -rf "$SHOTS"/*.sdr
if [ "${X4_LIVE:-0}" != 1 ]; then
    # A 40-chapter EPUB, so KOReader gives it a real page count.
    python3 - "$SHOTS/fixture.epub" <<'EOF'
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(40))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(40))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>X4 Stats Fixture</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id="id">x4stats-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(40):
        body = "".join(f"<p>Chapter {i} paragraph {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(40))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
EOF
    X4_BOOKS="$SHOTS/fixture.epub"
fi
X4_BOOKS="$X4_BOOKS" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/x4stats_test.lua" "$SHOTS" 300 >"$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|RESULT|LIVE|X4STATS|HARNESS)' "$SHOTS/ko.log"
grep -q '^X4STATS PASS' "$SHOTS/ko.log"
