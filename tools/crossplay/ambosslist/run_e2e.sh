#!/bin/sh
# What is opened from the AMBOSS tab is shown as a list (amboss_bookshelf.lua applyViewDefault).
#   tools/crossplay/ambosslist/run_e2e.sh [SHOTS]
# Headless KOReader at the Verta's size with the pinned Bookshelf and Kinda: phase a of the hybrid test sets
# "Bookshelf + Kinda's reading menus", then tools/crossplay/headless/amboss_list_test.lua starts on the same KO_HOME.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/ambosslist.XXXXXX")
mkdir -p "$H/books/xkcd/img"
# (crossplay_school_tab_1: as on a reader whose owner put the AMBOSS and Rads shelves back after the School shelf came.)
printf 'return { home_dir = "%s/books", crossplay_school_tab_1 = true }\n' "$H" > "$H/settings.reader.lua" # Kinda 2.6+ asks for a home folder otherwise
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png" # phase a of the hybrid test looks at an image last
# The hybrid test's fixture books (its python block, verbatim).
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${AMBOSSLIST_DISPLAY:-931}
rc=0
KO_EXTRA_PLUGINS="$EXTRA" HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "AMBOSSLIST FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
KO_EXTRA_PLUGINS="$EXTRA" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/amboss_list_test.lua" "$SHOTS" 200 > "$SHOTS/ambosslist.log" 2>&1
grep -E '^(CHECK|INFO)' "$SHOTS/ambosslist.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ambosslist.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
grep -q "^AMBOSSLIST PASS" "$SHOTS/ambosslist.log" || { rc=1; grep -E '^AMBOSSLIST' "$SHOTS/ambosslist.log" || echo "AMBOSSLIST FAIL no verdict"; }
[ $rc -eq 0 ] && echo "AMBOSS LIST E2E PASS"
rm -rf "$H"
exit $rc
