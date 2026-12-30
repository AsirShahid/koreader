#!/bin/sh
# Core fixes (tier 3), everything that needs no screen: the loader and plugin rules, the staging script (block
# fixes: an edit elsewhere survives, an edit where a fix goes stops it), the PocketBook driver fix run against
# the real driver file with InkView stubbed, and the gesture detector fix against the real file (KOReader's own LuaJIT).
#   tools/crossplay/core/run_test.sh
# The driver checks are mutation-checked here: upstream's file and four broken variants of the fix must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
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

# 1. Staging, against this KOReader (the fork's base): every diff applies and gives the fork's file exactly.
mkdir -p "$T/plugin"
if "$HERE/stage.sh" "$T/plugin" "$KO" > "$T/stage.log" 2>&1; then say "ok   stage.sh: fixes staged; each diff turns upstream's file into the fork's"
else say "FAIL stage.sh: $(cat "$T/stage.log")"; fail=1; fi
cp "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" "$ROOT/plugins/crossplay.koplugin/core/loader.lua" "$T/plugin/core/"

# 2. Staging against other KOReaders: an upstream edit elsewhere in a fixed file is fine (the blocks still apply);
# an edit where a fix goes, a fix upstream already has, and a diff that no longer gives the fork's file stop it (exit 3).
# Upstream's files the fixes were made from, rebuilt from the fork's files and the diffs (blocks.lua base), so these
# checks do not depend on which nightly is cached: CI fetches the newest one, often newer than the fork's base.
mkdir -p "$T/base"
grep -vE '^[[:space:]]*(#|$)' "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" > "$T/fixlist"
bad=
while read -r _m p sum; do
  mkdir -p "$T/base/$(dirname "$p")"
  "$KO/luajit" "$HERE/blocks.lua" base "$ROOT/$p" "$ROOT/plugins/crossplay.koplugin/core/diffs/$p.diff" "$T/base/$p" > /dev/null \
    && [ "$(sha256sum < "$T/base/$p" | cut -d' ' -f1)" = "$sum" ] || bad="$bad $p"
done < "$T/fixlist"
if [ -z "$bad" ]; then say "ok   each diff, backwards, gives exactly the upstream file fixes.txt names (its sha256)"
else say "FAIL a diff does not match its file and sha256:$bad (run update_fixes.sh)"; fail=1; fi
stock_tree() { # dir: a KOReader tree holding every fixed file as upstream had it at the fixes' base
  mkdir -p "$1"; cp -r "$T/base/." "$1/"
}
stock_tree "$T/newer"
{ echo "-- upstream moved on"; cat "$T/base/$DRIVER"; echo "-- and here"; } > "$T/newer/$DRIVER"
if "$HERE/stage.sh" "$T/out-newer" "$T/newer" > "$T/newer.log" 2>&1 && grep -q "newer than the fix's base; the fix still applies" "$T/newer.log" \
    && [ -f "$T/out-newer/core/diffs/$DRIVER.diff" ]; then
  say "ok   stage.sh: upstream edited the driver elsewhere: the fix still applies and is staged"
else say "FAIL stage.sh: an edit elsewhere in the driver: $(cat "$T/newer.log")"; fail=1; fi
stock_tree "$T/inside"
python3 - "$T/inside/$DRIVER" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
t = s.replace("if ev.code == C.EVT_HIDE or ev.code == C.EVT_BACKGROUND then", "if ev.code == C.EVT_HIDE or ev.code == C.EVT_BACKGROUND then -- upstream edit", 1)
assert t != s
open(p, "w").write(t)
PY
grep -q "^ .*if ev.code == C.EVT_HIDE or ev.code == C.EVT_BACKGROUND then" "$ROOT/plugins/crossplay.koplugin/core/diffs/$DRIVER.diff" \
  || { say "FAIL the edit for 'inside a block' is not in a block of the driver diff any more: pick another line"; fail=1; }
"$HERE/stage.sh" "$T/out-inside" "$T/inside" > "$T/inside.log" 2>&1; rc=$?
if [ "$rc" = 3 ] && grep -q "does not apply to this KOReader's file" "$T/inside.log" && [ ! -e "$T/out-inside/core/diffs/$DRIVER.diff" ]; then
  say "ok   stage.sh: upstream changed the code where the driver fix goes: exit 3, not staged"
else say "FAIL stage.sh: an edit inside a block gave exit $rc: $(cat "$T/inside.log")"; fail=1; fi
stock_tree "$T/same"
cp "$ROOT/$DRIVER" "$T/same/$DRIVER"
"$HERE/stage.sh" "$T/out-same" "$T/same" > "$T/same.log" 2>&1; rc=$?
if [ "$rc" = 3 ] && grep -q "same in upstream and in the fork" "$T/same.log"; then say "ok   stage.sh: fix already upstream: exit 3"
else say "FAIL stage.sh: an identical upstream file gave exit $rc: $(cat "$T/same.log")"; fail=1; fi
# A stale diff: the fork's file changed after update_fixes.sh ran (a copy of the tools and plugin, nothing in the tree).
F="$T/fake"
mkdir -p "$F/tools/crossplay/core" "$F/plugins/crossplay.koplugin"
cp "$HERE/stage.sh" "$HERE/blocks.lua" "$F/tools/crossplay/core/"
cp -r "$ROOT/plugins/crossplay.koplugin/core" "$F/plugins/crossplay.koplugin/"
grep -vE '^[[:space:]]*(#|$)' "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" | while read -r _m p _b; do
  mkdir -p "$F/$(dirname "$p")"; cp "$ROOT/$p" "$F/$p"; done
echo "-- a later edit in the fork" >> "$F/$DRIVER"
"$F/tools/crossplay/core/stage.sh" "$T/out-stale" "$T/base" > "$T/stale.log" 2>&1; rc=$?
if [ "$rc" = 3 ] && grep -q "does not turn upstream's file into the fork's" "$T/stale.log"; then
  say "ok   stage.sh: a diff older than the fork's file: exit 3, run update_fixes.sh"
else say "FAIL stage.sh: a stale diff gave exit $rc: $(cat "$T/stale.log")"; fail=1; fi
# The fixes against upstream's newest master (fetched): which still apply. Informational, never a failure.
if git -C "$ROOT" rev-parse -q --verify upstream/master > /dev/null 2>&1; then
  grep -vE '^[[:space:]]*(#|$)' "$ROOT/plugins/crossplay.koplugin/core/fixes.txt" | while read -r _m p _b; do
    git -C "$ROOT" show "upstream/master:$p" > "$T/master.lua" 2>/dev/null || continue
    if why=$("$KO/luajit" "$HERE/blocks.lua" apply "$T/master.lua" "$ROOT/plugins/crossplay.koplugin/core/diffs/$p.diff" "$T/master.out"); then
      say "info $p: applies to upstream master ($(git -C "$ROOT" rev-parse --short upstream/master)), $why"
    else say "info $p: does NOT apply to upstream master ($why): redo it before the nightly moves on"; fi
  done
fi

# 3. Loader and plugin rules.
mkdir -p "$T/logic"
if (cd "$KO" && CORE_ROOT="$ROOT" CORE_TMP="$T/logic" CORE_STAGED="$T/plugin" CORE_STOCK="$KO" ./luajit "$HERE/core_logic_test.lua") > "$T/logic.log" 2>&1; then
  say "ok   $(grep '^CORE LOGIC' "$T/logic.log")"
else grep -E '^(CHECK FAIL|CORE LOGIC)|luajit:' "$T/logic.log"; say "FAIL loader and plugin rules"; fail=1; fi

# 4. The driver fix: the fork's file, upstream's file, and what must fail.
drv() { (cd "$KO" && DRIVER="$1" EXPECT="$2" ./luajit "$HERE/driver_netui_test.lua") > "$T/drv.log" 2>&1; }
if drv "$ROOT/$DRIVER" fixed; then say "ok   fork's driver: $(grep '^DRIVER NETUI' "$T/drv.log")"
else grep -E '^(CHECK FAIL|DRIVER NETUI)|luajit:' "$T/drv.log"; say "FAIL fork's driver"; fail=1; fi
# What a reader runs is its own KOReader's file with the fix applied: the same as the fork's file on the KOReader the
# fix was made on, another file on an older or newer one (CROSSPLAY_CORE).
if "$KO/luajit" "$HERE/blocks.lua" apply "$KO/$DRIVER" "$ROOT/plugins/crossplay.koplugin/core/diffs/$DRIVER.diff" "$T/onreader.lua" > "$T/onreader.log" \
    && drv "$T/onreader.lua" fixed; then say "ok   this KOReader's driver with the fix applied: $(grep '^DRIVER NETUI' "$T/drv.log")"
else cat "$T/onreader.log"; grep -E '^(CHECK FAIL|DRIVER NETUI)|luajit:' "$T/drv.log"; say "FAIL this KOReader's driver with the fix applied"; fail=1; fi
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

# 5. The gesture detector fix (the Verta in a pocket, Dec 21): a tap beside a second contact that never came down.
GES=frontend/device/gesturedetector.lua
ges() { (cd "$KO" && GESTURES="$1" EXPECT="$2" ./luajit "$HERE/gesture_buddy_test.lua") > "$T/ges.log" 2>&1; }
if ges "$ROOT/$GES" fixed; then say "ok   fork's gesture detector: $(grep '^GESTURE BUDDY' "$T/ges.log")"
else grep -E '^(CHECK FAIL|GESTURE BUDDY)|luajit:' "$T/ges.log"; say "FAIL fork's gesture detector"; fail=1; fi
if ges "$KO/$GES" stock; then say "ok   upstream's gesture detector crashes as the device log showed: $(grep '^GESTURE BUDDY' "$T/ges.log")"
else grep -E '^(CHECK FAIL|GESTURE BUDDY)|luajit:' "$T/ges.log"; say "FAIL upstream's gesture detector no longer shows the bug (is the fix upstream?)"; fail=1; fi
if ges "$KO/$GES" fixed; then say "FAIL the fixed checks pass on upstream's gesture detector: they test nothing"; fail=1
else say "ok   upstream's gesture detector fails the fixed checks ($(grep -c '^CHECK FAIL' "$T/ges.log") of them)"; fi
python3 - "$ROOT/$GES" "$T/ges_mutant.lua" "$T/ges_mutant2.lua" <<'PY'
import sys
s = open(sys.argv[1]).read()
old = "    if buddy_contact.id == -1 or not buddy_contact.initial_tev then\n        return false\n    end\n\n    local time_diff0"
assert s.count(old) == 1, "the fix is not where the mutant expects it"
open(sys.argv[2], "w").write(s.replace(old, "    if not buddy_contact.initial_tev then\n        buddy_contact.initial_tev = deepCopyEv(buddy_contact.current_tev)\n    end\n\n    local time_diff0"))
open(sys.argv[3], "w").write(s.replace(old, "    if not buddy_contact.initial_tev then\n        return false\n    end\n\n    local time_diff0"))
PY
if [ $? != 0 ]; then say "FAIL the gesture detector mutant could not be made"; fail=1
elif ges "$T/ges_mutant.lua" fixed; then say "FAIL mutant 'records an initial_tev for the buddy instead of saying no' passes"; fail=1
elif grep -q "^CHECK FAIL B and it is the tap it was" "$T/ges.log"; then
  say "ok   mutant 'records an initial_tev for the buddy instead of saying no' fails ($(grep -c '^CHECK FAIL' "$T/ges.log") checks: a two-finger tap nobody made)"
else say "FAIL that mutant fails, but not on the tap: $(grep -E '^CHECK FAIL|luajit:' "$T/ges.log" | head -3)"; fail=1; fi
if ges "$T/ges_mutant2.lua" fixed; then say "FAIL mutant 'says no only while the initial_tev is missing' passes"; fail=1
elif grep -q "^CHECK FAIL I a second quick tap beside it" "$T/ges.log" && grep -q "^CHECK FAIL J the finger's quick tap" "$T/ges.log"; then
  say "ok   mutant 'says no only while the initial_tev is missing' fails ($(grep -c '^CHECK FAIL' "$T/ges.log") checks: quick taps beside a contact that never came down)"
else say "FAIL that mutant fails, but not on the quick taps: $(grep -E '^CHECK FAIL|luajit:' "$T/ges.log" | head -3)"; fail=1; fi

[ "$fail" = 0 ] && echo "CORE TESTS PASS" || echo "CORE TESTS FAIL"
exit "$fail"
