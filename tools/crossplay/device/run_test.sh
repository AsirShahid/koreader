#!/bin/sh
# Pure-logic tests for CrossPlay's device capability table under KOReader's own LuaJIT (the cached linux nightly).
#   tools/crossplay/device/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
CROSSPLAY_ROOT="$ROOT" exec ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" "$ROOT/tools/crossplay/device/caps_test.lua"
