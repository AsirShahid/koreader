#!/bin/sh
# Search in a book that keeps the reader's place (crossplay_search.lua): the box, the list with "Your place" (a row
# a passage, under its chapter's name; the chapters alone), a result on its page with the bar, and every way out.
#   tools/crossplay/search/run_e2e.sh [SHOTS]
# One headless KOReader start at the Verta's size with Bookshelf + Kinda's reading menus, as on the Verta
# (tools/crossplay/headless/search_flow_test.lua): a reflowable book (EPUB), then a fixed-layout one (PDF).
# SEARCH_MUTANT=stock|nostack|nodock|nopassage|nochapters runs the same checks on the code with that part taken
# out; each must fail. The words of a row (sentences, results that share a row) and the list's pages have checks
# of their own without KOReader: tools/crossplay/search/run_test.sh.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/search.XXXXXX")
mkdir -p "$H/books"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
FILL = "the quick brown fox jumps over the lazy dog, again and again, until the page fills."
def para(ch, k):
    # "lantern" five times a chapter; two phrases and one word that come up twice and once in the whole book
    if k % 9 == 4:
        return "the keeper raised the lantern over the quiet road and waited for the tide to turn."
    if k == 7 and ch in (3, 9):
        return "on the table lay a silver compass that nobody in the house had seen before that day."
    if k == 10 and ch == 2:
        return "a single heliotrope stood in the window, turned toward what little light there was."
    # a name, at the end of three chapters: three times close together in one paragraph (after "Dr." and "Mr."),
    # once by itself, and twice in one paragraph with more words between than a row of the list takes
    if k == 44 and ch == 6:
        return ("Dr. Marlow kept the log of the light. In it Marlow wrote the tides and the weather, as Mr. Marlow, his father, "
                "had done before him. Nobody else was allowed to read it.")
    if k == 44 and ch == 9:
        return "Long after that winter, Marlow came back to the light alone."
    if k == 44 and ch == 11:
        return ("Marlow lit the lamp at dusk, and the beam went round over the black water all through the long night while "
                "the wind rose and the rain came in and the gulls kept still, until Marlow put it out again at dawn.")
    return FILL
def epub(path, title, n_ch, paras, ident):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(n_ch))
        spine = "".join(f'<itemref idref="c{i}"/>' for i in range(n_ch))
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>CrossPlay Tests</dc:creator><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{items}</manifest><spine toc="ncx">{spine}</spine></package>')
        pts = "".join(f'<navPoint id="n{i}" playOrder="{i+1}"><navLabel><text>Chapter {i+1}</text></navLabel><content src="c{i}.html"/></navPoint>' for i in range(n_ch))
        z.writestr("OEBPS/toc.ncx", f'<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="{ident}"/></head><docTitle><text>{title}</text></docTitle><navMap>{pts}</navMap></ncx>')
        for i in range(n_ch):
            body = "".join(f"<p>Chapter {i+1}, paragraph {k}: {para(i + 1, k)}</p>" for k in range(paras))
            z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i+1}</h1>{body}</body></html>')
epub(os.path.join(out, "Search Fixture.epub"), "Search Fixture", 12, 45, "search-fixture")

# A plain text PDF (30 pages, a built-in font, nothing embedded): "lantern" on most pages, at every height.
def pdf(path, n_pages=30, lines_per_page=28):
    objs = [b"", b"", b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    kids = []
    for p in range(1, n_pages + 1):
        lines = []
        for k in range(lines_per_page):
            if (p * 31 + k) % 23 == 5:
                lines.append(f"Page {p}, line {k}: the keeper raised the lantern over the quiet road.")
            else:
                lines.append(f"Page {p}, line {k}: the quick brown fox jumps over the lazy dog again.")
        data = ("BT /F1 12 Tf 40 560 Td 19 TL " + " ".join("(%s) Tj T*" % t for t in lines) + " ET").encode("latin-1")
        objs.append(b"<< /Length %d >>\nstream\n" % len(data) + data + b"\nendstream")
        objs.append(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 595] /Contents %d 0 R /Resources << /Font << /F1 3 0 R >> >> >>" % len(objs))
        kids.append(len(objs))
    objs[0] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objs[1] = b"<< /Type /Pages /Kids [" + b" ".join(b"%d 0 R" % k for k in kids) + b"] /Count %d >>" % len(kids)
    body, offsets = bytearray(b"%PDF-1.4\n"), []
    for i, obj in enumerate(objs, 1):
        offsets.append(len(body))
        body += b"%d 0 obj\n" % i + obj + b"\nendobj\n"
    xref = len(body)
    body += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for off in offsets:
        body += b"%010d 00000 n \n" % off
    body += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
    open(path, "wb").write(body)
pdf(os.path.join(out, "Search Fixture.pdf"))
EOF
# (swipe_to_go_back on and cre_partial_rerendering off, as CrossPlay's reading defaults set them on the Verta;
# with partial re-rendering on, KOReader numbers pages anew as they are visited after a turn of the reader and
# reloads the book by itself once it is idle)
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    swipe_to_go_back = true,
    cre_partial_rerendering = false,
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
DISP=${SEARCH_DISPLAY:+:$SEARCH_DISPLAY}
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" SEARCH_BOOK="$H/books/Search Fixture.epub" SEARCH_PDF="$H/books/Search Fixture.pdf" KO_DISPLAY="${DISP:-${KO_DISPLAY:-:143}}" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/search_flow_test.lua" "$SHOTS" 300 > "$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|SEARCH)' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback|HARNESS' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rm -rf "$H"
grep -q "^SEARCH PASS" "$SHOTS/ko.log" && echo "SEARCH E2E PASS" || { echo "SEARCH E2E FAIL"; exit 1; }
