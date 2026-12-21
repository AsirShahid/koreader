#!/bin/sh
# Leaving a book parks it on the Verta's Bookshelf home even after the book was turned (crossplay_shelf_tweaks.lua).
#   tools/crossplay/shelfpark/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test sets
# "Bookshelf + Kinda's reading menus", then tools/crossplay/headless/shelf_park_test.lua starts on the same KO_HOME.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/shelfpark.XXXXXX")
mkdir -p "$H/books/xkcd/img"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks "Where are your books?" 0.5 s after start unless a home folder is set; the test would race it
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
# The hybrid test's fixture books (its python block, verbatim).
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${SHELFPARK_DISPLAY:-131}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "SHELF PARK FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/shelf_park_test.lua" "$SHOTS" 200 > "$SHOTS/park.log" 2>&1
grep -E '^CHECK' "$SHOTS/park.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/park.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^SHELF PARK PASS" "$SHOTS/park.log" || { rc=1; grep -E '^SHELF PARK' "$SHOTS/park.log" || echo "SHELF PARK FAIL no verdict"; }
[ $rc -eq 0 ] && echo "SHELF PARK E2E PASS"
rm -rf "$H"
exit $rc
