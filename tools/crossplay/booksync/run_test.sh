#!/bin/sh
# Pure-logic tests for hash-aware Sync Books under KOReader's own LuaJIT.
#   tools/crossplay/booksync/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$KO"
BOOKSYNC_TMP="$TMP" exec ./luajit \
  -e "require('setupkoenv'); package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" \
  "$ROOT/tools/crossplay/booksync/booksync_core_test.lua"
