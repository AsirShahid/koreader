#!/usr/bin/env python3
"""Cuts a small, real pack fixture (tools/crossplay/shelf/gen/xkcd/fixture/{index,images,text}.dat) out of the published
xkcd pack, for the Lua core tests: a handful of small comics (one stored sideways, one with a second rendition) with
their offsets re-based, in the exact v3 layout.

    python3 tools/crossplay/shelf/gen/xkcd/make_fixture.py <dir with the downloaded index.dat, text.dat and a prefix of images.dat>
"""
import os, struct, sys

src = sys.argv[1]
idx = open(os.path.join(src, "index.dat"), "rb").read()
txt = open(os.path.join(src, "text.dat"), "rb").read()
img = open(os.path.join(src, "images.dat"), "rb").read()
count = struct.unpack("<I", idx[8:12])[0]
recs = [idx[16 + i * 40:16 + (i + 1) * 40] for i in range(count)]

def fields(r):
    num, w, h, stride, year, month, day, ioff, toff, flags, _r, cw, ch, cs, coff = struct.unpack("<HHHHHBBIIBBHHHI", r[:32])
    return dict(num=num, w=w, h=h, stride=stride, ioff=ioff, toff=toff, flags=flags, cw=cw, ch=ch, cs=cs, coff=coff)

def size_of(f):
    return f["stride"] * f["h"] + (f["cs"] * f["ch"] if f["cw"] else 0)

def text_of(f):
    end = txt.index(b"\0", txt.index(b"\0", f["toff"]) + 1) + 1
    return txt[f["toff"]:end]

cands = []
for r in recs:
    f = fields(r)
    if f["ioff"] + size_of(f) <= len(img):
        cands.append((r, f))
pick = []
def first(pred, label):
    for r, f in cands:
        if pred(f) and f["num"] not in [p[1]["num"] for p in pick] and size_of(f) < 60000:
            pick.append((r, f)); print("picked", f["num"], label, size_of(f)); return
first(lambda f: f["flags"] == 0 and f["cw"] == 0 and f["w"] <= 480, "plain, narrow")
first(lambda f: f["flags"] == 1, "sideways")
best = min((c for c in cands if c[1]["cw"] > 0), key=lambda c: size_of(c[1]), default=None)
if best:
    pick.append(best); print("picked", best[1]["num"], "with overview", size_of(best[1]))
first(lambda f: f["flags"] == 0 and f["cw"] == 0 and f["h"] > 700, "tall")
first(lambda f: f["flags"] == 1 and f["num"] > 200, "another sideways")
pick.sort(key=lambda p: p[1]["num"])

out_idx, out_img, out_txt = bytearray(), bytearray(), bytearray()
for r, f in pick:
    page = img[f["ioff"]:f["ioff"] + f["stride"] * f["h"]]
    new_ioff = len(out_img)
    out_img += page
    new_coff = 0
    if f["cw"]:
        new_coff = len(out_img)
        out_img += img[f["coff"]:f["coff"] + f["cs"] * f["ch"]]
    new_toff = len(out_txt)
    out_txt += text_of(f)
    rec = bytearray(r)
    struct.pack_into("<I", rec, 12, new_ioff)
    struct.pack_into("<I", rec, 16, new_toff)
    struct.pack_into("<I", rec, 28, new_coff)
    out_idx += rec
header = b"XKCD" + struct.pack("<HHII", 3, 0, len(pick), pick[-1][1]["num"])
here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixture")
os.makedirs(here, exist_ok=True)
open(os.path.join(here, "index.dat"), "wb").write(header + out_idx)
open(os.path.join(here, "images.dat"), "wb").write(out_img)
open(os.path.join(here, "text.dat"), "wb").write(out_txt)
print("wrote", here, len(pick), "comics,", len(out_img), "image bytes")
