#!/bin/sh
# Pure-logic tests for the Kobo autostart module under KOReader's own LuaJIT (the cached linux nightly).
#   tools/crossplay/autostart/run_test.sh
# The shell scripts it installs have their own suite: run_shell_test.sh.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$KO"
CROSSPLAY_ROOT="$ROOT" AUTOSTART_TMP="$TMP" ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" "$ROOT/tools/crossplay/autostart/autostart_test.lua"
