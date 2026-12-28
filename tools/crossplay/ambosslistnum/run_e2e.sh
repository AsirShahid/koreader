#!/bin/sh
# The Contents list of an AMBOSS book has room for two-digit numbers (Asir, Dec 23 and Dec 27: "10." and "11." lose
# their first digit at the left edge of the Verta).
#   tools/crossplay/ambosslistnum/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size. The books are made here, with made-up text: a front page shaped like the
# builder's (its list, heading and paragraph rules; h2#visible-contents and the list right after it; thirteen
# sections, a nested list under the seventh) and a book of another make with a numbered list of thirteen items.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
H=$(mktemp -d "$CACHE/ambosslistnum.XXXXXX")
mkdir -p "$H/books/AMBOSS/PHD/Unit 1"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$H/books" <<'EOF' || exit 1
import sys, zipfile, os
books = sys.argv[1]
CONTAINER = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
# The rules of the builder's BOOK_CSS that decide how the list and its heading lie (build_epub.py).
CSS = """h1 { font-size: 1.45em; margin: 0.55em 0 0.35em; page-break-after: avoid; }
h2 { font-size: 1.22em; margin: 0.85em 0 0.3em; page-break-after: avoid; }
p { margin: 0.32em 0; text-indent: 0; }
ul, ol { margin: 0.3em 0 0.4em 1.25em; padding: 0; }
li { margin: 0.18em 0; }
a.xref { text-decoration: underline; }
"""
SECTIONS = ["Quick guide", "Summary", "Definitions", "Classification", "Etiology", "Clinical features", "Initial management",
            "Diagnosis", "Ongoing management", "Differential diagnosis", "Complications", "Prevention", "Self-check and glossary"]
def epub(path, title, front, extra=()):
    files = [("00-front.xhtml", front)] + list(extra)
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        z.writestr("style.css", CSS)
        items = '<item id="css" href="style.css" media-type="text/css"/>' + "".join(
            '<item id="i%d" href="%s" media-type="application/xhtml+xml"/>' % (i, f) for i, (f, _b) in enumerate(files))
        spine = "".join('<itemref idref="i%d"/>' % i for i, (f, _b) in enumerate(files))
        z.writestr("content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">'
                   '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>%s</dc:title><dc:creator>AMBOSS</dc:creator>'
                   '<dc:identifier id="id">%s</dc:identifier><dc:language>en</dc:language></metadata>'
                   '<manifest>%s</manifest><spine>%s</spine></package>' % (title, title, items, spine))
        for f, b in files:
            z.writestr(f, b)
def doc(title, body):
    return ('<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>%s</title>'
            '<link rel="stylesheet" type="text/css" href="style.css"/></head><body>%s</body></html>' % (title, body))
lis = []
for n, s in enumerate(SECTIONS, 1):
    nested = ""
    if n == 7:
        nested = '<ol><li><a class="xref" href="x.xhtml">Airway management</a></li><li><a class="xref" href="x.xhtml">Anaphylaxis treatment</a></li></ol>'
    lis.append('<li><a class="xref" href="x.xhtml">%s</a>%s</li>' % (s, nested))
amb_front = doc("Anaphylaxis", "<h1>Anaphylaxis</h1>\n<p>A made-up front page for the tests.</p>\n"
                '<h2 id="visible-contents">Contents</h2>\n<ol>' + "".join(lis) + "</ol>")
epub(os.path.join(books, "AMBOSS/PHD/Unit 1/Anaphylaxis fixture--r1.epub"), "Anaphylaxis fixture", amb_front,
     [("x.xhtml", doc("Section", "<h1>Section</h1><p>Text.</p>"))])
other_front = doc("Other", "<h1>Another make of book</h1>\n<p>A numbered list that is not an AMBOSS Contents list.</p>\n<h2>Steps</h2>\n<ol>"
                  + "".join('<li>Step number %d of the made-up list</li>' % k for k in range(1, 14)) + "</ol>")
epub(os.path.join(books, "Other fixture.epub"), "Other fixture", other_front)
EOF
KO_HOME_DIR="$H" KO_DISPLAY=":${AMBOSSLISTNUM_DISPLAY:-947}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/amboss_listnum_test.lua" "$SHOTS" 150 > "$SHOTS/ambosslistnum.log" 2>&1
grep -E '^(CHECK|INFO|AMBOSSLISTNUM)' "$SHOTS/ambosslistnum.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ambosslistnum.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rc=1
grep -q "^AMBOSSLISTNUM PASS" "$SHOTS/ambosslistnum.log" && rc=0
[ $rc -eq 0 ] && echo "AMBOSS LISTNUM E2E PASS" || { grep -E '^AMBOSSLISTNUM' "$SHOTS/ambosslistnum.log" || echo "AMBOSSLISTNUM FAIL no verdict"; }
rm -rf "$H"
exit $rc
