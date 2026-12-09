#!/bin/sh
# Runs a pure-logic shelf test under KOReader's own LuaJIT (same VM as the device), no UI.
#   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/<id>_core_test.lua
# Uses the linux nightly that tools/crossplay/headless/run.sh caches ($CROSSPLAY_CACHE).
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
TEST=$(realpath "$1")
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
exec ./luajit -e "package.path = '$ROOT/plugins/shelf.koplugin/?.lua;$ROOT/tools/crossplay/shelf/tests/?.lua;' .. package.path" "$TEST"
