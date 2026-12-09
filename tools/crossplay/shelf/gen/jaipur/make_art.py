#!/usr/bin/env python3
"""Copies Jaipur's marks from the C++ project into the shelf item, as black-stroke SVGs.

The C++ renders Lucide icons (ISC licence) for the six goods and the bonus token, plus its own camel drawing
(assets_local/jaipur/camel.svg), to 1-bit bitmaps. KOReader renders SVG at any size, so the vectors are copied
instead and `currentColor` is replaced with black (the SVG renderer does not know it).

    python3 tools/crossplay/shelf/gen/jaipur/make_art.py
"""
import os
import re
import sys

SRC = os.environ.get("CROSSPLAY_SRC", os.path.expanduser("~/projects/crosspoint-reader"))
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, "../../../../../plugins/shelf.koplugin/shelf/items/jaipur/art"))
LUCIDE = os.path.join(SRC, "freeink-sdk/libs/assets/Icons/lucide/icons")

# name used by the port: (source file, from tools_local/jaipur/jaipur_goods.txt and jaipur_art.txt)
MARKS = {
    "diamond": os.path.join(LUCIDE, "diamond.svg"),
    "gold": os.path.join(LUCIDE, "coins.svg"),
    "silver": os.path.join(LUCIDE, "weight.svg"),
    "cloth": os.path.join(LUCIDE, "shirt.svg"),
    "spice": os.path.join(LUCIDE, "leaf.svg"),
    "leather": os.path.join(LUCIDE, "beef.svg"),
    "bonus": os.path.join(LUCIDE, "sparkles.svg"),
    "camel": os.path.join(SRC, "assets_local/jaipur/camel.svg"),
}

os.makedirs(OUT, exist_ok=True)
for name, path in MARKS.items():
    with open(path, encoding="utf-8") as f:
        svg = f.read()
    svg = svg.replace("currentColor", "#000000")
    # stroke-width 2 on a 24 unit grid is thin once a card is 110 px: thicken a little for e-ink
    svg = re.sub(r'stroke-width="2"', 'stroke-width="2.4"', svg)
    with open(os.path.join(OUT, name + ".svg"), "w", encoding="utf-8") as f:
        f.write(svg)
    print("wrote", os.path.join(OUT, name + ".svg"))
