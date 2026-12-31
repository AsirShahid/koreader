#!/bin/sh
# CrossPlay: open KOReader when the Kobo Libra Colour starts (Tools > CrossPlay; crossplay_autostart.lua
# installs this in /usr/local/crossplay-autostart/). Runs at most once per boot, after Nickel is fully up.
# Every doubt means: do nothing and leave Nickel on screen.
# Do not put "nickel" in this file's name: koreader.sh does "pkill -0 nickel".
# CPA_ROOT and the CPA_* timings are for the tests; they are unset on the reader.
R=${CPA_ROOT:-}
[ -n "$R" ] || PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/lib
export PATH
cd / || exit 0

ONB="$R/mnt/onboard"
KO="$ONB/.adds/koreader"
MARK="$R/tmp/crossplay-autostart"
STRIKES="$KO/autostart.strikes"
OFF_AUTO="$ONB/no-koreader-autostart-turned-off-after-2-failed-starts"
DEST="$R/usr/local/crossplay-autostart"
RULE="$R/etc/udev/rules.d/99-crossplay-autostart.rules"
MAX_UPTIME=${CPA_MAX_UPTIME:-180}
NICKEL_WAIT=${CPA_NICKEL_WAIT:-240}
# From the moment Nickel is up: at least SETTLE seconds, the time to touch the screen and stay. NickelMenu's own check
# must be over by then (launcher_ready); where that cannot be seen, the wait is SETTLE_MAX, as it was for everyone up to
# 0.6.5 (Asir, Dec 30: "Let's decrease that time").
SETTLE=${CPA_SETTLE:-10}
SETTLE_MAX=${CPA_SETTLE_MAX:-30}
COUNTER_WAIT=${CPA_COUNTER_WAIT:-90}
MODS="$R/usr/local/Kobo/imageformats"

mounted() { grep -q " /mnt/onboard " "$R/proc/mounts" 2>/dev/null; }

# Open, append, close: a held-open file on onboard would break KOReader's USB storage mode.
log() {
    if mounted && [ -d "$KO" ]; then
        f="$KO/autostart.log"
        if [ -f "$f" ] && [ "$(wc -c <"$f")" -gt 16384 ]; then
            tail -n 100 "$f" >"$f.tmp" && mv -f "$f.tmp" "$f"
        fi
    else
        f="$R/tmp/crossplay-autostart.log"
    fi
    echo "CrossPlay AUTOSTART $(date '+%F %T') $*" >>"$f"
}

stop() { log "not starting: $*"; exit 0; }

# Visible off switch / uninstall request: any file OR folder at the top of the drive whose name
# starts with the word, in any letter case (the iPad likes to capitalise).
off_switch() {
    for f in "$ONB"/[Nn][Oo]-[Kk][Oo][Rr][Ee][Aa][Dd][Ee][Rr]-[Aa][Uu][Tt][Oo][Ss][Tt][Aa][Rr][Tt]*; do
        [ -e "$f" ] && return 0
    done
    return 1
}
uninstall_requested() {
    for f in "$ONB"/[Uu][Nn][Ii][Nn][Ss][Tt][Aa][Ll][Ll]-[Kk][Oo][Rr][Ee][Aa][Dd][Ee][Rr]-[Aa][Uu][Tt][Oo][Ss][Tt][Aa][Rr][Tt]*; do
        [ -e "$f" ] && return 0
    done
    return 1
}
uninstall() {
    rm -f "$RULE" || return 1
    command -v udevadm >/dev/null 2>&1 && udevadm control --reload-rules
    rm -f "$DEST/on-boot.sh" "$DEST/autostart.sh" "$STRIKES"
    rmdir "$DEST" "$OFF_AUTO" 2>/dev/null
    for f in "$ONB"/[Uu][Nn][Ii][Nn][Ss][Tt][Aa][Ll][Ll]-[Kk][Oo][Rr][Ee][Aa][Dd][Ee][Rr]-[Aa][Uu][Tt][Oo][Ss][Tt][Aa][Rr][Tt]*; do
        if [ -d "$f" ]; then rmdir "$f" 2>/dev/null; else rm -f "$f"; fi
    done
    sync
}
update_pending() {
    for f in KoboRoot.tgz Kobo.tgz update.tar upgrade; do
        [ -e "$ONB/.kobo/$f" ] && return 0
    done
    return 1
}
# SDP/CDP = a computer (or an iPad) on the cable, DCP = plain charger. Missing file = no check.
computer_attached() {
    case "$(cat "$R/sys/class/power_supply/bd71827_bat/charger_type" 2>/dev/null)" in
        SDP* | CDP*) return 0 ;;
    esac
    return 1
}
# An unfixed enable-wifi.sh reboots the reader; a KOReader update can bring it back. The same test as the menu's:
# the script is, byte for byte, the one in the plugin (which must still be there to mark a start as good).
wifi_fix_ok() { cmp -s "$KO/enable-wifi.sh" "$KO/plugins/crossplay.koplugin/kobo/enable-wifi.sh"; }
# Kobo's boot counter: byte 0x137 of the eMMC, stepped by "pickel should-factory-reset" at every boot; the
# fifth boot in a row that nothing cleared it offers a factory reset. READ ONLY. 0 = safe to go on.
boot_counter() {
    dd if="$R/dev/mmcblk0" bs=1 skip=311 count=1 2>/dev/null | od -An -tu1 | tr -d ' \n'
}

# NickelMenu, and every add-on built on the same NickelHook, renames its library to *.failsafe when Nickel loads it and
# back once Nickel has run with it for a few seconds (3 in NickelMenu 0.6.0). KOReader ends Nickel: done in between, the
# library would keep that name and NickelMenu would be gone at the next start.
launcher_ready() {
    for f in "$MODS"/*.failsafe; do
        [ -e "$f" ] && return 1
    done
    [ -e "$MODS/libnm.so" ] || return 0 # NickelMenu is not on this Kobo
    grep -q '/libnm\.so$' "$R/proc/${npid%% *}/maps" 2>/dev/null # loaded, so the name is back, not still to go
}

# Somebody at the reader: event0 is the power button, sleep cover and page buttons, event1 the screen
# (the two KOReader itself opens). One blocked read each, which ends with the first thing that happens.
watching=""
watch_input() {
    for i in 0 1; do
        if [ -e "$R/dev/input/event$i" ]; then
            dd if="$R/dev/input/event$i" of="$MARK/input$i" bs=16 count=1 2>/dev/null &
            watching="$watching $!"
        fi
    done
}
unwatch() {
    # shellcheck disable=SC2086
    [ -n "$watching" ] && kill $watching 2>/dev/null
    watching=""
}
trap unwatch EXIT
touched() { [ -s "$MARK/input0" ] || [ -s "$MARK/input1" ]; }

# /proc/uptime counts time asleep and "sleep" does not: a jump means the Kobo slept in between.
upnow() { cut -d. -f1 "$R/proc/uptime" 2>/dev/null; }
nap() {
    before=$(upnow)
    sleep "$1"
    after=$(upnow)
    [ -n "$before" ] && [ -n "$after" ] && [ $((after - before)) -gt $(($1 + 10)) ] && stop "the Kobo slept while waiting"
}

preflight() {
    mounted || stop "storage is not mounted (USB?)"
    [ -f "$KO/koreader.sh" ] || stop "koreader.sh is missing"
    off_switch && stop "off switch present"
    update_pending && stop "a Kobo update is waiting in .kobo"
    [ -e "$MARK/ran" ] && stop "KOReader has already run since this start"
    pkill -0 -f 'koreader\.sh|reader\.lua' && stop "KOReader is already running"
    computer_attached && stop "a computer is connected"
    wifi_fix_ok || stop "enable-wifi.sh has lost the MediaTek Wi-Fi fix"
    touched && stop "the screen or a button was used, so you stay in Kobo's software"
}

notice() {
    [ -x "$KO/fbink" ] && mounted && "$KO/fbink" -q -y -3 -pmh "$1" >/dev/null 2>&1
}

# ---- once per boot ---------------------------------------------------------------------------
mkdir "$MARK" 2>/dev/null || exit 0

up=$(upnow)
[ -n "$up" ] && [ "$up" -le "$MAX_UPTIME" ] || stop "not at boot time (uptime ${up:-unknown} s)"

# Nickel is up once its process exists and it has stopped the boot animation.
t=0
until pidof nickel >/dev/null 2>&1 && ! pkill -0 -f 'on-animator\.sh'; do
    [ "$t" -ge "$NICKEL_WAIT" ] && stop "Nickel did not finish starting within $NICKEL_WAIT s"
    nap 2
    t=$((t + 2))
done

if mounted && uninstall_requested; then
    log "uninstall requested by a file on the drive"
    uninstall
    exit 0
fi

preflight

n=$(cat "$STRIKES" 2>/dev/null)
case "$n" in '' | *[!0-9]*) n=0 ;; esac
if [ "$n" -ge 2 ]; then
    log "turning autostart off: $n starts in a row never reached a working KOReader"
    mkdir "$OFF_AUTO" && rm -f "$STRIKES"
    sync
    notice "Opening KOReader at start is now OFF (2 failed starts)"
    exit 0
fi

npid=$(pidof nickel)
nickel_up=$(upnow)
watch_input
notice "KOReader opens in $SETTLE seconds. Touch the screen to stay here."
t=0
for_nm="" for_counter=""
while :; do
    nap 1
    t=$((t + 1))
    touched && stop "the screen or a button was used, so you stay in Kobo's software"
    # Once more, for Nickel draws its home screen over the first one.
    [ "$t" = $((SETTLE - 5)) ] && notice "KOReader opens in 5 seconds. Touch the screen to stay here."
    [ "$t" -lt "$SETTLE" ] && continue
    if [ "$t" -lt "$SETTLE_MAX" ] && ! launcher_ready; then
        for_nm=", waited for NickelMenu"
        continue
    fi
    c=$(boot_counter)
    [ "$c" = 0 ] && break
    for_counter=", waited for the boot counter"
    [ "$t" -ge $((SETTLE + COUNTER_WAIT)) ] && stop "Kobo's boot counter is '${c:-unreadable}', not 0"
done
preflight
[ "$(pidof nickel)" = "$npid" ] || stop "Nickel restarted while we were waiting"
unwatch

# Count the attempt BEFORE it happens, so a hang or a crash is counted too. The plugin removes the count
# once KOReader has run for 5 minutes, or when it is powered off or restarted from its menu.
echo $((n + 1)) >"$STRIKES.tmp" && mv -f "$STRIKES.tmp" "$STRIKES" || stop "cannot write the strike counter"
sync
# In seconds since power-on, and what it took beyond SETTLE: so that the log can say whether SETTLE may be shorter.
log "starting KOReader (attempt $((n + 1)) since the last good start; Kobo's software up at $nickel_up s, KOReader at $(upnow) s$for_nm$for_counter)"

# Clean environment: koreader.sh copies what it needs from the running Nickel and udevd.
env -i PATH="$PATH" HOME=/ sh "$KO/koreader.sh" </dev/null >/dev/null 2>&1 &
wait $!
rc=$?
# 0 = left on purpose (back to Nickel), 88 = power off or reboot chosen in KOReader.
if mounted && { [ "$rc" = 0 ] || [ "$rc" = 88 ]; }; then
    rm -f "$STRIKES"
    sync
fi
log "koreader.sh exited with $rc"
exit 0
