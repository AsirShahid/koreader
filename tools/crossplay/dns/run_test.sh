#!/bin/sh
# Names and addresses of the servers a request goes to (crossplay_names.lua), with real sockets under KOReader's own
# LuaJIT, LuaSocket and LuaSec against standin.py: an IPv6 address that goes nowhere beside an IPv4 one that works,
# a name asked for once and kept, a kept address that has moved or stopped answering, a lookup that fails, and the
# resolver's settings. Then retry_test.lua: real lookups through glibc against lostdns.py, a name server that loses
# the first question for a name (5 s as glibc comes, 1 s as CrossPlay sets it). About 40 s.
#   tools/crossplay/dns/run_test.sh
# DNS_MUTANT=order tries the addresses in the order they come (IPv6 first): the timing checks must fail.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
KO=$(CROSSPLAY_CACHE="$CACHE" "$ROOT/tools/crossplay/headless/core.sh")
if [ ! -x "$KO/luajit" ]; then
  echo "No cached KOReader: run tools/crossplay/headless/run.sh once first." >&2
  exit 2
fi
TMP=$(mktemp -d)
BASE=${DNS_PORT:-18861}
P_HTTP=$BASE; P_TLS=$((BASE + 1)); P_FULL4=$((BASE + 2)); P_HOLD=$((BASE + 3)); P_LOST=$((BASE + 4))
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=dual.test \
  -addext "subjectAltName=DNS:dual.test,DNS:tls.test,DNS:moved.test,DNS:localhost,IP:127.0.0.1" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" > "$TMP/openssl.log" 2>&1 || { cat "$TMP/openssl.log"; exit 2; }
python3 "$ROOT/tools/crossplay/dns/standin.py" "$P_HTTP" "$P_TLS" "$P_FULL4" "$P_HOLD" \
  "$TMP/cert.pem" "$TMP/key.pem" > "$TMP/server.log" 2>&1 &
SPID=$!
python3 "$ROOT/tools/crossplay/dns/lostdns.py" "$P_LOST" > "$TMP/lostdns.log" 2>&1 &
LPID=$!
trap 'kill "$SPID" "$LPID" 2> /dev/null; rm -rf "$TMP"' EXIT
i=0
until grep -q '^READY' "$TMP/server.log" 2> /dev/null && grep -q '^READY' "$TMP/lostdns.log" 2> /dev/null; do
  i=$((i + 1))
  [ "$i" -lt 100 ] || { echo "the stand-in servers did not start"; cat "$TMP/server.log" "$TMP/lostdns.log"; exit 2; }
  sleep 0.1
done
cd "$KO"
LUA_SETUP="require('setupkoenv'); package.path = '$ROOT/plugins/crossplay.koplugin/?.lua;' .. package.path"
rc=0
DNS_HTTP="$P_HTTP" DNS_TLS="$P_TLS" DNS_FULL4="$P_FULL4" DNS_HOLD="$P_HOLD" DNS_CA="$TMP/cert.pem" DNS_FILE="$TMP/names" \
  ./luajit -e "$LUA_SETUP" "$ROOT/tools/crossplay/dns/dns_core_test.lua" || rc=$?
if [ "${DNS_MUTANT:-}" != "" ]; then
  if [ "$rc" -eq 0 ]; then echo "DNS MUTANT UNEXPECTEDLY PASSED"; exit 1; fi
  echo "DNS MUTANT FAILED AS EXPECTED"
  exit 0
fi
# The lookups of retry_test.lua have to go through glibc's own "dns", as on the readers. Where the host sends names
# elsewhere (systemd-resolved's "resolve", or nscd: NixOS), they never reach lostdns.py. There the test gets a plain
# nsswitch.conf and no nscd socket, in a mount namespace of its own; the host's files are not touched.
export DNS_LOST="$P_LOST" LUA_SETUP RETRY="$ROOT/tools/crossplay/dns/retry_test.lua"
if grep -Eq '^hosts:.*(resolve|mymachines)' /etc/nsswitch.conf 2> /dev/null || [ -e /run/nscd/socket ]; then
  printf 'hosts: files dns\n' > "$TMP/nsswitch.conf"
  mkdir -p "$TMP/empty"
  export NSS="$TMP/nsswitch.conf" EMPTY="$TMP/empty"
  unshare -rm sh -c 'mount --bind "$NSS" "$(readlink -f /etc/nsswitch.conf)" || exit 2
    [ ! -d /run/nscd ] || mount --bind "$EMPTY" /run/nscd || exit 2
    exec ./luajit -e "$LUA_SETUP" "$RETRY"' || rc=$?
else
  ./luajit -e "$LUA_SETUP" "$RETRY" || rc=$?
fi
exit "$rc"
