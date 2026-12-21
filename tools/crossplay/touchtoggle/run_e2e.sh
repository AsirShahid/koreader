#!/bin/sh
# Toggle touch screen (buttonshortcuts) in headless KOReader at the Verta's size, with a 12-chapter book open.
#   tools/crossplay/touchtoggle/run_e2e.sh [SHOTS]
# KO_DISPLAY picks the Xvfb display. TOUCH_OLD_BUTTONS=<dir>: use that buttonshortcuts.koplugin instead (the base
# commit's, to see that the single-press checks pass there too and the new ones fail).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(mkdir -p "${1:-$(mktemp -d)}" && cd "${1:-.}" && pwd)
rm -rf "$SHOTS"/*.sdr
python3 "$ROOT/tools/crossplay/touchtoggle/book.py" "$SHOTS/book.epub"
KO_TEST_BOOK="$SHOTS/book.epub" KO_EXTRA_PLUGINS="${TOUCH_OLD_BUTTONS:-}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/touch_toggle_test.lua" "$SHOTS" 120 >"$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|BENCH|TOUCH TOGGLE|HARNESS)' "$SHOTS/ko.log"
grep -q '^TOUCH TOGGLE PASS' "$SHOTS/ko.log"
