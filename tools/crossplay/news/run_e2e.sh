#!/bin/sh
# HOOPS and RSS end to end in headless KOReader: fixture, then tools/crossplay/headless/news_app_test.lua.
#   tools/crossplay/news/run_e2e.sh [SHOTS_DIR]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
FX=$(mktemp -d "${TMPDIR:-/tmp}/crossplay-news-fx.XXXXXX")
python3 "$HERE/make_fixture.py" "$FX"
NEWS_FIXTURE=$FX "$HERE/../headless/run.sh" "$HERE/../headless/news_app_test.lua" "${1:-./headless-shots}" 120
rm -rf "$FX"
