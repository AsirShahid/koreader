#!/bin/sh
# Checks the Lua engine against the C++ one: builds a reference driver from the CrossPlay sources, then plays
# random games in Lua, searches sampled positions with both, and compares best move, score and node count.
#   tools/crossplay/shelf/gen/chess/compare.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../../../.." && pwd)
SRC=${CROSSPOINT_SRC:-$HOME/projects/crosspoint-reader/src/apps_local/chess}
OUT=${TMPDIR:-/tmp}/chess-ref
mkdir -p "$OUT"
c++ -std=c++17 -O2 -I"$SRC" "$SRC/ChessCore.cpp" "$SRC/ChessEngine.cpp" "$HERE/ref_search.cpp" -o "$OUT/ref_search"
cd "$ROOT"
export CROSSPLAY_CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
CHESS_REF="$OUT/ref_search" tools/crossplay/shelf/run_core_test.sh "$HERE/compare.lua"
