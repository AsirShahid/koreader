#!/bin/sh
# The limits of a JSON request (crossplay_net.lua: Net.getJSON's limits, Net.SLOW_LIST) and the second try of the
# book list (crossplay_booksync.lua), with real sockets under KOReader's own LuaJIT, LuaSocket and LuaSec against
# slow_server.py: plain and TLS, an answer that comes late, one that never comes, a TLS handshake that never
# finishes, and a connect that gets no answer. About 50 s.
#   tools/crossplay/nettime/run_test.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
TMP=$(mktemp -d)
BASE=${NETTIME_PORT:-18841}
P_HTTP=$BASE; P_TLS=$((BASE + 1)); P_HOLD=$((BASE + 2)); P_FULL=$((BASE + 3))
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost \
  -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" > "$TMP/openssl.log" 2>&1 || { cat "$TMP/openssl.log"; exit 2; }
python3 "$ROOT/tools/crossplay/nettime/slow_server.py" "$P_HTTP" "$P_TLS" "$P_HOLD" "$P_FULL" \
  "$TMP/cert.pem" "$TMP/key.pem" > "$TMP/server.log" 2>&1 &
SPID=$!
trap 'kill "$SPID" 2> /dev/null; rm -rf "$TMP"' EXIT
i=0
until grep -q '^READY' "$TMP/server.log" 2> /dev/null; do
  i=$((i + 1))
  [ "$i" -lt 100 ] || { echo "the stand-in server did not start"; cat "$TMP/server.log"; exit 2; }
  sleep 0.1
done
cd "$KO"
NT_HTTP="http://127.0.0.1:$P_HTTP" NT_TLS="https://localhost:$P_TLS" NT_HOLD="localhost:$P_HOLD" NT_FULL="localhost:$P_FULL" \
NT_CA="$TMP/cert.pem" \
  ./luajit -e "require('setupkoenv'); package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path" \
  "$ROOT/tools/crossplay/nettime/nettime_core_test.lua"
