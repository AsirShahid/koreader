#!/bin/sh
# Core fixes (tier 3): puts the fork's fixed KOReader core files where the CrossPlay plugin ships them.
#
#   tools/crossplay/core/stage.sh PLUGIN_OUT_DIR [STOCK_KOREADER_DIR]
#
# PLUGIN_OUT_DIR is a copy of plugins/crossplay.koplugin that is being packaged (a release, a test home).
# For each line of plugins/crossplay.koplugin/core/fixes.txt the fork's file is copied to
# PLUGIN_OUT_DIR/core/<path>, where core/loader.lua looks for it.
#
# With STOCK_KOREADER_DIR (an unpacked upstream KOReader: the folder that holds frontend/), each of
# upstream's files must be the one the fix was made from (the sha256 in fixes.txt). If one is not, this
# prints which and exits 3: upstream changed that file, so rebase the fork onto that KOReader, redo the fix
# on the new file and run tools/crossplay/core/update_fixes.sh. On a reader the fix would simply not load.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
OUT=$1
STOCK=${2:-}
FIXES="$ROOT/plugins/crossplay.koplugin/core/fixes.txt"
[ -f "$FIXES" ] || { echo "stage.sh: no $FIXES" >&2; exit 2; }
LIST=$(mktemp)
trap 'rm -f "$LIST"' EXIT
grep -vE '^[[:space:]]*(#|$)' "$FIXES" > "$LIST" || true
rc=0
n=0
while read -r module path base; do
  [ -n "$module" ] || continue
  n=$((n + 1))
  src="$ROOT/$path"
  [ -f "$src" ] || { echo "stage.sh: $path is in fixes.txt but not in the fork" >&2; exit 2; }
  case "$base" in ????????????????????????????????????????????????????????????????) ;; *) echo "stage.sh: $module has no sha256 in fixes.txt" >&2; exit 2 ;; esac
  if [ -n "$STOCK" ]; then
    stock="$STOCK/$path"
    if [ ! -f "$stock" ]; then
      echo "stage.sh: $path is not in $STOCK" >&2; rc=3; continue
    fi
    have=$(sha256sum < "$stock" | cut -d' ' -f1)
    if cmp -s "$stock" "$src"; then
      echo "stage.sh: $path is the same in upstream and in the fork: upstream has the fix, or the fix is gone. Remove its line from fixes.txt." >&2
      rc=3; continue
    fi
    if [ "$have" != "$base" ]; then
      echo "stage.sh: upstream's $path is not the file the fix was made from" >&2
      echo "          (fixes.txt $base, this KOReader $have)." >&2
      echo "          Rebase the fork onto this KOReader, redo the fix, then tools/crossplay/core/update_fixes.sh." >&2
      rc=3; continue
    fi
  fi
  mkdir -p "$OUT/core/$(dirname "$path")"
  cp "$src" "$OUT/core/$path"
done < "$LIST"
[ "$rc" = 0 ] || exit "$rc"
echo "stage.sh: $n core fix(es) staged in $OUT/core${STOCK:+, checked against $STOCK}"
