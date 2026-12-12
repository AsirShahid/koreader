#!/bin/sh
# The path from Kinda's Home to the home-screen switch, step by step, at Verta size (headless).
# Run: tools/crossplay/homewalk/run.sh SHOTS
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:?shots dir}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
[ -d "$TP/kinda.koplugin" ] || "$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > /dev/null
mkdir -p "$SHOTS"
H=$(mktemp -d "$CACHE/homewalk.XXXXXX")
mkdir -p "$H/books"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
KO_EXTRA_PLUGINS="$TP/kinda.koplugin" KO_HOME_DIR="$H" KO_DISPLAY=":$(( 500 + $$ % 400 ))" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/homewalk_test.lua" "$SHOTS" 120 2>&1 | grep -E "^(HOME|SETTINGS|TAPPED|TOOLS|CrossPlay row|CROSSPLAY|HOME SCREEN|CHOICES|STEP FAIL|HOMEWALK)"
rm -rf "$H"
