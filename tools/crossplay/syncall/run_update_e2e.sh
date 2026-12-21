#!/bin/sh
# Sync & update with a release to install, over a real restart of KOReader (crossplay_syncall.lua): three starts
# of headless KOReader on one home, at the Verta's size, with Bookshelf as the home screen and Kinda loaded
# (tools/crossplay/headless/syncall_restart_test.lua).
#   tools/crossplay/syncall/run_update_e2e.sh [SHOTS]
#   1  the install question comes before any stage; Install; the stages; the release goes in; KOReader restarts
#      (exit code 85) with the run's summary kept
#   2  the summary comes up by itself over the home screen, with the version that is running, and stays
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
run 3 0
if [ "$rc" = 0 ]; then rm -rf "$H"; echo "SYNCUPD E2E PASS"; else echo "SYNCUPD E2E FAIL (home kept at $H)"; exit 1; fi
