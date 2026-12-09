#!/bin/sh
# Rebuilds tools/crossplay/shelf/tests/hearts_vectors.lua from the C++ Hearts rules and computer players.
set -eu
SRC=${CROSSPLAY_CPP:-$HOME/projects/crosspoint-reader}/src/apps_local
OUT=$(cd "$(dirname "$0")/../../tests" && pwd)/hearts_vectors.lua
TMP=${TMPDIR:-/tmp}/hearts_gen
g++ -std=c++17 -O1 -I"$SRC/hearts" -o "$TMP" "$(dirname "$0")/gen_vectors.cpp" "$SRC/hearts/HeartsCore.cpp" "$SRC/hearts/HeartsBrain.cpp"
"$TMP" > "$OUT"
rm -f "$TMP"
echo "wrote $OUT"
