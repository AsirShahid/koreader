#!/bin/sh
# The Bookshelf's list draws what a full repaint draws after page turns and a list that changed under the page.
#   tools/crossplay/shelfrepaint/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test, then
# tools/crossplay/headless/shelf_repaint_test.lua on the same KO_HOME.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/shelfrepaint.XXXXXX")
cleanup() { rm -rf "$H"; }
mkdir -p "$H/books/xkcd/img" "$H/books/AMBOSS/BMD/Unit 1"
# (crossplay_school_tab_1: as on a reader whose owner put the AMBOSS and Rads shelves back after the School shelf came.)
printf 'return { home_dir = "%s/books", crossplay_school_tab_1 = true }\n' "$H" > "$H/settings.reader.lua"
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { cleanup; exit 1; }
python3 - "$H/books/AMBOSS/BMD/Unit 1" <<'EOF' || { cleanup; exit 1; }
import sys, zipfile, os
out = sys.argv[1]
CONTAINER = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
def doc(title, body):
    return ('<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>%s</title></head>'
            '<body>%s</body></html>' % (title, body))
names = ["02 Parts of a bone and how to describe a fracture", "Nephritic syndrome (class cut, 8 of 12 min)",
         "Nephrotic syndrome (class cut, 9 of 12 min)", "Histology techniques (class cut, 7 of 9 min)",
         "Pathology techniques (class cut, 7 of 9 min)"] + ["Lecture fixture %02d with a longer name" % i for i in range(1, 20)]
for n, name in enumerate(names):
    files = [("00-front.xhtml", doc(name, "<h1>%s</h1><p>A made-up article for the tests.</p>" % name))]
    for s in range(1, 4):
        files.append(("%02d-section.xhtml" % (s * 10), doc("Section %d" % s, "<h2>Section %d</h2>" % s + "".join(
            "<p>Section %d, paragraph %d: a line of text long enough to wrap across the page more than once.</p>" % (s, k)
            for k in range(1, 30)))))
    with zipfile.ZipFile(os.path.join(out, name + "--r1.epub"), "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        items = "".join('<item id="i%d" href="%s" media-type="application/xhtml+xml"/>' % (i, f) for i, (f, _b) in enumerate(files))
        spine = "".join('<itemref idref="i%d"/>' % i for i in range(len(files)))
        z.writestr("content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">'
                   '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>%s</dc:title><dc:creator>AMBOSS</dc:creator>'
                   '<dc:identifier id="id">amboss-A%d-r1</dc:identifier><dc:language>en</dc:language></metadata>'
                   '<manifest>%s</manifest><spine>%s</spine></package>' % (name, n + 1, items, spine))
        for f, b in files:
            z.writestr(f, b)
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${SHELFREPAINT_DISPLAY:-951}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "SHELFREPAINT FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; cleanup; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/shelf_repaint_test.lua" "$SHOTS" 200 > "$SHOTS/shelfrepaint.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/shelfrepaint.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/shelfrepaint.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^SHELFREPAINT PASS" "$SHOTS/shelfrepaint.log" || { rc=1; grep -E '^SHELFREPAINT' "$SHOTS/shelfrepaint.log" || echo "SHELFREPAINT FAIL no verdict"; }
[ $rc -eq 0 ] && echo "SHELF REPAINT E2E PASS"
cleanup
exit $rc
