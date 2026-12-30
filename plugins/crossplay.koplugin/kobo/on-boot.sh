#!/bin/sh
# Called by udev. Must return at once: detach the real work and close every std fd.
R=${CPA_ROOT:-}
# nickel.sh runs "udevadm trigger" again each time KOReader exits to Nickel.
[ -d "$R/tmp/crossplay-autostart" ] && exit 0
S="$R/usr/local/crossplay-autostart/autostart.sh"
[ -f "$S" ] || exit 0
if command -v setsid >/dev/null 2>&1; then
    setsid sh "$S" </dev/null >/dev/null 2>&1 &
else
    sh "$S" </dev/null >/dev/null 2>&1 &
fi
exit 0
