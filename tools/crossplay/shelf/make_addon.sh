#!/bin/sh
# Builds a USB add-on zip with the Games and Apps shelf from this working tree (no release needed):
#   tools/crossplay/shelf/make_addon.sh [OUT.zip]
# On the Verta: copy the zip's applications/ folder onto the device root (merge), then restart KOReader.
# The zip holds only plugins/shelf.koplugin: no settings, logins or saved games.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
OUT=$(realpath -m "${1:-$ROOT/verta-games-addon.zip}")
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/applications/koreader/plugins"
cp -r "$ROOT/plugins/shelf.koplugin" "$STAGE/applications/koreader/plugins/"
find "$STAGE" \( -name '*.orig' -o -name '*.rej' -o -name '*~' -o -name '.DS_Store' \) -delete
REV=$(git -C "$ROOT" rev-parse --short HEAD)
DIRTY=$(git -C "$ROOT" status --porcelain -- plugins/shelf.koplugin | head -1)
printf '%s%s\n' "$REV" "${DIRTY:+ (uncommitted changes)}" > "$STAGE/applications/koreader/plugins/shelf.koplugin/BUILD"
rm -f "$OUT"
python3 - "$STAGE" "$OUT" <<'PY'
import os, sys, zipfile
stage, out = sys.argv[1], sys.argv[2]
n = 0
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for d, _dirs, files in sorted(os.walk(os.path.join(stage, "applications"))):
        for f in sorted(files):
            full = os.path.join(d, f)
            z.write(full, os.path.relpath(full, stage))
            n += 1
print(out, n, "files")
PY
