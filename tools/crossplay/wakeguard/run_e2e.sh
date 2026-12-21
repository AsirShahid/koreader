#!/bin/sh
# Touch waits for a page button after a wake (buttonshortcuts), in headless KOReader at the Verta's size with a
# 12-chapter book open: tools/crossplay/headless/wake_guard_test.lua.
#   tools/crossplay/wakeguard/run_e2e.sh [SHOTS]
# Then the same test against the plugin with one thing wrong each time (and against 0.5.9's plugin, which has no
# wake guard): every one has to fail, on the check named here. KO_DISPLAY picks the Xvfb display.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=$(mkdir -p "${1:-$(mktemp -d)}" && cd "${1:-.}" && pwd)
rm -rf "$SHOTS"/*.sdr "$SHOTS"/mutant-*
python3 "$ROOT/tools/crossplay/touchtoggle/book.py" "$SHOTS/book.epub"
SRC=$ROOT/plugins/buttonshortcuts.koplugin
run() {
  # run LOG [PLUGIN-DIR]
  rm -rf "$SHOTS"/*.sdr
  KO_TEST_BOOK="$SHOTS/book.epub" KO_EXTRA_PLUGINS="${2:-}" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/wake_guard_test.lua" "$SHOTS" 120 >"$1" 2>&1
  grep -q '^WAKE GUARD PASS' "$1"
}
fail=0
if run "$SHOTS/ko.log"; then grep -E '^(CHECK|WAKE GUARD)' "$SHOTS/ko.log"
else grep -E '^(CHECK .*FAIL|WAKE GUARD|HARNESS)|luajit:|attempt to' "$SHOTS/ko.log" | head -40; echo "WAKE GUARD: the plugin fails its own test"; fail=1; fi
mutant() {
  # mutant NAME PYTHON-EXPRESSION-ON-s EXPECTED-FAILED-CHECK
  d="$SHOTS/mutant-$1/buttonshortcuts.koplugin"
  rm -rf "$SHOTS/mutant-$1" && mkdir -p "$SHOTS/mutant-$1" && cp -r "$SRC" "$d" && python3 - "$SRC/main.lua" "$d/main.lua" "$2" <<'PY'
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
mutant reminders "s.replace('if remind and hold.reminders < Core.WAKE_HOLD_REMINDERS then', 'if remind then')" \
  "a fourth tap says nothing more"
mutant nolock "s.replace('and waited >= Core.WAKE_HOLD_MAX_S then', 'and false then')" \
  "without an idle lock of our own: a touch after the longest wait locks again"
# 0.5.9's plugin: no wake guard at all.
old="$SHOTS/mutant-0.5.9/buttonshortcuts.koplugin"
rm -rf "$SHOTS/mutant-0.5.9" && mkdir -p "$old" && (cd "$ROOT" && git archive crossplay-v0.5.9 plugins/buttonshortcuts.koplugin | tar -x -C "$SHOTS/mutant-0.5.9" --strip-components=1) \
  && judge 0.5.9 "$old" "on: a wake makes touch wait for a page button"
[ "$fail" = 0 ] && echo "WAKE GUARD E2E PASS" || echo "WAKE GUARD E2E FAIL"
exit "$fail"
