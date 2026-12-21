#!/bin/sh
# One Reading Stats screen: KOReader's five statistics screens, its menu, Kinda's Reading stats row and
# Bookshelf's calendar all open it (plugins/crossplay.koplugin/crossplay_stats.lua).
#   tools/crossplay/statsone/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Kinda and Bookshelf, first in the library, then in a book.
# STATSONE_MUTANT=nohook runs it with KOReader's and Kinda's own functions put back: every "[hook]" check must
# fail and nothing else (the script then passes when exactly those fail).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/statsone.XXXXXX")
mkdir -p "$H/books/xkcd/img"
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png" # the hybrid phase opens a picture last
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks for a home folder otherwise
# The home screen Asir uses: phase a of the hybrid test sets "Bookshelf + Kinda's reading menus" on this KO_HOME
# (its fixture books come from its own python block, verbatim). Bookshelf's home then sits over the library, and
# the actions reach the plugins through it, as on the reader.
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
D0=${STATSONE_DISPLAY:-$(( 900 + $$ % 90 ))}
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "STATS ONE FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
python3 - "$H/books/Stats One Fixture.epub" <<'EOF'
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(30))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(30))
    z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Stats One Fixture</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id="id">statsone-fixture</dc:identifier><dc:language>en</dc:language></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
    for i in range(30):
        body = "".join(f"<p>Chapter {i} paragraph {k}: the quick brown fox jumps over the lazy dog, again and again.</p>" for k in range(40))
        z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
EOF
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" STATSONE_BOOK="$H/books/Stats One Fixture.epub" KO_HOME_DIR="$H" \
    KO_DISPLAY=":$((D0 + 1))" "$ROOT/tools/crossplay/headless/run.sh" \
    "$ROOT/tools/crossplay/headless/stats_one_test.lua" "$SHOTS" 150 > "$SHOTS/statsone.log" 2>&1
grep -E '^(CHECK|RESULT|HARNESS|STATS ONE)' "$SHOTS/statsone.log"
grep -h "CrossPlay STATS screen" "$SHOTS/statsone.log" | sed 's/^.*CrossPlay STATS/LOG: CrossPlay STATS/' | cut -c1-160 | sort | uniq -c | sort -rn | head -12
grep -h -E 'lua:[0-9]+: ' "$SHOTS/statsone.log" | grep -v -i "font\|audiobook" | head -5 | sed 's/^/ERR: /'
rm -rf "$H"
total=$(grep -c '^CHECK ' "$SHOTS/statsone.log")
fails=$(grep -c '^CHECK .* FAIL' "$SHOTS/statsone.log")
if [ "${STATSONE_MUTANT:-}" = "nohook" ]; then
    hook_fails=$(grep -c '^CHECK \[hook\].* FAIL' "$SHOTS/statsone.log")
    hooks=$(grep -c '^CHECK \[hook\]' "$SHOTS/statsone.log")
    echo "MUTANT nohook: $hook_fails of $hooks hook checks fail, $(( fails - hook_fails )) other failures"
    [ "$hooks" -gt 0 ] && [ "$hook_fails" -eq "$hooks" ] && [ "$fails" -eq "$hook_fails" ] && { echo "STATS ONE MUTANT E2E PASS"; exit 0; }
    echo "STATS ONE MUTANT E2E FAIL"; exit 1
fi
if [ "$total" -gt 0 ] && [ "$fails" -eq 0 ] && grep -q '^RESULT [0-9]* passed, 0 failed' "$SHOTS/statsone.log"; then
    echo "STATS ONE PASS"
    exit 0
fi
echo "STATS ONE FAIL"
exit 1