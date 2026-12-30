#!/bin/sh
# Do the suites run on the KOReader the Verta runs?
#   tools/crossplay/headless/core_check.sh [DEVICE_LOG]
# DEVICE_LOG: the log the Verta uploads. Also taken from $CROSSPLAY_DEVICE_LOG, or from the first line of
# ~/.config/crossplay/device_log (where the server that receives the log names it once). Its last line
#   CrossPlay: start plugins=0.5.8 koreader=v2026.07.2-411-g0fddd7f_2026-12-12_pocketbookhf model=PB635 ...
# names its KOReader; core.sh names the one the suites run on (core.txt, or a CROSSPLAY_CORE in force). They must
# be the same nightly. One of the release gates (release_gates.py), so a Verta that moved to another KOReader, or
# gates run on another one, cannot pass for "tested on the Verta's".
# A release that takes the Verta to a newer KOReader is the one exception, and core.txt has to say so by name:
#   # moving from: v2026.07.2-411-g0fddd7f_2026-12-12
# While that is what the Verta runs, the check passes and says which way it goes. Run the gates on the old one as well
# (CROSSPLAY_CORE=<it>): a reader has the new plugins on the old KOReader when only the plugins of an update went in.
# Where there is no such log (another checkout, the GitHub runner) the check passes and says it compared nothing.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
CONF=${XDG_CONFIG_HOME:-$HOME/.config}/crossplay/device_log
LOG=${1:-${CROSSPLAY_DEVICE_LOG:-}}
[ -z "$LOG" ] && [ -r "$CONF" ] && LOG=$(head -1 "$CONF")
suites=$("$HERE/core.sh" version) || { echo "CHECK the suites' KOReader is known                                   FAIL"; echo "CORE FAIL"; exit 1; }
if [ -z "$LOG" ] || [ ! -r "$LOG" ]; then
    echo "CHECK the suites run on $suites; no device log to compare it with      PASS ${LOG:-no log named}"
    echo "CORE PASS"
    exit 0
fi
line=$(grep -a 'CrossPlay: start plugins=.* koreader=.* model=PB' "$LOG" | tail -1)
device=$(printf '%s\n' "$line" | sed -n 's/.* koreader=\([^ ]*\) .*/\1/p')
device=${device%_pocketbookhf}
when=$(printf '%s\n' "$line" | cut -c1-17)
if [ -z "$device" ]; then
    echo "CHECK the device log names the Verta's KOReader                         FAIL no start line of a PocketBook in $LOG"
    echo "CORE FAIL"
    exit 1
fi
if [ "$device" = "$suites" ]; then
    echo "CHECK the suites run on the Verta's KOReader                            PASS $suites (the Verta's start of $when)"
    echo "CORE PASS"
    exit 0
fi
moving=$(sed -n 's/^# moving from: *\([^ ]*\) *$/\1/p' "$HERE/core.txt" | head -1)
if [ -n "$moving" ] && [ "$device" = "$moving" ]; then
    echo "CHECK the suites run on the KOReader this release takes the Verta to     PASS $suites (from $device, as of $when)"
    echo "CORE PASS"
    exit 0
fi
echo "CHECK the suites run on the Verta's KOReader                            FAIL the suites: $suites; the Verta's start of $when: $device"
echo "CORE FAIL"
exit 1
