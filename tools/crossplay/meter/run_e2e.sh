#!/bin/sh
# End-to-end test of the download meter in a headless KOReader against a local slow server.
#   tools/crossplay/meter/run_e2e.sh [SHOTS]
# Prints CHECK lines and METER PASS / METER FAIL; exits non-zero on a failure.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
PORT=${METER_PORT:-18765}
LOG=$(mktemp)
python3 "$ROOT/tools/crossplay/meter/slow_server.py" "$PORT" 2> "$SHOTS.server.log" &
SPID=$!
sleep 0.5
METER_SERVER="http://127.0.0.1:$PORT" METER_LOG="$LOG" \
  "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/meter/meter_e2e_test.lua" "$SHOTS" 300 > "$SHOTS.ko.log" 2>&1
rc=$?
kill "$SPID" 2> /dev/null
grep -E '^(CHECK|METER|HARNESS)' "$SHOTS.ko.log"
echo "--- meter log ($LOG)"
cat "$LOG"
grep -q '^METER PASS' "$SHOTS.ko.log" || { echo "exit $rc"; exit 1; }
