#!/bin/sh
# Headless KOReader for testing this fork's plugins on Linux (arm64 or x86_64), no device needed.
#
#   tools/crossplay/headless/run.sh TEST.lua [SHOTS_DIR] [TIMEOUT_S]
#
# Downloads the newest upstream linux nightly (same Lua frontend as the pocketbookhf build) into
# $CROSSPLAY_CACHE (default ~/.cache/crossplay-headless), makes a fresh KO_HOME with the plugins listed in
# tools/crossplay/plugins.txt symlinked in, and runs KOReader at the Verta's 1072x1448 under Xvfb.
# TEST.lua runs 1.5 s after the UI is up (patch 2-harness.lua); it can call any KOReader API, take
# screenshots with require("device").screen:shot(os.getenv("KO_SHOTS") .. "/name.png") and must end with
# require("ui/uimanager"):quit(). Put an EPUB in $KO_HOME/books via KO_TEST_BOOK=/path/book.epub.
# KO_HOME_DIR=<dir> reuses a KO_HOME between runs (to test saved state); KO_DISPLAY picks the Xvfb display.
# A KO_HOME made here is removed after a passing run; a failing run keeps it, and so does KO_KEEP_HOME=1.
# Needs: gh (authenticated), Xvfb, tar with xz.
set -eu
TEST=$(realpath "$1")
SHOTS=$(realpath -m "${2:-./headless-shots}")
TIMEOUT=${3:-90}
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
case $(uname -m) in aarch64|arm64) KARCH=arm64 ;; x86_64) KARCH=x86_64 ;; *) echo "unsupported arch"; exit 1 ;; esac
mkdir -p "$CACHE" "$SHOTS"

cached=$(ls -d "$CACHE"/koreader-linux-$KARCH-*.d 2>/dev/null | tail -1 || true)
if [ -n "$cached" ] && [ -z "${CROSSPLAY_REFRESH:-}" ]; then
  # Reuse the cached nightly (set CROSSPLAY_REFRESH=1 to fetch the newest one).
  asset=$(basename "$cached" .d)
else
asset=$(gh release view ota -R koreader/koreader --json assets --jq \
  "[.assets[].name | select(test(\"^koreader-linux-$KARCH-v.*_[0-9]{4}-[0-9]{2}-[0-9]{2}\\\\.tar\\\\.xz\$\"))]
   | sort_by(capture(\"_(?<d>[0-9-]{10})\\\\.tar\").d) | last")
fi
if [ ! -d "$CACHE/$asset.d" ]; then
  gh release download ota -R koreader/koreader -p "$asset" -D "$CACHE" --clobber
  mkdir -p "$CACHE/$asset.d" && tar -xJf "$CACHE/$asset" -C "$CACHE/$asset.d" && rm -f "$CACHE/$asset"
fi
KO="$CACHE/$asset.d/lib/koreader"

HOME_DIR=${KO_HOME_DIR:-$(mktemp -d "$CACHE/home.XXXXXX")}
mkdir -p "$HOME_DIR/plugins" "$HOME_DIR/patches" "$HOME_DIR/books"
cp "$(dirname "$0")/2-harness.lua" "$HOME_DIR/patches/"
while read -r p; do
  [ -n "$p" ] && ln -sfn "$ROOT/plugins/$p.koplugin" "$HOME_DIR/plugins/$p.koplugin"
done < "$ROOT/tools/crossplay/plugins.txt"
# KO_EXTRA_PLUGINS="dir1 dir2": more <name>.koplugin folders to link in (e.g. from tools/crossplay/thirdparty.sh).
for p in ${KO_EXTRA_PLUGINS:-}; do
  ln -sfn "$p" "$HOME_DIR/plugins/$(basename "$p")"
done
[ -n "${KO_TEST_BOOK:-}" ] && cp "$KO_TEST_BOOK" "$HOME_DIR/books/"

DISP=${KO_DISPLAY:-:91}
Xvfb "$DISP" -screen 0 1072x1448x24 -nolisten tcp > /dev/null 2>&1 &
XPID=$!
sleep 0.5
set +e
(cd "$KO" && DISPLAY=$DISP KO_HOME=$HOME_DIR KO_HARNESS=$TEST KO_SHOTS=$SHOTS CROSSPLAY_ROOT=$ROOT \
  EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300 SDL_AUDIODRIVER=dummy \
  timeout -k 10 "$TIMEOUT" ./reader.lua "$HOME_DIR/books" 2>&1)
rc=$?
kill "$XPID" 2> /dev/null
# A home this script made itself is throwaway: remove it after a passing run (a failed run, KO_KEEP_HOME=1 or a
# caller-supplied KO_HOME_DIR keeps it). Updater tests copy ~270 MB into it, so unremoved homes fill the disk.
if [ -z "${KO_HOME_DIR:-}" ] && [ "$rc" = 0 ] && [ -z "${KO_KEEP_HOME:-}" ]; then
  case "$HOME_DIR" in "$CACHE"/home.?*) rm -rf "$HOME_DIR"; echo "KO_HOME removed; screenshots in $SHOTS; exit $rc"; exit $rc ;; esac
fi
echo "KO_HOME kept at $HOME_DIR; screenshots in $SHOTS; exit $rc"
exit $rc
