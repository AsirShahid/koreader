#!/bin/sh
# The KOReader the suites run on: the Verta's, named in core.txt beside this file.
#
#   tools/crossplay/headless/core.sh            prints the folder of its unpacked linux build (.../lib/koreader);
#                                               fetched once into $CROSSPLAY_CACHE (default ~/.cache/crossplay-headless)
#   tools/crossplay/headless/core.sh version    prints the version only (v2026.07.2-411-g0fddd7f_2026-12-12)
#
# CROSSPLAY_CORE=<version> runs everything on that nightly instead, CROSSPLAY_CORE=newest (or the older
# CROSSPLAY_REFRESH=1) on upstream's newest: how a newer KOReader is tried before core.txt is moved to it.
#
# Until Dec 20 run.sh took the newest build already in the cache and the logic suites the last one listed there.
# The cache held one build, v2026.07.2-397 of Dec 8, while the Verta had run 411 since Dec 15. Between the two
# KOReader reworked its bookmark list; the bookmarks of CrossPlay 0.5.8 passed every check on 397 and did not
# load on the Verta's.
# Needs: gh (authenticated) and tar with xz, for a build that is not in the cache yet.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
case $(uname -m) in aarch64|arm64) KARCH=arm64 ;; x86_64) KARCH=x86_64 ;; *) echo "core.sh: unsupported arch" >&2; exit 1 ;; esac
want=${CROSSPLAY_CORE:-}
[ -z "$want" ] && [ -n "${CROSSPLAY_REFRESH:-}" ] && want=newest
[ -n "$want" ] || want=$(grep -vE '^[[:space:]]*(#|$)' "$HERE/core.txt" | head -1 | tr -d '[:space:]')
[ -n "$want" ] || { echo "core.sh: no version in $HERE/core.txt" >&2; exit 1; }
if [ "$want" = newest ]; then
  asset=$(gh release view ota -R koreader/koreader --json assets --jq \
    "[.assets[].name | select(test(\"^koreader-linux-$KARCH-v.*_[0-9]{4}-[0-9]{2}-[0-9]{2}\\\\.tar\\\\.xz\$\"))]
     | sort_by(capture(\"_(?<d>[0-9-]{10})\\\\.tar\").d) | last")
  [ -n "$asset" ] || { echo "core.sh: could not ask upstream for its newest nightly" >&2; exit 1; }
else
  asset=koreader-linux-$KARCH-$want.tar.xz
fi
if [ "${1:-}" = version ]; then
  v=${asset#koreader-linux-$KARCH-}
  echo "${v%.tar.xz}"
  exit 0
fi
DIR="$CACHE/$asset.d"
if [ ! -x "$DIR/lib/koreader/luajit" ]; then
  mkdir -p "$CACHE"
  # One fetch at a time (the gates start four suites at once), unpacked beside its place and moved in whole.
  (
    command -v flock > /dev/null 2>&1 && flock 9
    if [ ! -x "$DIR/lib/koreader/luajit" ]; then
      part="$DIR.part.$$"
      rm -rf "$part" "$DIR"
      mkdir -p "$part"
      gh release download ota -R koreader/koreader -p "$asset" -D "$part" --clobber
      tar -xJf "$part/$asset" -C "$part"
      rm -f "$part/$asset"
      mv "$part" "$DIR"
    fi
  ) 9> "$CACHE/.core.lock" >&2 || { echo "core.sh: could not fetch $asset (is it still among upstream's ota assets?)" >&2; exit 1; }
fi
[ -x "$DIR/lib/koreader/luajit" ] || { echo "core.sh: $DIR has no KOReader in it" >&2; exit 1; }
echo "$DIR/lib/koreader"
