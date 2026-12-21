#!/bin/sh
# Core fixes end to end (tools/crossplay/headless/core_fix_test.lua): three starts of headless KOReader on one home.
#   tools/crossplay/core/run_e2e.sh SHOTS_DIR
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(mkdir -p "${1:?shots dir}" && cd "$1" && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
mkdir -p "$CACHE"
H=$(mktemp -d "$CACHE/corefix.XXXXXX")
mkdir -p "$H/books" "$H/patches"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
# The emulator never loads a PocketBook driver. This says one is loaded, after the fork's patch file has run
# (patches run in name order), which is what a Verta looks like to the plugin.
cat > "$H/patches/1-zzz-as-pocketbook.lua" <<'LUA'
package.loaded["device/pocketbook/device"] = package.loaded["device/pocketbook/device"] or { stand_in = true }
LUA
D0=${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}
rc=0
run() { # step, expected exit code of KOReader
  CORE_STEP=$1 KO_NO_CORE_SHIM=1 KO_DISPLAY="$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/core_fix_test.lua" "$SHOTS" 60 > "$SHOTS/core-$1.log" 2>&1
  got=$?
  grep -E '^(CHECK|CORE E2E|HARNESS)' "$SHOTS/core-$1.log"
  grep -h -E 'CrossPlay CORE|stage\.sh' "$SHOTS/core-$1.log" | sed -E "s/^[0-9/-]+ ?[0-9:]* *INFO *//; s/^/start $1 LOG: /"
  if [ "$got" = "$2" ]; then echo "CHECK KOReader ended with exit code $2 $( [ "$2" = 85 ] && echo '(restart)' )  PASS"
  else echo "CHECK KOReader ended with exit code $2 FAIL (got $got)"; rc=1; fi
  grep -q "^CORE E2E $1 PASS" "$SHOTS/core-$1.log" || rc=1
}
run 1 85
grep -q "CrossPlay CORE patch file installed; one restart to bring in: device/pocketbook/device" "$SHOTS/core-1.log" \
  && echo "CHECK start 1 logged the install and the restart PASS" || { echo "CHECK start 1 logged the install and the restart FAIL"; rc=1; }
run 2 0
grep -q "CrossPlay CORE device/pocketbook/device: the fixed file is in use" "$SHOTS/core-2.log" \
  && echo "CHECK start 2 logged the fixed driver in use PASS" || { echo "CHECK start 2 logged the fixed driver in use FAIL"; rc=1; }
grep -q "CrossPlay CORE device/gesturedetector: the fixed file is in use" "$SHOTS/core-2.log" \
  && echo "CHECK start 2 logged the fixed gesture detector in use PASS" || { echo "CHECK start 2 logged the fixed gesture detector in use FAIL"; rc=1; }
grep -q "one restart to bring in" "$SHOTS/core-2.log" && { echo "CHECK start 2 asks for no restart FAIL"; rc=1; } || echo "CHECK start 2 asks for no restart PASS"
rm -f "$H/patches/1-crossplay-core.lua"
run 3 0
grep -q "CrossPlay CORE patch file installed again after a restart for it; not restarting twice" "$SHOTS/core-3.log" \
  && echo "CHECK start 3 logged why it does not restart PASS" || { echo "CHECK start 3 logged why it does not restart FAIL"; rc=1; }
if [ "$rc" = 0 ]; then rm -rf "$H"; echo "CORE E2E PASS"; else echo "CORE E2E FAIL (home kept at $H)"; fi
exit $rc
