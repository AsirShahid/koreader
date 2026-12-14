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
# The fork's core fixes (tools/crossplay/core) are loaded as on a reader; KO_NO_CORE_SHIM=1 starts without their patch file.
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
# A real folder already in plugins/ (a test put an older release there, or an update was installed into this
# home) stays as it is. Never link over it: `ln -sfn` onto a folder puts the link INSIDE it, pointing at the
# source tree, and the updater's cleanup (purgeDir) follows links and empties what they point to.
# The one folder this script makes itself (the crossplay plugin's copy, below, marked .harness-core) is
# thrown away and linked afresh at every run.
link_plugin() {
  if [ -d "$2" ] && [ ! -L "$2" ]; then
    [ -f "$2/.harness-core" ] || return 0
    find "$2" -depth -delete
  fi
  ln -sfn "$1" "$2"
}
while read -r p; do
  [ -n "$p" ] && link_plugin "$ROOT/plugins/$p.koplugin" "$HOME_DIR/plugins/$p.koplugin"
done < "$ROOT/tools/crossplay/plugins.txt"
# KO_EXTRA_PLUGINS="dir1 dir2": more <name>.koplugin folders to link in (e.g. from tools/crossplay/thirdparty.sh).
for p in ${KO_EXTRA_PLUGINS:-}; do
  link_plugin "$p" "$HOME_DIR/plugins/$(basename "$p")"
done
# Core fixes (tools/crossplay/core): in a package the crossplay plugin carries the fork's fixed KOReader core
# fixes in core/diffs/, and KOReader's patch hook applies them at start. The same here: when the plugin in
# use is this tree's (not an older one a test linked in with KO_EXTRA_PLUGINS, nor a real folder), its link
# becomes a copy (no links inside: see above) with the fixed files staged and checked against this KOReader
# (a changed upstream file stops the run: see stage.sh), and the patch file sits in patches/ as in the full
# package. KO_NO_CORE_SHIM=1 leaves the patch file out, as after an update from a version without core
# fixes: the plugin then installs it itself.
CP="$HOME_DIR/plugins/crossplay.koplugin"
if [ -f "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" ] && [ -L "$CP" ] \
    && [ "$(readlink "$CP")" = "$ROOT/plugins/crossplay.koplugin" ]; then
  rm -f "$CP"
  cp -r "$ROOT/plugins/crossplay.koplugin" "$CP"
  : > "$CP/.harness-core"
  "$ROOT/tools/crossplay/core/stage.sh" "$CP" "$KO" > /dev/null
  [ -n "${KO_NO_CORE_SHIM:-}" ] || cp "$ROOT/plugins/crossplay.koplugin/core/1-crossplay-core.lua" \
    "$ROOT/plugins/crossplay.koplugin/core/8-crossplay-exit.lua" "$HOME_DIR/patches/"
fi
[ -n "${KO_TEST_BOOK:-}" ] && cp "$KO_TEST_BOOK" "$HOME_DIR/books/"

DISP=${KO_DISPLAY:-:91}
# Start Xvfb and wait until it says it is ready (-displayfd), up to 20 s. A fixed 0.5 s pause was too short
# under the gates' load: KOReader then found no display ("Cannot initialize SDL: No available video device").
# A display still held by a server that is going away (a previous run on the same number) is tried again for
# up to 5 s; after that the run goes on as before, on whatever server holds the number.
XRDY=$(mktemp)
tries=0
while :; do
    Xvfb "$DISP" -screen 0 1072x1448x24 -nolisten tcp -displayfd 3 3>"$XRDY" > /dev/null 2>&1 &
    XPID=$!
    i=0
    while [ ! -s "$XRDY" ] && kill -0 "$XPID" 2> /dev/null && [ $i -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
    if [ -s "$XRDY" ]; then break; fi
    if kill -0 "$XPID" 2> /dev/null; then echo "HARNESS Xvfb $DISP not ready after 20 s"; break; fi
    tries=$((tries + 1))
    if [ $tries -ge 10 ]; then echo "HARNESS Xvfb $DISP would not start (display in use by another run?)"; break; fi
    sleep 0.5
done
rm -f "$XRDY"
set +e
(cd "$KO" && DISPLAY=$DISP KO_HOME=$HOME_DIR KO_HARNESS=$TEST KO_SHOTS=$SHOTS CROSSPLAY_ROOT=$ROOT \
  EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300 SDL_AUDIODRIVER=dummy \
  timeout -k 10 "$TIMEOUT" ./reader.lua "$HOME_DIR/books" 2>&1)
rc=$?
kill "$XPID" 2> /dev/null
# Wait until it is gone, so the next run on the same display number does not meet a server still going away.
wait "$XPID" 2> /dev/null
# A home this script made itself is throwaway: remove it after a passing run (a failed run, KO_KEEP_HOME=1 or a
# caller-supplied KO_HOME_DIR keeps it). Updater tests copy ~270 MB into it, so unremoved homes fill the disk.
if [ -z "${KO_HOME_DIR:-}" ] && [ "$rc" = 0 ] && [ -z "${KO_KEEP_HOME:-}" ]; then
  case "$HOME_DIR" in "$CACHE"/home.?*) rm -rf "$HOME_DIR"; echo "KO_HOME removed; screenshots in $SHOTS; exit $rc"; exit $rc ;; esac
fi
echo "KO_HOME kept at $HOME_DIR; screenshots in $SHOTS; exit $rc"
exit $rc
