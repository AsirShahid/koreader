#!/bin/sh
# Front-light, warmth and brightness toasts on a PocketBook: why they stayed until the next touch, and that they
# now clear by themselves (the driver's refresh modes, KOReader's auto-standby plugin over a model of InkView's
# idle suspend, in the library and in a book). Not Kinda: the edge swipes with Kinda are run_swipe_e2e.sh.
# Run: tools/crossplay/light/run_toast_e2e.sh SHOTS_DIR      (KO_DISPLAY=:N picks the Xvfb display)
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:?shots dir}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/light.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H/books" <<'PY'
import sys, zipfile, os
with zipfile.ZipFile(os.path.join(sys.argv[1], "Toast Fixture.epub"), "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    z.writestr("c.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Toast Fixture</dc:title><dc:identifier id="id">toast-fx</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="t" href="t.html" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
    z.writestr("t.html", '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "".join(f"<p>Paragraph {i}, long enough to wrap across a few lines of text on the page.</p>" for i in range(200)) + "</body></html>")
PY
LIGHT_BOOK="$H/books/Toast Fixture.epub" KO_HOME_DIR="$H" KO_DISPLAY="${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/light_toast_test.lua" "$SHOTS" 150 > "$SHOTS/light-toast.log" 2>&1
grep -E '^(CHECK|INFO|LIGHT TOAST|HARNESS)' "$SHOTS/light-toast.log"
rm -rf "$H"
grep -q '^LIGHT TOAST PASS' "$SHOTS/light-toast.log"
