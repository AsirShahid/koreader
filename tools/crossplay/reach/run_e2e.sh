#!/bin/sh
# How many taps away the often-used CrossPlay things are: Settings > Tools in the Library and in a book, Kinda's
# Settings list, CrossPlay's list, the dispatcher actions and Bookshelf's ☰ shortcuts.
#   tools/crossplay/reach/run_e2e.sh [SHOTS]
# One headless KOReader start at the Verta's size, Bookshelf + Kinda's reading menus (tools/crossplay/headless/reach_test.lua).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/reach.XXXXXX")
mkdir -p "$H/books"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
def epub(path, title, ident):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>CrossPlay Tests</dc:creator><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="c0" href="c0.html" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c0"/></spine></package>')
        body = "".join(f"<p>Paragraph {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(60))
        z.writestr("OEBPS/c0.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head><body><h1>x</h1>{body}</body></html>')
epub(os.path.join(out, "Reach Fixture.epub"), "Reach Fixture", "reach-0")
for n in range(5):
    epub(os.path.join(out, f"Filler {n+1:02d}.epub"), f"Filler {n+1:02d}", f"reach-f{n}")
EOF
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" REACH_BOOK="$H/books/Reach Fixture.epub" KO_DISPLAY=":${REACH_DISPLAY:-99}" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/reach_test.lua" "$SHOTS" 150 > "$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|REACH)' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rm -rf "$H"
grep -q "^REACH PASS" "$SHOTS/ko.log" && echo "REACH E2E PASS" || { echo "REACH E2E FAIL"; exit 1; }
