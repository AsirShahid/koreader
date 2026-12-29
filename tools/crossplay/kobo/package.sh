#!/bin/sh
# Kobo package for CrossPlay: the upstream kobo (Kobo software 4.x) or kobov5 (5.x and 6.x) nightly named in
# tools/crossplay/headless/core.txt, the KOReader the suites run on, with the CrossPlay plugins, the core patch
# files, the pinned third-party plugins and NickelMenu v0.6.0, which puts KOReader in the menu at the bottom right
# of the Kobo home screen.
#
#   tools/crossplay/kobo/package.sh PLUGINS_DIR THIRDPARTY_DIR OUT_ZIP [MODEL] [SETUP_FILE]
#
# PLUGINS_DIR holds the *.koplugin folders to ship (out/crossplay-plugins in the release job, core fixes staged),
# THIRDPARTY_DIR the pinned third-party plugin folders (out/thirdparty). SETUP_FILE, a private crossplay-setup.lua
# with /mnt/onboard paths, goes in .adds/koreader/ for a USB install; a published release never carries one.
# The last line printed is "OTA <git-rev> <asset> <url> <sha256> <bytes>", for koreader-ota-MODEL.json.
#
# On the Kobo: copy the zip's .adds and .kobo folders to the top of the KOBOeReader drive (merging), then eject.
# The Kobo installs NickelMenu from .kobo/KoboRoot.tgz while it restarts.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PLUG=$1
TP=$2
OUT=$3
MODEL=kobo
SETUP=
[ $# -ge 4 ] && MODEL=$4
[ $# -ge 5 ] && SETUP=$5
case $OUT in /*) ;; *) OUT=$PWD/$OUT ;; esac
case $MODEL in kobo|kobov5) ;; *) echo "package.sh: MODEL is kobo or kobov5, not $MODEL" >&2; exit 2 ;; esac
NM_URL=https://github.com/pgaskin/NickelMenu/releases/download/v0.6.0/KoboRoot.tgz
NM_SHA=322ff9aa863860e8f5f7e0b55cae561c54bf95983b9bce1d19819d1225d064af
VER=$(sh "$ROOT/tools/crossplay/headless/core.sh" version)
W=$(mktemp -d)
trap 'rm -r -f "$W"' EXIT
url=$(sh "$ROOT/tools/crossplay/core/fetch_upstream.sh" "$MODEL" "$VER" "$W/dl")
asset=koreader-$MODEL-$VER.tar.xz
mkdir -p "$W/pkg/.adds/nm" "$W/pkg/.kobo"
tar -xJf "$W/dl/$asset" -C "$W/pkg/.adds"
K=$W/pkg/.adds/koreader
{ [ -f "$K/koreader.sh" ] && [ -f "$K/git-rev" ]; } || { echo "package.sh: $asset has no koreader/koreader.sh" >&2; exit 1; }
# Each core fix must apply to this KOReader's own file, as it must to the Verta's (exit 3 otherwise).
sh "$ROOT/tools/crossplay/core/stage.sh" "$PLUG/crossplay.koplugin" "$K" >&2
cp -r "$PLUG"/* "$K/plugins/"
if [ -d "$TP" ]; then cp -r "$TP"/* "$K/plugins/"; fi
mkdir -p "$K/patches"
cp "$ROOT/plugins/crossplay.koplugin/core/1-crossplay-core.lua" "$ROOT/plugins/crossplay.koplugin/core/8-crossplay-exit.lua" "$K/patches/"
curl -sfL --retry 3 --max-time 120 -o "$W/pkg/.kobo/KoboRoot.tgz" "$NM_URL"
[ "$(sha256sum "$W/pkg/.kobo/KoboRoot.tgz" | cut -d' ' -f1)" = "$NM_SHA" ] \
  || { echo "package.sh: NickelMenu KoboRoot.tgz does not match its pinned checksum" >&2; exit 1; }
printf '%s\n' '# KOReader in NickelMenu (the menu at the bottom right of the Kobo home screen). Written by CrossPlay.' \
  'menu_item:main:KOReader:cmd_spawn:quiet:exec /mnt/onboard/.adds/koreader/koreader.sh' > "$W/pkg/.adds/nm/koreader"
if [ -n "$SETUP" ]; then cp "$SETUP" "$K/crossplay-setup.lua"; fi
rm -f "$OUT"
(cd "$W/pkg" && zip -qr "$OUT" .adds .kobo)
echo "OTA $(cat "$K/git-rev") $asset $url $(sha256sum "$W/dl/$asset" | cut -d' ' -f1) $(wc -c < "$W/dl/$asset" | tr -d ' ')"
