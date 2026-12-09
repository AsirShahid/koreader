#!/usr/bin/env python3
"""Extracts the ten Toy Battle terrains from CrossPlay's ToyBattleCore.cpp into Lua data.

    python3 tools/crossplay/shelf/gen/toybattle/gen_terrains.py \
        [~/projects/crosspoint-reader/src/apps_local/toybattle/ToyBattleCore.cpp] \
        > plugins/shelf.koplugin/shelf/items/toybattle/terrains.lua

Terrain index order is the C++ TerrainId order (it is part of the save format there):
CastleField 0, ProvingGround 1, CityOfClouds 2, VolcanicJungle 3, CursedCemetery 4, Battlefield 5,
CaribbeanSea 6, TropicalPool 7, StationMetalX 8, LaCroisette 9.

All per-slot arrays are emitted 0-based (`{[0] = a, b, c}`), exactly like the C++, so slot and region
numbers in the Lua port are the C++ numbers. Region and gate masks are plain integers.
PROVING GROUND is built by loops in the C++ and is reproduced here by the same loops.
"""
import os
import re
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/projects/crosspoint-reader/src/apps_local/toybattle/ToyBattleCore.cpp")
text = open(SRC).read()

ORDER = [
    ("CastleField", "buildCastleField"),
    ("ProvingGround", "buildProvingGround"),
    ("CityOfClouds", "buildCityOfClouds"),
    ("VolcanicJungle", "buildVolcanicJungle"),
    ("CursedCemetery", "buildCursedCemetery"),
    ("Battlefield", "buildBattlefield"),
    ("CaribbeanSea", "buildCaribbeanSea"),
    ("TropicalPool", "buildTropicalPool"),
    ("StationMetalX", "buildStationMetalX"),
    ("LaCroisette", "buildLaCroisette"),
]
SPECIAL = {"None": 0, "Recall": 1, "Draw": 2, "Shove": 3, "Exhume": 4, "Suppress": 5, "Gate": 6, "Nullify": 7}
TROOP = {"Kwak": 0, "Skully": 1, "Capn": 2, "Jumbo": 3, "Hook": 4, "XB42": 5, "Star": 6, "Roxy": 7}


def body(fn):
    m = re.search(r"constexpr Terrain %s\(\) \{(.*?)\n\}\n" % fn, text, re.S)
    if not m:
        sys.exit("cannot find " + fn)
    return m.group(1)


def mask_of(expr):
    return sum(1 << int(n) for n in re.findall(r"1u << (\d+)", expr))


def gate_of(expr):
    return sum(1 << TROOP[n] for n in re.findall(r"Troop::(\w+)", expr))


def parse_real(fn):
    b = body(fn)
    t = {}
    t["name"] = re.search(r't\.name = "([^"]+)"', b).group(1)
    for key in ("baseCount", "hqCount", "medalsObjective"):
        t[key] = int(re.search(r"t\.%s = (\d+);" % key, b).group(1))
    t["hqSeat"] = [0] * t["hqCount"]
    for i, s in re.findall(r"t\.hqSeat\[(\d+)\] = (\d+);", b):
        t["hqSeat"][int(i)] = int(s)
    xs = [int(v) for v in re.search(r"xs\[\d+\] = \{([^}]*)\}", b).group(1).split(",")]
    ys = [int(v) for v in re.search(r"ys\[\d+\] = \{([^}]*)\}", b).group(1).split(",")]
    t["x"], t["y"] = xs, ys
    em = re.search(r"const Edge edges\[\] = \{(.*?)\};", b, re.S).group(1)
    t["edges"] = [(int(a), int(c)) for a, c in re.findall(r"\{(\d+),\s*(\d+)\}", em)]
    rm = re.search(r"const R regions\[\] = \{(.*?)\n  \};", b, re.S).group(1)
    regions = []
    for m in re.finditer(r"\{((?:\(1u << \d+\)(?: \| )?)+),\s*(\d+),\s*(\d+),\s*(\d+)\}", rm):
        regions.append((mask_of(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))))
    t["regions"] = regions
    slots = t["baseCount"] + t["hqCount"]
    t["special"] = [0] * t["baseCount"]
    for i, k in re.findall(r"t\.special\[(\d+)\] = static_cast<uint8_t>\(Special::(\w+)\);", b):
        t["special"][int(i)] = SPECIAL[k]
    t["gate"] = [0] * slots
    for m in re.finditer(r"t\.gate\[(\d+)\] = static_cast<uint8_t>\((.*?)\);", b, re.S):
        t["gate"][int(m.group(1))] = gate_of(m.group(2))
    return t


def proving_ground():
    t = {"name": "PROVING GROUND", "baseCount": 15, "hqCount": 2, "hqSeat": [0, 1], "medalsObjective": 7}
    xs = [0] * 17
    ys = [0] * 17
    for row in range(3):
        for col in range(5):
            b = row * 5 + col
            xs[b] = 200 + col * 150
            ys[b] = 200 + row * 300
    xs[15], ys[15] = 60, 500
    xs[16], ys[16] = 940, 500
    t["x"], t["y"] = xs, ys
    e = []
    for row in range(3):
        for col in range(4):
            e.append((row * 5 + col, row * 5 + col + 1))
    for row in range(2):
        for col in range(5):
            e.append((row * 5 + col, (row + 1) * 5 + col))
    e += [(15, 0), (15, 5), (15, 10), (16, 4), (16, 9), (16, 14)]
    t["edges"] = e
    regions = []
    for row in range(2):
        for col in range(4):
            tl = row * 5 + col
            mask = (1 << tl) | (1 << (tl + 1)) | (1 << (tl + 5)) | (1 << (tl + 6))
            regions.append((mask, 2, 0, 0))
    t["regions"] = regions
    special = [0] * 15
    special[2] = SPECIAL["Recall"]
    special[3] = SPECIAL["Exhume"]
    special[7] = SPECIAL["Draw"]
    special[8] = SPECIAL["Suppress"]
    special[12] = SPECIAL["Shove"]
    special[4] = SPECIAL["Nullify"]
    special[9] = SPECIAL["Gate"]
    t["special"] = special
    gate = [0] * 17
    gate[9] = (1 << TROOP["Star"]) | (1 << TROOP["Roxy"])
    t["gate"] = gate
    return t


def arr0(values):
    return "{[0] = " + ", ".join(str(v) for v in values) + "}"


out = []
out.append("-- GENERATED by tools/crossplay/shelf/gen/toybattle/gen_terrains.py from ToyBattleCore.cpp. Do not edit.")
out.append("-- All per-slot and per-region arrays are 0-based like the C++. Index = C++ TerrainId.")
out.append("return {")
for idx, (ident, fn) in enumerate(ORDER):
    t = proving_ground() if ident == "ProvingGround" else parse_real(fn)
    assert len(t["x"]) == t["baseCount"] + t["hqCount"], ident
    out.append("  [%d] = {" % idx)
    out.append('    id = "%s", name = "%s",' % (ident, t["name"]))
    out.append("    baseCount = %d, hqCount = %d, medalsObjective = %d, regionCount = %d, edgeCount = %d," % (
        t["baseCount"], t["hqCount"], t["medalsObjective"], len(t["regions"]), len(t["edges"])))
    out.append("    hqSeat = %s," % arr0(t["hqSeat"]))
    out.append("    x = %s," % arr0(t["x"]))
    out.append("    y = %s," % arr0(t["y"]))
    out.append("    special = %s," % arr0(t["special"]))
    out.append("    gate = %s," % arr0(t["gate"]))
    out.append("    edges = {[0] = " + ", ".join("{%d, %d}" % e for e in t["edges"]) + "},")
    out.append("    regions = {[0] = " + ", ".join(
        "{bases = %d, medals = %d, x = %d, y = %d}" % r for r in t["regions"]) + "},")
    out.append("  },")
out.append("}")
print("\n".join(out))
