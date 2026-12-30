#!/bin/sh
# Tools > CrossPlay on a faked Kobo Libra Colour: the two Kobo rows, real taps, screenshots.
#   tools/crossplay/autostart/run_e2e.sh [SHOTS]
# One headless KOReader start (tools/crossplay/headless/kobo_autostart_test.lua). The model is faked by a patch file
# and every Kobo path hangs off a throwaway tree (CPA_ROOT); nothing outside it is written.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
H=$(mktemp -d)
trap 'rm -rf "$H"' EXIT
K="$H/kobo"
KO="$K/mnt/onboard/.adds/koreader"
mkdir -p "$KO" "$K/etc/udev/rules.d" "$K/etc/init.d" "$K/usr/local" "$K/dev" "$K/tmp" "$H/home/patches"
printf '#!/bin/sh\n' > "$KO/koreader.sh"
# A reader on which the fix was on and a KOReader update has just put the stock script back.
cp "$ROOT/platform/kobo/enable-wifi.sh" "$KO/enable-wifi.sh"
cp "$ROOT/platform/kobo/enable-wifi.sh" "$KO/enable-wifi.sh.crossplay-stock"
printf '%s\n' 'LIBC_FATAL_STDERR_=1 /usr/local/Kobo/nickel -platform kobo -skipFontLoad &' \
    '[ $PLATFORM != freescale ] && rm -rf /dev/mmcblk1* && udevadm trigger &' > "$K/etc/init.d/rcS"
dd if=/dev/zero of="$K/dev/mmcblk0" bs=512 count=1 2> /dev/null
# KOReader's "late" patch stage: after the early one, before any plugin loads.
cat > "$H/home/patches/2-fake-monza.lua" <<'EOF2'
require("device").model = "Kobo_monza"
local fh = io.open(os.getenv("CPA_ROOT") .. "/mnt/onboard/.adds/koreader/enable-wifi.sh", "rb")
_G.CPA_FIXED_EARLY = fh ~= nil and fh:read("*a"):find("wmt_launcher", 1, true) ~= nil
if fh then fh:close() end
EOF2
CPA_ROOT="$K" KO_HOME_DIR="$H/home" "$ROOT/tools/crossplay/headless/run.sh" \
    "$ROOT/tools/crossplay/headless/kobo_autostart_test.lua" "$SHOTS" 90 > "$SHOTS/ko.log" 2>&1
grep -E '^(CHECK|AUTOSTART)|CrossPlay AUTOSTART|CrossPlay DEVICE' "$SHOTS/ko.log"
grep -h -E 'lua:[0-9]+: |traceback' "$SHOTS/ko.log" | grep -v -i "btmediacontrol\|audiobook\|font" | head -5 | sed "s/^/ERR: /"
if grep -q "^AUTOSTART PASS" "$SHOTS/ko.log"; then echo "AUTOSTART E2E PASS"; else echo "AUTOSTART E2E FAIL"; exit 1; fi
