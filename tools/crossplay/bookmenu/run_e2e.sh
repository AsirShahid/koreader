#!/bin/sh
# Bookshelf footer menus: with the start menu open, tapping a footer corner does what that button says
# (close, or open the other menu) instead of KOReader's bottom-left ToggleFrontlight
# (tools/crossplay/headless/bookshelf_corner_menu_test.lua).
# Run: tools/crossplay/bookmenu/run_e2e.sh SHOTS      (BOOKMENU E2E PASS)
# BOOKMENU_MUTANT=1 disables the corner hook; the tap checks must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/bookmenu.XXXXXX")
mkdir -p "$H/books"
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_HOME_DIR="$H" KO_DISPLAY=":${BOOKMENU_DISPLAY:-129}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/bookshelf_corner_menu_test.lua" "$SHOTS" 90 > "$SHOTS/ko.log" 2>&1
rc=0
grep -E '^(CHECK|BOOKMENU )' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rm -rf "$H"
grep -q "^BOOKMENU PASS" "$SHOTS/ko.log" || rc=1
if [ "${BOOKMENU_MUTANT:-}" = "1" ]; then
    if [ $rc -eq 0 ]; then echo "BOOKMENU MUTANT UNEXPECTEDLY PASSED"; exit 1; fi
    echo "BOOKMENU MUTANT FAILED AS EXPECTED"
    exit 0
fi
[ $rc -eq 0 ] && echo "BOOKMENU E2E PASS"
exit $rc
