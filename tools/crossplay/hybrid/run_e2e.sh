#!/bin/sh
# "Bookshelf + Kinda's reading menus": Bookshelf as the home screen, Kinda loaded for the menus inside a book.
#   tools/crossplay/hybrid/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size, started three times on one KO_HOME (phases a-c in
# tools/crossplay/headless/hybrid_home_test.lua). Needs the pinned third-party plugins (thirdparty.sh, cached).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/hybrid.XXXXXX")
mkdir -p "$H/books/xkcd/img" "$H/plugins"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks "Where are your books?" 0.5 s after start unless a home folder is set; the test would race it
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
python3 - "$H/books" <<'EOF'
import sys, zipfile, os
out = sys.argv[1]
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
            body = "".join(f"<p>Chapter {i+1}, paragraph {k}: the quick brown fox jumps over the lazy dog, again and again, until the page fills.</p>" for k in range(paras))
            z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i+1}</h1>{body}</body></html>')
epub(os.path.join(out, "Chapters Fixture.epub"), "Chapters Fixture", 12, 45, "hy-chapters")
for n in range(6):
    epub(os.path.join(out, f"Shelf Filler {n+1:02d}.epub"), f"Shelf Filler {n+1:02d}", 1, 3, f"hy-filler-{n}")
EOF
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${HYBRID_DISPLAY:-97}
rc=0
for ph in a b c; do
    KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=$ph HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/phase-$ph.log" 2>&1
    grep -E '^CHECK' "$SHOTS/phase-$ph.log"
    grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/phase-$ph.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/phase $ph ERR: /"
    grep -q "^HYBRID $ph PASS" "$SHOTS/phase-$ph.log" || { rc=1; grep -E '^HYBRID' "$SHOTS/phase-$ph.log"; }
    sleep 1
done
rm -rf "$H"
[ $rc -eq 0 ] && echo "HYBRID E2E PASS" || echo "HYBRID E2E FAIL"
exit $rc
