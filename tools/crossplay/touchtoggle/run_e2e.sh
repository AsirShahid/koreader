#!/bin/sh
# Toggle touch screen (buttonshortcuts) in headless KOReader at the Verta's size, with a 12-chapter book open.
#   tools/crossplay/touchtoggle/run_e2e.sh [SHOTS]
# KO_DISPLAY picks the Xvfb display. TOUCH_OLD_BUTTONS=<dir>: use that buttonshortcuts.koplugin instead (the base
# commit's, to see that the single-press checks pass there too and the new ones fail).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(mkdir -p "${1:-$(mktemp -d)}" && cd "${1:-.}" && pwd)
rm -rf "$SHOTS"/*.sdr
python3 - "$SHOTS/book.epub" <<'PY'
import sys, zipfile
p = sys.argv[1]
n_ch, paras = 12, 45
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(n_ch))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(n_ch))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Touch Fixture</dc:title><dc:creator>CrossPlay Tests</dc:creator><dc:identifier id="id">touch-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{items}</manifest><spine toc="ncx">{spine}</spine></package>')
    pts = "".join(f'<navPoint id="n{i}" playOrder="{i+1}"><navLabel><text>Chapter {i+1}</text></navLabel><content src="c{i}.html"/></navPoint>' for i in range(n_ch))
    z.writestr("OEBPS/toc.ncx", f'<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="touch-fixture"/></head><docTitle><text>Touch Fixture</text></docTitle><navMap>{pts}</navMap></ncx>')
    for i in range(n_ch):
        body = "".join(f"<p>Chapter {i+1}, paragraph {k}: the quick brown fox jumps over the lazy dog, again and again, until the page fills.</p>" for k in range(paras))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i+1}</h1>{body}</body></html>')
PY
KO_TEST_BOOK="$SHOTS/book.epub" KO_EXTRA_PLUGINS="${TOUCH_OLD_BUTTONS:-}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/touch_toggle_test.lua" "$SHOTS" 120 >"$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|BENCH|TOUCH TOGGLE|HARNESS)' "$SHOTS/ko.log"
grep -q '^TOUCH TOGGLE PASS' "$SHOTS/ko.log"
