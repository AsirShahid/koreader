#!/usr/bin/env python3
"""Generates the Lua data for the Underhand port from the C++ sources. Never edit the output by hand.

  python3 tools/crossplay/shelf/gen/underhand/gen_data.py

Reads (CrossPlay, read only):
  src/apps_local/underhand/UnderhandOriginalData.h   the game's two JSON files, as raw string literals
  src/apps_local/underhand/UnderhandIcons.h          the symbol bitmaps (1 bit per pixel, 0 = ink)
  src/apps_local/ui/ToyboxIcons.h                    the skull (icon_underhand_*) used on the menu

Writes (this checkout):
  plugins/shelf.koplugin/shelf/items/underhand/data.lua    gods and cards, as UnderhandCards.cpp reads them
  plugins/shelf.koplugin/shelf/items/underhand/icons.lua   the bitmaps as strings of 0 and 1

The card file is not strictly valid JSON (raw tabs inside strings, one option with outputtext twice, numcards a
number or a list). Python's json module with strict=False reads it; the last of two equal keys wins, as in the
C++ reader. The rules of CardsReader are repeated here (whitespace folding, blank options skipped, defaults,
validation), so a card the C++ would refuse stops this script too.

Lua conventions of the port: resources are arrays indexed 1..6 in the engine's order (relic, money, cultist,
food, prisoner, suspicion); options are numbered from 1; gods are numbered from 1 (the C++ numbers them from 0).
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "../../../../.."))
CPP = os.environ.get("CROSSPOINT", os.path.expanduser("~/projects/crosspoint-reader")) + "/src/apps_local"
OUT = os.path.join(ROOT, "plugins/shelf.koplugin/shelf/items/underhand")

RESOURCES = ["relic", "money", "cultist", "food", "prisoner", "suspicion"]
HALF = 420
ONLY_IF_NONE = 840
NO_SHUFFLE = 999


def pairs_last_wins(pairs):
    d = {}
    for k, v in pairs:
        d[k] = v
    return d


def parse(text):
    return json.loads(text, strict=False, object_pairs_hook=pairs_last_wins)


def fold(s):
    """CardsReader::store: leading whitespace dropped, runs of whitespace become one space, trailing dropped."""
    return " ".join(s.split())


def to_int(v):
    # strtol on the number's text; the data only has integers and 0/1 flags
    if isinstance(v, bool):
        return int(v)
    return int(v)


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def lua_counts(c):
    return "{" + ",".join(str(x) for x in c) + "}"


def load_gods(text):
    j = parse(text)
    names = {}
    for k, v in j["names"].items():
        names[int(k)] = fold(v)
    count = max(names) + 1
    assert sorted(names) == list(range(count)), "a gap in the god list"
    assert count <= 8
    gods = []
    for i in range(count):
        name = names[i]
        unlock = j["unlocked_cards"][name]
        assert len(unlock) == 2, "a god does not unlock exactly two cards"
        gods.append({"name": name, "unlock": [int(u) for u in unlock]})
    return gods


def load_cards(text, gods):
    j = parse(text)
    god_index = {g["name"]: i + 1 for i, g in enumerate(gods)}  # 1-based
    cards = []
    seen_ids = set()
    for key, c in j.items():
        cid = int(key)
        assert 1 <= cid <= 255, "card id outside 1..255"
        weight = to_int(c.get("weight", 0))
        assert 1 <= weight <= 255, "card %d weight outside 1..255" % cid
        title = fold(c.get("title", ""))
        assert title, "a card without a title"
        options = []
        for ok in sorted(k for k in c if k.startswith("option")):
            o = c[ok]
            text = fold(o.get("optiontext", ""))
            if not text:
                continue  # an unused slot
            assert len(options) < 3, "a card has more than three options"
            cost = [0] * 6
            gain = [0] * 6
            for r, name in enumerate(RESOURCES):
                v = to_int(o.get("requirements", {}).get(name, 0))
                assert 0 <= v <= ONLY_IF_NONE
                cost[r] = v
                v = to_int(o.get("rewards", {}).get(name, 0))
                assert 0 <= v <= ONLY_IF_NONE
                assert v != ONLY_IF_NONE, "840 means nothing in a reward"
                gain[r] = v
            fs = o.get("foresight", {})
            has_fs = to_int(fs.get("hasforesight", 0)) != 0
            can_discard = to_int(fs.get("candiscard", 0)) != 0
            sh = o.get("shuffle", {})
            lower = to_int(sh.get("lowerbound", NO_SHUFFLE))
            upper = to_int(sh.get("upperbound", NO_SHUFFLE))
            dupes = to_int(sh.get("allowsdupes", 0)) != 0
            ids = [to_int(x) for x in sh.get("specificids", [])]
            numcards = sh.get("numcards", 0)
            copies_is_list = isinstance(numcards, list)
            copies_list = [to_int(x) for x in numcards] if copies_is_list else []
            copies_scalar = 0 if copies_is_list else to_int(numcards)
            assert len(ids) <= 2, "an option adds more card kinds than kMaxAdds"
            add = []
            for i, cid2 in enumerate(ids):
                assert 1 <= cid2 <= 255
                copies = (copies_list[i] if i < len(copies_list) else -1) if copies_is_list else copies_scalar
                assert 1 <= copies <= 255, "a shuffled-in card has no copy count"
                add.append((cid2, copies))
            if copies_is_list:
                assert len(copies_list) == len(ids), "shuffle ids and counts differ in length"
            roll = None
            if lower != NO_SHUFFLE:
                assert not copies_is_list
                assert 1 <= lower <= upper <= 255, "bad random shuffle bounds"
                assert 1 <= copies_scalar <= 4, "bad random shuffle count"
                if not dupes:
                    assert upper - lower + 1 >= copies_scalar
                roll = (copies_scalar, lower, upper)
            win = o.get("iswin", "")
            win_god = None
            if isinstance(win, str) and win.strip():
                win_god = god_index[fold(win)]
            options.append({
                "text": text,
                "outcome": fold(o.get("outputtext", "")),
                "cost": cost, "gain": gain,
                "random_cost": to_int(o.get("randomrequirements", 0)),
                "swap": to_int(o.get("cultistequalsprisoner", 0)) != 0,
                "foresight": has_fs, "foresight_discard": has_fs and can_discard,
                "lose": to_int(o.get("islose", 0)) != 0,
                "win": win_god,
                "add": add, "roll": roll, "roll_repeats": dupes,
            })
        assert options, "card %d without options" % cid
        assert cid not in seen_ids, "two cards share an id"
        seen_ids.add(cid)
        cards.append({
            "id": cid, "title": title, "flavor": fold(c.get("flavortext", "")), "weight": weight,
            "initial": to_int(c.get("isinitial", 0)) != 0, "recurring": to_int(c.get("isrecurring", 0)) != 0,
            "options": options,
        })
    # references resolve
    for c in cards:
        for o in c["options"]:
            for cid2, _n in o["add"]:
                assert cid2 in seen_ids, "an option shuffles in a card that does not exist"
            if o["roll"]:
                for cid2 in range(o["roll"][1], o["roll"][2] + 1):
                    assert cid2 in seen_ids, "a random shuffle's range includes a card that does not exist"
    for g in gods:
        for cid2 in g["unlock"]:
            assert cid2 in seen_ids, "a god unlocks a card that does not exist"
    return cards


def write_data(gods, cards):
    out = ["-- GENERATED by tools/crossplay/shelf/gen/underhand/gen_data.py from UnderhandOriginalData.h. Do not edit.",
           "-- Resources are arrays 1..6: relic, money, cultist, food, prisoner, suspicion. Options and gods count from 1.",
           "-- Costs: 420 = half of what you hold (rounded up), 840 = only while you hold none.",
           "return {", "  gods = {"]
    for g in gods:
        out.append("    { name = %s, unlock = { %d, %d } }," % (lua_str(g["name"]), g["unlock"][0], g["unlock"][1]))
    out.append("  },")
    out.append("  cards = {")
    for c in cards:
        out.append("    { id = %d, title = %s, flavor = %s, weight = %d, initial = %s, recurring = %s, options = {" % (
            c["id"], lua_str(c["title"]), lua_str(c["flavor"]), c["weight"],
            str(c["initial"]).lower(), str(c["recurring"]).lower()))
        for o in c["options"]:
            parts = ["text = " + lua_str(o["text"])]
            if o["outcome"]:
                parts.append("outcome = " + lua_str(o["outcome"]))
            parts.append("cost = " + lua_counts(o["cost"]))
            parts.append("gain = " + lua_counts(o["gain"]))
            if o["random_cost"]:
                parts.append("random_cost = %d" % o["random_cost"])
            if o["swap"]:
                parts.append("swap = true")
            if o["foresight"]:
                parts.append("foresight = true")
            if o["foresight_discard"]:
                parts.append("foresight_discard = true")
            if o["lose"]:
                parts.append("lose = true")
            if o["win"]:
                parts.append("win = %d" % o["win"])
            if o["add"]:
                parts.append("add = { " + ", ".join("{ card = %d, copies = %d }" % a for a in o["add"]) + " }")
            if o["roll"]:
                parts.append("roll = { count = %d, low = %d, high = %d, repeats = %s }" % (
                    o["roll"][0], o["roll"][1], o["roll"][2], str(o["roll_repeats"]).lower()))
            out.append("      { " + ", ".join(parts) + " },")
        out.append("    } },")
    out.append("  },")
    out.append("}")
    with open(os.path.join(OUT, "data.lua"), "w") as f:
        f.write("\n".join(out) + "\n")


def icon_bits(text, name, w, h):
    m = re.search(r"static const uint8_t %s_bits\[\] = \{(.*?)\};" % name, text, re.S)
    if not m:
        sys.exit("no icon " + name)
    data = [int(x, 16) for x in re.findall(r"0x([0-9A-Fa-f]{2})", m.group(1))]
    stride = (w + 7) // 8
    assert len(data) == stride * h, (name, len(data))
    rows = []
    for y in range(h):
        row = ""
        for x in range(w):
            bit = (data[y * stride + x // 8] >> (7 - x % 8)) & 1
            row += "0" if bit else "1"  # stored as 1 = ink
        rows.append(row)
    return rows


def write_icons():
    icons_h = open(CPP + "/underhand/UnderhandIcons.h").read()
    toy_h = open(CPP + "/ui/ToyboxIcons.h").read()
    names = ["relic", "money", "cultist", "food", "prisoner", "suspicion", "alert", "deck", "help", "hand"]
    out = ["-- GENERATED by tools/crossplay/shelf/gen/underhand/gen_data.py from UnderhandIcons.h. Do not edit.",
           "-- Each icon is a list of rows; '1' is ink. s24 and s32 are the two sizes the C++ ships.",
           "return {"]
    for n in names:
        for size in (24, 32):
            rows = icon_bits(icons_h, "icon_uh_%s_%d" % (n, size), size, size)
            out.append("  %s%d = { %s }," % (n, size, ", ".join('"%s"' % r for r in rows)))
    for size in (24, 32):
        rows = icon_bits(toy_h, "icon_underhand_%d" % size, size, size)
        out.append("  skull%d = { %s }," % (size, ", ".join('"%s"' % r for r in rows)))
    out.append("}")
    with open(os.path.join(OUT, "icons.lua"), "w") as f:
        f.write("\n".join(out) + "\n")


def main():
    text = open(CPP + "/underhand/UnderhandOriginalData.h").read()
    gods_text = re.search(r"kGodsJson\[\] = R\"UNDERHAND\((.*?)\)UNDERHAND\";", text, re.S).group(1).replace("\r", "")
    cards_text = re.search(r"kCardsJson\[\] = R\"UNDERHAND\((.*?)\)UNDERHAND\";", text, re.S).group(1).replace("\r", "")
    gods = load_gods(gods_text)
    cards = load_cards(cards_text, gods)
    os.makedirs(OUT, exist_ok=True)
    write_data(gods, cards)
    write_icons()
    n_options = sum(len(c["options"]) for c in cards)
    print("gods %d, cards %d, options %d" % (len(gods), len(cards), n_options))


if __name__ == "__main__":
    main()
