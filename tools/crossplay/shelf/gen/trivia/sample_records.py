#!/usr/bin/env python3
"""Reads a trivia pack.dat with an independent Python parser (written from docs/apps/trivia-pack-format.md in the
CrossPlay repo) and prints a few facts the Lua reader is tested against.

    python3 sample_records.py pack.dat [step]

Output, tab separated:
    line 1:  count <TAB> bytes <TAB> choice-playable <TAB> us-centric <TAB> level1..level5 counts
    then every `step`th record: index, difficulty, us, year, nalt, nwrong, clue, answer, first distractor
Tabs and newlines inside text are replaced by spaces.
"""
import struct
import sys


def main():
    path = sys.argv[1]
    step = int(sys.argv[2]) if len(sys.argv) > 2 else 997
    data = open(path, "rb").read()
    assert data[:8] == b"XTRIVIA\x00", "bad magic"
    version, flags, resv, count = struct.unpack_from("<HBBI", data, 8)
    assert version == 1
    index = struct.unpack_from("<%dI" % (count + 1), data, 16)
    base = 16 + 4 * (count + 1)

    def record(i):
        rec = data[base + index[i]: base + index[i + 1]]
        diff, year, nalt, nwrong = struct.unpack_from("<BHBB", rec, 0)
        at = 5
        fields = []
        for _ in range(2 + nalt + nwrong):
            (n,) = struct.unpack_from("<H", rec, at)
            at += 2
            fields.append(rec[at:at + n].decode("utf-8"))
            at += n
        return diff & 0x7F, bool(diff & 0x80), year, nalt, nwrong, fields, len(rec)

    levels = [0] * 6
    playable = us = 0
    biggest = 0
    for i in range(count):
        d, u, y, na, nw, f, size = record(i)
        levels[d] += 1
        playable += nw >= 3
        us += u
        biggest = max(biggest, size)
    print("\t".join(map(str, [count, len(data), playable, us, biggest] + levels[1:6])))
    clean = lambda s: s.replace("\t", " ").replace("\n", " ")
    for i in range(0, count, step):
        d, u, y, na, nw, f, size = record(i)
        wrong = f[2 + na] if nw else ""
        print("\t".join([str(i), str(d), "1" if u else "0", str(y), str(na), str(nw), clean(f[0]), clean(f[1]), clean(wrong)]))


main()
