#!/bin/sh
# Compare home-screen plugins on the Verta's KOReader (headless, 1072x1448), with CrossPlay's plugins loaded.
#   tools/crossplay/home/compare.sh OUT_DIR NAME PLUGIN_DIR|- START_WITH BOOK...
# NAME labels the run; PLUGIN_DIR is an unpacked <name>.koplugin to add ("-" for none); START_WITH is the
# start_with value to set ("" keeps KOReader's default). The first three books are opened (history), all are
# in the library. Screens land in OUT_DIR/NAME/.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
OUT=$1; NAME=$2; PLUGIN=$3; START=$4; shift 4
SHOTS="$OUT/$NAME"; rm -rf "$SHOTS"; mkdir -p "$SHOTS"
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
H=$(mktemp -d "$CACHE/home.XXXXXX")
mkdir -p "$H/plugins" "$H/books"
[ "$PLUGIN" != "-" ] && cp -r "$PLUGIN" "$H/plugins/"
READ=""; n=0
for b in "$@"; do
    cp "$b" "$H/books/"; n=$((n + 1)); sleep 1   # distinct mtimes: newest added last
    [ $n -le 3 ] && READ="$READ|$H/books/$(basename "$b")"
done
export HOME_BOOKS="$H/books" HOME_READ="${READ#|}" HOME_START="$START"
D0=${HOME_DISPLAY:-93}
HOME_PHASE=seed KO_DISPLAY=":$D0" KO_HOME_DIR="$H" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/home_compare.lua" "$SHOTS" 120 > "$SHOTS/seed.log" 2>&1
sleep 2
HOME_PHASE=boot KO_DISPLAY=":$((D0 + 1))" KO_HOME_DIR="$H" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/home_compare.lua" "$SHOTS" 90 > "$SHOTS/boot.log" 2>&1
grep -h '^HOME' "$SHOTS/seed.log" "$SHOTS/boot.log" | sed "s/^/$NAME: /"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/seed.log" "$SHOTS/boot.log" | grep -v -i "btmediacontrol\|audiobook" | head -5 | sed "s/^/$NAME ERR: /"
rm -rf "$H"
