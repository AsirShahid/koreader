#!/bin/sh
# Touch waits for a page button after a wake (buttonshortcuts), in headless KOReader at the Verta's size with a
# 12-chapter book open: tools/crossplay/headless/wake_guard_test.lua.
#   tools/crossplay/wakeguard/run_e2e.sh [SHOTS]
# Then the same test against the plugin with one thing wrong each time (and against 0.5.9's plugin, which has no
# wake guard): every one has to fail, on the check named here. KO_DISPLAY picks the Xvfb display.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
# The book, its sidecar and the broken plugins live in a directory of this script's own; SHOTS gets the logs.
WORK=$SHOTS/wakeguard.work
rm -rf "$WORK" && mkdir -p "$WORK" || { echo "$0: cannot make $WORK" >&2; exit 2; }
python3 "$ROOT/tools/crossplay/touchtoggle/book.py" "$WORK/book.epub" || { echo "$0: no fixture book" >&2; exit 2; }
SRC=$ROOT/plugins/buttonshortcuts.koplugin
run() {
  # run LOG [PLUGIN-DIR]
  rm -rf "$WORK/book.sdr"
  KO_TEST_BOOK="$WORK/book.epub" KO_EXTRA_PLUGINS="${2:-}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/wake_guard_test.lua" "$SHOTS" 120 >"$1" 2>&1
  rc=$?
  # KOReader has to end by itself (exit 0) and say PASS: a PASS line before a crash is not a pass.
  [ "$rc" = 0 ] && grep -q '^WAKE GUARD PASS' "$1"
}
fail=0
if run "$SHOTS/ko.log"; then grep -E '^(CHECK|WAKE GUARD)' "$SHOTS/ko.log"
else grep -E '^(CHECK .*FAIL|WAKE GUARD|HARNESS)|luajit:|attempt to' "$SHOTS/ko.log" | head -40; echo "WAKE GUARD: the plugin fails its own test"; fail=1; fi
mutant() {
  # mutant NAME PYTHON-EXPRESSION-ON-s EXPECTED-FAILED-CHECK
  d="$WORK/mutant-$1/buttonshortcuts.koplugin"
  rm -rf "$WORK/mutant-$1" && mkdir -p "$WORK/mutant-$1" && cp -r "$SRC" "$d" && python3 - "$SRC/main.lua" "$d/main.lua" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
t = eval(sys.argv[3], {"s": s})
assert t != s, "the mutation changed nothing"
open(sys.argv[2], "w").write(t)
PY
  if [ $? != 0 ]; then echo "MUTANT $1: could not be made FAIL"; fail=1; return; fi
  judge "$1" "$d" "$3"
}
judge() {
  # judge NAME PLUGIN-DIR EXPECTED-FAILED-CHECK
  if run "$SHOTS/mutant-$1.log" "$2"; then echo "MUTANT $1: passes the test, so the test does not see it FAIL"; fail=1
  elif grep -q "^CHECK $3.* FAIL" "$SHOTS/mutant-$1.log"; then
    echo "MUTANT $1: fails $(grep -c '^CHECK .* FAIL' "$SHOTS/mutant-$1.log") checks, among them '$3' (as it should)"
  else echo "MUTANT $1: fails, but not on '$3' FAIL: $(grep -E '^CHECK .* FAIL|luajit:' "$SHOTS/mutant-$1.log" | head -3)"; fail=1; fi
}
mutant idle "s.replace('    if not lock.locked and Core.touchBlocked(event, handler) then return false end\n', '')" \
  "a dropped tap does not reset the idle lock"
mutant anykey "s.replace('if Core.wake_hold and (PAGE_DIR[name] or name == \"Home\") then', 'if Core.wake_hold then')" \
  "the power button does not end the wait"
mutant reminders "s.replace('            and not (hold and hold.reminders >= Core.WAKE_HOLD_REMINDERS) then', '            then')" \
  "a fourth tap says nothing more"
mutant nolock "s.replace('    if waited < Core.WAKE_HOLD_MAX_S then return false end', '    if true then return false end')" \
  "without an idle lock of our own: a touch after the longest wait locks again"
mutant opens "s.replace('    hold.asked = now\n', '    hold.asked = now\n    Core.wake_hold = nil\n')" \
  "... and touch goes on waiting until the sleep has come"
mutant everytouch "s.replace('    if hold.asked and time.to_s(now - hold.asked) < Core.WAKE_HOLD_RETRY_S then return false end\n', '')" \
  "... more touches in the same moment ask for nothing more"
mutant tail "s.replace('    Core.wake_tail = now\n', '')" \
  "a finger already on the screen at the press: its lift does nothing"
mutant batch "s.replace('    Core.wake_tail = now\n', '    Core.wake_tail = ((require(\"device\").input.gesture_detector.contact_count or 0) > 0) and now or nil\n')" \
  "a lift decoded in the same batch as the press does nothing"
mutant pair "s.replace('        if not (type(detector) == \"table\" and (tonumber(detector.contact_count) or 0) > 1) then return nil end\n', '        do return nil end\n')" \
  "a second finger beside the first does not end it"
mutant forever "s.replace('    if time.to_s(time.boottime_or_realtime() - Core.wake_tail) >= Core.WAKE_TAIL_S then return nil end\n', '')" \
  "... and passes once the tail has run out"
mutant queued "s.replace('    Core.wake_hold = { since = time.boottime_or_realtime(), dropped = 0, reminders = 0, asleep = true }\n', '    Core.wake_hold = nil\n')" \
  "a touch decoded before the sleep and dispatched after it does nothing"
mutant latelock "s.replace('        if Core.wake_hold ~= hold or hold.asleep then return end\n', '')" \
  "an overdue touch and a page button in the same batch of input"
mutant stale "s.replace('    if not (NW and NW.active()) then pcall(Core.wakeHoldSleep) end\n', '')" \
  "a sleep ends the wait"
# 0.5.9's plugin: no wake guard at all.
old="$WORK/mutant-0.5.9/buttonshortcuts.koplugin"
if rm -rf "$WORK/mutant-0.5.9" && mkdir -p "$WORK/mutant-0.5.9" \
    && (cd "$ROOT" && git archive crossplay-v0.5.9 plugins/buttonshortcuts.koplugin) | tar -x -C "$WORK/mutant-0.5.9" --strip-components=1 \
    && [ -f "$old/main.lua" ]; then
  judge 0.5.9 "$old" "on: a wake makes touch wait for a page button"
else echo "MUTANT 0.5.9: 0.5.9's plugin could not be taken from git FAIL"; fail=1; fi
[ "$fail" = 0 ] && echo "WAKE GUARD E2E PASS" || echo "WAKE GUARD E2E FAIL"
exit "$fail"
