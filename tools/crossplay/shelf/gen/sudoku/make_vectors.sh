#!/bin/sh
# Rebuilds tools/crossplay/shelf/tests/sudoku_vectors.lua from CrossPlay's C++ Sudoku generator.
#   tools/crossplay/shelf/gen/sudoku/make_vectors.sh [path to crosspoint-reader]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${1:-$HOME/projects/crosspoint-reader}/src/apps_local/sudoku
OUT=$HERE/../../tests/sudoku_vectors.lua
TMP=$(mktemp -d)
c++ -std=c++17 -O2 -I"$SRC" "$HERE/vectors.cpp" "$SRC/SudokuCore.cpp" -o "$TMP/vectors"
"$TMP/vectors" > "$OUT"
rm -rf "$TMP"
echo "wrote $OUT ($(grep -c 'level =' "$OUT") puzzles)"
