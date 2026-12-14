#!/bin/sh
# Sync everything (crossplay_syncall.lua) end to end in headless KOReader, with Bookshelf linked in for its
# start-menu row. Stub server in the test itself (the shared crossplay_net table).
#   tools/crossplay/syncall/run_e2e.sh [SHOTS]
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS"
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/bookshelf.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 \
    || { cat "$SHOTS/thirdparty.log"; exit 1; }
# A small real EPUB for the run inside a book (position up, newer one down).
python3 - "$SHOTS/Sync Fixture.epub" <<'EOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(6))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(6))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Sync Fixture</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id="id">sync-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(6):
        body = "".join(f"<p>Chapter {i} paragraph {k}: the quick brown fox jumps over the lazy dog.</p>" for k in range(30))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
EOF
KO_TEST_BOOK="$SHOTS/Sync Fixture.epub" KO_EXTRA_PLUGINS="$TP/bookshelf.koplugin" KO_DISPLAY="${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/sync_all_test.lua" "$SHOTS" 240 > "$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|SYNCALL)' "$SHOTS/ko.log"
grep -q '^SYNCALL PASS' "$SHOTS/ko.log"
