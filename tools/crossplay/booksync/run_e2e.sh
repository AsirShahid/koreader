#!/bin/sh
# End-to-end headless KOReader test of hash-aware Sync Books with real Bookshelf + CoverBrowser.
#   tools/crossplay/booksync/run_e2e.sh [SHOTS]
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/bookshelf.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/booksync.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
PORT=${BOOKSYNC_PORT:-18779}
python3 "$ROOT/tools/crossplay/booksync/booksync_server.py" "$PORT" 2> "$SHOTS/server.log" &
SPID=$!
sleep 0.5
BOOKSYNC_SERVER="http://127.0.0.1:$PORT" \
KO_EXTRA_PLUGINS="$TP/bookshelf.koplugin" \
KO_HOME_DIR="$H" \
KO_DISPLAY="${BOOKSYNC_DISPLAY:-:$(( 520 + $$ % 400 ))}" \
  "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/booksync_test.lua" "$SHOTS" 180 > "$SHOTS/ko.log" 2>&1
kill "$SPID" 2> /dev/null
grep -E '^(CHECK|BOOKSYNC )' "$SHOTS/ko.log"
rc=0
grep -q '^BOOKSYNC PASS' "$SHOTS/ko.log" || rc=1
if [ $rc = 0 ]; then
  rm -rf "$H"
else
  echo "KO_HOME kept at $H; log at $SHOTS/ko.log"
fi
exit $rc
