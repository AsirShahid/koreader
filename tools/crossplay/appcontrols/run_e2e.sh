#!/bin/sh
# The light over Reading Stats, the apps and full-screen lists, and a page button brushed with a double Home (item 194).
#   tools/crossplay/appcontrols/run_e2e.sh [SHOTS]
# tools/crossplay/headless/app_controls_test.lua twice, with the pinned Kinda and Bookshelf:
#   kinda      Kinda's home screen (a fresh KO_HOME)
#   bookshelf  "Bookshelf + Kinda's reading menus", set by the hybrid test's phase a as tools/crossplay/statsopen does
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
RUN="$ROOT/tools/crossplay/headless/run.sh"
TEST="$ROOT/tools/crossplay/headless/app_controls_test.lua"
export KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin"
D0=${APPCONTROLS_DISPLAY:-$(( 1060 + $$ % 40 ))}
rc=0
KO_DISPLAY=":$D0" "$RUN" "$TEST" "$SHOTS/kinda" 200 > "$SHOTS/kinda.log" 2>&1
H=$(mktemp -d "$CACHE/appcontrols.XXXXXX")
mkdir -p "$H/books/xkcd/img"
cp "$ROOT/resources/koreader.png" "$H/books/xkcd/img/3334.png"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
sed -n "/^python3 - \"\$H\/books\" <<'EOF'/,/^EOF/p" "$ROOT/tools/crossplay/hybrid/run_e2e.sh" | sed '1d;$d' > "$H/fixtures.py"
python3 "$H/fixtures.py" "$H/books" || { rm -rf "$H"; exit 1; }
HYBRID_PHASE=a HYBRID_BOOK="$H/books/Chapters Fixture.epub" KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" \
    "$RUN" "$ROOT/tools/crossplay/headless/hybrid_home_test.lua" "$SHOTS" 150 > "$SHOTS/setup.log" 2>&1
grep -q "^HYBRID a PASS" "$SHOTS/setup.log" || { echo "APPCONTROLS FAIL setup (hybrid phase a)"; grep -E '^CHECK.*FAIL' "$SHOTS/setup.log"; rm -rf "$H"; exit 1; }
sleep 1
APP_HOME=bookshelf KO_DISPLAY=":$((D0 + 2))" KO_HOME_DIR="$H" KO_KEEP_HOME=1 "$RUN" "$TEST" "$SHOTS/bookshelf" 200 > "$SHOTS/bookshelf.log" 2>&1
rm -rf "$H"
for run in kinda bookshelf; do
    grep -aE '^CHECK' "$SHOTS/$run.log" | sed "s/^/[$run] /"
    grep -ahE 'lua:[0-9]+: ' "$SHOTS/$run.log" | grep -v -i 'font\|audiobook\|^CHECK' | head -5 | sed "s/^/[$run] ERR: /"
    grep -aq '^APP CONTROLS PASS' "$SHOTS/$run.log" || rc=1
done
total=$(grep -ahc '^CHECK' "$SHOTS/kinda.log" "$SHOTS/bookshelf.log" | awk '{ n += $1 } END { print n }')
[ $rc -eq 0 ] && echo "$total checks, 0 failed" && echo "APPCONTROLS E2E PASS" || echo "APPCONTROLS E2E FAIL"
exit $rc
