#!/bin/sh
# Kinda's control centre and the front light: opening it with a swipe down must not turn the light on.
#   tools/crossplay/controlcentre/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size, twice (tools/crossplay/headless/controlcentre_test.lua):
#   fixed  CrossPlay's hook on: must pass.
#   orig   Kinda's own show: must FAIL on the swipe checks (so the test shows the bug it guards against). Kinda 2.8.0
#          has a guard of its own (Panel.armed); with it this run must pass as well.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/cc.XXXXXX")
mkdir -p "$H/books"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
n_ch, paras = 6, 40
with zipfile.ZipFile(os.path.join(out, "Light Fixture.epub"), "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(n_ch))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(n_ch))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Light Fixture</dc:title><dc:creator>CrossPlay Tests</dc:creator><dc:identifier id="id">cc-light</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(n_ch):
        body = "".join(f"<p>Chapter {i+1}, paragraph {k}: the quick brown fox jumps over the lazy dog, again and again, until the page fills.</p>" for k in range(paras))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i+1}</h1>{body}</body></html>')
EOF
D0=${CC_DISPLAY:-93}
rc=0
for mode in fixed orig; do
    # A fresh KO_HOME each time: the first run's settings (Kinda's defaults) must not leak into the second.
    HM=$(mktemp -d "$CACHE/cc-$mode.XXXXXX"); mkdir -p "$HM/books"; cp "$H/books/"*.epub "$HM/books/"
    printf 'return { home_dir = "%s/books" }\n' "$HM" > "$HM/settings.reader.lua"
    KO_EXTRA_PLUGINS="$TP/kinda.koplugin" CC_MODE=$mode CC_BOOK="$HM/books/Light Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$HM" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/controlcentre_test.lua" "$SHOTS" 120 > "$SHOTS/phase-$mode.log" 2>&1
    echo "--- $mode"
    grep -E '^CHECK' "$SHOTS/phase-$mode.log"
    grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/phase-$mode.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/phase $mode ERR: /"
    if [ "$mode" = fixed ]; then
        grep -q "^CC fixed PASS" "$SHOTS/phase-fixed.log" || { rc=1; grep -E '^CC ' "$SHOTS/phase-fixed.log"; }
    else
        # The unfixed run must show the bug: the swipe checks fail (and the run reports FAIL).
        if grep -q "self.armed = false" "$TP/kinda.koplugin/kinda/control_centre.lua"; then
            echo "Kinda guards the slider itself: its own run must pass"
            grep -q "^CC orig PASS" "$SHOTS/phase-orig.log" || { rc=1; grep -E '^CC ' "$SHOTS/phase-orig.log"; }
        else grep -q "^CC orig FAIL" "$SHOTS/phase-orig.log" && grep -E "^CHECK .*(swipe down leaves the light off).*FAIL" "$SHOTS/phase-orig.log" > /dev/null \
            || { rc=1; echo "orig run did not reproduce the bug"; }
        fi
    fi
    rm -rf "$HM"
    sleep 1
done
rm -rf "$H"
[ $rc -eq 0 ] && echo "CONTROLCENTRE E2E PASS" || echo "CONTROLCENTRE E2E FAIL"
exit $rc
