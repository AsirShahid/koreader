#!/bin/sh
# Fetch the NEWEST release of Kinda and Bookshelf (not the pinned one) and unpack each to OUT_DIR/<folder>.
#   tools/crossplay/upstream_plugins.sh OUT_DIR
# Newest = the latest release GitHub lists (not a draft, not a prerelease). The release's zip assets differ in name
# from release to release, so each zip is looked into and the one that holds <folder>/main.lua is used.
# Writes OUT_DIR/upstream.list, one line per plugin: "folder repo tag asset pinned-tag" (read by upstream_check.sh).
# Point CROSSPLAY_THIRDPARTY_OVERRIDE_DIR at OUT_DIR (tools/crossplay/thirdparty.sh) to run the suites on them.
# Needs gh (GITHUB_TOKEN or GH_TOKEN, or a logged-in gh) and unzip. Exits 1 when a plugin cannot be resolved.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$(mkdir -p "$1" && cd "$1" && pwd)
DL="$OUT/.dl"
mkdir -p "$DL"
meta_version() { sed -n 's/.*version *= *"\([^"]*\)".*/\1/p' "$1/_meta.lua" | head -1; }
: > "$OUT/upstream.list"
for pair in kinda.koplugin:RodrickRK/kinda.koplugin bookshelf.koplugin:AndyHazz/bookshelf.koplugin; do
    folder=${pair%%:*}
    repo=${pair#*:}
    tag=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
    [ -n "$tag" ] || { echo "no release found for $repo"; exit 1; }
    pinned=$(grep -v '^#' "$ROOT/tools/crossplay/thirdparty.txt" | awk -v f="$folder" '$1 == f { print $3 }')
    found=
    for asset in $(gh api "repos/$repo/releases/tags/$tag" --jq '.assets[].name | select(test("\\.zip$"))'); do
        mkdir -p "$DL/$folder-$tag"
        gh release download "$tag" -R "$repo" -p "$asset" -D "$DL/$folder-$tag" --clobber
        if unzip -l "$DL/$folder-$tag/$asset" | awk '{ print $4 }' | grep -qx "$folder/main.lua"; then
            rm -rf "${OUT:?}/$folder"
            unzip -q -o "$DL/$folder-$tag/$asset" "$folder/*" -d "$OUT"
            test -f "$OUT/$folder/_meta.lua" && test -f "$OUT/$folder/main.lua" || { echo "$asset has no $folder/_meta.lua and main.lua"; exit 1; }
            echo "$folder $repo $tag $asset ${pinned:-none}" >> "$OUT/upstream.list"
            echo "$folder: $repo $tag ($asset), pinned ${pinned:-none}, _meta version $(meta_version "$OUT/$folder")"
            found=1
            break
        fi
    done
    [ -n "$found" ] || { echo "no zip asset of $repo $tag holds $folder/main.lua"; exit 1; }
done
