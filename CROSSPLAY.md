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
| HOOPS, RSS, Hacker News, xkcd | KOReader's News downloader, preloaded by the setup file with the HOOPS feeds. |
| Reading Stats, Notes, Wikipedia, OPDS catalog, Calibre | Built into KOReader (Statistics, highlights and notes, Wikipedia lookup, OPDS, Calibre wireless). |
| Screen margin 0, fewer full refreshes | Built in (margins down to 0; Screen > Full refresh rate). |
| Games, Study (FSRS), offline Wikipedia packs, Weather on the sleep screen | Not ported. |

## Working on it

- Edit and test plugins headless: `tools/crossplay/headless/run.sh TEST.lua [SHOTS]` downloads the newest
  upstream linux nightly (same Lua frontend as the device build), loads the plugins in
  `tools/crossplay/plugins.txt`, runs KOReader at 1072x1448 under `Xvfb`, and runs TEST.lua inside it.
  `tools/crossplay/headless/smoke.lua` is the check the release workflow runs before publishing.
- Release: bump `plugins/crossplay.koplugin/crossplay_version.lua`, add `tools/crossplay/notes/<version>.md`,
  then tag `crossplay-v<version>` and push the tag. `.github/workflows/crossplay-release.yml` builds
  `crossplay-plugins.zip` and the full package and publishes them with `SHA256SUMS`.
- Upstream's own workflows are disabled on this fork.
