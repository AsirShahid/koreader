#!/bin/sh
# Core fixes (tier 3): rewrites the sha256 column of plugins/crossplay.koplugin/core/fixes.txt from the
# upstream commit this branch stands on. Run after a rebase onto a newer upstream, or after adding a line.
#
#   tools/crossplay/core/update_fixes.sh [UPSTREAM_REF]     (default: upstream/master)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"
REF=${1:-upstream/master}
BASE=$(git merge-base HEAD "$REF")
FIXES=plugins/crossplay.koplugin/core/fixes.txt
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
while IFS= read -r line; do
  case "$line" in
    ''|'#'*|' '*'#'*) printf '%s\n' "$line" ;;
    *)
      set -- $line
      module=$1; path=$2
      if ! git cat-file -e "$BASE:$path" 2>/dev/null; then echo "update_fixes.sh: $path is not in upstream at $BASE" >&2; exit 2; fi
      if git diff --quiet "$BASE" HEAD -- "$path" && git diff --quiet -- "$path"; then
        echo "update_fixes.sh: $path is unchanged from upstream: nothing to ship; remove its line" >&2; exit 2
      fi
      sum=$(git show "$BASE:$path" | sha256sum | cut -d' ' -f1)
      printf '%-28s %-41s %s\n' "$module" "$path" "$sum"
      ;;
  esac
done < "$FIXES" > "$TMP"
cat "$TMP" > "$FIXES"
echo "update_fixes.sh: fixes.txt now stands on upstream $(git rev-parse --short "$BASE")"
git diff --stat -- "$FIXES" || true
