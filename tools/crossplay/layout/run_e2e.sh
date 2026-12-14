#!/bin/sh
# Books set up before Kinda keep their own layout (tools/crossplay/headless/layout_keep_test.lua, two starts).
# Run: tools/crossplay/layout/run_e2e.sh SHOTS_DIR
# LAYOUT_OLD_CROSSPLAY=<dir>: use that crossplay.koplugin in phase 2 (e.g. 0.3.8's, to see books lose their layout).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:?shots dir}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/kinda.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/layout.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
def epub(path, title, ident):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("c.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="t" href="t.html" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
        z.writestr("t.html", '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "".join(f"<p>Paragraph {i} of {title}, long enough to wrap across a few lines of text.</p>" for i in range(60)) + "</body></html>")
for n in "ABC":
    epub(os.path.join(out, f"Layout {n}.epub"), f"Layout {n}", f"layout-{n}")
EOF
rc=0
D0=${LAYOUT_DISPLAY:-$(( 500 + $$ % 400 ))}
for ph in 1 2; do
    EXTRA=""
    if [ "$ph" = 2 ]; then
        EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
        [ -n "${LAYOUT_OLD_CROSSPLAY:-}" ] && EXTRA="$EXTRA $LAYOUT_OLD_CROSSPLAY"
    fi
    KO_EXTRA_PLUGINS="$EXTRA" LAYOUT_PHASE=$ph LAYOUT_BOOKS="$H/books" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/layout_keep_test.lua" "$SHOTS" 120 > "$SHOTS/phase-$ph.log" 2>&1
    grep -E '^(CHECK|LAYOUT )' "$SHOTS/phase-$ph.log"
    grep -h "CrossPlay HOME" "$SHOTS/phase-$ph.log" | sed "s/^/phase $ph LOG: /"
    grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/phase-$ph.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/phase $ph ERR: /"
    grep -q "^LAYOUT $ph PASS" "$SHOTS/phase-$ph.log" || rc=1
done
rm -rf "$H"
[ $rc = 0 ] && echo "LAYOUT E2E PASS" || echo "LAYOUT E2E FAIL"
exit $rc
