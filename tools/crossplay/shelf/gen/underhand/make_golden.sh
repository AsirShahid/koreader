#!/bin/sh
# Builds trace.cpp against CrossPlay's C++ Underhand sources and writes golden.txt next to it.
# Needs a C++17 compiler. CROSSPOINT=<crosspoint-reader checkout> (default ~/projects/crosspoint-reader).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
CP=${CROSSPOINT:-$HOME/projects/crosspoint-reader}
SRC=$CP/src/apps_local/underhand
JS=$CP/freeink-sdk/libs/network/JsonSax
OUT=${TMPDIR:-/tmp}/underhand-trace
${CXX:-c++} -std=c++17 -O1 -I"$SRC" -I"$JS/include" "$HERE/trace.cpp" "$SRC/UnderhandCards.cpp" \
  "$SRC/UnderhandEngine.cpp" "$SRC/UnderhandView.cpp" "$JS/src/StreamingJsonParser.cpp" -o "$OUT"
"$OUT" > "$HERE/golden.txt"
wc -l "$HERE/golden.txt"
