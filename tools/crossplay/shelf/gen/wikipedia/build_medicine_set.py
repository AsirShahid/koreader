#!/usr/bin/env python3
"""Builds the medicine set of a Wikipedia pack: a bitmap of the blocks that hold a medicine article.

  build_medicine_set.py MANIFEST PACKDIR LISTDIR OUT_DIR [--report]

MANIFEST   the pack's manifest.json (its blocksdir sha256 names the build; the reader looks the set up by it)
PACKDIR    a folder with the pack's blocks.dir, titles.0.idx and titles.1.idx (formats as in pack.lua)
LISTDIR    one <set>.txt of article titles a line per project (fetch_medicine_lists.py makes them)
OUT_DIR    gets <build key>.bin: plugins/shelf.koplugin/shelf/items/wikipedia/sets/

The reader (medicine.lua) fetches the blocks of the set that are not in the parts on the device, in ranged GETs, and
keeps them where it keeps any single block fetched by itself (fetched/<build>/). A block holds about eleven articles
and is the smallest thing the host can give, so the set is a set of blocks: it holds every medicine article and
the neighbours that share their block.

File layout (little endian):
    0   "WKMS"            4   version 1 (u8)      5   three zero bytes
    8   build key         16 ASCII hex bytes (the first 16 of blocksdir.sha256)
   24   blocks in the pack (u32)    28  articles of the lists that the pack has (u32)    32  blocks in the set (u32)
   36   bitmap, ceil(blocks / 8) bytes; block b is bit (b % 8), least significant first, of byte (b // 8)
"""
import json
import os
import struct
import sys


def load_dir(path):
    d = open(path, "rb").read()
    assert d[:4] == b"WKBD" and d[4] == 1, "not a blocks.dir"
    n = struct.unpack_from("<I", d, 8)[0]
    shard, off, cs = [], [], []
    for i in range(n):
        a, _b, c, e, _f = struct.unpack_from("<HHIII", d, 12 + 16 * i)
        shard.append(a)
        off.append(c)
        cs.append(e)
    return n, shard, off, cs


def scan_index(path, targets, found):
    d = open(path, "rb").read()
    assert d[:4] == b"WKTI" and d[4] == 1, "not a title index"
    _entries, blocks, bb = struct.unpack_from("<III", d, 8)
    for b in range(blocks):
        base = 32 + b * bb
        count = d[base] + d[base + 1] * 256
        pos = base + 2
        prev = b""
        for _ in range(count):
            shared, slen = d[pos], d[pos + 1]
            loc = d[pos + 4] | d[pos + 5] << 8 | d[pos + 6] << 16 | d[pos + 7] << 24
            pos += 8
            title = prev[:shared] + d[pos:pos + slen]
            pos += slen
            prev = title
            if title in targets and title not in found:
                found[title] = loc >> 12


def build(manifest_path, packdir, listdir, out_dir, report=False):
    man = json.load(open(manifest_path))
    key = man["blocksdir"]["sha256"][:16]
    n, shard, off, cs = load_dir(os.path.join(packdir, "blocks.dir"))
    assert n == man["blocks"], "blocks.dir has %d blocks, the manifest says %d" % (n, man["blocks"])
    targets = set()
    for name in sorted(os.listdir(listdir)):
        if name.endswith(".txt"):
            for line in open(os.path.join(listdir, name), encoding="utf-8"):
                if line.strip():
                    targets.add(line.rstrip("\n").encode("utf-8"))
    found = {}
    for idx in sorted(f for f in os.listdir(packdir) if f.startswith("titles.") and f.endswith(".idx")):
        scan_index(os.path.join(packdir, idx), targets, found)
    blocks = sorted(set(found.values()))
    assert blocks and blocks[-1] < n
    bits = bytearray((n + 7) // 8)
    for b in blocks:
        bits[b // 8] |= 1 << (b % 8)
    os.makedirs(out_dir, exist_ok=True)
    path = os.path.join(out_dir, key + ".bin")
    with open(path, "wb") as f:
        f.write(b"WKMS" + bytes([1, 0, 0, 0]) + key.encode("ascii") + struct.pack("<III", n, len(found), len(blocks)) + bytes(bits))
    print("%s: %d titles listed, %d of them in the pack, %d blocks (%.0f MB compressed), file %d bytes"
          % (path, len(targets), len(found), len(blocks), sum(cs[b] for b in blocks) / 1e6, os.path.getsize(path)))
    if report:
        per = {}
        for b in blocks:
            per[shard[b]] = per.get(shard[b], 0) + cs[b]
        print("MB of the set by part:", {s: round(v / 1e6, 1) for s, v in sorted(per.items())})
    return path


if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if not x.startswith("--")]
    build(a[0], a[1], a[2], a[3], report="--report" in sys.argv)
