# Study: reference data generated from CrossPlay's C++

The Lua port in `plugins/shelf.koplugin/shelf/items/study/` is checked against CrossPlay's own code, not
against a re-reading of it. Everything here can be redone:

| File | Made by | Used for |
| --- | --- | --- |
| `fsrs_vectors.lua` | `python3 gen_fsrs_vectors.py > fsrs_vectors.lua` (parses `host-tests/study/FsrsVectors.h`) | 301 real Anki card histories; the port must reproduce 287, as the C++ does |
| `scheduler_ref.txt` | `dump_scheduler.cpp` (build line in the file) runs the real `StudyScheduler`/`StudyFsrs` over 6400 generated scenarios | learning steps, intervals, lapses, Hard, midnight rollover |
| `text_probes.txt`, `text_ref.txt` | `dump_text.cpp` runs the real `StudyText.h` (`wrapText`, `drawWrappedMarked`, pages) | wrapping, kinsoku, ruby, underline span, paging |
| `fixture/` | `./make_fixture.sh` (CrossPlay's `make_fixture.py` runs the real converter `anki_to_deck.py`) | deck.dat/meta.dat/cards.dat/images.dat exactly as the converter writes them, plus a synthetic `collection.anki2` |
| `upgrade_collection.py` | hand written | adds the real Anki revlog/cards columns to a copy of the fixture collection so `deck_to_anki.py` can replay into it |

The core test also runs `inspect_deck.py` and `deck_to_anki.py` from `tools_local/study` on a journal this port wrote.
