#!/bin/sh
# Reading Stats opens a book (shelf/items/readingstats/files.lua, screen.lua Stats:openInReader).
#   tools/crossplay/statsopen/run_e2e.sh [SHOTS]
# One KO_HOME, three KOReader starts:
#   setup  hybrid phase a sets "Bookshelf + Kinda's reading menus" (as tools/crossplay/statsone does);
#   seed   no third-party plugins (the file browser in front): three books are opened once and read, Reading Stats
#          opens one from the library; then A's file is swapped for a retitled copy (sidecar kept, as Sync Books
#          does), B leaves the history (found by the folder walk), C's file is deleted;
#   open   the pinned Kinda and Bookshelf, Bookshelf's home in front: open A through Bookshelf, Back to reading,
#          switch to B from inside A, C not on the reader, and what is in front once B closes.
# STATSOPEN_MUTANT=1: the open button does nothing; every "[open]" check must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/statsopen.XXXXXX")
mkdir -p "$H/books/xkcd/img" "$H/books/Stats Open"
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
D0=${STATSOPEN_DISPLAY:-$(( 980 + $$ % 40 ))}
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "STATSOPEN FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
python3 - "$H/books/Stats Open" "$SHOTS" <<'EOF'
import sys, zipfile
d, shots = sys.argv[1], sys.argv[2]
def book(path, title, ident):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(20))
        spine = "".join(f'<itemref idref="c{i}"/>' for i in range(20))
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>Stats Writer</dc:creator><dc:identifier id="id">{ident}</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
        for i in range(20):
            body = "".join(f"<p>{title}, chapter {i}, paragraph {k}: words to turn pages over.</p>" for k in range(40))
            z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
book(d + "/Open Fixture A.epub", "Open Fixture A", "open-a")
book(d + "/Open Fixture B.epub", "Open Fixture B", "open-b")
book(d + "/Open Fixture C.epub", "Open Fixture C", "open-c")
book(shots + "/open-a-retitled.epub", "Open Fixture A, Second Edition", "open-a")
EOF
sleep 1
rc=0
# The library run: Bookshelf and Kinda unlinked (the setup run left them linked in this home), the file browser in front.
rm -f "$H/plugins/kinda.koplugin" "$H/plugins/bookshelf.koplugin"
KO_EXTRA_PLUGINS="" STATSOPEN_PHASE=seed STATSOPEN_DIR="$H/books/Stats Open" STATSOPEN_A2="$SHOTS/open-a-retitled.epub" \
    KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" KO_KEEP_HOME=1 \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/stats_open_test.lua" "$SHOTS" 150 > "$SHOTS/seed.log" 2>&1
sleep 1
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" STATSOPEN_PHASE=open STATSOPEN_DIR="$H/books/Stats Open" \
    KO_DISPLAY=":$((D0 + 2))" KO_HOME_DIR="$H" KO_KEEP_HOME=1 \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/stats_open_test.lua" "$SHOTS" 200 > "$SHOTS/open.log" 2>&1
for ph in seed open; do
    # "passed;": the release gate counts the first "N passed, 0 failed" it meets, which must be the total below.
    grep -E '^(CHECK|RESULT|HARNESS)' "$SHOTS/$ph.log" | sed "s/^/[$ph] /; s/ passed, / passed; /"
    grep -q '^RESULT [0-9]* passed, 0 failed' "$SHOTS/$ph.log" || rc=1
done
grep -h "Reading Stats: open\|Reading Stats: back" "$SHOTS/seed.log" "$SHOTS/open.log" | sed 's/^.*Reading Stats/LOG Reading Stats/' | cut -c1-200
grep -h -E 'lua:[0-9]+: ' "$SHOTS/seed.log" "$SHOTS/open.log" | grep -v -i "font\|audiobook" | head -5 | sed 's/^/ERR: /'
rm -rf "$H"
total=$(grep -h '^CHECK ' "$SHOTS/seed.log" "$SHOTS/open.log" | wc -l)
fails=$(grep -h '^CHECK .* FAIL' "$SHOTS/seed.log" "$SHOTS/open.log" | wc -l)
if [ "${STATSOPEN_MUTANT:-0}" = 1 ]; then
    opens=$(grep -h '^CHECK \[open\]' "$SHOTS/seed.log" "$SHOTS/open.log" | wc -l)
    open_fails=$(grep -h '^CHECK \[open\].* FAIL' "$SHOTS/seed.log" "$SHOTS/open.log" | wc -l)
    echo "MUTANT: $open_fails of $opens [open] checks fail; $(( fails - open_fails )) other failures"
    [ "$opens" -gt 0 ] && [ "$open_fails" -eq "$opens" ] && { echo "STATSOPEN MUTANT E2E PASS"; exit 0; }
    echo "STATSOPEN MUTANT E2E FAIL"; exit 1
fi
echo "STATSOPEN both starts: $total checks, $fails failed"
if [ $rc = 0 ] && [ "$fails" = 0 ] && [ "$total" -gt 0 ]; then echo "STATSOPEN E2E PASS"; exit 0; fi
echo "STATSOPEN E2E FAIL"
exit 1
