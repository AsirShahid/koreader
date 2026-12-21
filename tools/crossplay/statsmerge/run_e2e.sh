#!/bin/sh
# One book, one statistics entry after its file is replaced (plugins/crossplay.koplugin/crossplay_statsmerge.lua).
#   tools/crossplay/statsmerge/run_e2e.sh [SHOTS]
# Two KOReader starts on one KO_HOME, real statistics plugin:
#   open   a book is read, its file is swapped for one whose title lost its ISBN (sidecar kept, as Sync Books does),
#          and opened again: the new entry takes the old one's time at once;
#   sweep  a database that already holds such a split (Immune on the Verta, Dec 18) and a pair that must stay apart
#          (same title, different files): the once-a-start pass folds the first, leaves the second.
# STATSMERGE_MUTANT=1 runs both with the merge switched off: the "[merge]" checks must fail and nothing else.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SHOTS=${1:-$(mktemp -d)}
mkdir -p "$SHOTS" && SHOTS=$(cd "$SHOTS" && pwd -P) || SHOTS=
[ -n "$SHOTS" ] && [ "$SHOTS" != / ] || { echo "$0: no output directory" >&2; exit 2; }
CACHE=${CROSSPLAY_CACHE:-$HOME/.cache/crossplay-headless}
H=$(mktemp -d "$CACHE/statsmerge.XXXXXX")
mkdir -p "$H/books/Philipp Dettmer"
printf 'return { home_dir = "%s/books" }\n' "$H" > "$H/settings.reader.lua"
python3 - "$SHOTS" <<'EOF'
import sys, zipfile
out = sys.argv[1]
def book(path, title, chapters, extra_meta=""):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{i}" href="c{i}.html" media-type="application/xhtml+xml"/>' for i in range(chapters))
        spine = "".join(f'<itemref idref="c{i}"/>' for i in range(chapters))
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>Dettmer, Philipp</dc:creator><dc:identifier id="id">9780593241332</dc:identifier><dc:language>en</dc:language>{extra_meta}</metadata><manifest>{items}</manifest><spine>{spine}</spine></package>')
        for i in range(chapters):
            body = "".join(f"<p>Chapter {i} paragraph {k}: the immune system is a lot of cells doing a lot of things, again and again.</p>" for k in range(40))
            z.writestr(f"OEBPS/c{i}.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>')
book(out + "/immune-old.epub", "Immune : A Journey into the Mysterious System That Keeps You Alive (9780593241332)", 40)
book(out + "/immune-new.epub", "Immune: A Journey into the Mysterious System That Keeps You Alive", 60,
     "<dc:description>A gorgeously illustrated deep dive into the immune system.</dc:description>")
EOF
D0=${STATSMERGE_DISPLAY:-$(( 940 + $$ % 40 ))}
rc=0
for phase in open sweep; do
    TZ=America/New_York STATSMERGE_PHASE=$phase STATSMERGE_OLD="$SHOTS/immune-old.epub" STATSMERGE_NEW="$SHOTS/immune-new.epub" \
        KO_DISPLAY=":$D0" KO_HOME_DIR="$H" KO_KEEP_HOME=1 \
        "$ROOT/tools/crossplay/headless/run.sh" "$ROOT/tools/crossplay/headless/statsmerge_test.lua" "$SHOTS" 150 \
        > "$SHOTS/$phase.log" 2>&1
    grep -E '^(CHECK|STATSMERGE)' "$SHOTS/$phase.log"
    grep -q "^STATSMERGE $phase PASS" "$SHOTS/$phase.log" || rc=1
    sleep 1
done
grep -h "CrossPlay STATS merge" "$SHOTS"/open.log "$SHOTS"/sweep.log | sed 's/^/LOG /' | cut -c1-260
total=$(grep -h '^CHECK' "$SHOTS"/open.log "$SHOTS"/sweep.log | wc -l)
bad=$(grep -h '^CHECK' "$SHOTS"/open.log "$SHOTS"/sweep.log | grep -c ' FAIL' || true)
if [ "${STATSMERGE_MUTANT:-0}" = 1 ]; then
    # The mutant passes when every "[merge]" check failed and every other check passed.
    other=$(grep -h '^CHECK' "$SHOTS"/open.log "$SHOTS"/sweep.log | grep -v '\[merge\]' | grep -c ' FAIL' || true)
    merge_pass=$(grep -h '^CHECK' "$SHOTS"/open.log "$SHOTS"/sweep.log | grep '\[merge\]' | grep -c ' PASS' || true)
    merge_fail=$(grep -h '^CHECK' "$SHOTS"/open.log "$SHOTS"/sweep.log | grep '\[merge\]' | grep -c ' FAIL' || true)
    echo "MUTANT merge checks failed: $merge_fail, merge checks passed: $merge_pass, other checks failed: $other"
    rm -rf "$H"
    if [ "$merge_pass" = 0 ] && [ "$other" = 0 ] && [ "$merge_fail" -gt 0 ]; then echo "STATSMERGE MUTANT E2E PASS"; exit 0; fi
    echo "STATSMERGE MUTANT E2E FAIL"; exit 1
fi
rm -rf "$H"
echo "STATSMERGE both starts: $total checks, $bad failed"
if [ $rc = 0 ]; then echo "STATSMERGE E2E PASS"; else echo "STATSMERGE E2E FAIL"; fi
exit $rc
