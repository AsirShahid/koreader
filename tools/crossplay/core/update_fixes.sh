#!/bin/sh
# Core fixes (tier 3): writes each fix as a diff against upstream, and the sha256 column of fixes.txt, from the
# upstream commit this branch stands on. Run after changing a fixed file, after a rebase onto a newer upstream,
# or after adding a line to fixes.txt.
#
#   tools/crossplay/core/update_fixes.sh [UPSTREAM_REF]     (default: upstream/master)
#
# For each line: plugins/crossplay.koplugin/core/diffs/<path>.diff = git diff of upstream's file (at the merge base)
# to the fork's file (the working tree), with enough context that every block is in upstream's file exactly once,
# checked by applying it the way the reader does (tools/crossplay/core/blocks.lua) and comparing with the fork's file.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"
REF=${1:-upstream/master}
BASE=$(git merge-base HEAD "$REF")
FIXES=plugins/crossplay.koplugin/core/fixes.txt
DIFFS=plugins/crossplay.koplugin/core/diffs
LJ=${LUAJIT:-$(command -v luajit || true)}
if [ -z "$LJ" ]; then
  LJ=$(ls -d "${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}"/koreader-linux-*.d 2>/dev/null | tail -1)/lib/koreader/luajit
fi
[ -x "$LJ" ] || { echo "update_fixes.sh: no luajit (set LUAJIT, or run tools/crossplay/headless/run.sh once)" >&2; exit 2; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP" "$ROOT/$DIFFS.new"' EXIT
rm -rf "$DIFFS.new"
mkdir -p "$DIFFS.new"
while IFS= read -r line; do
  case "$line" in
    ''|'#'*|' '*'#'*) printf '%s\n' "$line" ;;
    *)
      set -- $line
      module=$1; path=$2
      if ! git cat-file -e "$BASE:$path" 2>/dev/null; then echo "update_fixes.sh: $path is not in upstream at $BASE" >&2; exit 2; fi
      if git diff --quiet "$BASE" -- "$path"; then
        echo "update_fixes.sh: $path is unchanged from upstream: nothing to ship; remove its line" >&2; exit 2
      fi
      git show "$BASE:$path" > "$TMP/base"
      made=
      for u in 3 5 8 12 20; do
        git diff --no-color --no-ext-diff -U$u "$BASE" -- "$path" > "$TMP/diff"
        if "$LJ" tools/crossplay/core/blocks.lua apply "$TMP/base" "$TMP/diff" "$TMP/out" > /dev/null && cmp -s "$TMP/out" "$path"; then
          made=$u
          break
        fi
      done
      [ -n "$made" ] || { echo "update_fixes.sh: $path: no diff whose blocks are each in upstream's file once" >&2; exit 2; }
      mkdir -p "$DIFFS.new/$(dirname "$path")"
      cp "$TMP/diff" "$DIFFS.new/$path.diff"
      sum=$(sha256sum < "$TMP/base" | cut -d' ' -f1)
      printf '%-28s %-41s %s\n' "$module" "$path" "$sum"
      echo "update_fixes.sh: $path: $(grep -c '^@@' "$TMP/diff") block(s), $made lines of context" >&2
      ;;
  esac
done < "$FIXES" > "$TMP/fixes"
cat "$TMP/fixes" > "$FIXES"
rm -rf "$DIFFS"
mv "$DIFFS.new" "$DIFFS"
echo "update_fixes.sh: fixes.txt and diffs/ now stand on upstream $(git rev-parse --short "$BASE")"
git status --short -- "$FIXES" "$DIFFS" || true
