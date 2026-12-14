#!/bin/sh
# Core fixes (tier 3), everything that needs no screen: the loader and plugin rules, the staging script, and
# the PocketBook driver fix run against the real driver file with InkView stubbed (KOReader's own LuaJIT).
#   tools/crossplay/core/run_test.sh
# The driver checks are mutation-checked here: upstream's file and four broken variants of the fix must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(ls -d "$CACHE"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
HERE="$ROOT/tools/crossplay/core"
DRIVER=frontend/device/pocketbook/device.lua
fail=0
say() { echo "CORE $*"; }

# 1. Staging, against this KOReader.
mkdir -p "$T/plugin"
if "$HERE/stage.sh" "$T/plugin" "$KO" > "$T/stage.log" 2>&1; then say "ok   stage.sh: fixes staged and upstream's files are the ones they were made from"
else say "FAIL stage.sh: $(cat "$T/stage.log")"; fail=1; fi
cp "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" "$ROOT/plugins/crossplay.koplugin/core/loader.lua" "$T/plugin/core/"

# 2. Staging must stop when upstream changed a fixed file, or when the fork's file is upstream's again.
mkdir -p "$T/newer/$(dirname $DRIVER)" "$T/same/$(dirname $DRIVER)"
{ cat "$KO/$DRIVER"; echo "-- upstream moved on"; } > "$T/newer/$DRIVER"
"$HERE/stage.sh" "$T/out-newer" "$T/newer" > "$T/newer.log" 2>&1; rc=$?
if [ "$rc" = 3 ] && grep -q "not the file the fix was made from" "$T/newer.log" && [ ! -e "$T/out-newer/core/$DRIVER" ]; then
  say "ok   stage.sh: upstream changed the driver: exit 3, nothing staged"
else say "FAIL stage.sh: a changed upstream file gave exit $rc: $(cat "$T/newer.log")"; fail=1; fi
cp "$ROOT/$DRIVER" "$T/same/$DRIVER"
"$HERE/stage.sh" "$T/out-same" "$T/same" > "$T/same.log" 2>&1; rc=$?
if [ "$rc" = 3 ] && grep -q "same in upstream and in the fork" "$T/same.log"; then say "ok   stage.sh: fix already upstream: exit 3"
else say "FAIL stage.sh: an identical upstream file gave exit $rc: $(cat "$T/same.log")"; fail=1; fi

# 3. Loader and plugin rules.
mkdir -p "$T/logic"
if (cd "$KO" && CORE_ROOT="$ROOT" CORE_TMP="$T/logic" CORE_STAGED="$T/plugin" CORE_STOCK="$KO" ./luajit "$HERE/core_logic_test.lua") > "$T/logic.log" 2>&1; then
  say "ok   $(grep '^CORE LOGIC' "$T/logic.log")"
else grep -E '^(CHECK FAIL|CORE LOGIC)|luajit:' "$T/logic.log"; say "FAIL loader and plugin rules"; fail=1; fi

# 4. The driver fix: the fork's file, upstream's file, and what must fail.
drv() { (cd "$KO" && DRIVER="$1" EXPECT="$2" ./luajit "$HERE/driver_netui_test.lua") > "$T/drv.log" 2>&1; }
if drv "$ROOT/$DRIVER" fixed; then say "ok   fork's driver: $(grep '^DRIVER NETUI' "$T/drv.log")"
else grep -E '^(CHECK FAIL|DRIVER NETUI)|luajit:' "$T/drv.log"; say "FAIL fork's driver"; fail=1; fi
if drv "$KO/$DRIVER" stock; then say "ok   upstream's driver behaves as the device log showed: $(grep '^DRIVER NETUI' "$T/drv.log")"
else grep -E '^(CHECK FAIL|DRIVER NETUI)|luajit:' "$T/drv.log"; say "FAIL upstream's driver no longer shows the bug (is the fix upstream?)"; fail=1; fi
if drv "$KO/$DRIVER" fixed; then say "FAIL the fixed checks pass on upstream's driver: they test nothing"; fail=1
else say "ok   upstream's driver fails the fixed checks ($(grep -c '^CHECK FAIL' "$T/drv.log") of them)"; fi

mutant() { # name, python expression turning the source `s` into the broken one, check that must fail
  python3 - "$ROOT/$DRIVER" "$T/mutant.lua" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
t = eval(sys.argv[3], {"s": s})
assert t != s, "the mutation changed nothing"
open(sys.argv[2], "w").write(t)
PY
  if [ $? != 0 ]; then say "FAIL mutant '$1' could not be made"; fail=1; return; fi
  if drv "$T/mutant.lua" fixed; then say "FAIL mutant '$1' passes"; fail=1
  elif grep -q "^CHECK FAIL $3" "$T/drv.log"; then say "ok   mutant '$1' fails ($(grep -c '^CHECK FAIL' "$T/drv.log") checks, among them: $3)"
  else say "FAIL mutant '$1' fails, but not on '$3': $(grep -E '^CHECK FAIL|luajit:' "$T/drv.log" | head -3)"; fail=1; fi
}
mutant "does not look whether the reader is in front" \
  "s.replace('local in_front = ok and active ~= 0', 'local in_front = true')" "D hide while not in front"
mutant "guard counted from the call, not from the first tick" \
  "s.replace('UIManager:nextTick(networkUIGuardExpire)', 'networkUIGuardExpire()')" "E menu events after a long callback"
mutant "guard never runs out" \
  "s.replace('UIManager:scheduleIn(device.network_ui_guard_s, networkUIGuardOff)', '')" "C a sleep after the guard ran out"
mutant "an earlier turn-on's timer ends the guard of a later one" \
  "s.replace('        UIManager:unschedule(networkUIGuardExpire)\n        UIManager:unschedule(networkUIGuardOff)\n', '')" "H second turn-on"

[ "$fail" = 0 ] && echo "CORE TESTS PASS" || echo "CORE TESTS FAIL"
exit "$fail"
