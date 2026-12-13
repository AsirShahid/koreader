# KOReader, CrossPlay branch

Asir's fork of [KOReader](https://github.com/koreader/koreader) for the **PocketBook Verta** (PB635), carrying the
server and reader features of his CrossPlay firmware for the XTEINK X4 Pro (a CrossPoint fork that merged
[ma-r-s/crossplay](https://github.com/ma-r-s/crossplay)).

Upstream KOReader is untouched. Everything this fork adds is a plugin in `plugins/` plus
`tools/crossplay/` and the release workflow, so the branch rebases onto upstream without conflicts. The
Verta's device support itself is upstream's ([#16438](https://github.com/koreader/koreader/pull/16438),
2026-11-24) and ships only in nightlies so far, in the 32-bit `pocketbookhf` build.

## Install on the Verta

1. Download `koreader-crossplay-*.zip` from this fork's
   [releases](https://github.com/AsirShahid/koreader/releases). It is the newest upstream `pocketbookhf`
   nightly with the plugins below added.
2. Connect the Verta over USB, unzip, and copy `applications/` and `system/` to the device root, merging.
3. Optional: also copy a filled-in `crossplay-setup.lua` (see `tools/crossplay/crossplay-setup.example.lua`)
   to `applications/koreader/`. On first start KOReader applies it and deletes it.
4. Eject and open **Apps > KOReader**.

## Updates

| What | From | How |
| --- | --- | --- |
| KOReader itself (including Verta fixes) | upstream nightlies | Tools > Update, nightly channel |
| These plugins | this fork's releases | Tools > CrossPlay > Check for CrossPlay updates (or offline from `crossplay-plugins.zip` copied over USB to the device root) |

The plugins are not listed in KOReader's `ota/package.index`, so an upstream update never removes them.
Third-party plugins marked `ota` in `tools/crossplay/thirdparty.txt` (Kinda, Bookshelf, Glimpse) also come with the CrossPlay
update, installed only when missing or older than the pinned version (`crossplay_updater.lua`, marker file
`.crossplay-thirdparty`); the Audiobook plugin is in the full package only. Test: `headless/updater_thirdparty_test.lua`.

## What carries over from CrossPlay

| CrossPlay on the X4 | Here |
| --- | --- |
| Sync Books (reader-inbox manifest) | `crossplay` plugin: Tools > CrossPlay > Sync books now. Whole library or the Relay app's shelf picks, full-size originals or e-ink editions, an optional check when Wi-Fi connects (asks first, never mid-book). Compares each book against the server's `sha256` (cached locally by size and mtime in `settings/crossplay_booksync_hashes.lua`), re-downloads changed books in place (preserving `.sdr` reading progress, skipping any currently open book, verifying the checksum before replacing), and invalidates BookInfoManager and Bookshelf caches so updated series/title tags appear without restarting KOReader. |
| Progress sync, Sync On Sleep, Sync On Book Open | KOReader's Progress sync (kosync) against the same server: pull on open and resume, push on close and suspend. Binary document matching, so BookBridge audiobook positions arrive as XPointers. |
| Check for updates from the fork | Tools > CrossPlay > Check for CrossPlay updates (plugins); KOReader's own updater for the core. |
| Weather app | `weather` plugin (Open-Meteo, no key): now, next 12 hours, 7 days, location search, offline cache. Dispatcher action "Show weather". |
| Power + side-button shortcuts, hold both side keys to refresh | `buttonshortcuts` plugin: actions for holding Home, Menu or either page button, and for both page buttons together (default: full refresh; hold forward / back: next chapter / chapter start or previous chapter, only where they can run). "Home and page buttons navigate": Home closes the menu, dialog or toolbar on top one step at a time (Back), otherwise goes home; on Kinda's Home the forward button opens the current book and back opens the Library. Includes a key tester. The short power press sleeps on the Verta; holds belong to the PocketBook system, so Power combos are not possible. See `plugins/buttonshortcuts.koplugin/README.md`. |
| Home screen (the X4's library view) | Tools > CrossPlay > Home screen: Kindle-style (third-party [Kinda](https://github.com/RodrickRK/kinda.koplugin): search, your library with the current book large, Up next, New in your library, a Home / book / Library bar, a Kindle-style reading toolbar and Settings list), [Bookshelf](https://github.com/AndyHazz/bookshelf.koplugin) (cover shelves), Bookshelf + Kinda's reading menus (Bookshelf's shelves as the home screen with Kinda still loaded for the toolbar, Aa sheet, Settings list and control centre inside a book; Kinda's Home, bottom bar and Library header are switched off and its interface size is set to Standard (slimmer toolbar and sheets than its default Large); their earlier values are kept in `crossplay_kinda_saved` and put back by any other choice, except a size picked by hand since; test: `tools/crossplay/hybrid/run_e2e.sh`), or KOReader's file browser. Both are pinned in `tools/crossplay/thirdparty.txt` with `ota` and ride in `crossplay-plugins.zip`; the updater installs them only when missing or older, so their own updates are kept. Only one home screen is active (`crossplay_home.lua`); the default is Kinda, with its Z-Library / Anna's Archive store sources and its update pop-up off. Kinda's "one layout for every book" ignores a book's saved layout unless the book is marked as changed (`kinda_custom_layout`); before Kinda's first start, CrossPlay marks every book in the history whose saved layout differs from the default (`Home.keepOwnLayouts`, once, setting `crossplay_layout_kept`), so books set up before Kinda keep their layout (test: `tools/crossplay/layout/run_e2e.sh`). Games, Apps, CrossPlay and Button shortcuts come first in KOReader's Tools tab (`Home.menuOrder`, so page 1 of Kinda's Settings > Tools too), and Games, Apps and CrossPlay are added once to the top of Bookshelf's start menu (`Home.addBookshelfShortcuts`; test: `tools/crossplay/menus/run_e2e.sh`). |
| Recently read = books only; Before you go goes home when finished | `crossplay_books.lua`: HOOPS / RSS posts (EPUBs in News downloader's folder) never stay in KOReader's reading history, so Kinda's Home, Reading history, Bookshelf and the sleep-screen cover list books only (`cleanHistory` at load, `articleClosed` on close; a post is `lastfile` only while open, which HOOPS and RSS use to return to their list). Kinda's end-of-book "Before you go": X after Mark as finished closes the book and goes to the home screen (an unfinished book still returns to its last page; Read now opens the next book). Test: `tools/crossplay/books/run_e2e.sh`. |
| Kinda's control centre no longer turns the front light on when opened | `crossplay_kinda.lua` (`installControlCentre`, wraps Kinda's `control_centre.show`): Kinda opens the panel on the first downward pan of a swipe from the top, so the rest of that swipe's pans reached its brightness slider (`Panel:onPan` -> `set_brightness` -> `setIntensity`), which on PocketBook also switches the light on. A new panel now ignores pans until its opening swipe has ended (swipe, pan release or tap; 3 s limit); taps on the slider, - and + and drags started afterwards work as before. Test: `tools/crossplay/controlcentre/run_e2e.sh` (runs the unfixed panel too and requires it to fail). |
| What is used often is two taps away (Settings > CrossPlay > Send device log now) | Menu rule: the things used often come first and are never behind a page break. (1) `crossplay_home.lua` `menuOrder` puts Games, Apps, CrossPlay, Home screen and Button shortcuts first in Settings > Tools in the Library's menu **and the reader's** (inside a book CrossPlay was row 16 of 21, behind the page break). (2) CrossPlay's menu is nine rows on one page: Send device log now, Sync books now, Refresh news, Bring in reading time from the X4, Check for CrossPlay updates, Home screen, then three groups (Books and news, Wi-Fi and battery, Log and diagnostics) holding the settings; it was 15 flat rows with the log 14th. (3) `crossplay_kinda.lua` `installSettingsRow` makes CrossPlay the first row of Kinda's Settings list (a row of Kinda's own shape, with `refs` = `crossplay/*`, added after Kinda builds the page; Kinda's files are untouched). (4) Dispatcher actions `crossplay_send_log` and `crossplay_check_updates` (next to the existing sync and news ones) can go on any gesture, and Bookshelf's ☰ gets Send log and Sync books after its CrossPlay row (`Home.addBookshelfShortcuts2`, once, setting `crossplay_bookshelf_shortcuts_rev` 2; removing them later is respected). Kinda's Settings also has a search (the magnifier in its header) that finds any entry by name. Test: `tools/crossplay/reach/run_e2e.sh` (taps the real rows, in the Library and in a book). |
| Wi-Fi off when not in use | `crossplay_wifisaver.lua`: on PocketBook, Wi-Fi goes off on sleep (the firmware does not) and after about a minute without real traffic, which is two 30 s checks. A check compares bytes received (>= 64 KiB) and sent (>= 4 KiB) summed over every non-loopback interface in `/proc/net/dev`, so a download is seen even when the kernel reports no transmit bytes on the interface `/proc/net/wireless` names. A running job holds Wi-Fi open for as long as it lasts: Sync Books, news, updates, AMBOSS bulk downloads and the device log upload (`WifiSaver.hold`), any `MeterUI.run` subprocess or kept meter dialog (`MeterUI.isBusy`), and any in-process HTTP request (`Meter.last_http_at`). The idle line carries the byte delta of the last check and of the session. Switch: Tools > CrossPlay > Wi-Fi and battery. Test: `tools/crossplay/wifisaver/run_test.sh`, `tools/crossplay/wifisaver/run_e2e.sh`. |
| PocketBook's own Wi-Fi menu is not a sleep and not a turn of the reader | `crossplay_nativewifi.lua` (wraps `NetworkMgr:turnOnWifi` on the Verta; hooks in `main.lua` `onSuspend`/`onResume` and in buttonshortcuts `watchSensor`/`onResume`): when KOReader's NetConnect cannot reach a known network the firmware runs `net_configurator.app` over KOReader. KOReader is blocked meanwhile; afterwards its queue holds EVT_HIDE/EVT_BACKGROUND and EVT_FOREGROUND/EVT_SHOW (which `pocketbook/device.lua` turns into Suspend and Resume, with no power key) and the firmware's orientation event. That switched Wi-Fi off the moment the menu closed (Wi-Fi saver: "off: sleep (on 0 min)"), logged a false sleep and wake, and could turn the screen by itself (`ROTATION sensor: 0 -> 1 ... 0.9 s after a wake`, device log Dec 12 16:33 ET). For 6 s after every Wi-Fi turn-on (unless the power key asked for a sleep) a Suspend is the menu: Wi-Fi stays on, sensor rotations and the wake sync wait; afterwards the G-sensor is read again (a real turn still happens) and, when the menu was seen, the screen is refreshed in full. Test: `tools/crossplay/nativewifi/run_e2e.sh` (24 checks, including the unguarded run reproducing the log). |
| X4 Pro reading time in KOReader's statistics | `crossplay_x4stats.lua`: on a Wi-Fi connect in the library (at most every 30 min), by hand (Tools > CrossPlay > Bring in reading time from the X4), and on closing a book when some X4 books wait and the statistics know a book more than at the last import (`onCloseDocument`; test: `tools/crossplay/x4stats/run_close_e2e.sh`). |
| Lighting and rotation from the corner (the X4's double-click habit) | `crossplay_corner.lua`: in a book, one tap on the bottom-right corner, or on the right third of the status bar, opens the rotation menu (90° CCW, Invert, 90° CW) at the finger; two taps turn night mode on or off. The rest of the bar still cycles. Switch: Tools > CrossPlay > Corner shortcuts in a book (on). |
| Temporary files | `crossplay_tmp.lua`: everything temporary goes in `<data>/cache/crossplay/`, never `<data>/cache/` itself, whose files KOReader's document cache snapshots and sorts on every book close (a file deleted in between made closing a book fail). |
| Colemak on-screen keyboard | `colemak` plugin: a Colemak layout in the keyboard layout list. |
| HOOPS, RSS, with REFRESH, due-first order, the 45 s budget and SKIP (firmware 2.1.0-ble.29) | KOReader's News downloader, preloaded by the setup file with the HOOPS feeds, driven by `crossplay_news.lua`: Tools > CrossPlay > Refresh news (feeds due) and Refresh all news (also dispatcher actions), longest-unread first, 45 s per feed behind the download meter with Skip and Stop, whole posts kept from a cut feed. See "Download meter and news" below. |
| Download meter and its log lines (firmware 2.1.0-ble.29/30) | `crossplay_meter.lua` and `crossplay_meterui.lua`: a box with bytes, speed, time left and a bar on Sync Books, the updater, news and the shelf apps; `CrossPlay NET` lines in the device log. |
| Audiobooks with BookBridge position sync | Third-party [Audiobook Read-Along](https://github.com/stradichenko/audiobook.koplugin) (pinned in `tools/crossplay/thirdparty.txt`, added to the full package only; it updates itself): browse Audiobookshelf, download, listen over Bluetooth, sync your place with Audiobookshelf. BookBridge then moves the ebook to the same sentence, and back. The Verta has no speaker: pair headphones first. |
| Games folder (25 games) and Apps folder (AMBOSS, Study, Hacker News, xkcd, Instapaper, Wallpapers, Wikipedia packs, Calculator, Notes, Reading Stats) | `shelf` plugin: Tools > Games and Tools > Apps, also as dispatcher actions for a button or gesture. See "Games and apps" below. |
| AMBOSS study reader and Glimpse image zoom | `amboss` plugin + third-party [Glimpse](https://github.com/Fank1/glimpse) (`v1.6.0`, `ota`): a registered Bookshelf shelf source (`AMBOSS` tab: `Continue`, `This week`, `Courses & blocks`, `Review`, `All`) excluded from regular book tabs, `amboss://` cross-article and commit-before-reveal links, `Send to Anki` on text selection, companion style tweaks (`High-yield only`, two-level `Cloze`, `Hide recall stops`, `Clean self-test`), read-only `.sdr` highlight return sync on book close, and StarDict medical dictionary installer. |
| OPDS catalog, Calibre | Built into KOReader (OPDS, Calibre wireless). |
| Screen margin 0, fewer full refreshes | Built in (margins down to 0; Screen > Full refresh rate). |
| Weather on the sleep screen | Not ported (the Wallpapers app sets the sleep screen image instead). |
| Device log sent to the server after syncs (firmware 2.1.0-ble.28) | `crossplay` plugin, `crossplay_devlog.lua`: KOReader's own `crash.log` goes to `PUT /inbox/log` with the progress sync login, after Sync Books and from the library when Wi-Fi is on (at most every 30 minutes, never with a book open). Tools > CrossPlay > Send device log to server (on by default) and Send device log now. See "Device log" below. |

## Games and apps

`plugins/shelf.koplugin` is CrossPlay's Games and Apps folders. Each game or app is a folder in
`shelf/items/<id>/`, found automatically: `main.lua` describes it, `core.lua` (and friends) holds the rules
and computer players in plain Lua with no KOReader dependencies, and `screen.lua` draws it on a
`GameScreen` (`shelf/lib/screen.lua`: title bar with a menu and close button, a body, a footer of buttons;
page buttons and Menu work). Saved games and records live in `settings/shelf/<id>.lua`. Two-device link
play from CrossPlay is left out; pass-and-play on one device stays.

- Porting guide and rules: `tools/crossplay/shelf/PORTING.md`. Worked example: `shelf/items/connectfour/`.
- Rules tests (plain LuaJIT, fast): `tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/<id>_core_test.lua`.
- UI tests (headless KOReader): `tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/<id>_ui_test.lua SHOTS`.
- Every item at once: `tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/all_items_smoke.lua SHOTS 900`
  opens each item, checks it draws without errors and closes cleanly (`SHELF_ONLY=id1,id2` to limit).

## Download meter and news

`crossplay_meter.lua` hooks LuaSocket's `socket.http` where every request passes (`http.open` once per
connection, and the handle's `receivestatusline`, `receiveheaders` and `receivebody`). The hooks do nothing
unless a request is tracked with `Meter.track(tag, url, fn)`. `crossplay_net`, Weather, News and the
shelf's `net.lua` files track theirs. A tracked request writes `CrossPlay NET` lines to KOReader's log.
A quick clean request (under 3 s) writes one line. A slow, failed, cut or cancelled one writes three: the
outcome, bytes, time and body speed; then answer and first-byte times, connections, connect time, the
longest gap, Wi-Fi signal (`/proc/net/wireless`) at both ends and free memory; then the time spent in the
caller's own sink. Query strings and logins never reach the log.

`crossplay_meterui.lua` draws the box. `MeterUI.run(task, opts)` runs the task in a Trapper subprocess,
which writes a small progress file (`cache/crossplay-meter-*.txt`) that the box reads each second. When the
box ends the subprocess (Skip, Stop, Cancel, a budget), it writes the request's log lines from that file
(`Meter.revive`). `MeterUI.offload(fn, opts)` serves code written as `body, err = get(url)`: inside
`MeterUI.wrap`, which `GameScreen:think` now uses, the request goes behind the box; anywhere else it runs in
place, still logged. The shelf reaches all of this through `shelf/lib/netmeter.lua`, which falls back to
plain calls when the CrossPlay plugin is not loaded.

`crossplay_news.lua` drives KOReader's unmodified News downloader one feed at a time, with the X4's rule
(`rss::refreshOrder`): feeds not read within 30 minutes (or all of them), the one read longest ago first,
read times kept in the `crossplay` setting `news_checked`. Each feed's XML is fetched behind the meter
(45 s, Skip and Stop). A cut feed is closed after its last whole post. The XML goes into News
downloader's cache, marked fresh for 5 minutes, and `processFeedSource` builds the EPUBs as before.
If News downloader no longer has `processFeedSource`, the refresh falls back to its own Sync news feeds.

Tests: `tools/crossplay/meter/run_test.sh` (pure logic, mutation-checked) and `tools/crossplay/meter/run_e2e.sh
[SHOTS]` (headless KOReader against `slow_server.py`: Sync Books with Skip, a news refresh with a trickling
feed cut at the budget, nothing due, a shelf request behind the box, a stall cancelled from the box).

## Device log

The PocketBook launcher writes everything KOReader logs to `applications/koreader/crash.log` and keeps only
its last 500 KB at each start (`tail -c 500000`, cut from the front). The plugin adds one `CrossPlay: start`
line per start (plugin and KOReader versions, model, available memory) and sends what the server has not
seen: at most five 32 KB parts per upload, each ending on a newline. The first upload sends the last 128 KB.

The cursor (`log_cursor` in the `crossplay` setting) is the byte offset plus the 64 bytes ending there.
After a trim those bytes are found again and the generation number bumps, so the server's duplicate check
(same generation, earlier offset) never drops new lines and never stores a resend. If the place was cut
away, the next part starts with a `[CROSSPLAY] the log was cut` note. The cursor only moves on an `ok`
answer, so a failed or cancelled upload loses nothing.

Server side: `reader-inbox` stores `state/device-logs/koreader-<model>.log` (`GET /inbox/log?dev=...&tail=N`).
KOReader's Developer options > Enable debug logging adds detail to the same file.

Tests: `tools/crossplay/devlog/run_test.sh` (pure logic, mutation-checked) and
`tools/crossplay/devlog/devlog_e2e_test.lua` (headless, against a live reader-inbox: needs `DEVLOG_SERVER`,
`DEVLOG_USER`, `DEVLOG_KEY`, `DEVLOG_FILE`).

## Working on it

- Edit and test plugins headless: `tools/crossplay/headless/run.sh TEST.lua [SHOTS]` downloads the newest
  upstream linux nightly (same Lua frontend as the device build), loads the plugins in
  `tools/crossplay/plugins.txt`, runs KOReader at 1072x1448 under `Xvfb`, and runs TEST.lua inside it.
  `tools/crossplay/headless/smoke.lua` is the check the release workflow runs before publishing.
- Release: bump `plugins/crossplay.koplugin/crossplay_version.lua`, add `tools/crossplay/notes/<version>.md`,
  then tag `crossplay-v<version>` and push the tag. `.github/workflows/crossplay-release.yml` builds
  `crossplay-plugins.zip` and the full package and publishes them with `SHA256SUMS`.
- Upstream's own workflows are disabled on this fork.