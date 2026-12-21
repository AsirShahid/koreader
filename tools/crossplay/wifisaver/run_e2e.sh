#!/bin/sh
# Wi-Fi off when not in use, in headless KOReader with a book open.
#   tools/crossplay/wifisaver/run_e2e.sh [SHOTS]        WIFI_OLD=1 runs with the switch off, which must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
rm -rf "$SHOTS"/*.sdr
    python3 - "$SHOTS/book.epub" <<'EOF'
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(40))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(40))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Wi-Fi Saver Fixture</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id="id">x4stats-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(40):
        body = "".join(f"<p>Chapter {i} paragraph {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(40))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
EOF
WIFI_BOOK="$SHOTS/book.epub" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/wifisaver_test.lua" "$SHOTS" 90 >"$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|WIFISAVER|HARNESS)' "$SHOTS/ko.log"
grep -q '^WIFISAVER PASS' "$SHOTS/ko.log"
