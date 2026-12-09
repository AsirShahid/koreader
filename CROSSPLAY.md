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
| These plugins | this fork's releases | Tools > CrossPlay > Check for CrossPlay updates |

The plugins are not listed in KOReader's `ota/package.index`, so an upstream update never removes them.

## What carries over from CrossPlay

| CrossPlay on the X4 | Here |
| --- | --- |
| Sync Books (reader-inbox manifest) | `crossplay` plugin: Tools > CrossPlay > Sync books now. Whole library or the Relay app's shelf picks, full-size originals or e-ink editions, an optional check when Wi-Fi connects (asks first, never mid-book). |
| Progress sync, Sync On Sleep, Sync On Book Open | KOReader's Progress sync (kosync) against the same server: pull on open and resume, push on close and suspend. Binary document matching, so BookBridge audiobook positions arrive as XPointers. |
| Check for updates from the fork | Tools > CrossPlay > Check for CrossPlay updates (plugins); KOReader's own updater for the core. |
| Weather app | `weather` plugin (Open-Meteo, no key): now, next 12 hours, 7 days, location search, offline cache. Dispatcher action "Show weather". |
| Power + side-button shortcuts, hold both side keys to refresh | `buttonshortcuts` plugin: actions for holding Home, Menu or either page button, and for both page buttons together (default: full refresh). Includes a key tester. The power button belongs to the PocketBook system, so Power combos are not possible. |
| Colemak on-screen keyboard | `colemak` plugin: a Colemak layout in the keyboard layout list. |
| HOOPS, RSS | KOReader's News downloader, preloaded by the setup file with the HOOPS feeds. |
| Audiobooks with BookBridge position sync | Third-party [Audiobook Read-Along](https://github.com/stradichenko/audiobook.koplugin) (pinned in `tools/crossplay/thirdparty.txt`, added to the full package only; it updates itself): browse Audiobookshelf, download, listen over Bluetooth, sync your place with Audiobookshelf. BookBridge then moves the ebook to the same sentence, and back. The Verta has no speaker: pair headphones first. |
| Games folder (25 games) and Apps folder (Study, Hacker News, xkcd, Instapaper, Wallpapers, Wikipedia packs, Calculator, Notes, Reading Stats) | `shelf` plugin: Tools > Games and Tools > Apps, also as dispatcher actions for a button or gesture. See "Games and apps" below. |
| OPDS catalog, Calibre | Built into KOReader (OPDS, Calibre wireless). |
| Screen margin 0, fewer full refreshes | Built in (margins down to 0; Screen > Full refresh rate). |
| Weather on the sleep screen | Not ported (the Wallpapers app sets the sleep screen image instead). |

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

## Working on it

- Edit and test plugins headless: `tools/crossplay/headless/run.sh TEST.lua [SHOTS]` downloads the newest
  upstream linux nightly (same Lua frontend as the device build), loads the plugins in
  `tools/crossplay/plugins.txt`, runs KOReader at 1072x1448 under `Xvfb`, and runs TEST.lua inside it.
  `tools/crossplay/headless/smoke.lua` is the check the release workflow runs before publishing.
- Release: bump `plugins/crossplay.koplugin/crossplay_version.lua`, add `tools/crossplay/notes/<version>.md`,
  then tag `crossplay-v<version>` and push the tag. `.github/workflows/crossplay-release.yml` builds
  `crossplay-plugins.zip` and the full package and publishes them with `SHA256SUMS`.
- Upstream's own workflows are disabled on this fork.
