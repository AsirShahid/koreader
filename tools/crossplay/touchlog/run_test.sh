#!/bin/sh
# Pure-logic tests for the CrossPlay TOUCH log line under KOReader's own LuaJIT (the cached linux nightly).
#   tools/crossplay/touchlog/run_test.sh
# TOUCHLOG_MODULE_DIR=<dir with a crossplay_touchlog.lua>: test that copy instead (the mutants in this script).
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
SRC=$ROOT/plugins/crossplay.koplugin/crossplay_touchlog.lua
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
run() { (cd "$KO" && ./luajit -e "package.path = '$1/?.lua;' .. package.path" "$ROOT/tools/crossplay/touchlog/touchlog_core_test.lua") > "$T/out.log" 2>&1; }
fail=0
if run "$ROOT/plugins/crossplay.koplugin"; then echo "TOUCHLOG ok   $(grep '^TOUCHLOG CORE' "$T/out.log")"
else cat "$T/out.log"; echo "TOUCHLOG FAIL the module"; fail=1; fi
# Each mutant is the module with one thing wrong; the test has to notice.
mutant() {
  # mutant NAME PYTHON-EXPRESSION-ON-s EXPECTED-FAILED-CHECK
  mkdir -p "$T/m" && python3 - "$SRC" "$T/m/crossplay_touchlog.lua" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
t = eval(sys.argv[3], {"s": s})
assert t != s, "the mutation changed nothing"
open(sys.argv[2], "w").write(t)
PY
  if [ $? != 0 ]; then echo "TOUCHLOG FAIL mutant '$1' could not be made"; fail=1; return; fi
  if run "$T/m"; then echo "TOUCHLOG FAIL mutant '$1' passes"; fail=1
  elif grep -q "^FAIL $3" "$T/out.log"; then echo "TOUCHLOG ok   mutant '$1' fails ($(grep -c '^FAIL' "$T/out.log") checks, among them: $3)"
  else echo "TOUCHLOG FAIL mutant '$1' fails, but not on '$3': $(grep -E '^FAIL|luajit:' "$T/out.log" | head -3)"; fail=1; fi
}
mutant "a lift is not counted" "s.replace('st.ndown = st.ndown - 1', 'st.ndown = st.ndown')" "frames: lifted"
mutant "a moving finger is a new contact every frame" "s.replace(' and not st.down[slot] then', ' then')" "frames: a finger that moves is one contact"
mutant "continuous pans are counted" "s.replace('pan_release = \"pan\",', 'pan_release = \"pan\", pan = \"pan\",')" "gestures: a drag is one pan"
mutant "a silent stretch writes a line" "s.replace('if not st or not hadInput(st) then return nil end', 'if not st then return nil end')" "finish: a stretch with no input writes nothing"
mutant "a line with every input" "s.replace('now - st.last_line < TouchLog.EVERY_S', 'now - st.last_line < 0')" "due: nothing before EVERY_S"
mutant "a reset of Input's slots is not noticed" "s.replace('    if gen ~= st.gen then', '    if false then')" "reset: a finger after a reset is a new contact"
mutant "a long gap with a finger down is added to the time" "s.replace('if gap < TouchLog.GAP_S * 1e6 then st.touching = st.touching + gap else st.cut = st.cut + 1 end', 'st.touching = st.touching + gap')" "gap: a gap of more than GAP_S"
mutant "a two-finger motion is counted with every move" "s.replace('pinch = \"multi\", spread = \"multi\", rotate = \"multi\",', 'pinch = \"multi\", spread = \"multi\", rotate = \"multi\", inward_pan = \"multi\",')" "gestures: a two-finger motion that goes on"
mutant "the first two minutes are only closed by a gesture or a key" "s.replace('        if st.frame_origin and stamp - st.frame_origin >= TouchLog.EARLY_S * 1e6 then st.early = early(st) end\n', '')" "early: a finger that first comes down after EARLY_S is not in it"
mutant "the first two minutes are not kept apart" "s.replace('    if not st.early and now - st.t0 >= TouchLog.EARLY_S then st.early = early(st) end\n', '')" "early: kept at the first input after EARLY_S"
[ "$fail" = 0 ] && echo "TOUCHLOG TESTS PASS" || echo "TOUCHLOG TESTS FAIL"
exit "$fail"
