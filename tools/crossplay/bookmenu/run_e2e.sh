#!/bin/sh
# Bookshelf footer menus: with the start menu open, tapping a footer corner does what that button says
# (close, or open the other menu) instead of KOReader's bottom-left ToggleFrontlight
# (tools/crossplay/headless/bookshelf_corner_menu_test.lua).
# Run: tools/crossplay/bookmenu/run_e2e.sh SHOTS      (BOOKMENU E2E PASS)
# BOOKMENU_MUTANT=1 disables the corner hook; the tap checks must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/bookmenu.XXXXXX")
mkdir -p "$H/books"
# One short book, for the taps that come while a book is parked under the shelf.
python3 - "$H/books/Quick Taps.epub" <<'EOF' || { rm -rf "$H"; exit 1; }
import sys, zipfile
def doc(title, body):
    return ('<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>%s</title></head>'
            '<body>%s</body></html>' % (title, body))
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
               'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" '
               'media-type="application/oebps-package+xml"/></rootfiles></container>')
    z.writestr("content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">'
               '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Quick Taps</dc:title><dc:creator>Test</dc:creator>'
               '<dc:identifier id="id">bookmenu-quick-taps</dc:identifier><dc:language>en</dc:language></metadata>'
               '<manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest>'
               '<spine><itemref idref="a"/></spine></package>')
    z.writestr("a.xhtml", doc("Quick Taps", "<h1>Quick Taps</h1>" + "".join(
        "<p>Paragraph %d of a made-up book that only has to be open for a moment.</p>" % k for k in range(1, 60))))
EOF
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_HOME_DIR="$H" KO_DISPLAY=":${BOOKMENU_DISPLAY:-129}" \
    BOOKMENU_BOOK="$H/books/Quick Taps.epub" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/bookshelf_corner_menu_test.lua" "$SHOTS" 150 > "$SHOTS/ko.log" 2>&1
rc=0
grep -E '^(CHECK|BOOKMENU )' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rm -rf "$H"
grep -q "^BOOKMENU PASS" "$SHOTS/ko.log" || rc=1
if [ "${BOOKMENU_MUTANT:-}" = "1" ]; then
    if [ $rc -eq 0 ]; then echo "BOOKMENU MUTANT UNEXPECTEDLY PASSED"; exit 1; fi
    echo "BOOKMENU MUTANT FAILED AS EXPECTED"
    exit 0
fi
[ $rc -eq 0 ] && echo "BOOKMENU E2E PASS"
exit $rc
