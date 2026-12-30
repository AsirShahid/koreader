#!/bin/sh
# The other readers' reading history into this reader's statistics (crossplay_history.lua), and the Verta's shelves on
# the Kobo (crossplay_kobosetup.lua), on real SQLite under KOReader's own LuaJIT.
#   tools/crossplay/history/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$KO"
HISTORY_TMP="$TMP" ./luajit -e "dofile('setupkoenv.lua'); package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" \
    "$ROOT/tools/crossplay/history/history_core_test.lua"
