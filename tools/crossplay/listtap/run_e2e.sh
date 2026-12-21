#!/bin/sh
# One tap on a book in a Bookshelf list opens it (crossplay_shelf_tweaks.lua installListTapOpens).
#   tools/crossplay/listtap/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test sets
# "Bookshelf + Kinda's reading menus", then tools/crossplay/headless/list_tap_test.lua starts on the same KO_HOME.
# LISTTAP_MUTANT=off leaves the wrapper out (the tap check must fail); LISTTAP_ROTATE=1 runs it in landscape.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/listtap.XXXXXX")
mkdir -p "$H/books/xkcd/img"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks for a home folder otherwise
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
# The hybrid test's fixture books (its python block, verbatim), then three books with a description each.
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
rm -f "$H"/books/Shelf\ Filler\ *.epub
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
def epub(name, author, ident):
    desc = (f"{name} is a book about streaks, data and decisions. " * 8).strip()
    with zipfile.ZipFile(os.path.join(out, name + ".epub"), "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{name}</dc:title><dc:creator>{author}</dc:creator><dc:description>{desc}</dc:description><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="c0" href="c0.html" media-type="application/xhtml+xml"/></manifest><spine toc="ncx"><itemref idref="c0"/></spine></package>')
        z.writestr("OEBPS/toc.ncx", f'<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="{ident}"/></head><docTitle><text>{name}</text></docTitle><navMap><navPoint id="n0" playOrder="1"><navLabel><text>One</text></navLabel><content src="c0.html"/></navPoint></navMap></ncx>')
        body = "".join(f"<p>Paragraph {k}: the quick brown fox jumps over the lazy dog.</p>" for k in range(30))
        z.writestr("OEBPS/c0.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c0</title></head><body><h1>One</h1>{body}</body></html>')
epub("Alpha Book", "Ann Author", "lt-alpha")
epub("Beta Book", "Bob Author", "lt-beta")
epub("Gamma Book", "Cy Author", "lt-gamma")
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${LISTTAP_DISPLAY:-861}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "LISTTAP FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/list_tap_test.lua" "$SHOTS" 200 > "$SHOTS/listtap.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/listtap.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/listtap.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^LISTTAP PASS" "$SHOTS/listtap.log" || { rc=1; grep -E '^LISTTAP' "$SHOTS/listtap.log" || echo "LISTTAP FAIL no verdict"; }
[ $rc -eq 0 ] && echo "LIST TAP E2E PASS"
rm -rf "$H"
exit $rc
