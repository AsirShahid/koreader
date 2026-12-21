#!/bin/sh
# The Bookshelf start menu opens on its first page (tools/crossplay/headless/start_menu_first_page_test.lua):
# portrait and landscape, page forward then reopen, at the Verta's size.
# Run: tools/crossplay/startmenupage/run_e2e.sh SHOTS
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/smpage.XXXXXX")
mkdir -p "$H/books"
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_HOME_DIR="$H" KO_DISPLAY=":${SM_PAGE_DISPLAY:-97}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/start_menu_first_page_test.lua" "$SHOTS" 90 > "$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|STARTPAGE )' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
rm -rf "$H"
grep -q "^STARTPAGE PASS" "$SHOTS/ko.log" && echo "STARTPAGE E2E PASS" || { echo "STARTPAGE E2E FAIL"; exit 1; }
