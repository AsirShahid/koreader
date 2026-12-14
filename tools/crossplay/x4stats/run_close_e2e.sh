#!/bin/sh
# A book the X4 import waited for gets its X4 time when it is closed (tools/crossplay/headless/x4stats_close_test.lua).
# Run: tools/crossplay/x4stats/run_close_e2e.sh SHOTS      (X4_OLD_CROSSPLAY=<dir>: that crossplay.koplugin instead)
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(realpath -m "${1:?shots dir}")
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/x4close.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
def epub(path, title, ident):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(20))
        spine = "".join(f'<itemref idref="c{i}"/>' for i in range(20))
        z.writestr("c.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
        for i in range(20):
            z.writestr(f"c{i}.html", '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "".join(f"<p>{title} chapter {i} paragraph {k}, long enough to wrap across lines.</p>" for k in range(30)) + "</body></html>")
epub(os.path.join(sys.argv[1], "Opened Book.epub"), "Opened Book", "x4close-a")
epub(os.path.join(sys.argv[1], "Waiting Book.epub"), "Waiting Book", "x4close-w")
EOF
EXTRA=""
[ -n "${X4_OLD_CROSSPLAY:-}" ] && EXTRA="$X4_OLD_CROSSPLAY"
KO_EXTRA_PLUGINS="$EXTRA" X4_BOOK_A="$H/books/Opened Book.epub" X4_BOOK_W="$H/books/Waiting Book.epub" KO_HOME_DIR="$H" \
    KO_DISPLAY=":$(( 500 + $$ % 400 ))" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/x4stats_close_test.lua" "$SHOTS" 120 > "$SHOTS/x4close.log" 2>&1
grep -E '^(CHECK|X4 CLOSE)' "$SHOTS/x4close.log"
grep -h "CrossPlay STATS X4" "$SHOTS/x4close.log" | sed 's/^/LOG: /' | cut -c1-200
grep -h -E 'lua:[0-9]+: ' "$SHOTS/x4close.log" | grep -v -i "font\|audiobook" | head -5 | sed 's/^/ERR: /'
rm -rf "$H"
grep -q '^X4 CLOSE PASS' "$SHOTS/x4close.log"
