#!/bin/sh
# One upstream KOReader nightly package, checked:
#
#   tools/crossplay/core/fetch_upstream.sh MODEL VERSION DEST_DIR
#
# MODEL is upstream's package name (pocketbookhf, kobo, kobov5, linux-x86_64), VERSION as in
# tools/crossplay/headless/core.txt (v2026.07.2-411-g0fddd7f_2026-12-12). Upstream's GitHub "ota" release keeps only
# its last three nightlies; build.koreader.rocks keeps them for weeks, with a .sha256 beside each file. So the build
# server goes first (checksum checked), then GitHub. Prints the URL the file came from: the one a koreader-ota*.json
# should name, the build server's when it has the file, as it outlives the GitHub copy.
set -eu
MODEL=$1
VER=$2
DEST=$3
asset=koreader-$MODEL-$VER.tar.xz
dir=$(printf '%s' "$VER" | sed -e 's/^v//' -e 's/_[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}$//')
build=https://build.koreader.rocks/download/nightly/$dir/$asset
mkdir -p "$DEST"
if curl -sfL --retry 3 --max-time 600 -o "$DEST/$asset" "$build" \
   && curl -sfL --retry 3 --max-time 60 -o "$DEST/$asset.sha256" "$build.sha256"; then
  want=$(cut -d' ' -f1 < "$DEST/$asset.sha256")
  have=$(sha256sum "$DEST/$asset" | cut -d' ' -f1)
  rm -f "$DEST/$asset.sha256"
  [ "$want" = "$have" ] || { echo "fetch_upstream.sh: $asset does not match the build server's checksum" >&2; exit 1; }
  echo "$build"
  exit 0
fi
gh release download ota -R koreader/koreader -p "$asset" -D "$DEST" --clobber >&2 \
  || { echo "fetch_upstream.sh: $asset is neither on build.koreader.rocks nor among upstream's ota assets" >&2; exit 1; }
echo "https://github.com/koreader/koreader/releases/download/ota/$asset"
