#!/usr/bin/env python3
"""Builds a small test pack for the Wallpapers port without PIL or numpy.

  tools/crossplay/shelf/gen/wallpapers/make_fixture.py [out.dat]

Writes three synthetic 480x800, 1-bit, uncompressed BMPs (62-byte header, 48062 bytes each, the
same layout as the real pack made by tools_local/wallpapers/build_pack.py) and concatenates them:
a checker, diagonal stripes and a Bayer-dithered gradient. The pack format has no header, so this
is a faithful stand-in for the downloaded 21-picture pack in tests that must not touch the network.
Also writes the three images as BMP files beside it (fixture-*.bmp) for eyeballing.
"""
import struct
import sys
from pathlib import Path

W, H = 480, 800
BYTES = 48062

BAYER8 = [
    [0, 48, 12, 60, 3, 51, 15, 63], [32, 16, 44, 28, 35, 19, 47, 31],
    [8, 56, 4, 52, 11, 59, 7, 55], [40, 24, 36, 20, 43, 27, 39, 23],
    [2, 50, 14, 62, 1, 49, 13, 61], [34, 18, 46, 30, 33, 17, 45, 29],
    [10, 58, 6, 54, 9, 57, 5, 53], [42, 26, 38, 22, 41, 25, 37, 21],
]


def bmp(pixel):
    """pixel(x, y) -> 1 for white, 0 for black. Rows are written bottom-up, like the real files."""
    rowbytes = ((W + 31) // 32) * 4
    out = bytearray()
    out += b"BM" + struct.pack("<IHHI", BYTES, 0, 0, 62)
    out += struct.pack("<IiiHHIIiiII", 40, W, H, 1, 1, 0, rowbytes * H, 3780, 3780, 2, 2)
    out += bytes([0, 0, 0, 0, 255, 255, 255, 0])
    for y in range(H - 1, -1, -1):
        row = bytearray(rowbytes)
        for x in range(W):
            if pixel(x, y):
                row[x >> 3] |= 0x80 >> (x & 7)
        out += row
    assert len(out) == BYTES, len(out)
    return bytes(out)


def checker(x, y):
    return ((x // 40) + (y // 40)) % 2


def stripes(x, y):
    return ((x + y) // 12) % 2


def gradient(x, y):
    level = (y * 64) // H + (x * 16) // W - 8
    return 1 if level > BAYER8[y % 8][x % 8] else 0


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name("fixture_pack.dat")
    images = [("checker", checker), ("stripes", stripes), ("gradient", gradient)]
    blob = b""
    for name, fn in images:
        data = bmp(fn)
        out.with_name(f"fixture-{name}.bmp").write_bytes(data)
        blob += data
    out.write_bytes(blob)
    print(f"wrote {out}: {len(images)} images, {len(blob)} bytes")


if __name__ == "__main__":
    main()
