#!/bin/sh
# Rebuilds the fixture deck the Study tests read: CrossPlay's own host-tests/study/make_fixture.py runs the
# REAL converter (tools_local/study/anki_to_deck.py) over a synthetic Anki collection, so the deck.dat,
# meta.dat, cards.dat and images.dat here are byte-for-byte what the converter writes. It also leaves the
# synthetic collection.anki2 next to them, which the replay test (deck_to_anki.py) needs.
set -eu
CP=${CP:-/home/ubuntu/projects/crosspoint-reader}
OUT=$(cd "$(dirname "$0")" && pwd)/fixture
rm -rf "$OUT"
python3 "$CP/host-tests/study/make_fixture.py" --out "$OUT"
ls -la "$OUT"
