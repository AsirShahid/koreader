#!/bin/sh
# Core fixes (tier 3): checks and stages the fixes the CrossPlay plugin carries for KOReader core files.
#
#   tools/crossplay/core/stage.sh PLUGIN_OUT_DIR [STOCK_KOREADER_DIR]
#
# PLUGIN_OUT_DIR is a copy of plugins/crossplay.koplugin that is being packaged (a release, a test home). Each line
# of plugins/crossplay.koplugin/core/fixes.txt has its fix in core/diffs/<path>.diff (written by update_fixes.sh),
# which core/loader.lua applies, block by block, to KOReader's own file on the reader.
#
# With STOCK_KOREADER_DIR (an unpacked upstream KOReader: the folder that holds frontend/), each fix must apply to
# that KOReader's file the way the reader applies it (every block there exactly once; tools/crossplay/core/blocks.lua).
# When upstream's file is still the one the fix was made from (the sha256 in fixes.txt), the result must also be the
# fork's file byte for byte, so a stale diff is caught. If a fix does not apply, or upstream already has it, this
# says which and exits 3: rebase the fork onto that KOReader, redo the fix and run update_fixes.sh (or remove the
# line). On a reader the fix would simply not load. An upstream edit elsewhere in the file is fine.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
HERE="$ROOT/tools/crossplay/core"
OUT=$1
STOCK=${2:-}
FIXES="$ROOT/plugins/crossplay.koplugin/core/fixes.txt"
[ -f "$FIXES" ] || { echo "stage.sh: no $FIXES" >&2; exit 2; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
grep -vE '^[[:space:]]*(#|$)' "$FIXES" > "$TMP/list" || true
if [ -n "$STOCK" ]; then
  LJ=${LUAJIT:-$(command -v luajit || true)}
  if [ -z "$LJ" ]; then
    LJ=$(ls -d "${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader/luajit
  fi
  [ -x "$LJ" ] || { echo "stage.sh: no luajit to check the fixes with (set LUAJIT)" >&2; exit 2; }
fi
rm -rf "$OUT/core/frontend" # whole-file fixes of CrossPlay before 0.4
rc=0
n=0
while read -r module path base; do
  [ -n "$module" ] || continue
  n=$((n + 1))
  src="$ROOT/$path"
  diff="$ROOT/plugins/crossplay.koplugin/core/diffs/$path.diff"
  [ -f "$src" ] || { echo "stage.sh: $path is in fixes.txt but not in the fork" >&2; exit 2; }
  [ -f "$diff" ] || { echo "stage.sh: $path has no core/diffs/$path.diff: run tools/crossplay/core/update_fixes.sh" >&2; exit 2; }
  case "$base" in ????????????????????????????????????????????????????????????????) ;; *) echo "stage.sh: $module has no sha256 in fixes.txt" >&2; exit 2 ;; esac
  if [ -n "$STOCK" ]; then
    stock="$STOCK/$path"
    if [ ! -f "$stock" ]; then
      echo "stage.sh: $path is not in $STOCK" >&2; rc=3; continue
    fi
    if cmp -s "$stock" "$src"; then
      echo "stage.sh: $path is the same in upstream and in the fork: upstream has the fix, or the fix is gone. Remove its line from fixes.txt." >&2
      rc=3; continue
    fi
    if ! why=$("$LJ" "$HERE/blocks.lua" apply "$stock" "$diff" "$TMP/out"); then
      echo "stage.sh: the fix for $path does not apply to this KOReader's file ($why):" >&2
      echo "          upstream changed the code where it goes. Rebase the fork onto this KOReader, redo the fix," >&2
      echo "          then tools/crossplay/core/update_fixes.sh." >&2
      rc=3; continue
    fi
    have=$(sha256sum < "$stock" | cut -d' ' -f1)
    if [ "$have" = "$base" ] && ! cmp -s "$TMP/out" "$src"; then
      echo "stage.sh: core/diffs/$path.diff does not turn upstream's file into the fork's: run tools/crossplay/core/update_fixes.sh" >&2
      rc=3; continue
    fi
    [ "$have" = "$base" ] || echo "stage.sh: $path: this KOReader's file is newer than the fix's base; the fix still applies ($why)"
  fi
  mkdir -p "$OUT/core/diffs/$(dirname "$path")"
  [ "$diff" -ef "$OUT/core/diffs/$path.diff" ] || cp "$diff" "$OUT/core/diffs/$path.diff"
done < "$TMP/list"
[ "$rc" = 0 ] || exit "$rc"
echo "stage.sh: $n core fix(es) staged in $OUT/core${STOCK:+, checked against $STOCK}"
