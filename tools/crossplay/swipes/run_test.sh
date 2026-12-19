#!/bin/sh
# Pure-logic tests for a stroke across the page (crossplay_swipes.lua), under KOReader's own LuaJIT (the cached
# linux nightly), with stand-ins for KOReader's modules.
#   tools/crossplay/swipes/run_test.sh
# SWIPES_MUTANT=noflick|noslant|noslow|anyfinger|silent runs the same checks on the code with that part taken out;
# each must fail.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
exec ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" "$ROOT/tools/crossplay/swipes/swipes_core_test.lua"
