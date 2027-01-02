#!/bin/sh
# Recent stacks Rads lessons as it stacks AMBOSS articles (amboss_bookshelf.lua installRadsSeries). Synthetic books only.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/radsseries.XXXXXX")
mkdir -p "$H/books/xkcd/img" "$H/books/AMBOSS/Radiology/Primer"
# (crossplay_school_tab_1: as on a reader whose owner put the AMBOSS and Rads shelves back after the School shelf came.)
printf 'return { home_dir = "%s/books", crossplay_school_tab_1 = true }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks for a home folder otherwise
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png" # phase a of the hybrid test looks at an image last
# The hybrid test's fixture books (its python block, verbatim).
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
python3 - "$H/books/AMBOSS/Radiology/Primer" <<'EOF' || { rm -rf "$H"; exit 1; }
import sys, zipfile, os
out = sys.argv[1]
CONTAINER = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
def doc(title, body):
    return ('<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>%s</title></head>'
            '<body>%s</body></html>' % (title, body))
def article(name, ident, dest, front, series=None):
    path=os.path.join(out, dest)
    os.makedirs(os.path.dirname(path),exist_ok=True)
    files=[("00-front.xhtml",doc(name,front + '<p>Read the example beneath the heading.</p>'*30))]
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        items = "".join('<item id="i%d" href="%s" media-type="application/xhtml+xml"/>' % (i, f) for i, (f, _b) in enumerate(files))
        spine = "".join('<itemref idref="i%d"%s/>' % (i, ' linear="no"' if f.startswith("99-") else "") for i, (f, _b) in enumerate(files))
        z.writestr("content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">'
                   '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>%s</dc:title><dc:creator>AMBOSS</dc:creator>'
                   '<dc:identifier id="id">%s</dc:identifier><dc:language>en</dc:language>%s</metadata>'
                   '<manifest>%s</manifest><spine>%s</spine></package>' % (name, ident, '<meta name="calibre:series" content="%s"/>' % series if series else "", items, spine))
        for f, b in files:
            z.writestr(f, b)
def lesson(folder, num, ident, title):
    article(title, "amboss-" + ident + "-r1", "../../%s/%02d-%s--r1.epub" % (folder, num, ident), "<h1>%s</h1>" % title)
lesson("Radiology/Primer", 1, "RADP01", "01 Light and shadow")
lesson("Radiology/Primer", 2, "RADP02", "02 Lines and edges")
lesson("Radiology/Ultrasound", 1, "RADU01", "01 Waves and echoes")
lesson("Radiology/Ultrasound", 2, "RADU02", "02 Knobs and depth")
for course, name in (("PHD", "a"), ("PHD", "b"), ("BMD", "c"), ("BMD", "d")):
    article("Example " + name, "amboss-" + name + "-r1", "../../%s/Unit 1/%s.epub" % (course, name), "<h1>Example</h1>", "AMBOSS - %s - Unit 1" % course)
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${RADSSERIES_DISPLAY:-985}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "RADSSERIES FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/rads_series_test.lua" "$SHOTS" 280 > "$SHOTS/radsseries.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/radsseries.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/radsseries.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^RADSSERIES PASS" "$SHOTS/radsseries.log" || { rc=1; grep -E '^RADSSERIES' "$SHOTS/radsseries.log" || echo "RADSSERIES FAIL no verdict"; }
[ $rc -eq 0 ] && echo "RADS SERIES E2E PASS"
rm -rf "$H"
exit $rc
