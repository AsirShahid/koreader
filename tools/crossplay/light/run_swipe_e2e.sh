#!/bin/sh
# Edge swipes for warmth (right edge) and brightness (left edge) in a book, with Kinda installed.
# Run: tools/crossplay/light/run_swipe_e2e.sh SHOTS_DIR      (LIGHT_NO_KINDA=1: without Kinda)
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:?shots dir}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/kinda.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/light.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
with zipfile.ZipFile(os.path.join(sys.argv[1], "Light Fixture.epub"), "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    z.writestr("c.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Light Fixture</dc:title><dc:identifier id="id">light-fx</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="t" href="t.html" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
    z.writestr("t.html", '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "".join(f"<p>Paragraph {i}, long enough to wrap across a few lines of text on the page.</p>" for i in range(200)) + "</body></html>")
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
[ -n "${LIGHT_NO_KINDA:-}" ] && EXTRA=""
KO_EXTRA_PLUGINS="$EXTRA" LIGHT_BOOK="$H/books/Light Fixture.epub" KO_HOME_DIR="$H" KO_DISPLAY=":$(( 500 + $$ % 400 ))" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/light_swipe_test.lua" "$SHOTS" 120 > "$SHOTS/light-swipe.log" 2>&1
grep -E '^(CHECK|INFO|LIGHT SWIPE)' "$SHOTS/light-swipe.log"
rm -rf "$H"
grep -q '^LIGHT SWIPE PASS' "$SHOTS/light-swipe.log"
