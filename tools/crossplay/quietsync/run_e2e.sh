#!/bin/sh
# Automatic Progress sync while Wi-Fi is off: no box, no blocking connect (headless KOReader).
#   tools/crossplay/quietsync/run_e2e.sh [SHOTS]        QUIET_OLD=1 checks a legacy quiet_sync=false setting.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
rm -f "$SHOTS/netagent.calls"
# A rebuilt fixture has a new MD5; an old sidecar would keep the old one (KOReader caches it there).
rm -rf "$SHOTS"/*.sdr
    # A 40-chapter EPUB, so KOReader gives it a real page count.
    python3 - "$SHOTS/book.epub" <<'EOF'
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(40))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(40))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Quiet Sync Fixture</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id="id">x4stats-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(40):
        body = "".join(f"<p>Chapter {i} paragraph {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(40))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
EOF
QUIET_BOOK="$SHOTS/book.epub" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/quietsync_test.lua" "$SHOTS" 120 >"$SHOTS/ko.log" 2>&1
grep -aE '^(CHECK|QUIET|HARNESS)' "$SHOTS/ko.log"
grep -aq '^QUIET PASS' "$SHOTS/ko.log"
