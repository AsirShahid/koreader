# Porting a CrossPlay game or app to the KOReader shelf

The shelf plugin (`plugins/shelf.koplugin`) is CrossPlay's Games and Apps folders inside KOReader
(Tools > Games, Tools > Apps). Each game or app is one folder, `shelf/items/<id>/`, found automatically.
`shelf/items/connectfour/` is the complete worked example: read it first, all four files.

Source of truth for each port: the C++ in `~/projects/crosspoint-reader/src/apps_local/<dir>/`, its docs in
`~/projects/crosspoint-reader/docs/` and its host tests in `~/projects/crosspoint-reader/host-tests/<dir>/`.
That checkout holds CrossPlay as of Dec 5 (`57c9d6e`). Items added later (v1.16.3, Dec 10: Train Tracks, Sign,
Pomodoro) come from a checkout of `ma-r-s/crossplay` at the release tag; the task brief gives its path.
Port the rules, computer players, puzzle and word data, scoring, records and how-to text faithfully.
Leave out two-device "link" play (`LinkPlay`, `*Link.h`, `ChessWire.h`); keep pass-and-play on one device.

## Files you write

| Path | What |
| --- | --- |
| `plugins/shelf.koplugin/shelf/items/<id>/main.lua` | Descriptor: `{ title, folder = "games"/"apps", summary, screen = "shelf/items/<id>/screen" }` (or `open = function(shelf) end`) |
| `.../items/<id>/core.lua` (and more) | Rules and computer player. **Pure Lua: no KOReader `require`s**, so it runs under plain LuaJIT |
| `.../items/<id>/screen.lua` | `GameScreen` subclass: drawing and input |
| `.../items/<id>/data*.lua` | Extracted data (word lists, puzzles) as Lua tables |
| `tools/crossplay/shelf/tests/<id>_core_test.lua` | Pure-logic tests (see `connectfour_core_test.lua`, `testlib.lua`) |
| `tools/crossplay/shelf/tests/<id>_ui_test.lua` | Headless UI test (see `connectfour_ui_test.lua`, `harness.lua`) |
| `tools/crossplay/shelf/gen/<id>/` | Scripts that extracted data from the C++ (python3 is available), so it can be redone |

Never edit `shelf/lib/`, `main.lua`, other items, or anything outside your own paths. If the framework is
missing something, add a helper inside your item folder and mention it in your report. Do not `git commit`.

Module names are paths: `require("shelf/items/<id>/core")`.

## Framework

- `shelf/lib/screen.lua` (`GameScreen`): title bar with a menu icon and close X, a body you draw, an
  optional footer button row. Override `setup`, `paintBody(bb, x, y, w, h)`, `onBodyTap(lx, ly, w, h)`
  (return true to repaint), `onBodyHold`, `onBodySwipe`, `onKeyNext`/`onKeyPrev` (page buttons),
  `getButtons`, `getMenuItems`, `save`, and set `rules`. Helpers: `refresh(mode)`, `refreshBody(mode)`,
  `rebuild()` (after the footer changes), `setStatus(text)` (the line under the title), `later(secs, fn)`,
  `think(fn)`, `message`, `ask`, `choose(title, entries)`, `input(title, initial, on_done)`, `close()`.
  Read the file header for details.
- `shelf/lib/draw.lua`: `rect`, `frame`, `box`, `line`, `circle`, `disc`, `invert`, `dim`, `text`
  (align/valign), `para` (wrapped), `fitSize`, `symbol` (FreeSerif: suits U+2660..2667, chess U+2654..265F,
  dice U+2680..2685), `card`, `die`, `grid`, `S(n)` (scale), `px2size(px)`.
- `shelf/lib/store.lua`: `Store.load(id)`, `Store.save(id, table)`, `Store.clear(id)`; plain data only.
- Network apps: `NetworkMgr:runWhenOnline(fn)` (`ui/network/manager`), `socket.http` with `socketutil`
  timeouts and `rapidjson`; see `plugins/crossplay.koplugin/crossplay_net.lua` and
  `plugins/weather.koplugin/weather_api.lua`. Show "Loading..." in the status line first
  (`setStatus` then `require("ui/uimanager"):forceRePaint()`), and handle failures with a message, never a crash.
- The sleep screen: `shelf/lib/sleepstatus.lua` is where an app leaves what the sleep screen should show
  (keep this screen as it is, a status line and when it changes, hold off the idle lock). The lock only reads
  it; set it when your state changes and clear it in `onCloseWidget`. Read the file header.
- User content on the device belongs in a folder under the home folder:
  `G_reader_settings:readSetting("home_dir") or require("device").home_dir` (on the Verta `/mnt/ext1/...`).

## The device

PocketBook Verta: 6 in, **1072x1448 portrait, 300 dpi, grayscale e-ink**, capacitive touch, page buttons
(`LPgBack`/`LPgFwd` arrive as `onKeyPrev`/`onKeyNext`), Menu (opens the screen menu) and Back (closes).
CPU: 4x Cortex-A55 1.8 GHz, 1 GB RAM, LuaJIT on 32-bit ARM.

- Design for touch first; page buttons as a bonus (cursor or next/previous).
- E-ink: black on white, thick lines, large targets (at least about 90 px), no animation. Use
  `refreshBody("fast")` for cursor moves, plain `refreshBody()` otherwise, `refresh("full")` on new game.
- Hidden information in pass-and-play (cards, secret words): show a "pass the device" cover screen first.
- Computer players: this server's Neoverse-N1 is about 5x faster than the Verta. Keep each move under
  0.3 s of CPU here (measure with `os.clock()`, which is CPU time and stays honest while other jobs run).
  Use iterative deepening or a node budget where the C++ searched deeply. Run AI moves through
  `self:later(0.1, ...)` after setting a status, as Connect Four does, so the screen paints first.

## Rules that bite

- **Run UI tests with your own `KO_HOME_DIR`** (`mktemp -d`), and delete only that folder afterwards. Never
  `rm -rf $CROSSPLAY_CACHE/home.*`: parallel runs share that cache, and a wildcard delete breaks every other
  run in flight ("no shelf item X", missing saves).
- `Draw.para` always paints a white box behind the text; for text on a dark fill, draw lines with `Draw.text`.
- Tests may read optional data (the crosspoint-reader checkout, downloaded archives) but must skip, not
  fail, when it is absent: CI has neither.
- **Never name a loop variable `_`** in a file that uses `local _ = require("gettext")`: it shadows the
  translation function (`attempt to call local '_' (a number value)`). Use `_i` or a real name.
- User-facing text: plain English, short, and **no em dashes** (use commas, colons or parentheses).
- Parse check: `cd $KO && ./luajit -e "assert(loadfile('/abs/path.lua'))"` (`$KO` below).
- Everything you draw goes through `paintBody`; never paint from a timer directly.
- Save enough in `save()` to resume an unfinished game exactly; records (wins and so on) too.

## Testing

```sh
export CROSSPLAY_CACHE=$HOME/.cache/crossplay-headless   # cached KOReader nightly (the default)
KO=$(ls -d $CROSSPLAY_CACHE/koreader-linux-*.d | tail -1)/lib/koreader
cd ~/projects/koreader
tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/<id>_core_test.lua
KO_DISPLAY=:<your display> tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/<id>_ui_test.lua <shots dir> 180
```

The UI run prints `CHECK ... PASS|FAIL` lines and `RESULT n passed, m failed`; grep its output for
`traceback`, `attempt to` and `ERROR` too. Each run makes a fresh KO_HOME under `$CROSSPLAY_CACHE/home.*`
(the path is printed at the end); delete yours when done. Look at every screenshot with vision_analyze:
nothing overlapping, cut off, or too small to read on a 6 in screen.

Acceptance for every item:
1. Core tests cover the rules (legal moves, scoring, end and win conditions), the computer player
   (only legal moves, takes an immediate win, finishes a self-play game) and the data (counts match the
   C++; puzzles valid).
2. The UI test plays a complete game or session through taps and keys, checks the result, closes,
   reopens and confirms the saved state comes back, with 0 failures and no Lua errors.
3. Screenshots of start, mid-game, end and the menu, checked by eye.
4. Your report lists what was ported, what was left out and why, the test results, and any limit to
   check on the real Verta.
