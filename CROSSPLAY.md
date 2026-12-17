# KOReader, CrossPlay branch

Asir's fork of [KOReader](https://github.com/koreader/koreader) for the **PocketBook Verta** (PB635), carrying the
server and reader features of his CrossPlay firmware for the XTEINK X4 Pro (a CrossPoint fork that merged
[ma-r-s/crossplay](https://github.com/ma-r-s/crossplay)).

What goes where (three tiers, since 2026-12-14; before that the rule was "plugins only, upstream untouched"):

| Kind of change | Where it lives |
| --- | --- |
| Features (sync, weather, games and apps, AMBOSS, the home screen glue) | Plugins in `plugins/`, as before. |
| Changes to third-party plugins (Kinda, Bookshelf) | Wrapped from a fork plugin. They update themselves, and a fork of them would have to follow. |
| Bugs in KOReader's own files, first of all the Verta's device driver | Fixed in the file itself, in git, at its own path (`frontend/...`), as a small commit that can go upstream unchanged. See "Core fixes" below. |

A plugin can only guess around a driver bug: wrap a function, open a time window, undo the effect afterwards.
The third tier exists so that such a bug is fixed where it is. Everything else is still a plugin, plus
`tools/crossplay/` and the release workflow. The Verta's device support itself is upstream's
([#16438](https://github.com/koreader/koreader/pull/16438), 2026-11-24) and ships only in nightlies so far, in
the 32-bit `pocketbookhf` build.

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
| KOReader itself (including upstream's Verta fixes) | upstream nightlies | Tools > Update, nightly channel |
| These plugins, and this fork's core fixes (they ride inside the crossplay plugin) | this fork's releases | Tools > CrossPlay > Check for CrossPlay updates (or offline from `crossplay-plugins.zip` copied over USB to the device root) |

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
| Power + side-button shortcuts, hold both side keys to refresh | `buttonshortcuts` plugin: actions for holding Home, Menu or either page button, and for both page buttons together (default: full refresh; hold forward / back: next chapter / chapter start or previous chapter, only where they can run). Holding both page buttons for about 1 s toggles the touch screen on the Verta (action Toggle touch screen, capability `touch_toggle`; single page presses are not delayed, the quick both-press refresh runs when the first button is released, the choice survives the lock and wake, touch comes back on at exit and at every start; test: `tools/crossplay/touchtoggle/run_e2e.sh`). "Home and page buttons navigate": Home closes the menu, dialog or toolbar on top one step at a time (Back), otherwise goes home; on Kinda's Home the forward button opens the current book and back opens the Library; a double press of Home opens the last book read, the first press's own Home held for the 0.4 s double-press window (a single press still does its Home once the window passes; presses KOReader's own handler must see act at once). Includes a key tester. The short power press sleeps on the Verta; holds belong to the PocketBook system, so Power combos are not possible. See `plugins/buttonshortcuts.koplugin/README.md`. |
| Home screen (the X4's library view) | Tools > CrossPlay > Home screen: Kindle-style (third-party [Kinda](https://github.com/RodrickRK/kinda.koplugin): search, your library with the current book large, Up next, New in your library, a Home / book / Library bar, a Kindle-style reading toolbar and Settings list), [Bookshelf](https://github.com/AndyHazz/bookshelf.koplugin) (cover shelves), Bookshelf + Kinda's reading menus (Bookshelf's shelves as the home screen with Kinda still loaded for the toolbar, Aa sheet, Settings list and control centre inside a book; Kinda's Home, bottom bar and Library header are switched off and its interface size is set to Standard (slimmer toolbar and sheets than its default Large); their earlier values are kept in `crossplay_kinda_saved` and put back by any other choice, except a size picked by hand since; test: `tools/crossplay/hybrid/run_e2e.sh`), or KOReader's file browser. Both are pinned in `tools/crossplay/thirdparty.txt` with `ota` and ride in `crossplay-plugins.zip`; the updater installs them only when missing or older, so their own updates are kept. Only one home screen is active (`crossplay_home.lua`); the default is Kinda, with its Z-Library / Anna's Archive store sources and its update pop-up off. Kinda's "one layout for every book" ignores a book's saved layout unless the book is marked as changed (`kinda_custom_layout`); before Kinda's first start, CrossPlay marks every book in the history whose saved layout differs from the default (`Home.keepOwnLayouts`, once, setting `crossplay_layout_kept`), so books set up before Kinda keep their layout (test: `tools/crossplay/layout/run_e2e.sh`). Games, Apps, CrossPlay and Button shortcuts come first in KOReader's Tools tab (`Home.menuOrder`, so page 1 of Kinda's Settings > Tools too), and Games, Apps and CrossPlay are added once to the top of Bookshelf's start menu (`Home.addBookshelfShortcuts`; test: `tools/crossplay/menus/run_e2e.sh`). |
| Recently read = books only; Before you go goes home when finished | `crossplay_books.lua`: HOOPS / RSS posts (EPUBs in News downloader's folder) never stay in KOReader's reading history, so Kinda's Home, Reading history, Bookshelf and the sleep-screen cover list books only (`cleanHistory` at load, `articleClosed` on close; a post is `lastfile` only while open, which HOOPS and RSS use to return to their list). Kinda's end-of-book "Before you go": X after Mark as finished closes the book and goes to the home screen (an unfinished book still returns to its last page; Read now opens the next book). Test: `tools/crossplay/books/run_e2e.sh`. |
| Kinda's control centre no longer turns the front light on when opened | `crossplay_kinda.lua` (`installControlCentre`, wraps Kinda's `control_centre.show`): Kinda opens the panel on the first downward pan of a swipe from the top, so the rest of that swipe's pans reached its brightness slider (`Panel:onPan` -> `set_brightness` -> `setIntensity`), which on PocketBook also switches the light on. A new panel now ignores pans until its opening swipe has ended (swipe, pan release or tap; 3 s limit); taps on the slider, - and + and drags started afterwards work as before. Test: `tools/crossplay/controlcentre/run_e2e.sh` (runs the unfixed panel too and requires it to fail). |
| Hook health: what CrossPlay's hooks into Kinda and Bookshelf did, and a weekly check against their newest releases | `crossplay_hooks.lua` (CrossPlay 0.4). Kinda and Bookshelf update themselves and CrossPlay wraps functions inside them, so an upstream rename used to turn a wrapper into a silent no-op. Every hook site (Kinda's control centre, Settings list, Before you go, lock screen and the settings keys CrossPlay writes; Bookshelf's book repository, settings store, reader park, start menu model, start menu paging, the list rows (one tap on a book in a list opens it: `crossplay_shelf_tweaks.lua` `installListTapOpens`, test `tools/crossplay/listtap/run_e2e.sh`) and the widget the library corners recognise (its name and rotation handler); AMBOSS's tab model, source API and module kit) now reports `ok`, `waiting` (its target is not loaded yet), `n/a` (the plugin is absent or not in use) or `skipped` with exactly what is missing (`control_centre.show missing`). `Hooks.SPECS` is the one list of what each hook needs, so the install code and the tests share it. The start line in the log ends with ` thirdparty=kinda 2.5.0, bookshelf 6.10.0 (pinned 6.9.0) hooks=ok (14 ok, 2 waiting)` (or `hooks=skipped: kinda.control_centre (control_centre.show missing)`), and Tools > CrossPlay > About shows the same with each skipped hook by name; a change of state logs one `CrossPlay HOOKS` line. `Hooks.PINNED` mirrors `tools/crossplay/thirdparty.txt` (a test compares them). `.github/workflows/crossplay-upstream-plugins.yml` (Mondays 09:00 UTC, or by hand) downloads the newest Kinda and Bookshelf releases (`tools/crossplay/upstream_plugins.sh`), makes the headless suites use them instead of the pinned copies (`CROSSPLAY_THIRDPARTY_OVERRIDE_DIR`, `thirdparty.sh`), and runs smoke, the hook health test (any skipped hook fails) and the suites that load either plugin (`tools/crossplay/upstream_check.sh`); the job summary names the tags tested and each suite's result. Test: `tools/crossplay/headless/hooks_health_test.lua` (needs the pinned plugins: `KO_EXTRA_PLUGINS="<kinda.koplugin> <bookshelf.koplugin>"`). |
| What is used often is two taps away (Settings > CrossPlay > Send device log now) | Menu rule: the things used often come first and are never behind a page break. (1) `crossplay_home.lua` `menuOrder` puts Games, Apps, CrossPlay, Home screen and Button shortcuts first in Settings > Tools in the Library's menu **and the reader's** (inside a book CrossPlay was row 16 of 21, behind the page break). (2) CrossPlay's menu is nine rows on one page: Send device log now, Sync books now, Refresh news, Bring in reading time from the X4, Check for CrossPlay updates, Home screen, then three groups (Books and news, Wi-Fi and battery, Log and diagnostics) holding the settings; it was 15 flat rows with the log 14th. (3) `crossplay_kinda.lua` `installSettingsRow` makes CrossPlay the first row of Kinda's Settings list (a row of Kinda's own shape, with `refs` = `crossplay/*`, added after Kinda builds the page; Kinda's files are untouched). (4) Dispatcher actions `crossplay_send_log` and `crossplay_check_updates` (next to the existing sync and news ones) can go on any gesture, and Bookshelf's ☰ gets Send log and Sync books after its CrossPlay row (`Home.addBookshelfShortcuts2`, once, setting `crossplay_bookshelf_shortcuts_rev` 2; removing them later is respected). Kinda's Settings also has a search (the magnifier in its header) that finds any entry by name. Test: `tools/crossplay/reach/run_e2e.sh` (taps the real rows, in the Library and in a book). |
| Wi-Fi off when not in use | `crossplay_wifisaver.lua`: on PocketBook, Wi-Fi goes off on sleep (the firmware does not) and after about a minute without real traffic, which is two 30 s checks. A check compares bytes received (>= 64 KiB) and sent (>= 4 KiB) summed over every non-loopback interface in `/proc/net/dev`, so a download is seen even when the kernel reports no transmit bytes on the interface `/proc/net/wireless` names. A running job holds Wi-Fi open for as long as it lasts: Sync Books, news, updates, AMBOSS bulk downloads and the device log upload (`WifiSaver.hold`), any `MeterUI.run` subprocess or kept meter dialog (`MeterUI.isBusy`), and any in-process HTTP request (`Meter.last_http_at`). The idle line carries the byte delta of the last check and of the session. Switch: Tools > CrossPlay > Wi-Fi and battery. Test: `tools/crossplay/wifisaver/run_test.sh`, `tools/crossplay/wifisaver/run_e2e.sh`. |
| PocketBook's own Wi-Fi menu is not a sleep and not a turn of the reader | `crossplay_nativewifi.lua` (wraps `NetworkMgr:turnOnWifi` on the Verta; hooks in `main.lua` `onSuspend`/`onResume` and in buttonshortcuts `watchSensor`/`onResume`; since 2026-12-14 the false sleep is also fixed in the driver itself, see "Core fixes", and this module's window is the net behind it): when KOReader's NetConnect cannot reach a known network the firmware runs `net_configurator.app` over KOReader. KOReader is blocked meanwhile; afterwards its queue holds EVT_HIDE/EVT_BACKGROUND and EVT_FOREGROUND/EVT_SHOW (which `pocketbook/device.lua` turns into Suspend and Resume, with no power key) and the firmware's orientation event. That switched Wi-Fi off the moment the menu closed (Wi-Fi saver: "off: sleep (on 0 min)"), logged a false sleep and wake, and could turn the screen by itself (`ROTATION sensor: 0 -> 1 ... 0.9 s after a wake`, device log Dec 12 16:33 ET). For 6 s after every Wi-Fi turn-on (unless the power key asked for a sleep) a Suspend is the menu: Wi-Fi stays on, sensor rotations and the wake sync wait; afterwards the G-sensor is read again (a real turn still happens) and, when the menu was seen, the screen is refreshed in full. Test: `tools/crossplay/nativewifi/run_e2e.sh` (24 checks, including the unguarded run reproducing the log). |
| PocketBook's desktop without a restart (USB transfer, Bluetooth, its settings) | `crossplay_devhome.lua`, v2 startup shortcut (CrossPlay 0.4): the shortcut at `/mnt/ext1/system/bin/bookshelf.app` still parks itself before KOReader starts, but runs KOReader as a child instead of exec'ing it, and when KOReader ends (Exit, Tools > CrossPlay > Direct startup, USB, Bluetooth > PocketBook desktop (also a Dispatcher action, `crossplay_pocketbook_desktop`, for a gesture or a button), or the launcher giving up after 5 crashes) it execs `/ebrmain/bin/bookshelf.app` in the same process, as it already did when parked. Direct startup stays armed, so the next start is KOReader. "PocketBook desktop" also writes `/tmp/crossplay-desktop` (tmpfs on the Verta, empty after a restart), and while it is there the shortcut sends any relaunch of the desktop to PocketBook's. A v1 shortcut (0.3.21 to 0.3.x) is recognised and replaced by v2 at the next start, by a new file renamed over it; the first start after the update still came from v1, so the action asks for one restart there. Before: off, restart, transfer, Try once, restart, Keep. The switch "Start straight into KOReader" moved into that group with them, so CrossPlay's list stays one page (11 rows; `reach_test.lua`). Test: `tools/crossplay/headless/devhome_desktop_test.lua` (runs the real script against a fake KOReader and desktop; the v1 body as the control). |
| PocketBook's control panel, light settings and Bluetooth over KOReader | `crossplay_nativeapp.lua` (CrossPlay 0.4, not yet tried on the Verta): Tools > CrossPlay > Direct startup, USB, Bluetooth calls libinkview's `OpenControlPanel(control_panel*)`, `OpenFrontLightConfig()`, `OpenBTInfo()` or `OpenA2dpInfo()` (the calls the firmware's status panel makes; SDK `inkview.h`, libinkview event table), each greyed out when the firmware lacks it (one inventory line per start: `CrossPlay NATIVE calls in this firmware`). While the window is up, NativeWifi's window is held open (no sleep, rotation held, orientation read again and a full refresh after) and its hide events are dropped before the driver sees them (wrapper on `Device.input.handleMiscEv`). It closes at the first show after a hide, after a blocking call once its queued events are in (2 s), with "nothing came up" if no hide comes within 5 s, and after 15 min at most. Not done: `EVT_USBSTORE_IN` (163) means a USB stick on the reader (OTG), not a computer, so there is no prompt on plugging in. Test: `tools/crossplay/headless/nativeapp_test.lua`. |
| One table of what each reader can do, instead of model checks in every plugin | `crossplay_device.lua` (CrossPlay 0.4): `Caps.has(name, Device)` and `Caps.value(name, Device)` answer by meaning (`power_is_menu`, `manual_wifi_only`, `native_wifi_menu`, `touch_hold_ms`, `disable_wipe_anim`, `supports_guarded_boot`, `gsensor_sync`, `kinda_lock_overlay_off` and so on). Two layers: every PocketBook (`Device:isPocketBook()`: Wi-Fi saver, quiet sync, light probe, the PocketBook menus), then one profile per model string over it; only the Verta's is defined. A reader that is neither gets nothing, so it behaves as stock KOReader. The plugins (buttonshortcuts, Kinda glue, Bookshelf tweaks, native Wi-Fi, touch, quiet sync, Wi-Fi saver, light, devhome) ask for the capability, never for the model; buttonshortcuts treats every capability as off and logs once when CrossPlay is missing. A new model (the Verta Color, a PocketBook Q) is one profile, once its model string is known from the "CrossPlay DEVICE" line each start logs. Test, with a guard that no plugin code names the model: `tools/crossplay/device/run_test.sh`. |
| The firmware holding the brightness is told, not only logged | `crossplay_light.lua`: when the firmware keeps its level (or warmth) through 3 changes in a row, at the end of the drag, CrossPlay says why once per start and offers PocketBook's light settings (or control panel, or its desktop). `hw_is_frontlight_auto()` (where libinkview has it) is logged with the light inventory and used for the wording. The Verta's log of Dec 11 to 14 shows no held changes in 183 and no automatic-light key in `global.cfg`, so nothing is written there. Test: `tools/crossplay/light/run_test.sh`. |
| Front light, warmth and brightness toasts clear by themselves (Dec 14) | `crossplay_light.lua` (`installToasts`, class-wide on KOReader's `Notification`, called from `main.lua` at start): on a PocketBook KOReader turns InkView's auto-standby on and InkView suspends the CPU about 2 s after the last touch, which stops UIManager's clock; the auto-standby plugin holds that back for only 1 s (not at all at 60 % battery or less), less than a toast's 2 s, so the toast's close timer waited for the next touch ("stays until I press the screen or change the page"). A toast with a timeout now holds standby (`UIManager:preventStandby` when shown, `allowStandby` once when closed) and its closing strip is still repainted in `flashui`, which on this driver is the same InkView `PartialUpdate` as `ui` (only `full` calls `FullUpdate`), so the old fix alone never flashed anything. Not yet tried on the Verta; `InfoMessage` boxes with a timeout (2 to 4 s) have the same exposure and are not covered. Test: `tools/crossplay/light/run_toast_e2e.sh` (the suspend is a model: the one thing a desktop cannot show). |
| X4 Pro reading time in KOReader's statistics | `crossplay_x4stats.lua`: on a Wi-Fi connect in the library (at most every 30 min), by hand (Tools > CrossPlay > Bring in reading time from the X4), and on closing a book when some X4 books wait and the statistics know a book more than at the last import (`onCloseDocument`; test: `tools/crossplay/x4stats/run_close_e2e.sh`). |
| One Reading Stats screen, whatever way statistics are asked for | `crossplay_stats.lua` and the shelf plugin's `shelf/items/readingstats/` (`core.lua` the figures, `db.lua` the reads of KOReader's `statistics.sqlite3`, `screen.lua` the screen). There used to be seven screens: KOReader's own five (Current book, Reading progress, Time range, Calendar view, Today's timeline), Kinda's Reading stats, and this app's week chart; which one came up depended on where it was asked for. Now there is one, with four tabs: **Overview** (today, this week, the streak, minutes a day for two weeks, the book being read with the time left at its own pace, this month, this year, all time), **Calendar** (a month at a time, days shaded by time; a tap on a day opens its hours and its books), **Books** (everything read, the one read last first; a tap on one opens that book inside the tab: progress, time read and left, pages, pace, days, dates, its own two weeks, with "All books" back to the list and arrows to the next and the previous book; until 0.5.4 that was a tab of its own called Book, beside Books) and **Totals** (today to all time in one table, records, the hours of the day; a tap on a row opens that period inside the tab: time, days read, daily average and best day, a bar for each day of a week or a month and each month of a year or of all time, what was read in it with the time each took, and "All periods" back to the table with arrows to the next and the previous period; a bar opens that day or month in the Calendar; a day's titles and a period's are listed longest read first, and when they do not all fit the last line ("Show 2 more · 16 min") turns the list's page; the Overview's week, month, year and all-time cards open the same pages). The page buttons and a swipe walk through all of it and wrap; in a day they step a day, in a book a book and in a period a period; "Back to the calendar", "All books" or "All periods", the tab itself or a Back key leaves a day for the month, a book for the list and a period for the table, and the X or Home closes the screen in one tap from anywhere. Every way in opens it on the matching tab: KOReader's five show-functions are replaced on the Statistics plugin's class (so its menu rows, its five Dispatcher actions and Bookshelf's streak and Reading calendar, which run those actions, land here; the sleep screen's Reading progress widget is left alone), Kinda's `reading_stats.show` is wrapped (hook `kinda.reading_stats`), and the action "Reading Stats" (`shelf_reading_stats`) is new. Tools > Reading statistics now starts with Reading Stats and keeps KOReader's five under "KOReader's own screens", where each still opens KOReader's own and "Everything opens Reading Stats" (on) turns the sending off. In a book the open book is the one shown, at the reader's own page, and its unwritten minutes are written first. A shelf screen open across a turn of the display is laid out again (`shelf/lib/screen.lua`; it kept the old layout), and asks for the whole display when it opens (from Bookshelf's start menu only the menu's rectangle was refreshed). Small print is near black (`SOFT`): mid grey was unreadable on the panel. Articles are told from books by their author as the statistics hold it (`Core.isArticle`: AMBOSS, or nobody named, which is what News posts carry): they are marked Article in the list, and what was finished this year is counted apart ("1 book, 5 articles finished"; the year card says the books alone where both do not fit). Tests: `tools/crossplay/shelf/tests/readingstats_core_test.lua` (278), `readingstats_ui_test.lua` (141, every tab in both orientations) and `tools/crossplay/statsone/run_e2e.sh` (61, with the pinned Kinda and Bookshelf, in the library and in a book; `STATSONE_MUTANT=nohook` must fail its 12 hook checks and nothing else). |
| Lighting and rotation from the corner (the X4's double-click habit) | `crossplay_corner.lua`: in a book, one tap on the bottom-right corner, or on the right third of the status bar, opens the rotation menu (90° CCW, Invert, 90° CW) at the finger; two taps turn night mode on or off. The rest of the bar still cycles. Switch: Tools > CrossPlay > Corner shortcuts in a book (on). |
| One input router instead of one `UIManager.sendEvent` wrapper per plugin (CrossPlay 0.4) | `crossplay_input.lua`: the only wrapper on `UIManager.sendEvent`; each part registers a stage and every touch, key and other event meets the stages in the same fixed order, whatever the load order of the plugins: 1 `lock` (the in-KOReader lock of direct boot, `verta_lock.lua`), 2 `power` (the power key as sleep), 3 `window` (input while the firmware's own window covers KOReader, `crossplay_nativeapp.lua`: dropped, logged once per window), 4 `corners` (the library's top corners, `crossplay_corner.lua`), 5 `keys` (button shortcuts). The first stage that consumes the event ends the chain; the sleep trace is an observer that sees events after the lock and never consumes; a stage that raises an error is logged once and skipped, except the lock, which eats the event while locked (fails closed). Without CrossPlay, ButtonShortcuts keeps one wrapper of its own with the same order. Log: `CrossPlay INPUT chain: lock > power > window > corners > keys (registered: ...)`. Bug it fixes: the corner wrapper was installed after ButtonShortcuts's, so it was the outer one and saw taps before the lock; the lock's sleep screen pushes no widget, so the library still counted as on top, and a tap in the top left corner on the locked screen toggled the front light (top right: opened the rotation menu) and never reached the lock. Corner taps now also reset the lock's idle timer. Test: `tools/crossplay/input/run_test.sh` (logic: fixed order under all 120 registration orders, consumption, observers, error isolation, one wrapper) and `tools/crossplay/headless/input_router_test.lua` (real KOReader with both plugins: the repro on the locked screen, which fails on the old code, wake, idle reset, fail closed, window stage). |
| Temporary files | `crossplay_tmp.lua`: everything temporary goes in `<data>/cache/crossplay/`, never `<data>/cache/` itself, whose files KOReader's document cache snapshots and sorts on every book close (a file deleted in between made closing a book fail). |
| Colemak on-screen keyboard | `colemak` plugin: a Colemak layout in the keyboard layout list. |
| HOOPS, RSS, with REFRESH, due-first order, the 45 s budget and SKIP (firmware 2.1.0-ble.29) | KOReader's News downloader, preloaded by the setup file with the HOOPS feeds, driven by `crossplay_news.lua`: Tools > CrossPlay > Refresh news (feeds due) and Refresh all news (also dispatcher actions), longest-unread first, 45 s per feed behind the download meter with Skip and Stop, whole posts kept from a cut feed. See "Download meter and news" below. |
| Download meter and its log lines (firmware 2.1.0-ble.29/30) | `crossplay_meter.lua` and `crossplay_meterui.lua`: a box with bytes, speed, time left and a bar on Sync Books, the updater, news and the shelf apps; `CrossPlay NET` lines in the device log. |
| Audiobooks with BookBridge position sync | Third-party [Audiobook Read-Along](https://github.com/stradichenko/audiobook.koplugin) (pinned in `tools/crossplay/thirdparty.txt`, added to the full package only; it updates itself): browse Audiobookshelf, download, listen over Bluetooth, sync your place with Audiobookshelf. BookBridge then moves the ebook to the same sentence, and back. The Verta has no speaker: pair headphones first. |
| Games folder (25 games) and Apps folder (AMBOSS, Study, Hacker News, xkcd, Instapaper, Wallpapers, Wikipedia packs, Calculator, Notes, Reading Stats) | `shelf` plugin: Tools > Games and Tools > Apps, also as dispatcher actions for a button or gesture. See "Games and apps" below. |
| AMBOSS study reader and Glimpse image zoom | `amboss` plugin + third-party [Glimpse](https://github.com/Fank1/glimpse) (`v1.6.0`, `ota`): a registered Bookshelf shelf source (`AMBOSS` tab: `Continue`, `This week`, `Courses & blocks`, `Review`, `All`) excluded from regular book tabs, `amboss://` cross-article and commit-before-reveal links, `Send to Anki` on text selection, companion style tweaks (`High-yield only`, two-level `Cloze`, `Hide recall stops`, `Clean self-test`), read-only `.sdr` highlight return sync on book close, and StarDict medical dictionary installer. |
| A dictionary for every book; AMBOSS Medical Terms only in medical books | `crossplay_dict.lua` (CrossPlay 0.4.x). **Scope:** the AMBOSS dictionary (any dictionary whose name starts with "AMBOSS", bookname `AMBOSS Medical Terms`) answers only in a book inside `<books folder>/AMBOSS` (`amboss_store` `isAmbossPath`) or with a tag containing "medic" in the book's Keywords (the EPUB's `dc:subject` values, one per line: Medical, Medicine, Biomedical, Paramedic; "Comedic" is not one). The decision is made per book at every lookup, and logged once per open (`CrossPlay DICT: AMBOSS on (tag Medicine)`, `on (AMBOSS book)`, `off (no medical tag)`). It hooks `ReaderDictionary:rawSdcv` on the open book's own instance (`onReaderReady`): the names handed to sdcv lose AMBOSS, and an AMBOSS answer to a lookup with no names (every dictionary) is dropped. Nothing is saved: not `dicts_disabled`, not the book's `disabled_dicts`, and `enabled_dict_names` is left alone because dictionary presets are built from it and loading one writes the global `dicts_disabled` (editing it would turn AMBOSS off everywhere). The library, with no book open, still shows every dictionary. **General dictionary:** the Verta had only AMBOSS's. English-English Wiktionary (KOReader's own list, `ui/data/dictionaries.lua`; 462,079 headwords and 394,031 inflected forms; CC BY-SA 3.0 and GFDL; 21.8 MB download, 31 MB installed) is fetched once from its own address (github.com/Vuizur/Wiktionary-Dictionaries) through the download meter, with no login headers, against the pinned size and sha256 (a changed file is refused; update the pin in `crossplay_dict.lua` when KOReader's list moves), unpacked into `<data>/data/dict/English-English Wiktionary` and checked (`.ifo` bookname, `.idx` size, `.dict`). ReaderDictionary's cached list is reset and the open reader's and library's own lists rebuilt (plugin buttons kept), so it answers without a restart. Only inside a sync the user started: Sync everything's `dictionary` stage (after news, before the log; "Sync everything includes"), Sync books by hand, or Tools > CrossPlay > Sync just one > Get the English dictionary; never on Wi-Fi connecting or in the automatic Sync books. Once: recorded in the `crossplay` setting `dict_general`; a reader that already has a non-AMBOSS dictionary of its own is left alone. Not in `crossplay-plugins.zip`. Tests: `headless/dict_scope_test.lua` (plain novel, "Comedic" novel, medical-tagged book, AMBOSS book, library), `headless/dict_fetch_test.lua` (stubbed network: never on its own, refusal, wrong and damaged archives, Sync books, the row, in a book, once), and the dictionary stage inside `headless/sync_all_test.lua`; fixtures in `tools/crossplay/dict/fixtures.lua`. **A held term opens the dictionary:** KOReader's word under the finger ends at a hyphen, so "HLA-A3" needed a drag, and a drag got the highlight menu. `crossplay_wordhold.lua`: a hold on either half (or the hyphen) selects and looks up the whole term when a dictionary of the book has it (one exact sdcv question, only for hyphenated terms; inside the term's own paragraph or list item, through links); otherwise the held word as before. A drag that stays inside one word opens the dictionary too; two words or more get the menu. KOReader's "Dictionary on single word selection" and its very long press still decide. `crossplay_reader_ux.lua` rev 2 takes back the 1.3 s very-long-press interval that 0.5.0 wrote on the Verta (KOReader's 3 s applies; a value the reader set himself is kept). Test: `headless/word_hold_test.lua` (41: the settings step, the timer, both controls on stock KOReader, each half, a term half inside a link, the paragraph before never read in). |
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

## Core fixes

`plugins/crossplay.koplugin/core/fixes.txt` lists the KOReader core files this fork has fixed, one line each:
module, path, and the sha256 of upstream's file the fix was made from. The fix itself is an ordinary commit to
the file at its own path; what travels is its diff against upstream (`core/diffs/<path>.diff`).

| Fix | File | What it replaces |
| --- | --- | --- |
| Picking a QuickMenu position crashed KOReader (item 66, Verta Dec 13; upstream since `0d5a272`, #15640, still on master Dec 14) | `frontend/dispatcher.lua` | `Dispatcher:addSubMenu` built the six position rows with `local actions = location[settings]` taken when the menu was built. For a gesture or button with no action yet that is nil, and after the first action every row threw (`util.lua` "attempt to index local 'q'"); after "Nothing" replaced the table, a row wrote to the old one and the choice was lost. The rows now read `location[settings]` when used. Test: `tools/crossplay/headless/dispatcher_quickmenu_test.lua` (upstream's file, loaded beside it, must still fail). |
| The firmware's Wi-Fi menu is not a sleep (2026-12-14) | `frontend/device/pocketbook/device.lua` | `NetConnect()` blocks while the firmware runs its network UI over KOReader, and the hide/show events of that UI arrive afterwards. Upstream's driver turns them into Suspend and Resume. The driver now expects them around its own `NetConnect()` call (from the call until 2 s after the event loop runs again) and, when KOReader is in front again by then (`IsTaskActive`), does not suspend; the screen gets one flashing refresh. One log line per such event: `PocketBook: hide event after NetConnect, ...`. The sleep half of `crossplay_nativewifi.lua` (its 6 s window) stays as a net until this has run on a Verta; its rotation half is not replaced. |

How a fix reaches a reader, without a compiler and without touching KOReader's folders:

1. `tools/crossplay/core/update_fixes.sh` writes each fix's diff (git diff of upstream's file at the merge base to
   the fork's file, with enough context that every block, a hunk's context and removed lines, is in upstream's
   file exactly once) and the sha256 column. Run it after changing a fixed file, after a rebase, or for a new line.
2. A package is built: `tools/crossplay/core/stage.sh` puts the diffs in the crossplay plugin. Given an unpacked
   upstream KOReader (the release's newest nightly; the headless runner's cached one) it applies each diff the
   way a reader does (`tools/crossplay/core/blocks.lua`, which runs the plugin's own loader) and stops the build
   (exit 3) when one does not apply, or when upstream's file is the fix's base and the result is not the fork's
   file byte for byte (a stale diff). An upstream edit elsewhere in the file is fine.
3. KOReader runs its user patches before it loads the device driver. `patches/1-crossplay-core.lua` (in the
   full package; on an updated reader the plugin puts it there, and KOReader restarts once, a single time) runs
   `core/loader.lua`.
4. The loader reads KOReader's own file and applies the fix's blocks: only when every block is in it exactly
   once. The result is registered under KOReader's own file name (`package.preload`, so tracebacks show the real
   file), and `require` hands out the fixed code. Otherwise KOReader's file is used and the log says why. Each
   start logs one `CrossPlay CORE <module>: ...` line per fix (`the fixed file is in use (N blocks)`, with "on a
   newer KOReader file" when upstream's file has moved on since the fix's base).

So an upstream update (Tools > Update) cannot revert a fix, a fix is never applied to code it was not made for
(each block is matched in full, context included), and an upstream edit elsewhere in the same file leaves it
working; until item 67 (Dec 14) a fix was a whole file and switched itself off at any upstream change, which
ruled out busy files such as `dispatcher.lua`. To switch all of it off by hand: KOReader's Patch management, or
delete `patches/1-crossplay-core.lua`; the plugin leaves a patch file switched off there off.

Other patch files the plugin keeps (`crossplay_core.lua`, `Core.PATCHES`): `patches/8-crossplay-exit.lua` stops
CrossPlay's background jobs at KOReader's before-exit stage (item 68). A CrossPlay patch file an older version put
there and this one no longer carries is removed at start (KOReader runs every file in `patches/`, and an update
only adds files); only files named `N-crossplay-*.lua` that carry the plugin's mark line are ever removed.

Rules for this tier:

- Only bugs, and only where the bug is. No features, no fork-only switches: each fix should be a pull request
  upstream would take as it is. When upstream has it, remove the line from `fixes.txt` and delete the plugin
  workaround it replaced.
- One fix, one commit that touches only upstream's file. After a rebase onto a newer upstream, or a new line:
  `tools/crossplay/core/update_fixes.sh`.
- Every fix has a test that runs the real file, and that upstream's file fails.
- The loader covers modules `require` finds (`frontend/`). Upstream's plugins (`plugins/kosync.koplugin`, ...)
  are loaded by path and are not covered.

Tests: `tools/crossplay/core/run_test.sh` (loader and plugin rules; staging, where an edit elsewhere in a fixed file
must still stage and an edit inside a block, a fix already upstream and a stale diff must stop it; each fix against
upstream's newest master, for information; the driver fix run on the real `device.lua` with InkView stubbed, where
upstream's file and four broken variants of the fix must fail), `tools/crossplay/headless/dispatcher_quickmenu_test.lua`,
`tools/crossplay/core/run_e2e.sh SHOTS` (headless, three starts: patch file installed and one restart, the fixed
driver handed out by `require`, no second restart) and `tools/crossplay/core/run_update_e2e.sh SHOTS [TAG]` (the
previous release's plugins and its own updater install a bundle built from this tree).

Next in this tier (each is worked around in a plugin today; none is done):

| In KOReader | Worked around in |
| --- | --- |
| `PocketBook:suspend()` sends `REQ_KEYLOCK`, which goes unanswered without the PocketBook desktop | `buttonshortcuts.koplugin/verta_lock.lua` |
| The firmware's orientation event after its Wi-Fi menu and at wake turns the page | `buttonshortcuts` (`Core.watchSensor`), the rotation half of `crossplay_nativewifi.lua` |
| `NetConnect()` blocks the reader for seconds on every automatic Wi-Fi turn-on | `crossplay_quietsync.lua` |
| The driver has no `getNetworkInterfaceName`, and pings `NetMgrPing` every 30 s while Wi-Fi is on | `crossplay_wifisaver.lua` |
| Setting the front-light level does not move it on firmware 6.12 | `crossplay_light.lua` (logs only) |

Not covered by this tier as built, and still done from plugins: Progress sync only exists inside a book
(`is_doc_only`), Dispatcher keeps its action table local (`buttonshortcuts` reads it through `debug.getupvalue`),
and the dictionary list is cached in a local (`amboss_store.lua` clears it the same way). Those want a small
hook upstream rather than a fix.

Open: one button for everything. KOReader's own files still come through Tools > Update, so a reader can take
a nightly this fork was never tested with. The plan is for Check for CrossPlay updates to bring a pinned,
tested upstream nightly as well, once this tier has run on the Verta.

## Working on it

- Edit and test plugins headless: `tools/crossplay/headless/run.sh TEST.lua [SHOTS]` downloads the newest
  upstream linux nightly (same Lua frontend as the device build), loads the plugins in
  `tools/crossplay/plugins.txt` and the core fixes as a reader would, runs KOReader at 1072x1448 under `Xvfb`,
  and runs TEST.lua inside it. It never links a plugin over a real folder already in the test home: the
  updater's cleanup follows links, and a link inside an older release's folder once emptied the source tree.
  `tools/crossplay/headless/smoke.lua` is the check the release workflow runs before publishing.
- Release: bump `plugins/crossplay.koplugin/crossplay_version.lua`, add `tools/crossplay/notes/<version>.md`,
  then tag `crossplay-v<version>` and push the tag. `.github/workflows/crossplay-release.yml` builds
  `crossplay-plugins.zip` and the full package and publishes them with `SHA256SUMS`.
- Upstream's own workflows are disabled on this fork.