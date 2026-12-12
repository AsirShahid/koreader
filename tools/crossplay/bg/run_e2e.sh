#!/bin/sh
# Background jobs end to end (tools/crossplay/headless/bg_test.lua) against the meter's local slow server.
#   tools/crossplay/bg/run_e2e.sh [SHOTS]        BG_OLD=1 runs the old foreground path, which must fail.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS"
PORT=${METER_PORT:-18766}
python3 "$ROOT/tools/crossplay/meter/slow_server.py" "$PORT" 2> "$SHOTS/server.log" &
SPID=$!
sleep 0.5
METER_SERVER="http://127.0.0.1:$PORT" "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/bg_test.lua" "$SHOTS" 300 > "$SHOTS/ko.log" 2>&1
kill "$SPID" 2> /dev/null
grep -E '^(CHECK|BG )' "$SHOTS/ko.log"
grep -q '^BG PASS' "$SHOTS/ko.log"
