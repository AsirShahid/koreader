#!/bin/sh
# Pure-logic tests for what a row of the search list says (crossplay_passages.lua), under KOReader's own LuaJIT
# (the cached linux nightly).
#   tools/crossplay/search/run_test.sh
# PASSAGES_MUTANT=nomerge|nosentence|nokeep runs the same checks on the code with that part taken out; each must fail.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
exec ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" "$ROOT/tools/crossplay/search/passages_core_test.lua"
