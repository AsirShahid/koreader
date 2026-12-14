#!/bin/sh
# Core fixes over an update, as a reader gets them (headless KOReader, three starts on one home):
#   A  the previous release's plugins are installed; its own updater installs a crossplay-plugins.zip
#      built from this tree the way crossplay-release.yml builds it (plugins + tools/crossplay/core/stage.sh)
#   B  first start of the new plugins: the patch file is installed, KOReader restarts once
#   C  the fixed driver is the one require() hands out
#   tools/crossplay/core/run_update_e2e.sh SHOTS_DIR [FROM_TAG]      (default: the newest crossplay-v* tag without core fixes)
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(mkdir -p "${1:?shots dir}" && cd "$1" && pwd)
# Default: the newest release WITHOUT core fixes, because this suite is the first core install (a reader
# coming from before 0.4.0). "The newest tag" stopped meaning that once 0.4.0 shipped with a core folder.
newest_without_core() {
    for t in $(git -C "$ROOT" tag -l 'crossplay-v*' --sort=-v:refname); do
        git -C "$ROOT" cat-file -e "$t:plugins/crossplay.koplugin/core" 2>/dev/null || { echo "$t"; return; }
    done
}
FROM_TAG=${2:-$(newest_without_core)}
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
H=$(mktemp -d "$CACHE/coreupd.XXXXXX")
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$H/books" "$H/patches" "$H/plugins" "$W/out/crossplay-plugins"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
cat > "$H/patches/1-zzz-as-pocketbook.lua" <<'LUA'
package.loaded["device/pocketbook/device"] = package.loaded["device/pocketbook/device"] or { stand_in = true }
LUA

# The previous release's plugins, as real folders (what the reader has).
(cd "$ROOT" && git archive "$FROM_TAG" $(sed 's|^\(..*\)$|plugins/\1.koplugin|' tools/crossplay/plugins.txt | while read -r p; do git cat-file -e "$FROM_TAG:$p" 2>/dev/null && echo "$p"; done)) | tar -x -C "$W"
cp -r "$W/plugins/"*.koplugin "$H/plugins/"
FROM=$(sed -n 's/^return "\(.*\)"$/\1/p' "$H/plugins/crossplay.koplugin/crossplay_version.lua")
TO=$(sed -n 's/^return "\(.*\)"$/\1/p' "$ROOT/plugins/crossplay.koplugin/crossplay_version.lua")

# This tree's bundle, as the release workflow makes it ("Plugin bundle" step).
while read -r p; do
  [ -n "$p" ] && cp -r "$ROOT/plugins/$p.koplugin" "$W/out/crossplay-plugins/"
done < "$ROOT/tools/crossplay/plugins.txt"
"$ROOT/tools/crossplay/core/stage.sh" "$W/out/crossplay-plugins/crossplay.koplugin" "$KO" || { echo "CORE UPDATE FAIL: staging"; exit 1; }
python3 - "$W/out" <<'PY'
import os, sys, zipfile
out = sys.argv[1]
with zipfile.ZipFile(os.path.join(out, "crossplay-plugins.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for base, _dirs, files in os.walk(os.path.join(out, "crossplay-plugins")):
        for f in files:
            full = os.path.join(base, f)
            z.write(full, os.path.relpath(full, out))
PY
cp "$W/out/crossplay-plugins.zip" "$H/crossplay-plugins.zip"
echo "bundle: $(python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); print(len(z.namelist()), 'files;', [n for n in z.namelist() if '/core/' in n])" "$H/crossplay-plugins.zip")"

# The source tree must come out of this untouched: the updater empties the folders it replaces, and a link
# from the test home into the tree (the test runner used to make one inside a real plugin folder) is followed.
tree() { (cd "$ROOT" && { git status --porcelain -- plugins; find plugins -maxdepth 2 -path '*.koplugin/*' | wc -l; } | sha256sum); }
TREE_BEFORE=$(tree)

D0=${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}
rc=0
run() { # name, test file, CORE_STEP, expected exit
  CORE_STEP=$3 CORE_ZIP="$H/crossplay-plugins.zip" CORE_FROM="$FROM" CORE_TO="$TO" KO_NO_CORE_SHIM=1 KO_DISPLAY="$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/$2" "$SHOTS" 90 > "$SHOTS/update-$1.log" 2>&1
  got=$?
  grep -E '^(CHECK|CORE E2E|CORE UPDATE|HARNESS)' "$SHOTS/update-$1.log"
  grep -h -E 'CrossPlay CORE|CrossPlay: start' "$SHOTS/update-$1.log" | sed -E "s/^[0-9/-]+ ?[0-9:]* *INFO *//; s/^/start $1 LOG: /" | cut -c1-200
  grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/update-$1.log" | grep -v -i "font" | head -5 | sed "s/^/start $1 ERR: /"
  if [ "$got" = "$4" ]; then echo "CHECK start $1 ended with exit code $4 PASS"; else echo "CHECK start $1 ended with exit code $4 FAIL (got $got)"; rc=1; fi
}
echo "update $FROM ($FROM_TAG) -> $TO"
run A core_update_test.lua 0 85
grep -q "^CORE UPDATE A PASS" "$SHOTS/update-A.log" || rc=1
if [ -n "$(find "$H/plugins" -maxdepth 2 -type l)" ]; then echo "CHECK no link from the test home's plugin folders into the source tree FAIL: $(find "$H/plugins" -maxdepth 2 -type l | head -3)"; rc=1
else echo "CHECK no link from the test home's plugin folders into the source tree PASS"; fi
if [ "$(tree)" = "$TREE_BEFORE" ]; then echo "CHECK the source tree's plugins are untouched by the update PASS"
else echo "CHECK the source tree's plugins are untouched by the update FAIL"; rc=1; fi
run B core_fix_test.lua 1 85
grep -q "^CORE E2E 1 PASS" "$SHOTS/update-B.log" || rc=1
run C core_fix_test.lua 2 0
grep -q "^CORE E2E 2 PASS" "$SHOTS/update-C.log" || rc=1
if [ "$rc" = 0 ]; then rm -rf "$H"; echo "CORE UPDATE PASS"; else echo "CORE UPDATE FAIL (home kept at $H)"; fi
exit $rc
