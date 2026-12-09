#!/usr/bin/env python3
"""Renders the fourteen Sea Salt & Paper card faces from Lucide SVGs to PNGs for the KOReader port.

    uv run --with pymupdf python tools/crossplay/shelf/gen/seasalt/gen_icons.py

The icon choices are the CrossPlay app's (tools_local/seasalt/seasalt_cards.txt): Lucide has no
octopus or penguin, so those cards are the Turtle and the Gull, and the multiplier for gulls is the Nest.
Output: plugins/shelf.koplugin/shelf/items/seasalt/icons/k<kind>.png, 160 px, black on white, grayscale.
"""
import os
import sys

try:
    import pymupdf as fitz
except ImportError:  # older pymupdf
    import fitz

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", "..", "..", ".."))
SRC = os.environ.get("CROSSPLAY_SRC", os.path.expanduser("~/projects/crosspoint-reader"))
LUCIDE = os.path.join(SRC, "freeink-sdk/libs/assets/Icons/lucide/icons")
OUT = os.path.join(ROOT, "plugins/shelf.koplugin/shelf/items/seasalt/icons")

# kind index (as core.lua) -> Lucide icon
FACES = [
    "shrimp",        # 0 crab
    "sailboat",      # 1 boat
    "fish",          # 2 fish
    "waves-ladder",  # 3 swimmer
    "skull",         # 4 shark
    "shell",         # 5 shell
    "turtle",        # 6 turtle (the rulebook's octopus)
    "bird",          # 7 gull (the rulebook's penguin)
    "anchor",        # 8 sailor
    "sparkles",      # 9 mermaid
    "tower-control", # 10 lighthouse
    "fish-symbol",   # 11 shoal of fish
    "egg",           # 12 nest (the rulebook's penguin colony)
    "ship-wheel",    # 13 captain
]
SIZE = 160


def main():
    os.makedirs(OUT, exist_ok=True)
    for kind, name in enumerate(FACES):
        path = os.path.join(LUCIDE, name + ".svg")
        if not os.path.exists(path):
            sys.exit("missing " + path)
        doc = fitz.open(path)
        pix = doc[0].get_pixmap(matrix=fitz.Matrix(SIZE / 24.0, SIZE / 24.0), colorspace=fitz.csGRAY, alpha=False)
        pix.save(os.path.join(OUT, "k%d.png" % kind))
        print("k%d.png <- %s (%dx%d)" % (kind, name, pix.width, pix.height))


if __name__ == "__main__":
    main()
