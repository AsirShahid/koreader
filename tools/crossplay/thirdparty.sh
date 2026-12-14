#!/bin/sh
# Fetch the third-party plugins pinned in tools/crossplay/thirdparty.txt, check their SHA-256 and unpack them.
#   tools/crossplay/thirdparty.sh OUT_DIR [DL_DIR]
# OUT_DIR/<folder>.koplugin for every pinned plugin. The ones marked "ota" also get the marker file
# .crossplay-thirdparty ("repo tag"), which tells CrossPlay's updater to install them only when missing or
# older (crossplay_updater.lua); the release workflow copies those into crossplay-plugins.zip.
# Lists what it unpacked in OUT_DIR/thirdparty.list ("folder (repo tag)") and OUT_DIR/ota.list (folders).
# Used by .github/workflows/crossplay-release.yml and the headless tests. Needs gh (authenticated) and unzip.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$1
DL=${2:-$OUT/.dl}
mkdir -p "$OUT" "$DL" "$OUT/.stamps"
# Gates run several suites at once and each calls this: one at a time, and a folder already unpacked from the same
# verified asset is left alone (re-unpacking deleted files under a KOReader that was running on them).
if command -v flock > /dev/null 2>&1; then exec 9> "$OUT/.lock"; flock 9; fi
: > "$OUT/thirdparty.list"
: > "$OUT/ota.list"
grep -v '^#' "$ROOT/tools/crossplay/thirdparty.txt" | while read -r folder repo tag asset sha ota; do
    [ -n "$folder" ] || continue
    if [ ! -f "$DL/$asset" ] || ! echo "$sha  $DL/$asset" | sha256sum -c - > /dev/null 2>&1; then
        gh release download "$tag" -R "$repo" -p "$asset" -D "$DL" --clobber
    fi
    echo "$sha  $DL/$asset" | sha256sum -c -
    stamp="$OUT/.stamps/$folder"
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$sha" ] && [ -f "$OUT/$folder/main.lua" ]; then
        : # unpacked from this very asset already (the stamp sits outside the folder, so it never ships)
    else
        rm -rf "${OUT:?}/$folder"
        unzip -q -o "$DL/$asset" "$folder/*" -d "$OUT"
        test -f "$OUT/$folder/_meta.lua" && test -f "$OUT/$folder/main.lua" \
            || { echo "$asset has no $folder/main.lua"; exit 1; }
        echo "$sha" > "$stamp"
    fi
    if [ "${ota:-}" = "ota" ]; then
        echo "$repo $tag" > "$OUT/$folder/.crossplay-thirdparty"
        echo "$folder" >> "$OUT/ota.list"
    fi
    echo "$folder ($repo $tag)" >> "$OUT/thirdparty.list"
done
cat "$OUT/thirdparty.list"
