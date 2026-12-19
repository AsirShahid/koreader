#!/bin/sh
# CrossPlay against the NEWEST Kinda and Bookshelf (the weekly job, .github/workflows/crossplay-upstream-plugins.yml).
#   tools/crossplay/upstream_check.sh OUT_DIR
# Resolves and unpacks the newest releases (tools/crossplay/upstream_plugins.sh, into OUT_DIR/upstream, or use the ones
# already in $UPSTREAM_DIR), makes the headless suites run on them instead of the pinned copies
# (CROSSPLAY_THIRDPARTY_OVERRIDE_DIR, see thirdparty.sh), then runs, one after the other:
#   smoke, hooks_health_test (every hook must report ok: a skipped one fails), shelf_tweaks_test, start_menu_keys_test
#   and the end to end suites that load Kinda or Bookshelf: controlcentre, reach, hybrid, menus, shelfpark, books,
#   nav, layout, syncall, booksync, statsone, search (Kinda's toolbar search icon opens CrossPlay's search),
#   bookmarks (Kinda's toolbar star opens CrossPlay's bookmarks).
# A suite passes as in release_gates.py: exit code 0, no "CHECK ... FAIL" line and a verdict line.
# Writes OUT_DIR/summary.md (also appended to $GITHUB_STEP_SUMMARY when that is set), one log per suite, and
# exits 1 when anything failed or an upstream release could not be fetched.
# UPSTREAM_DISPLAY_BASE=N puts every Xvfb on display :N (and :N+1 for shelfpark) instead of the suites' own picks.
# CROSSPLAY_CACHE (default ~/.cache/crossplay-headless) holds the nightly and the unpacked plugins.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$(mkdir -p "$1" && cd "$1" && pwd)
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
export CROSSPLAY_CACHE=$CACHE
T=$ROOT/tools/crossplay
RUN=$T/headless/run.sh
SUMMARY=$OUT/summary.md
: > "$OUT/results.tsv"

finish() {
    # $1: exit code. Writes the summary table and exits.
    {
        echo "## CrossPlay against the newest upstream Kinda and Bookshelf"
        echo
        if [ -s "$UP/upstream.list" ]; then
            echo "| plugin | tag tested | pinned in CrossPlay | asset |"
            echo "|---|---|---|---|"
            while read -r folder repo tag asset pinned; do
                echo "| $folder ($repo) | $tag | $pinned | $asset |"
            done < "$UP/upstream.list"
            echo
        fi
        if [ -f "$OUT/hooks.txt" ]; then
            echo "Hooks: $(cat "$OUT/hooks.txt")"
            echo
        fi
        if [ -s "$OUT/results.tsv" ]; then
            echo "| suite | result | checks |"
            echo "|---|---|---|"
            while IFS="$(printf '\t')" read -r name res n; do echo "| $name | $res | $n |"; done < "$OUT/results.tsv"
            echo
        fi
        [ -n "${NOTE:-}" ] && echo "$NOTE"
        if [ "$1" = 0 ]; then echo "Result: every suite passed on the newest upstream releases."
        else echo "Result: FAILED (logs: $OUT/*.log)"; fi
    } > "$SUMMARY"
    cat "$SUMMARY"
    [ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$SUMMARY" >> "$GITHUB_STEP_SUMMARY"
    exit "$1"
}

UP=${UPSTREAM_DIR:-$OUT/upstream}
if [ ! -s "$UP/upstream.list" ]; then
    "$T/upstream_plugins.sh" "$UP" || { NOTE="Could not fetch the newest releases (see the log)."; finish 1; }
fi
TP=$CACHE/thirdparty
export CROSSPLAY_THIRDPARTY_OVERRIDE_DIR=$UP
"$T/thirdparty.sh" "$TP" "$TP/.dl" > "$OUT/thirdparty.log" 2>&1 || { cat "$OUT/thirdparty.log"; NOTE="thirdparty.sh failed."; finish 1; }
cat "$OUT/thirdparty.log"
EXTRA="$TP/kinda.koplugin $TP/bookshelf.koplugin"

fail=0
# judge LOG RC: pass/fail by release_gates.py's rules; prints the number of checks.
judge() {
    log=$1; rc=$2
    n=$(grep -c '^CHECK .* PASS' "$log")
    m=$(sed -n 's/.*[^0-9]\([0-9][0-9]*\) \(checks\|passed\),\{0,1\} 0 failed.*/\1/p' "$log" | head -1)
    [ -n "$m" ] && n=$m
    if [ "$rc" != 0 ]; then return 1; fi
    if grep -qE '^[A-Z0-9 _-]+ E2E PASS[[:space:]]*$' "$log"; then return 0; fi
    if grep -qE '^CHECK .* FAIL' "$log"; then return 1; fi
    grep -qE '^[A-Z0-9 _-]+ PASS[[:space:]]*$' "$log" || [ -n "$m" ]
}
record() {
    # record NAME LOG RC
    name=$1; log=$2; rc=$3
    n=$(grep -c '^CHECK .* PASS' "$log")
    if judge "$log" "$rc"; then res=pass; else res=FAIL; fail=1; fi
    printf '%s\t%s\t%s\n' "$name" "$res" "$n" >> "$OUT/results.tsv"
    echo "== $name: $res ($n checks, exit $rc)"
}
D=${UPSTREAM_DISPLAY_BASE:-}

headless() {
    # headless NAME TEST TIMEOUT [extra plugins]
    name=$1; test=$2; to=$3; extra=${4:-}
    if [ -n "$D" ]; then export KO_DISPLAY=":$D"; fi
    KO_EXTRA_PLUGINS="$extra" "$RUN" "$T/headless/$test.lua" "$OUT/shots/$name" "$to" > "$OUT/$name.log" 2>&1
    record "$name" "$OUT/$name.log" $?
}
e2e() {
    # e2e NAME SCRIPT
    name=$1; script=$2
    if [ -n "$D" ]; then
        export CC_DISPLAY=$D REACH_DISPLAY=$D HYBRID_DISPLAY=$D SHELFPARK_DISPLAY=$D NAV_DISPLAY=$D BOOKS_DISPLAY=$D \
            LAYOUT_DISPLAY=$D MENUS_DISPLAY=":$D" BOOKSYNC_DISPLAY=":$D" STATSONE_DISPLAY=$D SEARCH_DISPLAY=$D BOOKMARKS_DISPLAY=$D SWIPES_DISPLAY=$D SYNCUPD_DISPLAY=$D KO_DISPLAY=":$D"
    fi
    "$T/$script" "$OUT/shots/$name" > "$OUT/$name.log" 2>&1
    record "$name" "$OUT/$name.log" $?
}

headless smoke smoke 150 "$EXTRA"
headless hooks_health_test hooks_health_test 150 "$EXTRA"
# What the hooks said, for the summary (and for whoever reads the job log).
grep -E '^HOOKS HEALTH (versions|every hook|About)' "$OUT/hooks_health_test.log"
{ grep -h '^HOOKS HEALTH versions:' "$OUT/hooks_health_test.log" | sed 's/^HOOKS HEALTH //'
  grep -h '^HOOKS HEALTH every hook:' "$OUT/hooks_health_test.log" | sed 's/^HOOKS HEALTH //'; } | tr '\n' ' ' > "$OUT/hooks.txt"
grep -E '^CHECK .*FAIL' "$OUT/hooks_health_test.log" | cut -c1-300 | head -20 >> "$OUT/hooks.txt"
# The shelves' settings in the device log are read through Bookshelf's tab model.
headless shelf_log_test shelf_log_test 150 "$EXTRA"
headless shelf_tweaks_test shelf_tweaks_test 90 "$TP/bookshelf.koplugin"
headless start_menu_keys_test start_menu_keys_test 90 "$TP/bookshelf.koplugin"
for s in controlcentre reach hybrid menus shelfpark books nav layout syncall booksync statsone search bookmarks swipes; do
    e2e "e2e $s" "$s/run_e2e.sh"
done
# Sync & update's summary after the update's restart comes up over Bookshelf's home screen.
e2e "e2e syncall update" "syncall/run_update_e2e.sh"
finish $fail