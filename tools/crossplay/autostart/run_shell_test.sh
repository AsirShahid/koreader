#!/bin/sh
# The Kobo scripts under busybox sh (from PATH, or from nixpkgs).
#   tools/crossplay/autostart/run_shell_test.sh
# KOBO_SYSROOT=<folder> runs them under the Kobo's own ARM busybox instead (needs qemu-arm): the folder holds
# bin/busybox from a Kobo update's KoboRoot.tgz and lib/ with an armhf glibc (the update carries none).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
if [ -n "${KOBO_SYSROOT:-}" ]; then
    command -v qemu-arm > /dev/null || { echo "qemu-arm not found (nix-shell -p qemu-user)" >&2; exit 2; }
    R=$(cd "$KOBO_SYSROOT" && pwd)
    D=$(mktemp -d)
    trap 'rm -rf "$D"' EXIT
    Q=$(command -v qemu-arm)
    # The shell's real path: where /bin/sh is looked up in PATH (NixOS envfs), a wrapper called "sh" would find itself.
    SH=$(readlink -f "$(command -v bash || command -v sh)")
    printf '#!%s\nexec "%s" -L "%s" -E LD_LIBRARY_PATH="%s/lib" "%s/bin/busybox" "$@"\n' "$SH" "$Q" "$R" "$R" "$R" > "$D/busybox"
    chmod +x "$D/busybox"
    for a in $("$D/busybox" --list); do
        [ "$a" = busybox ] && continue
        printf '#!%s\nexec "%s" -0 %s -L "%s" -E LD_LIBRARY_PATH="%s/lib" "%s/bin/busybox" "$@"\n' "$SH" "$Q" "$a" "$R" "$R" "$R" > "$D/$a"
        chmod +x "$D/$a"
    done
    BUSYBOX="$D/busybox" APPLETS="$D" sh "$HERE/shell_test.sh"
elif command -v busybox > /dev/null; then
    exec sh "$HERE/shell_test.sh"
else
    exec nix-shell -p busybox --run "sh '$HERE/shell_test.sh'"
fi
