#!/bin/sh
# Isolated Verta Bookshelf, synthetic books and offline index only.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/studyreader.XXXXXX")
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
def article(name, ident, dest, front):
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
                   '<dc:identifier id="id">%s</dc:identifier><dc:language>en</dc:language></metadata>'
                   '<manifest>%s</manifest><spine>%s</spine></package>' % (name, ident, items, spine))
        for f, b in files:
            z.writestr(f, b)
article("Light and shadow", "amboss-RADP01-r1", "01-RADP01--r1.epub", '<p class="k">RADIOLOGY / PRIMER 01</p><h1 id="top">Light and shadow</h1>')
article("Waves and echoes", "amboss-RADU01-r2", "../Ultrasound/01-RADU01--r2.epub", '<h1 id="top">Waves and echoes</h1>')
article("Study example", "amboss-A1-r1", "../../Class/a.epub", '<div class="chapter"><h1>Study example</h1></div>')
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${STUDY_DISPLAY:-975}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "STUDY FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/study_reader_test.lua" "$SHOTS" 280 > "$SHOTS/studyreader.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/studyreader.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/studyreader.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^STUDY PASS" "$SHOTS/studyreader.log" || { rc=1; grep -E '^STUDY' "$SHOTS/studyreader.log" || echo "STUDY FAIL no verdict"; }
[ $rc -eq 0 ] && echo "STUDY READER E2E PASS"
rm -rf "$H"
exit $rc
