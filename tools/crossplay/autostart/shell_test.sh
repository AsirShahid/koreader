#!/bin/sh
# The scripts autostart puts on the Kobo, off the device: busybox sh, a fake Kobo file tree, fake commands.
# Run through run_shell_test.sh. BUSYBOX=<binary or wrapper> picks the busybox; APPLETS=<dir> a ready-made folder
# of its applets (used to run the suite under the Kobo's own ARM busybox).
BB=${BUSYBOX:-$(command -v busybox)}
[ -n "$BB" ] || { echo "busybox not found"; exit 1; }
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
P="$ROOT/plugins/crossplay.koplugin/kobo"
W=$(mktemp -d "${TMPDIR:-/tmp}/cpa.XXXXXX")
if [ -n "${APPLETS:-}" ]; then
    APP=$APPLETS
else
    APP="$W/applets"
    mkdir "$APP"
    for a in $($BB --list); do ln -s "$BB" "$APP/$a"; done
fi
PATH="$APP:$PATH"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() {
    FAIL=$((FAIL + 1))
    echo "FAIL - $1"
    [ -f "$KO/autostart.log" ] && sed 's/^/       log: /' "$KO/autostart.log"
}
check() {
    d=$1
    shift
    if "$@"; then ok "$d"; else bad "$d"; fi
}

nm_loaded() { echo "7f0000-7f1000 r-xp 00000000 b3:0a 42 /usr/local/Kobo/imageformats/libnm.so" >"$T/proc/100/maps"; }
new_tree() {
    T=$(mktemp -d "$W/t.XXXXXX")
    KO="$T/mnt/onboard/.adds/koreader"
    ONB="$T/mnt/onboard"
    NM_DIR="$T/usr/local/Kobo/imageformats"
    mkdir -p "$T/proc" "$T/tmp" "$T/state" "$T/bin" "$T/dev/input" "$T/etc/udev/rules.d" "$T/usr/local" \
        "$T/sys/class/power_supply/bd71827_bat" "$KO" "$ONB/.kobo"
    echo "/dev/mmcblk0p12 /mnt/onboard vfat rw 0 0" >"$T/proc/mounts"
    echo "25.10 40.00" >"$T/proc/uptime"
    dd if=/dev/zero of="$T/dev/mmcblk0" bs=512 count=1 2>/dev/null
    # The button and touch devices: a pipe nobody writes to until somebody "touches".
    mkfifo "$T/dev/input/event0" "$T/dev/input/event1"
    echo 100 >"$T/state/nickel"
    : >"$T/state/procs"
    : >"$T/state/starts"
    echo quit >"$T/state/ko_mode"
    echo 0 >"$T/state/naps"
    # NickelMenu, loaded by Nickel and past its own check.
    mkdir -p "$T/usr/local/Kobo/imageformats" "$T/proc/100"
    : >"$NM_DIR/libnm.so"
    nm_loaded
    mkdir -p "$KO/plugins/crossplay.koplugin/kobo"
    cp "$P/enable-wifi.sh" "$KO/plugins/crossplay.koplugin/kobo/"
    cp "$P/enable-wifi.sh" "$KO/enable-wifi.sh"

    cat >"$T/bin/pidof" <<EOF
#!/bin/sh
[ "\$1" = nickel ] && [ -s "$T/state/nickel" ] && cat "$T/state/nickel"
EOF
    cat >"$T/bin/pkill" <<EOF
#!/bin/sh
for last; do :; done
grep -Eq "\$last" "$T/state/procs"
EOF
    # Fake sleep: records the call, counts the one-second naps of the wait, runs what is set for the Nth, naps briefly.
    cat >"$T/bin/sleep" <<EOF
#!/bin/sh
echo "\$1" >>"$T/state/sleeps"
if [ "\$1" = 1 ]; then
    n=\$((\$(cat "$T/state/naps") + 1))
    echo \$n >"$T/state/naps"
    if [ -f "$T/state/on_nap_\$n" ]; then mv "$T/state/on_nap_\$n" "$T/state/ev"; sh "$T/state/ev"; fi
fi
exec "$APP/sleep" 0.02
EOF
    cat >"$T/bin/udevadm" <<EOF
#!/bin/sh
echo "\$*" >>"$T/state/udevadm"
EOF
    chmod +x "$T/bin/"*
    cat >"$KO/fbink" <<EOF
#!/bin/sh
echo "\$*" >>"$T/state/fbink"
EOF
    cat >"$KO/koreader.sh" <<EOF
#!/bin/sh
echo "start NICKEL_HOME=\${NICKEL_HOME:-unset} ACTION=\${ACTION:-unset}" >>"$T/state/starts"
case \$(cat "$T/state/ko_mode") in
    quit) exit 0 ;;
    halt) exit 88 ;;
    crash) exit 1 ;;
    good_then_crash) rm -f "$KO/autostart.strikes"; exit 1 ;; # what the plugin does after 5 minutes
    hang) echo \$\$ >"$T/state/ko_pid"; exec "$APP/sleep" 30 ;;
esac
EOF
    chmod +x "$KO/fbink"
}

run() { CPA_ROOT="$T" PATH="$T/bin:$PATH" ACTION=change CPA_NICKEL_WAIT=8 CPA_COUNTER_WAIT=10 $BB sh "$P/autostart.sh"; }
reboot_sim() {
    rm -rf "$T/tmp/crossplay-autostart"
    : >"$T/state/procs"
    echo 0 >"$T/state/naps"
}
starts() { wc -l <"$T/state/starts" | tr -d ' '; }
started() { [ "$(starts)" = "$1" ]; }
logged() { grep -q "$1" "$KO/autostart.log" "$T/tmp/crossplay-autostart.log" 2>/dev/null; }
no_strikes() { [ ! -e "$KO/autostart.strikes" ]; }
strikes_are() { [ "$(cat "$KO/autostart.strikes" 2>/dev/null)" = "$1" ]; }
on_nap() { printf '%s\n' "$2" >"$T/state/on_nap_$1"; }
naps_are() { [ "$(cat "$T/state/naps")" = "$1" ]; }
# A tap (or a press) is one 16-byte input event.
touch_ev() { on_nap "$1" "dd if=/dev/zero of='$T/dev/input/event$2' bs=16 count=1 2>/dev/null; '$APP/sleep' 0.3"; }
# Processes whose command line matches (the bracket keeps grep from finding itself).
procs() { grep -l "$1" /proc/[0-9]*/cmdline 2>/dev/null | cut -d/ -f3; }
no_readers_left() { [ -z "$(procs 'dev/input/even[t]')" ]; }
OFFNAME=no-koreader-autostart-turned-off-after-2-failed-starts

echo "== syntax (busybox sh -n)"
for f in "$P/autostart.sh" "$P/on-boot.sh" "$P/enable-wifi.sh"; do
    check "sh -n ${f##*/}" $BB sh -n "$f"
done

echo "== happy path and once per boot"
new_tree
run
check "starts KOReader once" started 1
check "leaving on purpose leaves no strike" no_strikes
check "logs the exit code" logged "exited with 0"
check "log lines start with CrossPlay AUTOSTART and a date" grep -q '^CrossPlay AUTOSTART 20[0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9:]* starting KOReader' "$KO/autostart.log"
check "clean environment (no udev ACTION, no NICKEL_HOME)" grep -q "NICKEL_HOME=unset ACTION=unset" "$T/state/starts"
check "10 s from Kobo's software being up" naps_are 10
check "the notice is there from the start and says how to stay" grep -q "opens in 10 seconds. Touch the screen to stay here" "$T/state/fbink"
check "  and again for the last 5 s" grep -q "opens in 5 seconds. Touch the screen to stay here" "$T/state/fbink"
check "the log has the times" logged "Kobo's software up at 25 s, KOReader at 25 s)"
check "no input reader left behind" no_readers_left
run
check "second udev event in the same boot (exit to Nickel) does not restart" started 1
reboot_sim
run
check "next boot starts again" started 2

echo "== reasons to do nothing"
new_tree
rm "$KO/koreader.sh"
run
check "koreader.sh missing" started 0
new_tree
echo "proc /proc proc rw 0 0" >"$T/proc/mounts"
run
check "storage not mounted (USB)" started 0
check "  and nothing written to the unmounted drive" [ ! -e "$KO/autostart.log" ]
for u in KoboRoot.tgz Kobo.tgz update.tar upgrade; do
    new_tree
    : >"$ONB/.kobo/$u"
    run
    check "update pending: $u" started 0
done
for n in no-koreader-autostart No-KOReader-Autostart.txt no-koreader-autostart-please; do
    new_tree
    : >"$ONB/$n"
    run
    check "off switch file: $n" started 0
done
new_tree
mkdir "$ONB/No-koreader-autostart"
run
check "off switch can be a folder (iPad Files)" started 0
new_tree
echo "900.0 1.0" >"$T/proc/uptime"
run
check "late udev event (uptime 900 s) ignored" started 0
new_tree
: >"$T/state/nickel"
run
check "Nickel never starts: gives up" started 0
new_tree
echo "/bin/sh /etc/init.d/on-animator.sh" >"$T/state/procs"
run
check "boot animation never stops: gives up" started 0
new_tree
echo "luajit ./reader.lua" >"$T/state/procs"
run
check "KOReader already running (opened by hand)" started 0
new_tree
on_nap 3 "echo 1 >'$T/tmp/crossplay-autostart/ran'"
run
check "KOReader opened and left again while we waited" started 0
new_tree
echo SDP >"$T/sys/class/power_supply/bd71827_bat/charger_type"
run
check "computer on the cable at boot" started 0
new_tree
echo CDP >"$T/sys/class/power_supply/bd71827_bat/charger_type"
run
check "charging port of a computer or iPad (CDP)" started 0
new_tree
echo DCP >"$T/sys/class/power_supply/bd71827_bat/charger_type"
run
check "plain charger does not block" started 1
new_tree
echo '# stock script' >"$KO/enable-wifi.sh"
run
check "enable-wifi.sh without the Wi-Fi fix" started 0
new_tree
echo '# another script that only mentions wmt_launcher' >"$KO/enable-wifi.sh"
run
check "a Wi-Fi script CrossPlay does not know" started 0
new_tree
rm -r "$KO/plugins/crossplay.koplugin"
run
check "the CrossPlay plugin is gone" started 0

echo "== somebody at the reader, or it sleeps"
new_tree
touch_ev 1 1
run
check "a touch in the first second: stays in Kobo's software" started 0
check "  at once, not after the wait" naps_are 1
check "  reason logged" logged "was used"
new_tree
touch_ev 4 0
run
check "power button, sleep cover or page button during the settle" started 0
new_tree
touch_ev 9 1
run
check "a touch in the last second" started 0
check "no input reader left after stopping" no_readers_left
new_tree
on_nap 3 "echo '900.0 1.0' >'$T/proc/uptime'"
run
check "the Kobo slept during the settle (uptime jumped)" started 0
check "  reason logged" logged "slept while waiting"
new_tree
rm "$T/dev/input/event0" "$T/dev/input/event1"
run
check "no input devices: still starts" started 1

echo "== Kobo boot counter gate"
new_tree
printf '\003' | dd of="$T/dev/mmcblk0" bs=1 seek=311 conv=notrunc 2>/dev/null
run
check "counter not cleared: not started" started 0
check "  reason logged" logged "boot counter is '3'"
new_tree
printf '\002' | dd of="$T/dev/mmcblk0" bs=1 seek=311 conv=notrunc 2>/dev/null
on_nap 14 "dd if=/dev/zero of='$T/dev/mmcblk0' bs=1 count=1 seek=311 conv=notrunc 2>/dev/null"
run
check "counter cleared while waiting: started" started 1
check "  right then" naps_are 14
check "  and the log says so" logged "waited for the boot counter)"
new_tree
rm "$T/dev/mmcblk0"
run
check "boot counter device missing: not started" started 0
check "  reason logged" logged "boot counter is 'unreadable'"
new_tree
: >"$T/dev/mmcblk0"
run
check "boot counter beyond the end of the device: not started" started 0

echo "== NickelMenu's own check"
new_tree
mv "$NM_DIR/libnm.so" "$NM_DIR/libnm.so.failsafe"
on_nap 4 "mv '$NM_DIR/libnm.so.failsafe' '$NM_DIR/libnm.so'"
run
check "over within the 10 s: no longer wait" naps_are 10
check "  started" started 1
new_tree
mv "$NM_DIR/libnm.so" "$NM_DIR/libnm.so.failsafe"
on_nap 15 "[ ! -s '$T/state/starts' ] && mv '$NM_DIR/libnm.so.failsafe' '$NM_DIR/libnm.so'"
run
check "still going after 10 s: KOReader waits for it" naps_are 15
check "  NickelMenu has its name back before Nickel is ended" [ -e "$NM_DIR/libnm.so" ]
check "  and the log says so" logged "waited for NickelMenu)"
new_tree
echo "7f0000-7f1000 r-xp 00000000 b3:0a 41 /usr/local/Kobo/libnickel.so.1.0.0" >"$T/proc/100/maps"
on_nap 12 "echo '7f0000-7f1000 r-xp 00000000 b3:0a 42 /usr/local/Kobo/imageformats/libnm.so' >'$T/proc/100/maps'"
run
check "not loaded by Nickel yet: KOReader waits for that too" naps_are 12
new_tree
mv "$NM_DIR/libnm.so" "$NM_DIR/libnm.so.failsafe"
run
check "left over from a crash: 30 s, as before" naps_are 30
check "  started" started 1
new_tree
: >"$NM_DIR/libother.so.failsafe"
on_nap 13 "mv '$NM_DIR/libother.so.failsafe' '$NM_DIR/libother.so'"
run
check "another add-on of that kind is waited for too" naps_are 13
new_tree
rm "$NM_DIR/libnm.so"
run
check "no NickelMenu on the Kobo: 10 s" naps_are 10

echo "== things change while waiting"
new_tree
on_nap 3 "echo 'proc /proc proc rw 0 0' >'$T/proc/mounts'"
run
check "USB storage during the settle" started 0
new_tree
on_nap 8 ": >'$ONB/no-koreader-autostart'"
run
check "off switch appears during the countdown" started 0
new_tree
on_nap 3 "echo 222 >'$T/state/nickel'"
run
check "Nickel restarted during the settle" started 0

echo "== two-strike rule"
new_tree
echo crash >"$T/state/ko_mode"
run
check "crash 1 counted" strikes_are 1
reboot_sim
run
check "crash 2 counted" strikes_are 2
reboot_sim
run
check "third boot: not started" started 2
check "  visible off folder created" [ -d "$ONB/$OFFNAME" ]
reboot_sim
run
check "stays off" started 2
rmdir "$ONB/$OFFNAME"
echo quit >"$T/state/ko_mode"
reboot_sim
run
check "deleting the folder re-arms it" started 3
new_tree
echo good_then_crash >"$T/state/ko_mode"
run
check "crash after the plugin's 5 minute mark: no strike" no_strikes
new_tree
echo halt >"$T/state/ko_mode"
run
check "power off from KOReader: no strike" no_strikes
new_tree
echo hang >"$T/state/ko_mode"
run &
sup=$!
i=0
while [ ! -s "$T/state/ko_pid" ] && [ $i -lt 400 ]; do
    "$APP/sleep" 0.05
    i=$((i + 1))
done
# While KOReader runs: nothing of ours holds a file or folder on the drive (that would break USB storage mode).
held=0
seen=0
for p in $(procs "$P/autostart[.]sh"); do
    seen=$((seen + 1))
    for fd in /proc/"$p"/fd/* /proc/"$p"/cwd; do
        case "$(readlink "$fd" 2>/dev/null)" in "$ONB"*) held=1 ;; esac
    done
done
check "supervisor found ($seen) with no fd or cwd on onboard" [ "$seen" -ge 1 -a "$held" = 0 ]
for p in $(procs "$P/autostart[.]sh"); do kill -9 "$p" 2>/dev/null; done
kill -9 "$sup" "$(cat "$T/state/ko_pid")" 2>/dev/null
wait "$sup" 2>/dev/null
check "hang then forced power off: strike survives" strikes_are 1

echo "== log size"
new_tree
i=0
while [ $i -lt 400 ]; do
    echo "old line $i ...................................................."
    i=$((i + 1))
done >"$KO/autostart.log"
run
check "log stays small" [ "$(wc -c <"$KO/autostart.log")" -lt 17000 ]

echo "== udev entry point and uninstall by a file"
install_tree() {
    mkdir -p "$T/usr/local/crossplay-autostart"
    cp "$P/autostart.sh" "$P/on-boot.sh" "$T/usr/local/crossplay-autostart/"
    cp "$P/99-crossplay-autostart.rules" "$T/etc/udev/rules.d/"
}
onboot() { CPA_ROOT="$T" PATH="$T/bin:$PATH" $BB sh "$P/on-boot.sh"; }
new_tree
install_tree
onboot
i=0
while ! logged "exited with" && [ $i -lt 400 ]; do
    "$APP/sleep" 0.05
    i=$((i + 1))
done
check "on-boot detaches the launcher, which starts KOReader" started 1
onboot
"$APP/sleep" 0.3
check "on-boot is a no-op once the boot is marked" started 1
new_tree
install_tree
mkdir "$ONB/Uninstall-KOReader-autostart" "$ONB/$OFFNAME"
onboot
i=0
while [ -e "$ONB/Uninstall-KOReader-autostart" ] && [ $i -lt 400 ]; do
    "$APP/sleep" 0.05
    i=$((i + 1))
done
check "uninstall by a folder on the drive: rule and scripts gone" [ ! -e "$T/etc/udev/rules.d/99-crossplay-autostart.rules" -a ! -e "$T/usr/local/crossplay-autostart" ]
check "  its markers gone" [ ! -e "$ONB/Uninstall-KOReader-autostart" -a ! -e "$ONB/$OFFNAME" ]
check "  udev rules reloaded" grep -q reload-rules "$T/state/udevadm"
check "  KOReader not started" started 0

echo "== patched enable-wifi.sh, MediaTek branch (hardware paths redirected)"
wifi() { # $1 = does wmt_launcher create the driver node?  $2 = launcher already running?
    new_tree
    mkdir -p "$T/usr/bin" "$T/proc/driver" "$T/kobo"
    echo 'wlan_drv_gen4m 1 0' >"$T/proc/modules"
    for m in wmt_drv wmt_chrdev_wifi wmt_cdev_bt; do echo "$m 1 0" >>"$T/proc/modules"; done
    printf '#!/bin/sh\necho loader >>"%s/state/daemons"\n' "$T" >"$T/usr/bin/wmt_loader"
    printf '#!/bin/sh\necho "launcher cwd=$(pwd)" >>"%s/state/daemons"\n[ %s = yes ] && : >"%s/proc/driver/wmt_dbg"\n' "$T" "$1" "$T" >"$T/usr/bin/wmt_launcher"
    chmod +x "$T/usr/bin/"*
    for c in ifconfig wpa_supplicant usleep insmod; do
        printf '#!/bin/sh\nexit 0\n' >"$T/bin/$c"
        chmod +x "$T/bin/$c"
    done
    if [ "$2" = yes ]; then
        printf '#!/bin/sh\n[ "$1" = wmt_launcher ]\n' >"$T/bin/pidof"
        : >"$T/proc/driver/wmt_dbg"
    else
        printf '#!/bin/sh\nexit 1\n' >"$T/bin/pidof"
    fi
    : >"$T/dev/wmtWifi"
    : >"$T/state/daemons"
    sed -e "s#/proc/driver#$T/proc/driver#g" -e "s#/proc/modules#$T/proc/modules#g" -e "s#/dev/wmtWifi#$T/dev/wmtWifi#g" \
        -e "s#/usr/bin/wmt_#$T/usr/bin/wmt_#g" "$P/enable-wifi.sh" >"$T/kobo/enable-wifi.sh"
    (cd "$T/kobo" && PATH="$T/bin:$PATH" WIFI_MODULE=wlan_drv_gen4m INTERFACE=wlan0 PLATFORM=mt8113t-ntx $BB sh ./enable-wifi.sh >"$T/state/wifi.out" 2>&1)
    rc=$?
}
powered() { [ "$(cat "$T/dev/wmtWifi")" = 1 ]; }
wifi yes no
check "cold boot: loader and launcher started from /" grep -q "launcher cwd=/$" "$T/state/daemons"
check "cold boot: chip powered after the node appeared" powered
wifi no no
check "node never appears: chip NOT powered" eval '! powered'
check "  message printed, script carries on (exit $rc)" grep -q "not powering" "$T/state/wifi.out"
wifi yes yes
check "launcher already running: no second copy" [ ! -s "$T/state/daemons" ]
check "  chip powered as before" powered

echo
echo "$((PASS + FAIL)) checks, $FAIL failed"
rm -rf "$W"
[ "$FAIL" -eq 0 ] && echo "AUTOSTART SHELL PASS"
