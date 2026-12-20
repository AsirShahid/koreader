#!/bin/sh
# Pure-logic tests for the download x4stats and news rules under KOReader's own LuaJIT (the cached linux nightly).
#   tools/crossplay/x4stats/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
exec ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" "$ROOT/tools/crossplay/wifisaver/wifisaver_core_test.lua"
