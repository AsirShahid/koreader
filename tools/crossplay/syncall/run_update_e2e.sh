#!/bin/sh
# Sync & update with a release to install, over a real restart of KOReader (crossplay_syncall.lua): three starts
# of headless KOReader on one home, at the Verta's size, with Bookshelf as the home screen and Kinda loaded
# (tools/crossplay/headless/syncall_restart_test.lua).
#   tools/crossplay/syncall/run_update_e2e.sh [SHOTS]
#   1  the install question comes before any stage; Install; the stages; the release goes in; KOReader restarts
#      (exit code 85) with the run's summary kept
#   2  the summary comes up by itself over the home screen, with the version that is running, and stays; the
#      device log goes up by itself with this start in it (to log_server.py, a stand-in for the sync server), and
#      Turn Wi-Fi off waits for it
#   3  nothing comes up again
# SYNCUPDATE_MUTANT=last|nocarry runs the same checks on the code with that part taken out; each must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
TP="$CACHE/thirdparty"
"$ROOT/tools/crossplay/thirdparty.sh" "$TP" "$TP/.dl" > "$SHOTS/thirdparty.log" 2>&1 || { cat "$SHOTS/thirdparty.log"; exit 1; }
H=$(mktemp -d "$CACHE/syncupd.XXXXXX")
mkdir -p "$H/books"
cat > "$H/settings.reader.lua" <<EOF
return {
    home_dir = "$H/books",
    start_with = "bookshelf",
    kinda = { home = false, navbar = false, library_header = false, ui_size = "standard", store_zlibrary = false, store_annas = false, auto_update_check = false },
}
EOF
# The reader is signed in to a stand-in for the sync server that takes PUT /inbox/log, and KOReader's log
# (crash.log on a reader) is the second start's own output, so what goes up after the restart can be read.
LS="$SHOTS/log-server"
rm -rf "$LS"
python3 "$ROOT/tools/crossplay/syncall/log_server.py" "$LS" &
LSPID=$!
trap 'kill "$LSPID" 2>/dev/null' EXIT
for _try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$LS/port" ] && break; sleep 0.25; done
[ -s "$LS/port" ] || { echo "$0: the stand-in log server did not start" >&2; exit 2; }
mkdir -p "$H/settings"
printf 'return { settings = { custom_server = "http://127.0.0.1:%s", username = "u", userkey = "k" } }\n' "$(cat "$LS/port")" > "$H/settings/kosync.lua"
ln -s "$SHOTS/start-2.log" "$H/crash.log"
DISP=${SYNCUPD_DISPLAY:+:$SYNCUPD_DISPLAY}
D0=${DISP:-${KO_DISPLAY:-:$(( 500 + $$ % 400 ))}}
rc=0
run() { # step, expected exit code of KOReader
  SYNCUPD_STEP=$1 KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" KO_DISPLAY="$D0" KO_HOME_DIR="$H" \
    "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/syncall_restart_test.lua" "$SHOTS" 90 > "$SHOTS/start-$1.log" 2>&1
  got=$?
  grep -E '^(CHECK|SYNCUPD|HARNESS)' "$SHOTS/start-$1.log"
  grep -h -E 'CrossPlay SYNCALL' "$SHOTS/start-$1.log" | sed -E "s/^[0-9/-]+ ?[0-9:]* *INFO *//; s/^/start $1 LOG: /" | cut -c1-200
  grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/start-$1.log" | grep -v -i "font\|btmediacontrol\|audiobook" | head -5 | sed "s/^/start $1 ERR: /"
  if [ "$got" = "$2" ]; then echo "CHECK start $1 ended with exit code $2 $( [ "$2" = 85 ] && echo '(a restart)' ) PASS"
  else echo "CHECK start $1 ended with exit code $2 FAIL (got $got)"; rc=1; fi
  grep -q "^SYNCUPD $1 PASS" "$SHOTS/start-$1.log" || rc=1
}
run 1 85
grep -q "CrossPlay SYNCALL update first: .* accepted and downloaded; installed at the end" "$SHOTS/start-1.log" \
  && echo "CHECK start 1 logged the question's answer before the stages PASS" || { echo "CHECK start 1 logged the question's answer before the stages FAIL"; rc=1; }
run 2 0
grep -q "CrossPlay SYNCALL: back after the update's restart" "$SHOTS/start-2.log" \
  && echo "CHECK start 2 logged that it is back after the restart PASS" || { echo "CHECK start 2 logged that it is back after the restart FAIL"; rc=1; }
# What the stand-in server got from the second start.
B="$LS/bodies.jsonl"
if [ -s "$B" ] && grep -q '"fw":"[^"]*CrossPlay ' "$B"; then echo "CHECK start 2 sent the device log by itself after the restart PASS ($(wc -l < "$B") part(s))"
else echo "CHECK start 2 sent the device log by itself after the restart FAIL (the server got nothing)"; rc=1; fi
if grep -q "CrossPlay: start plugins=" "$B" 2>/dev/null && grep -q "CrossPlay SYNCALL: back after the update's restart" "$B"; then
  echo "CHECK ... with this start's own first lines in it PASS"
else echo "CHECK ... with this start's own first lines in it FAIL"; rc=1; fi
grep -q "CrossPlay SYNCALL: the device log, with this start in it: going up" "$SHOTS/start-2.log" \
  && echo "CHECK start 2 logged that the log went up again PASS" || { echo "CHECK start 2 logged that the log went up again FAIL"; rc=1; }
run 3 0
if [ "$rc" = 0 ]; then rm -rf "$H"; echo "SYNCUPD E2E PASS"; else echo "SYNCUPD E2E FAIL (home kept at $H)"; exit 1; fi
