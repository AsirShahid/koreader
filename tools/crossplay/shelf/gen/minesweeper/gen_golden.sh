#!/bin/sh
# Rebuilds golden.lua from the real CrossPlay C++ (needs g++ and the crosspoint-reader checkout).
set -e
cd "$(dirname "$0")"
SRC=${CROSSPOINT:-$HOME/projects/crosspoint-reader}/src/apps_local/minesweeper
BUILD=${TMPDIR:-/tmp}/minesweeper-golden
mkdir -p "$BUILD"
g++ -std=c++17 -O2 -I"$SRC" gen_golden.cpp -o "$BUILD/gen_golden"
"$BUILD/gen_golden" > golden.lua
echo "wrote $(pwd)/golden.lua"
