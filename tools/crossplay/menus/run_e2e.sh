#!/bin/sh
# Games, Apps and CrossPlay under each home screen (tools/crossplay/headless/menus_test.lua): Kinda, then Bookshelf.
# Run: tools/crossplay/menus/run_e2e.sh SHOTS      (MENUS_OLD_CROSSPLAY=<dir>: that crossplay.koplugin instead)
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:?shots dir}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/kinda.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/menus.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"
[ -n "${MENUS_OLD_CROSSPLAY:-}" ] && EXTRA="$EXTRA $MENUS_OLD_CROSSPLAY"
rc=0
for ph in k b; do
    KO_EXTRA_PLUGINS="$EXTRA" MENUS_PHASE=$ph KO_HOME_DIR="$H" KO_DISPLAY="${MENUS_DISPLAY:-:$(( 500 + $$ % 400 ))}" \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/menus_test.lua" "$SHOTS" 120 > "$SHOTS/phase-$ph.log" 2>&1
    grep -E '^(CHECK|MENUS )' "$SHOTS/phase-$ph.log"
    grep -h "CrossPlay HOME" "$SHOTS/phase-$ph.log" | sed "s/^/phase $ph LOG: /" | cut -c1-200
    grep -h -E 'lua:[0-9]+: ' "$SHOTS/phase-$ph.log" | grep -v -i "font\|audiobook\|^CHECK" | head -5 | sed "s/^/phase $ph ERR: /"
    grep -q "^MENUS $ph PASS" "$SHOTS/phase-$ph.log" || rc=1
done
rm -rf "$H"
[ $rc = 0 ] && echo "MENUS E2E PASS" || echo "MENUS E2E FAIL"
exit $rc
