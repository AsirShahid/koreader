#!/bin/sh
# The Wi-Fi saver's rules, and the saver with KOReader's PocketBook driver (the fork's device.lua) against a firmware
# that switches idle Wi-Fi off by itself, under KOReader's own LuaJIT (the cached linux nightly).
#   tools/crossplay/wifisaver/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
cd "$KO"
P="package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path"
./luajit -e "$P" "$ROOT/tools/crossplay/wifisaver/wifisaver_core_test.lua" > /dev/null || {
  ./luajit -e "$P" "$ROOT/tools/crossplay/wifisaver/wifisaver_core_test.lua"; exit 1; }
DRIVER="$ROOT/frontend/device/pocketbook/device.lua" ./luajit -e "$P" "$ROOT/tools/crossplay/wifisaver/driver_idle_test.lua"
exec ./luajit -e "$P" "$ROOT/tools/crossplay/wifisaver/wifisaver_core_test.lua"
