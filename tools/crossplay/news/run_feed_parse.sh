#!/bin/sh
# Real feeds through News downloader's XML parser, raw and after CrossPlay's CDATA wrap.
#   tools/crossplay/news/run_feed_parse.sh [DIR]    (default: tools/crossplay/news/feeds)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
DIR=$(realpath "${1:-$ROOT/tools/crossplay/news/feeds}")
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
[ -x "$KO/luajit" ] || { echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2; exit 2; }
cd "$KO"
exec ./luajit -e "package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;$ROOT/plugins/newsdownloader.koplugin/?.lua;' .. package.path" \
  "$ROOT/tools/crossplay/news/feed_parse_test.lua" "$DIR"
