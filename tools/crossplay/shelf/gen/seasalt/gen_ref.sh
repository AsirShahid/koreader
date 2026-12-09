#!/bin/sh
# Builds ref_dump.cpp against the CrossPlay C++ Sea Salt core and brain and writes ref_vectors.lua,
# which tools/crossplay/shelf/tests/seasalt_core_test.lua replays against the Lua port.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${CROSSPLAY_SRC:-$HOME/projects/crosspoint-reader}/src/apps_local/seasalt
BUILD=${TMPDIR:-/tmp}/seasalt-ref
mkdir -p "$BUILD"
c++ -std=c++17 -O2 -I"$SRC" "$SRC/SeaSaltCore.cpp" "$SRC/SeaSaltBrain.cpp" "$HERE/ref_dump.cpp" -o "$BUILD/ref_dump"
"$BUILD/ref_dump" > "$HERE/ref_vectors.lua"
echo "wrote $HERE/ref_vectors.lua"
