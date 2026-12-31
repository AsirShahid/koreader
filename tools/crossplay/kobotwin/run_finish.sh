#!/bin/sh
# Finishing an article with the page buttons on a KOReader that says it is a Libra Colour (finish_buttons_test.lua).
#   tools/crossplay/kobotwin/run_finish.sh [SHOTS]
# FINISH_BOOKS=DIR: real articles (AMBOSS/PHD/Unit 1 class cut/*.epub under it) instead of the fixtures.
# FINISH_ROOT=TREE: the plugins of another checkout (an older release).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PLUG=${FINISH_ROOT:-$ROOT}
SHOTS=$(realpath -m "${1:-$(mktemp -d)}")
mkdir -p "$SHOTS"
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/finish.XXXXXX")
D="$H/books/AMBOSS/PHD/Unit 1 class cut"
mkdir -p "$D" "$H/plugins" "$H/patches" "$H/settings"
cat > "$H/patches/2-a-fake-libra.lua" <<'LUA'
local Device = require("device")
Device.model = "Kobo_monza"
Device.hasGSensor = function() return true end
Device.toggleGSensor = function(_self, on) Device.test_gsensor = on end
LUA
printf 'return { home_dir = "%s/books", start_with = "bookshelf", crossplay = { books_dir = "%s/books", on_wifi = "off", on_wifi_news = false, send_log = false }, crossplay_core_note = true }\n' "$H" "$H" > "$H/settings.reader.lua"
if [ -n "${FINISH_BOOKS:-}" ]; then
    cp -r "$FINISH_BOOKS/." "$H/books/"
else
    python3 - "$D" <<'PY'
import os, sys, zipfile
# As an AMBOSS article is made: sections, a self-check page, then the glossary outside the reading order.
def epub(path, title, sections, paras, gloss):
    files = [(f"s{i}.xhtml", f"<h1>{title} {i}</h1>" + "".join(f"<p>Section {i}, line {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(paras)), True) for i in range(sections)]
    files.append(("90-selfcheck.xhtml", "<h1>Self-check</h1><p>What did the fox jump over?</p><p>disclosures: 4 of 4 blocks</p>", True))
    files.append(("99-glossary.xhtml", "<h1>Glossary</h1>" + "".join(f'<p id="g{k}">Term {k}: a definition that is long enough to fill a line or two of the page.</p>' for k in range(gloss)), False))
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="i{n}" href="{f}" media-type="application/xhtml+xml"/>' for n, (f, _b, _l) in enumerate(files))
        spine = "".join(f'<itemref idref="i{n}"{"" if l else chr(32) + chr(108) + "inear=" + chr(34) + "no" + chr(34)}/>' for n, (_f, _b, l) in enumerate(files))
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>AMBOSS</dc:creator><dc:identifier id="id">amboss-{title}</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
        for f, b, _l in files:
            z.writestr("OEBPS/" + f, f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body>{b}</body></html>')
epub(os.path.join(sys.argv[1], "Alpha (class cut)--r1.epub"), "Alpha", 4, 18, 120)
epub(os.path.join(sys.argv[1], "Beta (class cut)--r1.epub"), "Beta", 7, 30, 400)
PY
fi
for ph in setup test; do
    FINISH_PHASE=$ph KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_SCREEN_W=1264 KO_SCREEN_H=1680 KO_DISPLAY="${KO_DISPLAY:-:133}" KO_HOME_DIR="$H" \
        "$PLUG/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/finish_buttons_test.lua" "$SHOTS" "${FINISH_TIMEOUT:-420}" > "$SHOTS/finish.log" 2>&1
    [ $ph = setup ] && mv "$SHOTS/finish.log" "$SHOTS/setup.log"
    sleep 1
done
grep -E '^(CHECK|NOTE)' "$SHOTS/finish.log"
rc=0
grep -q '^FINISH PASS' "$SHOTS/finish.log" || { rc=1; grep -E '^FINISH|lua:[0-9]+:' "$SHOTS/finish.log" | grep -v btmedia | head -8; }
rm -rf "$H"
[ $rc -eq 0 ] && echo "FINISH E2E PASS" || echo "FINISH E2E FAIL"
exit $rc
