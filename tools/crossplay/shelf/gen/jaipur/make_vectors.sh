#!/bin/sh
# Rebuilds tests/jaipur_vectors.lua from the C++ Jaipur rules and opponent (needs a C++17 compiler).
#   tools/crossplay/shelf/gen/jaipur/make_vectors.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${CROSSPLAY_SRC:-$HOME/projects/crosspoint-reader}/src/apps_local/jaipur
OUT=$HERE/../../tests/jaipur_vectors.lua
TMP=${TMPDIR:-/tmp}/jaipur_vectors_build
mkdir -p "$TMP"
"${CXX:-c++}" -std=c++17 -O1 -I"$SRC" "$SRC/JaipurCore.cpp" "$SRC/JaipurBrain.cpp" "$HERE/vectors.cpp" -o "$TMP/vectors"
"$TMP/vectors" > "$OUT"
echo "wrote $OUT ($(wc -c < "$OUT") bytes)"
