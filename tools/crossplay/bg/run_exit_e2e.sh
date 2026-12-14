#!/bin/sh
# Background jobs and KOReader's exit (item 68), end to end in the headless KOReader:
#   1. a job still running when KOReader quits is stopped and collected (patches/8-crossplay-exit.lua, KOReader's
#      before-exit stage), and KOReader still exits normally;
#   2. control: with that patch file gone, the same worker outlives KOReader (so check 1 tests something);
#   3. at the next start, a worker an earlier start left running (its recorded start time matches) is stopped, and
#      a recorded pid that now belongs to another process (start time differs) is left alone.
#   tools/crossplay/bg/run_exit_e2e.sh [SHOTS]
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS"
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
DISP=${BGEXIT_DISPLAY:-:931}
fail=0
check() { if [ "$2" = 0 ]; then echo "CHECK $1 PASS"; else echo "CHECK $1 FAIL ${3:-}"; fail=$((fail + 1)); fi; }
alive() { kill -0 "$1" 2> /dev/null && [ "$(awk '{print $3}' "/proc/$1/stat" 2> /dev/null)" != Z ]; }
starttime() { sed -E 's/^.*\) //' "/proc/$1/stat" | awk '{print $20}'; }
spawn() { # a process in its own group, as a worker is; its output must not hold this script's pipe open
  python3 -c "import subprocess as s; print(s.Popen(['sleep', '300'], start_new_session=True, stdin=s.DEVNULL, stdout=s.DEVNULL, stderr=s.DEVNULL).pid)"; }
run() { # mode, home
  KO_HOME_DIR=$2 BG_EXIT_MODE=$1 KO_DISPLAY=$DISP "$ROOT/tools/crossplay/headless/run.sh" \
    "$ROOT/tools/crossplay/headless/bg_exit_test.lua" "$SHOTS" 90 > "$SHOTS/$1.log" 2>&1
}

# 1. Stopped at exit.
H=$(mktemp -d "$CACHE/bgexit.XXXXXX")
t0=$(date +%s)
run keep "$H"; rc=$?
t=$(( $(date +%s) - t0 ))
pid=$(cat "$SHOTS/pid-keep" 2> /dev/null || echo 0)
check "a job was running when KOReader quit" "$([ "$pid" -gt 1 ] && echo 0 || echo 1)" "pid $pid"
check "KOReader exited normally" "$([ "$rc" = 0 ] && echo 0 || echo 1)" "rc $rc"
alive "$pid"; a=$?
check "the worker did not outlive KOReader" "$([ "$a" != 0 ] && echo 0 || echo 1)"
left=$(pgrep -g "$pid" 2> /dev/null | tr '\n' ' ')
check "nothing the job started outlived KOReader either (its process group is empty)" "$([ -z "$left" ] && echo 0 || echo 1)" "$left"
[ "$a" = 0 ] || [ -n "$left" ] && kill -9 -- "-$pid" 2> /dev/null
check "the exit stage logged it" "$(grep -q "CrossPlay BG exittest stopped at exit" "$SHOTS/keep.log"; echo $?)"
check "its on_done did not run (KOReader was going)" "$(grep -q 'BGEXIT on_done ran' "$SHOTS/keep.log" && echo 1 || echo 0)"
check "no pid file left behind" "$(ls "$H/cache/crossplay/"crossplay-bg-exittest.* > /dev/null 2>&1 && echo 1 || echo 0)"
check "the run took less than a minute (the exit did not wait for the job)" "$([ "$t" -lt 60 ] && echo 0 || echo 1)" "${t} s"
rm -rf "$H"

# 2. Control: no exit patch file.
H=$(mktemp -d "$CACHE/bgexit.XXXXXX")
run nopatch "$H"
pid=$(cat "$SHOTS/pid-nopatch" 2> /dev/null || echo 0)
alive "$pid"; a=$?
check "control: without the exit patch file the worker outlives KOReader" "$a" "pid $pid"
[ "$pid" -gt 1 ] && kill -9 -- "-$pid" 2> /dev/null
# 3. The next start (same home): this left a pid file; and two hand-made ones.
p1=$(spawn); p2=$(spawn)
sleep 0.2
mkdir -p "$H/cache/crossplay"
echo "$p1 $(starttime "$p1")" > "$H/cache/crossplay/crossplay-bg-stale.pid"
echo "$p2 12345" > "$H/cache/crossplay/crossplay-bg-reused.pid"
run idle "$H"
alive "$p1"; a1=$?
alive "$p2"; a2=$?
check "next start: the worker an earlier start left running is stopped" "$([ "$a1" != 0 ] && echo 0 || echo 1)" "pid $p1"
check "next start: a pid whose start time differs (given to another process) is left alone" "$a2" "pid $p2"
check "next start: the log names it" "$(grep -q "stale: stopped a worker an earlier start left running (pid $p1)" "$SHOTS/idle.log"; echo $?)"
check "next start: the pid files are gone" "$(ls "$H/cache/crossplay/"*.pid > /dev/null 2>&1 && echo 1 || echo 0)"
kill -9 "$p1" "$p2" 2> /dev/null
rm -rf "$H"

[ "$fail" = 0 ] && echo "BGEXIT E2E PASS" || echo "BGEXIT E2E FAIL $fail"
exit "$fail"
