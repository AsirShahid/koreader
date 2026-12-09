#!/bin/sh
# Rebuilds tools/crossplay/shelf/tests/solitaire_vectors.lua from the C++ Klondike rules.
set -eu
SRC=${CROSSPLAY_CPP:-$HOME/projects/crosspoint-reader}/src/apps_local
OUT=$(cd "$(dirname "$0")/../../tests" && pwd)/solitaire_vectors.lua
TMP=${TMPDIR:-/tmp}/sol_gen
g++ -std=c++17 -O1 -I"$SRC/solitaire" -o "$TMP" "$(dirname "$0")/gen_vectors.cpp" "$SRC/solitaire/SolitaireCore.cpp"
"$TMP" > "$OUT"
rm -f "$TMP"
echo "wrote $OUT"
