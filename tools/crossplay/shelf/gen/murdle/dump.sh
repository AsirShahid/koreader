#!/bin/sh
# Builds the C++ reference dump against ~/projects/crosspoint-reader and runs it: dump.sh [cases per tier]
set -e
SRC=${CROSSPOINT:-$HOME/projects/crosspoint-reader}/src/apps_local
OUT=${TMPDIR:-/tmp}/murdle-dump
c++ -std=c++17 -O2 -I"$SRC/murdle" -I"$SRC/ui" -I"$SRC" "$SRC/murdle/MurdleCore.cpp" "$SRC/murdle/MurdleCast.cpp" \
  "$SRC/murdle/MurdleText.cpp" "$(dirname "$0")/dump.cpp" -o "$OUT"
"$OUT" "$@"
