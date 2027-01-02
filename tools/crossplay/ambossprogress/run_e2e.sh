#!/bin/sh
# An AMBOSS article read from the AMBOSS tab shows where it is on the list it was opened from as soon as the list
# is back, and what is queued for the server is where the book was closed (Asir, Dec 26: "I finished one of my
# amboss articles but it showed at 70% for a bit").
#   tools/crossplay/ambossprogress/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test sets
# "Bookshelf + Kinda's reading menus" (the Verta's home), then tools/crossplay/headless/amboss_progress_test.lua
# starts on the same KO_HOME. The two articles are made here, shaped like the server's (sections and a self-check
# in the reading order, a glossary outside it), with made-up text.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/ambossprogress.XXXXXX")
mkdir -p "$H/books/xkcd/img" "$H/books/AMBOSS/BMD/Unit 1"
# (crossplay_school_tab_1: as on a reader whose owner put the AMBOSS and Rads shelves back after the School shelf came.)
printf 'return { home_dir = "%s/books", crossplay_school_tab_1 = true }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks for a home folder otherwise
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png" # phase a of the hybrid test looks at an image last
# The hybrid test's fixture books (its python block, verbatim).
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
python3 - "$H/books/AMBOSS/BMD/Unit 1" <<'EOF' || { rm -rf "$H"; exit 1; }
import sys, zipfile, os
out = sys.argv[1]
CONTAINER = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
def doc(title, body):
    return ('<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>%s</title></head>'
            '<body>%s</body></html>' % (title, body))
def article(name, ident, sections, paras, terms):
    files = [("00-front.xhtml", doc(name, "<h1>%s</h1><p>A made-up article for the tests.</p>" % name))]
    for s in range(1, sections + 1):
        body = "<h2>Section %d</h2>" % s + "".join(
            '<p>Section %d, paragraph %d: the afternoon light moved slowly across the kitchen table while somebody in the next '
            'room read the newspaper aloud, and <a href="99-glossary.xhtml#t%d">term %d</a> came up again.</p>' % (s, k, k, k)
            for k in range(1, paras + 1))
        files.append(("%02d-section.xhtml" % (s * 10), doc("Section %d" % s, body)))
    files.append(("90-selfcheck.xhtml", doc("Self-check", "<h2>Self-check</h2>" + "".join(
        "<p>Question %d: which paragraph said so?</p>" % q for q in range(1, 6)))))
    files.append(("99-glossary.xhtml", doc("Glossary", "".join(
        '<div id="t%d"><p>Term %d: a definition long enough to take a few lines of the page, so that the glossary is a '
        'good part of the book although nobody reads it from end to end.</p></div>' % (t, t) for t in range(1, terms + 1)))))
    with zipfile.ZipFile(os.path.join(out, name + "--r1.epub"), "w") as z:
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
article("Fixture article one", "amboss-A1-r1", 6, 40, 160)
article("Fixture article two", "amboss-A2-r1", 2, 12, 40)
out = out.replace("/Unit 1", "/Unit 1 class cut")
os.makedirs(out)
for n, r in (("one", "r1"), ("one", "r2"), ("three", "r1")):
    article("Cut of " + n, "amboss-A-cut-" + r, 1, 4, 4)
    if r == "r2":
        os.rename(os.path.join(out, "Cut of one--r1.epub"), os.path.join(out, "Cut of one--r2.epub"))
        article("Cut of one", "amboss-A-cut-r1", 1, 4, 4)
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${AMBOSSPROGRESS_DISPLAY:-941}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "AMBOSSPROGRESS FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/amboss_progress_test.lua" "$SHOTS" 280 > "$SHOTS/ambossprogress.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/ambossprogress.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ambossprogress.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^AMBOSSPROGRESS PASS" "$SHOTS/ambossprogress.log" || { rc=1; grep -E '^AMBOSSPROGRESS' "$SHOTS/ambossprogress.log" || echo "AMBOSSPROGRESS FAIL no verdict"; }
[ $rc -eq 0 ] && echo "AMBOSS PROGRESS E2E PASS"
rm -rf "$H"
exit $rc
