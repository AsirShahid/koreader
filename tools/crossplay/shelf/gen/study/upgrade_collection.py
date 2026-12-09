#!/usr/bin/env python3
"""Gives the synthetic fixture collection the columns real Anki has, so deck_to_anki.py can replay into it.

host-tests/study/make_fixture.py writes a minimal collection (revlog has only id, cid, ease, type; cards has
no mod or usn), enough for the converter but not for the replay, which writes Anki's full revlog row and
`mod`/`usn` on the card. This only ADDS columns to a copy; nothing else is changed.

    python3 upgrade_collection.py collection.anki2
"""
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
for table, column in [("revlog", "usn integer default 0"), ("revlog", "ivl integer default 0"),
                      ("revlog", "lastIvl integer default 0"), ("revlog", "factor integer default 0"),
                      ("revlog", "time integer default 0"), ("cards", "mod integer default 0"),
                      ("cards", "usn integer default 0")]:
    try:
        db.execute("alter table %s add column %s" % (table, column))
    except sqlite3.OperationalError:
        pass            # already there
db.commit()
