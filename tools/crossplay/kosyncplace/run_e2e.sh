#!/bin/sh
# A pulled reading position goes back only when it is really further back (item 75), in headless KOReader.
#   tools/crossplay/kosyncplace/run_e2e.sh [SHOTS]
# The fixture EPUB's chapter headings are shaped like the Verta's A Court of Thorns and Roses (calibre):
# <h2 id="chN"><a id="page_N"></a><a href="...#chN">Chapter N</a></h2>, and the server answers with
# BookBridge's locator for chapter 11's file, "#_doc_fragment_10_ ch6".
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
rm -rf "$SHOTS"/*.sdr
python3 - "$SHOTS/Place Fixture.epub" <<'EOF'
import sys, zipfile
p = sys.argv[1]
n = 16
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="Text/part{i:04d}.html" media-type="application/xhtml+xml"/>' for i in range(n))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(n))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Place Fixture</dc:title><dc:identifier id="id">kosync-place</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(n):
        ch = i - 4  # spine 10 is "Chapter 6" with id ch6, as in the Verta's book
        head = f'<h2 class="h" id="ch{ch}"><a id="page_{40 + i}"></a><a href="part0002.html#ch{ch}">Chapter {ch}</a></h2>' if ch > 0 else f'<h1>Front {i}</h1>'
        body = "".join(f"<p>Chapter {ch} paragraph {k}: the quick brown fox jumps over the lazy dog, again and again, until the page is full of words.</p>" for k in range(45))
        z.writestr(f"OEBPS/Text/part{i:04d}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>p{i}</title></head><body>{head}{body}</body></html>')
EOF
KO_TEST_BOOK="$SHOTS/Place Fixture.epub" KO_DISPLAY="${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/kosync_place_test.lua" "$SHOTS" 120 > "$SHOTS/ko.log" 2>&1
grep -aE '^(CHECK|KOSYNC PLACE|HARNESS)' "$SHOTS/ko.log"
grep -aq '^KOSYNC PLACE PASS' "$SHOTS/ko.log"
