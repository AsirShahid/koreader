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
# When less context (2 lines, or 1) lets the same diff also apply to UPSTREAM_REF's newer file, and to the KOReader
# readers still come from ("# moving from:" in tools/crossplay/headless/core.txt), that one is written: the fix then
# works on the KOReader the Verta runs, on the one this release brings and on the nightly after it.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"
REF=${1:-upstream/master}
BASE=$(git merge-base HEAD "$REF")
FROM=$(sed -n 's/^# moving from:.*-g\([0-9a-f]*\)_.*$/\1/p' tools/crossplay/headless/core.txt | head -1)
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
      git show "$REF:$path" > "$TMP/newest" 2>/dev/null || cp "$TMP/base" "$TMP/newest"
      { [ -n "$FROM" ] && git show "$FROM:$path" > "$TMP/from" 2>/dev/null; } || cp "$TMP/base" "$TMP/from"
      made=
      newest="applies to $REF${FROM:+ and $FROM} too"
      for u in 3 2 1 5 8 12 20; do
        git diff --no-color --no-ext-diff -U$u "$BASE" -- "$path" > "$TMP/diff.$u"
        if "$LJ" tools/crossplay/core/blocks.lua apply "$TMP/base" "$TMP/diff.$u" "$TMP/out" > /dev/null && cmp -s "$TMP/out" "$path"; then
          if "$LJ" tools/crossplay/core/blocks.lua apply "$TMP/newest" "$TMP/diff.$u" "$TMP/out" > /dev/null \
              && "$LJ" tools/crossplay/core/blocks.lua apply "$TMP/from" "$TMP/diff.$u" "$TMP/out" > /dev/null; then made=$u; break; fi
        else
          : > "$TMP/diff.$u" # not even on the base
        fi
      done
      if [ -z "$made" ]; then
        newest="does NOT apply to every one of $REF $FROM: redo the fix so that it does"
        for u in 3 5 8 12 20; do if [ -s "$TMP/diff.$u" ]; then made=$u; break; fi; done
      fi
      [ -n "$made" ] || { echo "update_fixes.sh: $path: no diff whose blocks are each in upstream's file once" >&2; exit 2; }
      mkdir -p "$DIFFS.new/$(dirname "$path")"
      cp "$TMP/diff.$made" "$DIFFS.new/$path.diff"
      sum=$(sha256sum < "$TMP/base" | cut -d' ' -f1)
      printf '%-28s %-41s %s\n' "$module" "$path" "$sum"
      echo "update_fixes.sh: $path: $(grep -c '^@@' "$TMP/diff.$made") block(s), $made lines of context; $newest" >&2
      ;;
  esac
done < "$FIXES" > "$TMP/fixes"
cat "$TMP/fixes" > "$FIXES"
rm -rf "$DIFFS"
mv "$DIFFS.new" "$DIFFS"
echo "update_fixes.sh: fixes.txt and diffs/ now stand on upstream $(git rev-parse --short "$BASE")"
git status --short -- "$FIXES" "$DIFFS" || true
