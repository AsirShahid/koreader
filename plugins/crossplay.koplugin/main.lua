--[[--
CrossPlay for KOReader.

Brings the CrossPlay firmware's server features to KOReader:
  * Sync Books: download every book on the reader-inbox shelf that is missing from the books folder.
  * A check when Wi-Fi connects (in the library, never mid-book), asking before it downloads.
  * One-time setup from crossplay-setup.lua (progress sync login, OPDS catalog, news feeds, settings).
  * Updates for the fork's plugins from GitHub releases.
  * The device log: KOReader's crash.log goes up to the sync server after a sync (crossplay_devlog).
  * A download meter on every download it makes, and log lines that say why one was slow (crossplay_meter).
  * News (HOOPS) read like the X4 reads it: due feeds first, 45 s each, Skip and Stop (crossplay_news).

Progress sync itself is KOReader's own Progress sync plugin pointed at the same server; the login it
stores is the one Sync Books uses, so there is a single place to sign in.

@module koplugin.crossplay
]]

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local Event = require("ui/event")
local _ = require("gettext")
local T = require("ffi/util").template

local BookSync = require("crossplay_booksync")
local Battery = require("crossplay_battery")
local TouchLog = require("crossplay_touchlog")
local Bg = require("crossplay_bg")
local X4Stats = require("crossplay_x4stats")
local QuietSync = require("crossplay_quietsync")
local WifiSaver = require("crossplay_wifisaver")
local DevLog = require("crossplay_devlog")
local Light = require("crossplay_light")
local Meter = require("crossplay_meter")
local Names = require("crossplay_names")
local MeterUI = require("crossplay_meterui")
local News = require("crossplay_news")
local Setup = require("crossplay_setup")
local Core = require("crossplay_core")
local Updater = require("crossplay_updater")
local VERSION = require("crossplay_version")
local Home = require("crossplay_home")
local Books = require("crossplay_books")
local ReaderUX = require("crossplay_reader_ux")
local ArticleTables = require("crossplay_articletables")
local Hooks = require("crossplay_hooks")
local KindaFix = require("crossplay_kinda")
local NativeWifi = require("crossplay_nativewifi")
local Corner = require("crossplay_corner")
local ShelfTweaks = require("crossplay_shelf_tweaks")
local Touch = require("crossplay_touch")
local Saves = require("crossplay_saves")
local Power = require("crossplay_power")
local Caps = require("crossplay_device")
local ShelfLog = require("crossplay_shelflog")
local SyncAll = require("crossplay_syncall")
local Dictionary = require("crossplay_dict")
local WordHold = require("crossplay_wordhold")
local BookSearch = require("crossplay_search")
local Swipes = require("crossplay_swipes")
local BookMarks = require("crossplay_bookmarks")
local OneStats = require("crossplay_stats")
local StatsMerge = require("crossplay_statsmerge")
local Reindex = require("crossplay_reindex")

-- Home-screen defaults (crossplay_home.lua) at load time, before any plugin's init runs: Kinda reads its
-- update-check setting in its own init.
do
    local src = debug.getinfo(1, "S").source or ""
    local plugins_dir = src:match("^@(.*)/[^/]+%.koplugin/main%.lua$")
    if plugins_dir then
        local ok, err = pcall(Home.applyDefaults, plugins_dir)
        if not ok then logger.warn("CrossPlay HOME defaults failed:", err) end
    end
    -- Recently read lists books only: HOOPS / RSS posts opened earlier leave the history (crossplay_books.lua).
    local okh, errh = pcall(Books.cleanHistory)
    if not okh then logger.warn("CrossPlay BOOKS history clean failed:", errh) end
end

local function defaultBooksDir()
    local Device = require("device")
    local home = Device.home_dir or G_reader_settings:readSetting("home_dir") or DataStorage:getDataDir()
    return home:gsub("/+$", "") .. "/Books"
end

local DEFAULTS = {
    scope = "all",          -- "all": the whole library; "shelf": the picks made in the Relay app
    originals = true,       -- full-size originals instead of the X4's 1 MiB e-ink editions
    on_wifi = "ask",        -- "ask", "download" or "off": what happens when Wi-Fi connects in the library
    on_wifi_news = false,   -- also run News downloader then
    check_every_hours = 6,
    send_log = true,        -- send KOReader's log to the sync server after syncs (PUT /inbox/log)
    corner_shortcuts = true, -- bottom-right in a book: one tap the status bar's own, two taps night mode; the library's top corners (crossplay_corner.lua)
}

-- The log goes up at most this often from the Wi-Fi trigger; Sync Books and the menu send at once.
local LOG_EVERY_S = 30 * 60

local CrossPlay = WidgetContainer:extend{
    name = "crossplay",
    is_doc_only = false,
}

function CrossPlay:init()
    local start_log -- the start line, written at the end of init once every hook has reported (below)
    Hooks.plugins_dir = self:pluginsDir()
    self.settings = G_reader_settings:readSetting("crossplay") or {}
    for k, v in pairs(DEFAULTS) do
        if self.settings[k] == nil then self.settings[k] = v end
    end
    if not self.settings.books_dir then self.settings.books_dir = defaultBooksDir() end
    -- Apply a setup file now, synchronously: KOReader broadcasts NetworkConnected on the next tick
    -- when Wi-Fi is already up, and the Wi-Fi check must see the configured settings, not defaults.
    if Setup.pending() and not CrossPlay.setup_checked then
        CrossPlay.setup_checked = true
        self:runSetup()
    end
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    -- Background workers an earlier start left running (it crashed before its exit stage): stop them first.
    if not CrossPlay.bg_reaped then
        CrossPlay.bg_reaped = true
        local okb, errb = pcall(function() require("crossplay_bg").reapStale() end)
        if not okb then logger.warn("CrossPlay BG: could not look for workers left running:", errb) end
    end
    -- Core fixes (crossplay_core.lua): KOReader's patch hook loads the fork's fixes to its core files before the
    -- driver starts. Keep the patch files in place; the first time it arrives, KOReader restarts once to bring them in.
    if not CrossPlay.core_checked then
        CrossPlay.core_checked = true
        local okc, errc = pcall(Core.check, self.path, self.settings, function()
            self:save()
            G_reader_settings:flush()
        end, function()
            CrossPlay.core_restart_pending = true -- (what this start still has to show waits for the next one)
            UIManager:scheduleIn(1.5, function()
                UIManager:show(InfoMessage:new{
                    text = _("CrossPlay is finishing its update. KOReader restarts once."),
                    timeout = 4,
                })
                UIManager:scheduleIn(2.5, function() UIManager:restartKOReader() end)
            end)
        end)
        if not okc then logger.warn("CrossPlay CORE check failed:", errc) end
    end
    -- A Sync & update that ended in the update's restart: its summary, now that KOReader is back (crossplay_syncall.lua).
    if not CrossPlay.carry_checked then
        CrossPlay.carry_checked = true
        local oka, erra = pcall(SyncAll.afterRestart, self, { restart_pending = CrossPlay.core_restart_pending })
        if not oka then logger.warn("CrossPlay SYNCALL: the summary from before the restart could not be shown:", erra) end
    end
    -- What this reader needs, once per start (crossplay_device.lua).
    if not CrossPlay.device_logged then
        CrossPlay.device_logged = true
        logger.info(Caps.describe(require("device")))
    end
    -- Kobo Libra Colour: the Wi-Fi fix goes back after an update, the boot log joins this one, and a KOReader
    -- that runs for 5 minutes counts as a good start (crossplay_autostart.lua).
    if Caps.has("kobo_autostart", require("device")) then
        local oka, erra = pcall(function()
            require("crossplay_autostart").start(self.settings, function(s, fn) UIManager:scheduleIn(s, fn) end)
        end)
        if not oka then logger.warn("CrossPlay AUTOSTART start failed:", erra) end
    end
    -- Kinda's Before you go: the X goes home once the book is marked finished (crossplay_books.lua).
    pcall(Books.installBeforeYouGo)
    -- Kinda's control centre: opening it with a swipe down no longer sets the brightness slider (crossplay_kinda.lua).
    pcall(KindaFix.installControlCentre)
    -- Kinda's "one layout for every book" must not drop a font size, spacing, margin or boldness changed while
    -- reading (crossplay_kinda.lua installLayoutKeep).
    pcall(KindaFix.installLayoutKeep)
    -- Kinda's Settings list gets CrossPlay as its first row (crossplay_kinda.lua).
    pcall(KindaFix.installSettingsRow)
    pcall(KindaFix.installHomeUnderApps)
    -- Kinda's time/date/quote over the sleep screen: off on the Verta while never set (crossplay_kinda.lua).
    pcall(KindaFix.installLockScreenDefault, require("device"))
    -- Kinda 2.7.0+ opens every book in the Library's rotation; on the Verta each book keeps its own (crossplay_kinda.lua).
    pcall(KindaFix.installBookRotationKeep)
    -- Kinda's bottom-fifth swipe/pan zones: leave the left/right edges for brightness and warmth (crossplay_kinda.lua).
    pcall(KindaFix.installReaderSwipeZones)
    -- Kinda's reading toolbar counts pages as the status bar does: a hidden glossary after an article is not part of it
    -- (crossplay_kinda.lua installToolbarFlow).
    pcall(KindaFix.installToolbarFlow)
    -- Verta reading UX defaults (partial rerender off, gesture-anchored highlights; a held word opens the dictionary;
    -- a swipe right goes back after a link).
    pcall(ReaderUX.install, require("device"))
    pcall(ReaderUX.installOpensAsHeld, require("device"))
    pcall(ReaderUX.installRenderModeRepair)
    if self.ui.name ~= "ReaderUI" then
        ReaderUX.screen_seen = true
        if not CrossPlay.layout_logged then
            CrossPlay.layout_logged = true
            pcall(function() logger.info(ReaderUX.layoutLine()) end)
        end
    end
    -- A table in an AMBOSS or Rads article is laid out as blocks, so no line is cut at a page break
    -- (crossplay_articletables.lua).
    pcall(ArticleTables.install)
    -- One Reading Stats screen: KOReader's five statistics screens, Kinda's Reading stats and Bookshelf's streak
    -- and calendar all open it (crossplay_stats.lua).
    pcall(OneStats.install, self, UIManager)
    -- One book, one statistics entry: entries a replaced file split off are folded together, once a start, a few
    -- seconds in (crossplay_statsmerge.lua).
    if not CrossPlay.stats_merge_scheduled then
        CrossPlay.stats_merge_scheduled = true
        UIManager:scheduleIn(4, function()
            local okm, errm = pcall(StatsMerge.sweep)
            if not okm then logger.warn("CrossPlay STATS merge failed:", errm) end
        end)
    end
    -- Books Sync wrote that KOReader has not read yet (a read cut short, a restart straight after a sync, or an
    -- older version's sync): queued and read in the background, so every series shelf is whole (crossplay_reindex.lua).
    -- Only where Sync Books has run: the sweep is for the books it wrote, and books_dir defaults to <home>/Books.
    if not CrossPlay.reindex_scheduled and self.settings.last_sync then
        CrossPlay.reindex_scheduled = true
        UIManager:scheduleIn(8, function()
            local env = self:reindexEnv()
            if not env then return end
            local okr, errr = pcall(Reindex.sweep, env)
            if not okr then logger.warn("CrossPlay REINDEX: start sweep failed:", errr) end
        end)
    end
    -- The Kinda settings CrossPlay writes still exist (crossplay_kinda.lua), and the hooks whose target loads
    -- later (Bookshelf's start menu, the caches the book sync drops) are waiting until it does (crossplay_hooks.lua).
    pcall(KindaFix.probeSettings)
    pcall(Hooks.probeLazy)
    -- PocketBook's own Wi-Fi menu is not a sleep and not a turn of the reader (crossplay_nativewifi.lua).
    NativeWifi.install(require("device"), NetworkMgr)
    pcall(WifiSaver.install, require("device"), NetworkMgr)
    -- Every request: a server's name is looked up once while Wi-Fi is up and its address kept, an address that
    -- answers is tried before one that does not, and a name question that gets no answer is repeated after 1 s
    -- instead of 5 (crossplay_names.lua; small requests took 4 to 12 s for their connection).
    Names.enabled = self.settings.fast_connect ~= false
    if Names.enabled then
        local okn, errn = pcall(Names.install)
        if not okn then logger.warn("CrossPlay DNS: could not be put in place:", errn) end
    end
    pcall(Power.installAutoStandby, require("device"))
    pcall(Power.installAudiobookOnDemand, require("device"), self.path)
    -- PocketBook's own control panel, light settings and Bluetooth from CrossPlay, under the same rules
    -- (crossplay_nativeapp.lua); and the light probe tells the reader when the firmware holds the level.
    pcall(function() require("crossplay_nativeapp").install(require("device")) end)
    if Light.onHeld == nil then
        Light.onHeld = function(kind, info) CrossPlay.lightHeld(kind, info) end
    end
    -- Bookshelf on the Verta: start menu in one refresh, no "Closing book..." box (crossplay_shelf_tweaks.lua).
    pcall(ShelfTweaks.install, require("device"))
    -- Leaving a book read in another orientation: the shelf takes that orientation so the book parks
    -- instead of closing (crossplay_shelf_tweaks.lua).
    pcall(ShelfTweaks.installPark, require("device"))
    pcall(ShelfTweaks.installCloseKeepsRotation, require("device"))
    pcall(ShelfTweaks.installHomeIsShelf)
    -- Bookshelf's start menu opens on its first page, not its last (crossplay_shelf_tweaks.lua).
    pcall(ShelfTweaks.installStartMenuFirstPage, require("device"))
    -- Bookshelf's start menu: one at a time, and one closed before it was drawn is not taken for a crash, so its
    -- modules are not switched off ("Reading stats (disabled - tap to retry)") after two quick taps
    -- (crossplay_shelf_tweaks.lua).
    pcall(ShelfTweaks.installStartMenuMark)
    -- One tap on a book in a Bookshelf list opens it; covers keep preview-then-open (crossplay_shelf_tweaks.lua).
    pcall(ShelfTweaks.installListTapOpens, require("device"))
    -- The Kobo gets the Verta's home screen, shelves and menu side, once (crossplay_kobosetup.lua). A few seconds in:
    -- AMBOSS adds its own shelves first.
    if not CrossPlay.kobosetup_scheduled and self.ui.name ~= "ReaderUI" then
        CrossPlay.kobosetup_scheduled = true
        local KoboSetup = require("crossplay_kobosetup")
        -- On their own: the setup below has already run on his Libra.
        pcall(KoboSetup.articles, require("device"))
        local oks, errs = pcall(KoboSetup.screen, require("device"))
        if not oks then logger.warn("CrossPlay KOBO setup, screen:", errs) end
        if KoboSetup.applies(require("device")) then
            UIManager:scheduleIn(5, function()
                local okk, _done, restart = pcall(KoboSetup.run, require("device"), self:pluginsDir())
                if not okk then logger.warn("CrossPlay KOBO setup failed:", _done) end
                if okk and restart and not CrossPlay.core_restart_pending then
                    UIManager:askForRestart(_("The home screen is now Bookshelf with Kinda's reading menus, as on your Verta. It shows after a restart."))
                end
            end)
        end
    end
    -- A steady tap on the Verta passed KOReader's 500 ms hold line and opened the shelf editor or a book's
    -- details (crossplay_touch.lua). 900 ms, once, before any viewer reads it.
    pcall(Touch.install, require("device"))
    -- The reading place is written once a minute, not once every 15 (crossplay_saves.lua): a crash then costs a
    -- page or two instead of ten.
    pcall(Saves.install, require("device"))
    -- The library's top corners: front light and the rotation menu (crossplay_corner.lua). Only outside a
    -- book: in a book the bottom-right corner is the reader's own target.
    if self.settings.corner_shortcuts ~= false and self.ui.name ~= "ReaderUI" then
        pcall(Corner.installLibrary, self.ui)
    end
    -- The library's front-light taps say the level too, as in a book (crossplay_light.lua).
    if self.ui.name ~= "ReaderUI" then
        local ui = self.ui
        UIManager:nextTick(function() pcall(Light.installNotices, ui) end)
    end
    -- PocketBook: log what the firmware reports for each front-light change (see crossplay_light.lua).
    pcall(Light.install, require("device"))
    -- The light's edge slides and the control centre over Reading Stats, the other apps and full-screen lists
    -- (crossplay_screenlight.lua).
    pcall(function() require("crossplay_screenlight").install(require("device")) end)
    -- A picture opened full screen in an AMBOSS or Rads article gets a bright, white light (crossplay_picturelight.lua).
    pcall(function() require("crossplay_picturelight").install(require("device")) end)
    -- Toasts (front light, warmth, brightness) clear by themselves: standby is held while one is up (crossplay_light.lua).
    pcall(Light.installToasts, require("device"))
    -- Regional flash: monochrome PocketBook "flashui" uses PartialUpdateHQ instead of PartialUpdate.
    pcall(Light.installRegionalFlash, require("device"))
    -- One line per start, as the X4's BOOT line: which build this log came from, and the memory it had.
    if not CrossPlay.start_logged then
        CrossPlay.start_logged = true
        if self:devhomeAvailable() then self:devhome().startup() end
        CrossPlay.started_at = os.time()
        local Device = require("device")
        local mem = ""
        local fh = io.open("/proc/meminfo", "r")
        if fh then
            local text = fh:read("*a") or ""
            fh:close()
            mem = (text:match("MemAvailable:%s*(%d+)") or "?") .. " kB available"
        end
        -- The keyboard in use, and whether the Colemak layout registered (both settable only in KOReader's keyboard).
        local kb = tostring(G_reader_settings:readSetting("keyboard_layout") or "default")
        local ok_vk, VK = pcall(require, "ui/widget/virtualkeyboard")
        local colemak = ok_vk and VK.lang_to_keyboard_layout and VK.lang_to_keyboard_layout.colemak and "registered" or "missing"
        -- Written at the end of init, so "hooks=" says how every hook attempt of this start went.
        start_log = function()
            local okv, versions = pcall(Hooks.versions)
            logger.info(string.format("CrossPlay: start plugins=%s koreader=%s model=%s %s keyboard=%s colemak=%s thirdparty=%s %s", VERSION,
                require("version"):getCurrentRevision() or "?", tostring(Device.model), mem, kb, colemak,
                okv and versions or "unknown", Hooks.summary()))
            self:noteBattery("start")
            self:touchLogBegin("start")
        end
    end
    -- The library opening (at start, or after closing a book with Wi-Fi still on) is a quiet moment.
    if not self.ui.document then
        self:scheduleLogUpload()
        local okf, errf = pcall(Books.installBookshelfFallback)
        if not okf then
            logger.warn("CrossPlay BOOKS current book fallback failed:", errf)
            Hooks.note("bookshelf.image_fallback", "skipped", "raised: " .. tostring(errf):sub(1, 100))
        end
        -- Bookshelf as home screen: Games, Apps and CrossPlay in its start menu (once; crossplay_home.lua).
        local okb, errb = pcall(Home.addBookshelfShortcuts)
        if not okb then
            logger.warn("CrossPlay HOME Bookshelf shortcuts failed:", errb)
            Hooks.note("bookshelf.start_menu_shortcuts", "skipped", "raised: " .. tostring(errb):sub(1, 100))
        end
        local okb2, errb2 = pcall(Home.addBookshelfShortcuts2)
        if not okb2 then
            logger.warn("CrossPlay HOME Bookshelf shortcuts (2) failed:", errb2)
            Hooks.note("bookshelf.start_menu_shortcuts_2", "skipped", "raised: " .. tostring(errb2):sub(1, 100))
        end
        local okb3, errb3 = pcall(Home.addBookshelfShortcuts3)
        if not okb3 then
            logger.warn("CrossPlay HOME Bookshelf shortcuts (3) failed:", errb3)
            Hooks.note("bookshelf.start_menu_shortcuts_3", "skipped", "raised: " .. tostring(errb3):sub(1, 100))
        end
        local okb4, errb4 = pcall(Home.addBookshelfShortcuts4)
        if not okb4 then
            logger.warn("CrossPlay HOME Bookshelf shortcuts (4) failed:", errb4)
            Hooks.note("bookshelf.start_menu_shortcuts_4", "skipped", "raised: " .. tostring(errb4):sub(1, 100))
        end
        local okb5, errb5 = pcall(Home.addBookshelfShortcuts5)
        if not okb5 then
            logger.warn("CrossPlay HOME Bookshelf shortcuts (5) failed:", errb5)
            Hooks.note("bookshelf.start_menu_shortcuts_5", "skipped", "raised: " .. tostring(errb5):sub(1, 100))
        end
        local okb6, errb6 = pcall(Home.addBookshelfShortcuts6)
        if not okb6 then
            logger.warn("CrossPlay HOME Bookshelf shortcuts (6) failed:", errb6)
            Hooks.note("bookshelf.start_menu_shortcuts_6", "skipped", "raised: " .. tostring(errb6):sub(1, 100))
        end
    end
    -- What Bookshelf's shelves are set to, once a start, as soon as they can be read (crossplay_shelflog.lua).
    -- Before the start line, so its "hooks=" counts this one too; a later init of this start only looks at the hook.
    if CrossPlay.shelves_logged then
        pcall(Hooks.probe, ShelfLog.HOOK_ID)
    else
        local oks, n = pcall(ShelfLog.log, "start")
        if not oks then
            logger.warn("CrossPlay SHELVES could not be written:", n)
            Hooks.note(ShelfLog.HOOK_ID, "skipped", "raised: " .. tostring(n):sub(1, 100))
        elseif (n or 0) > 0 then
            CrossPlay.shelves_logged = true
        end
    end
    if start_log then start_log() end
end

function CrossPlay:save()
    G_reader_settings:saveSetting("crossplay", self.settings)
end

function CrossPlay:onDispatcherRegisterActions()
    -- One tap for every sync (crossplay_syncall.lua); bindable to Hold Home in Button shortcuts.
    Dispatcher:registerAction("crossplay_sync_all", {
        category = "none", event = "CrossPlaySyncAll", title = _("CrossPlay: sync & update now"), general = true,
    })
    Dispatcher:registerAction("crossplay_sync_books", {
        category = "none", event = "CrossPlaySyncBooks", title = _("CrossPlay: sync books"), general = true,
    })
    Dispatcher:registerAction("crossplay_news_refresh", {
        category = "none", event = "CrossPlayNewsRefresh", title = _("CrossPlay: refresh news (feeds due)"), general = true,
    })
    Dispatcher:registerAction("crossplay_send_log", {
        category = "none", event = "CrossPlaySendLog", title = _("CrossPlay: send device log now"), general = true,
    })
    Dispatcher:registerAction("crossplay_check_updates", {
        category = "none", event = "CrossPlayCheckUpdates", title = _("CrossPlay: check for updates"), general = true,
    })
    -- PocketBook's desktop without a restart (crossplay_devhome.lua), for a gesture or a button.
    Dispatcher:registerAction("crossplay_pocketbook_desktop", {
        category = "none", event = "CrossPlayPocketBookDesktop", title = _("CrossPlay: PocketBook desktop (USB, Bluetooth)"), general = true,
    })
    Dispatcher:registerAction("crossplay_news_refresh_all", {
        category = "none", event = "CrossPlayNewsRefreshAll", title = _("CrossPlay: refresh all news"), general = true,
    })
end

--- The progress sync login (KOReader's Progress sync plugin), which the inbox also accepts.
function CrossPlay:getCredentials()
    local s
    if self.ui.kosync and self.ui.kosync.settings then
        s = self.ui.kosync.settings
    else
        s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua"):readSetting("settings") or {}
    end
    if not (s.custom_server and s.username and s.userkey) then
        return nil, _("Sign in to your sync server first: open a book, then Tools > Progress sync > Custom sync server and Login.")
    end
    return {
        server = s.custom_server:gsub("/+$", ""),
        username = s.username,
        userkey = s.userkey,
    }
end

function CrossPlay:runSetup()
    local done, err = Setup.apply(self.settings)
    if not done then
        UIManager:nextTick(function() UIManager:show(InfoMessage:new{ text = err }) end)
        return
    end
    UIManager:nextTick(function() UIManager:show(ConfirmBox:new{
        text = T(_("CrossPlay setup applied: %1.\n\nThe setup file was deleted because it held your login.\n\nRestart KOReader now so every plugin reads the new settings?"),
            table.concat(done, ", ")),
        ok_text = _("Restart"),
        ok_callback = function() UIManager:restartKOReader() end,
    }) end)
end

-- Sync Books ---------------------------------------------------------------

function CrossPlay:bookHashesPath()
    return DataStorage:getSettingsDir() .. "/crossplay_booksync_hashes.lua"
end

function CrossPlay:loadBookHashes()
    local ok, s = pcall(LuaSettings.open, LuaSettings, self:bookHashesPath())
    if not (ok and s) then return {} end
    local h = s:readSetting("hashes")
    return type(h) == "table" and h or {}
end

function CrossPlay:saveBookHashes(hashes)
    if type(hashes) ~= "table" then return end
    BookSync.pruneHashes(hashes)
    local ok, s = pcall(LuaSettings.open, LuaSettings, self:bookHashesPath())
    if not (ok and s) then return end
    s:saveSetting("hashes", hashes)
    s:flush()
end

function CrossPlay:openDocumentPath()
    if self.ui and self.ui.document and self.ui.document.file then
        return self.ui.document.file
    end
    local ReaderUI = package.loaded["apps/reader/readerui"]
    if type(ReaderUI) == "table" and ReaderUI.instance
            and ReaderUI.instance.document and ReaderUI.instance.document.file then
        return ReaderUI.instance.document.file
    end
    return nil
end

--- Drops cached metadata for books replaced in place and triggers re-extraction so Bookshelf and
-- CoverBrowser pick up updated series, title and author tags without restarting KOReader.
--- Bookshelf's caches for books whose file Sync wrote (crossplay-booksync: drop_files, right after the swap;
--- crossplay-booksync-extracted: after each read of them, crossplay_reindex.lua). new_count > 0 also drops the
--- shelf's file walk so new books are listed.
function CrossPlay:dropShelfCaches(paths, reason, drop_files, new_count)
    paths = type(paths) == "table" and paths or {}
    new_count = tonumber(new_count) or 0
    local path_set = {}
    for _i, fp in ipairs(paths) do path_set[fp] = true end
    -- Reports what the drops below can reach (crossplay_hooks.lua: bookshelf.cache_drop); nothing is loaded for it.
    pcall(Hooks.probe, "bookshelf.cache_drop")
    local Repo = package.loaded["lib/bookshelf_book_repository"]
    if type(Repo) ~= "table" then return end
    local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
    for _i, fp in ipairs(paths) do
        if drop_files and Repo.forgetBook then pcall(Repo.forgetBook, fp) end
        -- Both passes, as Bookshelf's own Refresh metadata does: while the book is re-read, the file browser
        -- under the shelf can re-extract its cover first, at its list-row size (131 px tall on the Verta), and
        -- the shelf then scales that up for the hero card and keeps it. Dropping the scaled cover and firing
        -- the per-book invalidation (invalidateProgressCache -> on_book_invalidated, which clears the shelf's
        -- "cover already checked" memo) once the re-read is done lets the shelf see the cover is too small for
        -- the card and extract it again at the card's size (Immune on Dec 17: a blurry hero card until
        -- Refresh metadata).
        if type(SCC) == "table" and SCC.drop then pcall(SCC.drop, SCC, fp) end
        if Repo.invalidateProgressCache then pcall(Repo.invalidateProgressCache, fp) end
    end
    -- The hero card's record memo (Refresh metadata clears it too).
    for _i, e in ipairs(UIManager._window_stack or {}) do
        local w = e.widget
        if type(w) == "table" and w.name == "bookshelf" and type(w._hero_current_memo) == "table"
                and path_set[w._hero_current_memo.fp] then
            w._hero_current_memo = nil
        end
    end
    if drop_files and new_count > 0 and Repo.invalidateWalkCache then
        pcall(Repo.invalidateWalkCache)
    end
    -- After a read: the rows in memory are from before it, so the books it read would have no series until
    -- Bookshelf's background refresh (its issue 581); reloadLightMeta also drops the Series/Authors shelves.
    if not drop_files and #paths > 0 and Repo.reloadLightMeta then
        pcall(Repo.reloadLightMeta)
    end
    if #paths > 0 and Repo.invalidateLightMeta then
        pcall(Repo.invalidateLightMeta)
    end
    if Repo.invalidateBookCache then
        pcall(Repo.invalidateBookCache, reason)
    end
end

local REINDEX_EXT = { epub = true, pdf = true, fb2 = true, mobi = true, azw3 = true, azw = true, djvu = true,
    cbz = true, txt = true, docx = true, rtf = true, html = true, htm = true, md = true }

--- Queues the open book for a background read when KOReader has no finished book info row for it
--- (crossplay_reindex.lua: read only while nothing else is extracting). True when it was queued.
function CrossPlay:reindexOpened()
    local fp = self.ui and self.ui.document and self.ui.document.file
    if type(fp) ~= "string" then return false end
    local env = self:reindexEnv()
    if not env or not env.isBook(fp) then return false end
    local ok, row = pcall(env.bim.getBookInfo, env.bim, fp, false)
    row = ok and row or nil
    local state = Reindex.rowState(row, true)
    -- With its cover, at the size of the home screen's card: a text-only read left the card without one until
    -- Bookshelf had read the book a second time (Asir, Dec 30: "Took some time for the cover to load").
    local specs = self:cardCoverSpecs()
    if state == "missing" or state == "cut" then
        logger.info("CrossPlay REINDEX: the open book has no book info yet; queued")
    elseif state == "done" and Reindex.coverShort(row, specs) then
        logger.info("CrossPlay REINDEX: the open book has no cover for the home screen's card yet; queued")
    else
        return false
    end
    Reindex.covers[fp] = specs
    Reindex.add(env, { fp })
    return true
end

--- The size of the cover on the home screen's book card, as BookInfoManager's cover_specs; nil without Bookshelf.
--- The shelf under the book knows it; without one, the widest Bookshelf allows upright (HERO_COVER_MAX_FRAC).
function CrossPlay:cardCoverSpecs()
    if not (self.ui and self.ui.bookshelf) and type(package.loaded["lib/bookshelf_widget"]) ~= "table" then return nil end
    for _i, e in ipairs(UIManager._window_stack or {}) do
        local d = e.widget.name == "bookshelf" and e.widget._hero_dims
        local w, h = d and tonumber(d.hero_cover_w), d and tonumber(d.hero_cover_h)
        if w and h and w > 0 and h > 0 then return { max_cover_w = w, max_cover_h = h } end
    end
    local screen = require("device").screen
    local w = math.floor(math.min(screen:getWidth(), screen:getHeight()) * 0.58)
    return { max_cover_w = w, max_cover_h = math.floor(w * 1.5) }
end

--- KOReader looks for finished background reads every 10 s only. Until then a read counts as running, and Bookshelf
--- starts none of its own (covers). Takes the finished ones off the list now; its own timer finds the rest.
function CrossPlay.reapReads(BIM, isDone)
    local pids = BIM.subprocesses_pids
    if type(pids) ~= "table" or #pids == 0 then return 0 end
    isDone = isDone or require("ffi/util").isSubProcessDone
    local n = 0
    for i = #pids, 1, -1 do
        if isDone(pids[i]) then
            table.remove(pids, i)
            UIManager:allowStandby() -- one prevent per read (extractInBackground)
            n = n + 1
        end
    end
    if #pids == 0 and BIM.delayed_cleanup then
        BIM.delayed_cleanup = false
        BIM:cleanUp()
    end
    return n
end

--- What crossplay_reindex.lua needs from KOReader, Bookshelf and this plugin.
function CrossPlay:reindexEnv()
    local ok_bim, BIM = pcall(require, "bookinfomanager")
    if not (ok_bim and BIM and BIM.extractInBackground and BIM.getBookInfo) then return nil end
    return {
        settings = G_reader_settings,
        ui = UIManager,
        bim = BIM,
        books_dir = self.settings.books_dir,
        now = os.time,
        reap = function() return CrossPlay.reapReads(BIM) end,
        log = function(msg) logger.info(msg) end,
        exists = function(fp) return lfs.attributes(fp, "mode") == "file" end,
        attr = function(fp) return lfs.attributes(fp, "mode") end,
        listDir = function(d) return lfs.dir(d) end,
        isBook = function(fp)
            local ext = fp:lower():match("%.(%w+)$")
            return ext ~= nil and REINDEX_EXT[ext] == true
        end,
        -- Every row BIM has, in one read: path -> { in_progress, unsupported, series }.
        allRows = function()
            local rows = {}
            local ok = pcall(function()
                BIM:openDbConnection()
                local res = BIM.db_conn:exec(
                    "SELECT directory, filename, in_progress, unsupported, series FROM bookinfo;")
                if res then
                    for i = 1, #res[1] do
                        local series = res[5] and res[5][i]
                        rows[tostring(res[1][i]) .. tostring(res[2][i])] = {
                            in_progress = tonumber(res[3][i]), unsupported = res[4][i],
                            series = series ~= nil and tostring(series) or nil }
                    end
                end
            end)
            return ok and rows or nil
        end,
        onRound = function(paths)
            self:dropShelfCaches(paths, "crossplay-booksync-extracted", false, 0)
            UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
            self:refreshFileBrowser()
        end,
    }
end

--- After Sync wrote books: their old rows go (replaced files are read again), Bookshelf's caches are dropped, and
--- every replaced or new book is queued until KOReader has read it (crossplay_reindex.lua), so it shows in its
--- series, author and genre shelves even when the read is cut short or KOReader restarts first.
function CrossPlay:invalidateUpdatedBooks(replaced_paths, new_count, new_paths)
    replaced_paths = type(replaced_paths) == "table" and replaced_paths or {}
    new_paths = type(new_paths) == "table" and new_paths or {}
    new_count = tonumber(new_count) or #new_paths
    if #replaced_paths == 0 and new_count == 0 and #new_paths == 0 then return end

    local ok_bim, BIM = pcall(require, "bookinfomanager")
    if #replaced_paths > 0 then
        local deleted_tx = false
        if ok_bim and BIM then
            local loc = BIM.db_location
            local is_cb_db = type(loc) ~= "string" or loc:find("/bookinfo_cache%.sqlite3$") ~= nil
            if is_cb_db then
                pcall(function()
                    BIM:openDbConnection()
                    local conn = BIM.db_conn
                    if not conn then return end
                    local in_tx = pcall(function() conn:exec("BEGIN;") end)
                    local stmt = conn:prepare("DELETE FROM bookinfo WHERE directory=? AND filename=?;")
                    for _i, fp in ipairs(replaced_paths) do
                        local dir, name = util.splitFilePathName(fp)
                        if dir and name then
                            stmt:reset()
                            stmt:bind(dir, name)
                            stmt:step()
                            stmt:clearbind()
                        end
                    end
                    stmt:close()
                    if in_tx then pcall(function() conn:exec("COMMIT;") end) end
                    deleted_tx = true
                end)
            end
        end
        if not deleted_tx then
            for _i, fp in ipairs(replaced_paths) do
                UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", fp))
            end
        end
    end

    self:dropShelfCaches(replaced_paths, "crossplay-booksync", true, new_count)

    local queue = {}
    for _i, fp in ipairs(replaced_paths) do queue[#queue + 1] = fp end
    for _i, fp in ipairs(new_paths) do queue[#queue + 1] = fp end
    local env = #queue > 0 and self:reindexEnv() or nil
    if env then
        local okr, errr = pcall(Reindex.add, env, queue)
        if not okr then logger.warn("CrossPlay REINDEX: could not queue the synced books:", errr) end
    end

    UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
end

function CrossPlay:onCrossPlaySyncBooks()
    self:syncBooks(false)
    return true
end

function CrossPlay:onCrossPlaySyncAll()
    self:syncEverything()
    return true
end

--- Sync & update now (crossplay_syncall.lua): one Wi-Fi question, the update question, every sync in turn, one summary.
function CrossPlay:syncEverything(after)
    SyncAll.start(self, CrossPlay, after)
end

--- A menu row that keeps the menu open redraws its own text (a "last" time) once its job is over, unless the
-- menu was closed in the meantime.
local function refreshMenuIfShown(touchmenu_instance)
    if touchmenu_instance and touchmenu_instance.show_parent
            and UIManager:isWidgetShown(touchmenu_instance.show_parent) then
        touchmenu_instance:updateItems()
    end
end

--- Entry point for both the menu (interactive) and the Wi-Fi check (auto). `after` runs when it is over,
-- however it ended (the Wi-Fi check refreshes news then).
function CrossPlay:syncBooks(auto, after)
    if not auto and (Bg.running("books") or Bg.running("books-check")) then
        UIManager:show(InfoMessage:new{ text = _("Books are already syncing in the background. They appear in the library when they arrive."), timeout = 3 })
        return
    end
    if CrossPlay.syncing then
        if not auto then UIManager:show(InfoMessage:new{ text = _("Sync Books is already running."), timeout = 2 }) end
        if after then after() end
        return
    end
    local creds, err = self:getCredentials()
    if not creds then
        if not auto then UIManager:show(InfoMessage:new{ text = err }) end
        if after then after() end
        return
    end
    local run = function()
        Trapper:wrap(function()
            CrossPlay.syncing = true
            WifiSaver.hold("sync")
            local ok, e = pcall(self.syncBooksWrapped, self, creds, auto)
            if not ok then
                logger.err("CrossPlay: Sync Books failed:", e)
                Trapper:reset()
                UIManager:show(InfoMessage:new{ text = T(_("Sync Books stopped with an error:\n%1"), tostring(e)) })
            end
            -- The general English dictionary, once, when the reader has none: a sync the user started may fetch it.
            if not auto and Dictionary.due(self.settings) then self:fetchDictionary(false) end
            -- The log goes up with the sync, success or not: a failed run is the one most worth reading.
            pcall(self.uploadLogWrapped, self, false)
            WifiSaver.release("sync")
            CrossPlay.syncing = false
            if after then UIManager:nextTick(after) end
        end)
    end
    if auto then
        if NetworkMgr:isOnline() then run() elseif after then after() end
    else
        NativeWifi.runManual(run, "sync books")
    end
end

--- The general English dictionary (crossplay_dict.lua), inside a Trapper coroutine with Wi-Fi up. Says what happened
-- in a box. force: fetch it even though the reader has one.
function CrossPlay:fetchDictionary(force)
    local ok, state, text = pcall(Dictionary.stage, self, { force = force })
    if not ok then
        logger.err("CrossPlay: the dictionary stopped with an error:", state)
        Trapper:reset()
        state, text = "failed", tostring(state)
    end
    UIManager:show(InfoMessage:new{ text = T(_("English dictionary:\n%1"), text or ""), timeout = state == "ok" and 5 or nil })
end

--- Sync just one > Get the English dictionary: one Wi-Fi question, then the download.
function CrossPlay:getDictionary()
    if CrossPlay.syncing or SyncAll.running then
        UIManager:show(InfoMessage:new{ text = _("A sync is already running. Try again when it ends."), timeout = 3 })
        return
    end
    if Dictionary.hasSpec() then
        UIManager:show(InfoMessage:new{ text = T(_("%1 is already on this reader."), Dictionary.GENERAL.name), timeout = 4 })
        return
    end
    NativeWifi.runManual(function()
        Trapper:wrap(function()
            CrossPlay.syncing = true
            WifiSaver.hold("dictionary")
            self:fetchDictionary(true)
            WifiSaver.release("dictionary")
            CrossPlay.syncing = false
        end)
    end, "get dictionary")
end

--- report (Sync everything): the closing message and any error go into this list instead of a box.
function CrossPlay:syncBooksWrapped(creds, auto, report)
    local function say(text, timeout)
        if report then report[#report + 1] = text else UIManager:show(InfoMessage:new{ text = text, timeout = timeout }) end
    end
    local books_dir = self.settings.books_dir
    local opts = { scope = self.settings.scope, originals = self.settings.originals }
    local hash_cache = self:loadBookHashes()
    local open_file = self:openDocumentPath()
    local function checkServer()
        local res = BookSync.fetchManifest(creds, opts)
        if not (res and res.ok) then return res end
        local queue, have, skipped, stats, cache_updates = BookSync.plan(res.books, books_dir, {
            hashes = hash_cache,
            open_file = open_file,
        })
        return {
            ok = true,
            queue = queue,
            have = have,
            skipped = skipped,
            stats = stats,
            cache_updates = cache_updates,
        }
    end
    -- In auto mode the check is invisible and a tap anywhere simply cancels it.
    local completed, result
    if auto then
        completed, result = Trapper:dismissableRunInSubprocess(checkServer, true)
    else
        local _choice
        completed, _choice, result = MeterUI.run(checkServer, {
            title = _("Sync Books"),
            detail = _("Checking your books against the server"),
        })
    end
    if not completed then
        Trapper:reset()
        return
    end
    if not (result and result.ok) then
        Trapper:reset()
        if not auto then
            say(T(_("Could not get the book list:\n%1"), result and result.err or "?"))
        end
        if report then report.failed = true end
        return
    end
    local queue = result.queue or {}
    local have = result.have or 0
    local skipped = result.skipped or 0
    local stats = result.stats or { missing = #queue, changed = 0, open = 0, hashed = 0 }
    if BookSync.mergeHashes(hash_cache, result.cache_updates) > 0 then
        self:saveBookHashes(hash_cache)
    end
    self.settings.last_check = os.time()
    self:save()
    if #queue == 0 then
        Trapper:reset()
        if not auto then
            local msg = T(_("All %1 books are already up to date.\n\n%2"), have, books_dir)
            if (stats.open or 0) > 0 then
                msg = T(_("%1 books are up to date, and %2 open book(s) have an update. Close the open book and sync again.\n\n%3"),
                    have, stats.open, books_dir)
            end
            say(report and (stats.open or 0) == 0 and T(_("All %1 books are already up to date."), have) or msg, 4)
        end
        return
    end

    local total = 0
    for _, b in ipairs(queue) do total = total + (b.bytes or 0) end
    if auto and self.settings.on_wifi ~= "download" and self.settings.on_wifi ~= "ask" then
        Trapper:reset()
        return
    end
    if auto and self.settings.on_wifi == "ask" then
        local go = Trapper:confirm(
            BookSync.askText(stats.missing, stats.changed, total, false),
            _("Later"), _("Download"))
        if not go then
            Trapper:reset()
            return
        end
    end

    util.makePath(books_dir)
    local got_new, got_changed, replaced, failed, skipped_now, stopped = {}, {}, {}, {}, {}, false
    local cache_dirty = false
    local started = os.time()
    local dialog = MeterUI.dialog{
        title = _("Sync Books"),
        buttons = { { id = "skip", text = _("Skip") }, { id = "stop", text = _("Stop") } },
    }
    local left = total
    for i, book in ipairs(queue) do
        local prefix = book.reason == "changed"
            and T(_("Updating %1 of %2: %3"), i, #queue, BookSync.label(book))
            or T(_("Book %1 of %2: %3"), i, #queue, BookSync.label(book))
        local detail = prefix
        if #queue > 1 then detail = detail .. "\n" .. T(_("%1 left in all"), BookSync.humanSize(left)) end
        local done, choice, ok, err, meta = MeterUI.run(function()
            return BookSync.download(creds, book)
        end, { dialog = dialog, keep = true, detail = detail, total = (book.bytes or 0) > 0 and book.bytes or nil })
        left = math.max(0, left - (book.bytes or 0))
        if not done then
            os.remove(book.dest .. ".part")
            if choice == "skip" then
                table.insert(skipped_now, book)
            else
                stopped = true
                break
            end
        elseif ok then
            if book.reason == "changed" then
                table.insert(got_changed, book)
                table.insert(replaced, book.dest)
            else
                table.insert(got_new, book)
            end
            if meta then
                hash_cache[book.dest] = meta
                cache_dirty = true
            end
        else
            table.insert(failed, BookSync.label(book) .. ": " .. tostring(err))
        end
    end
    MeterUI.close(dialog)
    Trapper:reset()
    local got_total = #got_new + #got_changed
    if cache_dirty then
        self:saveBookHashes(hash_cache)
    end
    Meter.log(string.format("CrossPlay SYNC %d of %d downloaded%s, %d skipped, %d failed%s, %d already here%s, %d s",
        got_total, #queue,
        #got_changed > 0 and string.format(" (%d new, %d updated)", #got_new, #got_changed) or "",
        #skipped_now, #failed, stopped and ", stopped" or "", have,
        (stats.open or 0) > 0 and string.format(", %d open", stats.open) or "",
        os.time() - started))

    self.settings.last_sync = os.time()
    self.settings.last_result = string.format("%d downloaded%s, %d up to date, %d failed%s%s",
        got_total,
        #got_changed > 0 and string.format(" (%d updated)", #got_changed) or "",
        have, #failed,
        #skipped_now > 0 and string.format(", %d skipped", #skipped_now) or "",
        stopped and ", stopped" or "")
    self:save()
    local new_paths = {}
    for _i, book in ipairs(got_new) do
        if type(book) == "table" and book.dest then new_paths[#new_paths + 1] = book.dest end
    end
    self:invalidateUpdatedBooks(replaced, #got_new, new_paths)
    self:refreshFileBrowser()

    local lines = {}
    table.insert(lines, BookSync.summaryLine(#got_new, #got_changed, stats.missing, stats.changed))
    table.insert(lines, T(_("Up to date: %1."), have))
    if (stats.open or 0) > 0 then
        table.insert(lines, T(_("Open book skipped: %1 (close it and sync again)."), stats.open))
    end
    if #skipped_now > 0 then table.insert(lines, T(_("Skipped: %1 (they download next time)."), #skipped_now)) end
    if stopped then table.insert(lines, _("Stopped before the end.")) end
    if skipped > 0 then table.insert(lines, T(_("Skipped %1 entries with unusable names."), skipped)) end
    if #failed > 0 then
        table.insert(lines, "")
        table.insert(lines, _("Failed:"))
        for i = 1, math.min(#failed, 8) do table.insert(lines, "• " .. failed[i]) end
        if #failed > 8 then table.insert(lines, T(_("…and %1 more."), #failed - 8)) end
    end
    if report and (#failed > 0 or stopped) then report.failed = #failed > 0 and got_total == 0 end
    say(table.concat(lines, "\n"))
end

function CrossPlay:refreshFileBrowser()
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:onRefresh()
    end
end

--- Wi-Fi came up. Books: only in the library, at most every few hours, and never twice at once. News
-- (when turned on) after that, reading only the feeds that are due, so a quick reconnect costs nothing.
function CrossPlay:onNetworkConnected()
    -- The signal goes in the log with every join, as on the X4: a slow download is read against it.
    if not CrossPlay.last_link_log or os.time() - CrossPlay.last_link_log > 60 then
        CrossPlay.last_link_log = os.time()
        logger.info("CrossPlay WIFI connected: " .. Meter.describeLink())
    end
    -- The addresses kept for the network that was are dropped, and the resolver's state goes in the log.
    pcall(Names.onNetwork, "up")
    if self.settings.wifi_saver ~= false and WifiSaver.applies(require("device")) then pcall(WifiSaver.startChecks) end
    if WifiSaver.applies(require("device")) then pcall(WifiSaver.startKeepUp) end
    -- Sync everything was tapped and turned Wi-Fi on: it does all of this itself, once.
    if SyncAll.busy() then
        logger.info("CrossPlay SYNCALL: Wi-Fi's own jobs on connecting wait for Sync everything")
        return
    end
    self:scheduleLogUpload()
    if self.ui.document then return end
    local now = os.time()
    local every = (tonumber(self.settings.check_every_hours) or 6) * 3600
    local books_due = self.settings.on_wifi ~= "off"
        and not (CrossPlay.last_auto and now - CrossPlay.last_auto < every)
        and not (self.settings.last_check and now - self.settings.last_check < every)
    local news_due = self.settings.on_wifi_news and self.ui.newsdownloader
        and not (CrossPlay.last_news_auto and now - CrossPlay.last_news_auto < 10 * 60)
    -- Reading time from the X4 Pro into KOReader's statistics: in the background, at most every 30 minutes,
    -- or now when a book it was waiting for has been opened since (CrossPlay.x4_due, set on closing a book).
    if self.settings.x4_stats ~= false
            and (CrossPlay.x4_due or not (CrossPlay.last_x4_auto and now - CrossPlay.last_x4_auto < 30 * 60)) then
        CrossPlay.x4_due = nil
        CrossPlay.last_x4_auto = now
        UIManager:scheduleIn(5, function() if not SyncAll.ranSince(now) then self:importX4Stats(true) end end)
    end
    if not books_due and not news_due then return end
    if books_due then CrossPlay.last_auto = now end
    if news_due then CrossPlay.last_news_auto = now end
    local function news()
        if news_due then self:refreshNewsBackground() end
    end
    UIManager:scheduleIn(3, function()
        if SyncAll.ranSince(now) then return end
        if books_due and self.settings.on_wifi ~= "off" then
            self:syncBooksBackground(news)
        else
            news()
        end
    end)
end

-- In the background ----------------------------------------------------------
-- What Wi-Fi starts on its own runs in a low-priority subprocess (crossplay_bg.lua): the screen and buttons
-- stay free, nothing pops up, and the results go to the log. Asked for by Asir on Dec 11, after the news
-- refresh covered the Tools menu with "News 13 of 13: hnrss.org".

function CrossPlay:refreshNewsBackground()
    if not NetworkMgr:isOnline() or CrossPlay.news_running then return end
    News.runBackground(self, "due", function()
        UIManager:broadcastEvent(Event:new("CrossPlayNewsUpdated"))
    end)
end

--- Books: the server's list is checked in the background. New and updated books download in the background
-- too, after one question when Wi-Fi sync is set to "ask" (asked in the library only; otherwise next time).
function CrossPlay:syncBooksBackground(after)
    local function done() if after then after() end end
    if CrossPlay.syncing or Bg.running("books") or Bg.running("books-check") or not NetworkMgr:isOnline() then return done() end
    local creds = self:getCredentials()
    if not creds then return done() end
    local books_dir = self.settings.books_dir
    local opts = { scope = self.settings.scope, originals = self.settings.originals }
    local hash_cache = self:loadBookHashes()
    local open_file = self:openDocumentPath()
    local started = Bg.start("books-check", function()
        local result = BookSync.fetchManifest(creds, opts)
        if not (result and result.ok) then return { ok = false, err = result and result.err or "?" } end
        local queue, have, skipped, stats, cache_updates = BookSync.plan(result.books, books_dir, {
            hashes = hash_cache,
            open_file = open_file,
        })
        return {
            ok = true,
            missing = queue,
            have = have,
            skipped = skipped,
            stats = stats,
            cache_updates = cache_updates,
        }
    end, function(res, err)
        if not (res and res.ok) then
            logger.warn("CrossPlay SYNC background check failed:", err or (res and res.err))
            return done()
        end
        if BookSync.mergeHashes(hash_cache, res.cache_updates) > 0 then
            self:saveBookHashes(hash_cache)
        end
        self.settings.last_check = os.time()
        self:save()
        local queue = res.missing or {}
        local stats = res.stats or { missing = #queue, changed = 0, open = 0 }
        if #queue == 0 then
            Meter.log(string.format("CrossPlay SYNC background check: all %d books up to date%s",
                res.have or 0,
                (stats.open or 0) > 0 and string.format(" (%d open book skipped)", stats.open) or ""))
            return done()
        end
        local total = 0
        for _i, b in ipairs(queue) do total = total + (b.bytes or 0) end
        if self.settings.on_wifi == "download" then
            return self:downloadBooksBackground(creds, queue, res.have or 0, done)
        end
        -- "ask": only where a question belongs, the library; otherwise the next Wi-Fi check asks.
        local FileManager = require("apps/filemanager/filemanager")
        if self.settings.on_wifi ~= "ask" or not FileManager.instance or self.ui ~= FileManager.instance then
            self.settings.last_check = nil
            self:save()
            return done()
        end
        local ConfirmBox = require("ui/widget/confirmbox")
        UIManager:show(ConfirmBox:new{
            text = BookSync.askText(stats.missing, stats.changed, total, true),
            cancel_text = _("Later"),
            ok_text = _("Download"),
            ok_callback = function() self:downloadBooksBackground(creds, queue, res.have or 0, done) end,
            cancel_callback = done,
        })
    end, { max_s = 300 })
    if not started then done() end
end

function CrossPlay:downloadBooksBackground(creds, queue, have, after)
    local books_dir = self.settings.books_dir
    util.makePath(books_dir)
    local started = Bg.start("books", function(status)
        local got_new, got_changed, replaced, new_paths, hash_updates, failed = 0, 0, {}, {}, {}, {}
        local t0 = os.time()
        for i, book in ipairs(queue) do
            status{ pos = i, total = #queue, label = BookSync.label(book) }
            local ok, err, meta = BookSync.download(creds, book)
            if ok then
                if book.reason == "changed" then
                    got_changed = got_changed + 1
                    replaced[#replaced + 1] = book.dest
                else
                    got_new = got_new + 1
                    new_paths[#new_paths + 1] = book.dest
                end
                if meta then hash_updates[book.dest] = meta end
            else
                failed[#failed + 1] = BookSync.label(book) .. ": " .. tostring(err)
            end
        end
        local got = got_new + got_changed
        Meter.log(string.format("CrossPlay SYNC %d of %d downloaded%s (background), %d failed, %d already here, %d s",
            got, #queue,
            got_changed > 0 and string.format(" (%d new, %d updated)", got_new, got_changed) or "",
            #failed, have, os.time() - t0))
        return {
            got = got,
            got_new = got_new,
            got_changed = got_changed,
            replaced = replaced,
            new_paths = new_paths,
            hash_updates = hash_updates,
            failed = failed,
        }
    end, function(res, err)
        if res and type(res.hash_updates) == "table" and next(res.hash_updates) ~= nil then
            local hash_cache = self:loadBookHashes()
            if BookSync.mergeHashes(hash_cache, res.hash_updates) > 0 then
                self:saveBookHashes(hash_cache)
            end
        end
        self.settings.last_sync = os.time()
        self.settings.last_result = res and string.format("%d downloaded%s, %d up to date, %d failed (background)",
            res.got,
            (res.got_changed or 0) > 0 and string.format(" (%d updated)", res.got_changed) or "",
            have, #res.failed) or ("background sync: " .. tostring(err))
        self:save()
        if res then
            self:invalidateUpdatedBooks(res.replaced, res.got_new, res.new_paths)
        end
        self:refreshFileBrowser()
        if after then after() end
    end, { max_s = 3600 })
    if not started and after then after() end
end

--- What the other readers read, once the worker has it: the Recent shelf and the places (crossplay_history.lua).
function CrossPlay:applyHistory(h)
    if type(h) ~= "table" then return nil end
    local History = require("crossplay_history")
    local ok, entries, seeded = pcall(History.apply, h.list)
    if not ok then logger.warn("CrossPlay HISTORY could not be shown:", entries) entries, seeded = 0, 0 end
    local line = History.summary(h, entries, seeded)
    Meter.log("CrossPlay HISTORY " .. tostring(line))
    if entries > 0 or seeded > 0 then self:refreshFileBrowser() end
    return line, entries, seeded
end

--- Reading time from the X4 Pro (crossplay_x4stats.lua), in the background. By hand, the result is shown.
function CrossPlay:importX4Stats(auto)
    local creds, why = self:getCredentials()
    if not creds then
        if not auto then UIManager:show(InfoMessage:new{ text = why }) end
        return
    end
    if not auto and not NetworkMgr:isOnline() then
        UIManager:show(InfoMessage:new{ text = _("Connect to Wi-Fi first: the X4's reading time comes from your sync server.") })
        return
    end
    if Bg.running("x4stats") then
        if not auto then UIManager:show(InfoMessage:new{ text = _("Already bringing in the X4's reading time."), timeout = 3 }) end
        return
    end
    local stats_settings = G_reader_settings:readSetting("statistics") or {}
    local opts = {
        db = DataStorage:getSettingsDir() .. "/statistics.sqlite3",
        cache = require("crossplay_tmp").dir(), -- not <data>/cache itself: see crossplay_tmp.lua
        max_sec = tonumber(stats_settings.max_sec) or X4Stats.MAX_SEC,
        books_dir = self.settings.books_dir,
        info_db = DataStorage:getSettingsDir() .. "/bookinfo_cache.sqlite3",
    }
    local started = Bg.start("x4stats", function() return X4Stats.runWithHistory(creds, opts) end, function(res, err)
        res = res or { ok = false, err = err }
        self:applyHistory(res.history)
        local line = X4Stats.summary(res)
        Meter.log("CrossPlay STATS X4 " .. line)
        self.settings.x4_stats_last = os.time()
        self.settings.x4_stats_result = line
        if res.ok then
            self.settings.x4_stats_waiting = #(res.waiting or {})
            self.settings.x4_stats_books = res.local_books
        end
        self:save()
        if not auto then
            UIManager:show(InfoMessage:new{ text = T(_("Reading time from the X4:\n%1"), (line:gsub("; ", "\n"))) })
        end
    end, { max_s = 300 })
    if started and not auto then
        UIManager:show(InfoMessage:new{ text = _("Bringing in the X4's reading time in the background…"), timeout = 2 })
    end
end

--- The device log, in the background: no cancel box, so it can go up with a book open too. Returns true when it
-- was started, or false and why not.
function CrossPlay:uploadLogBackground()
    if self.settings.send_log then self:noteBattery("log") end
    pcall(ShelfLog.log, "upload") -- (a shelf setting changed since the last lines: it goes up with this log)
    local args, why = self:logArgs()
    if not args then return false, why end
    CrossPlay.last_log_upload = os.time()
    return Bg.start("log", function() return DevLog.upload(args) end, function(res, err)
        res = res or { ok = false, err = err }
        if res.cursor then self.settings.log_cursor = res.cursor end
        self.settings.log_last = os.time()
        self.settings.log_result = res.ok
            and string.format("sent %d KB in %d part(s)%s", math.ceil((res.sent_bytes or 0) / 1024), res.chunks or 0,
                (res.remaining or 0) > 0 and string.format(", %d KB left for next time", math.ceil(res.remaining / 1024)) or "")
            or ("failed: " .. tostring(res.err))
        self:save()
        logger.info("CrossPlay: device log", self.settings.log_result)
    end, { max_s = 300 })
end

-- News ---------------------------------------------------------------------

--- Power off or Restart chosen in KOReader (or the automatic power off): this start worked.
function CrossPlay:onPowerOff()
    if Caps.has("kobo_autostart", require("device")) then require("crossplay_autostart").goodStart("powered off from KOReader") end
end

function CrossPlay:onReboot()
    if Caps.has("kobo_autostart", require("device")) then require("crossplay_autostart").goodStart("restarted from KOReader") end
end

function CrossPlay:onCrossPlayPocketBookDesktop()
    if self:devhomeAvailable() then self:devhome().openDesktop() end
    return true
end

function CrossPlay:onCrossPlaySendLog()
    self:sendLogNow()
    return true
end

function CrossPlay:onCrossPlayCheckUpdates()
    -- "a check for updates should also be a sync everything" (Asir, Dec 15): the action runs the whole sync,
    -- whose last stage checks for a newer release; the separated Check for CrossPlay updates menu row is gone.
    self:syncEverything()
    return true
end

function CrossPlay:onCrossPlayNewsRefresh()
    self:refreshNews("due", false)
    return true
end

function CrossPlay:onCrossPlayNewsRefreshAll()
    self:refreshNews("all", false)
    return true
end

--- scope "due": feeds not read in the last 30 minutes; "all": every feed. Both longest-unread first.
-- opts (from HOOPS or RSS): only(entry) picks the feeds, title names the meter, on_done() replaces the
-- closing question.
function CrossPlay:refreshNews(scope, auto, opts)
    if Bg.running("news") then
        local st = Bg.status("news")
        UIManager:show(InfoMessage:new{
            text = st and st.total and T(_("News is updating in the background (%1 of %2). It finishes on its own."), st.pos, st.total)
                or _("News is updating in the background. It finishes on its own."),
            timeout = 3,
        })
        return
    end
    if CrossPlay.news_running or CrossPlay.syncing then
        if not auto then UIManager:show(InfoMessage:new{ text = _("A refresh or sync is already running."), timeout = 2 }) end
        return
    end
    local run = function()
        Trapper:wrap(function()
            CrossPlay.news_running = true
            WifiSaver.hold("news")
            local ok, e = pcall(News.runWrapped, self, scope, auto, opts)
            WifiSaver.release("news")
            CrossPlay.news_running = false
            if not ok then
                logger.err("CrossPlay NEWS: refresh failed:", e)
                Trapper:reset()
                if not auto then UIManager:show(InfoMessage:new{ text = T(_("The news refresh stopped with an error:\n%1"), tostring(e)) }) end
            end
        end)
    end
    if auto then
        if NetworkMgr:isOnline() then run() end
    else
        NativeWifi.runManual(run, "news refresh")
    end
end

-- Battery ------------------------------------------------------------------

--- One CrossPlay BATTERY line in the device log (see crossplay_battery.lua).
function CrossPlay:noteBattery(reason)
    local ok, err = pcall(function()
        local Device = require("device")
        if not Device:hasBattery() then return end
        -- Share one volatile window between the library and reader instances.
        CrossPlay.battery_trace = self.settings.send_log and (CrossPlay.battery_trace or {}) or nil
        if Battery.note(Device:getPowerDevice(), self.settings, reason, function(line) logger.info(line) end,
                nil, CrossPlay.battery_trace) then
            self:save()
        end
    end)
    if not ok then logger.warn("CrossPlay BATTERY reading failed:", err) end
end

local function checkpoint(self, page)
    if self.settings.send_log and CrossPlay.battery_trace then
        pcall(Battery.checkpoint, CrossPlay.battery_trace, page)
    end
end

function CrossPlay:onPageUpdate()
    checkpoint(self, true)
    TouchLog.page()
end

-- Touch counts ---------------------------------------------------------------

--- Seconds of the clock the touch counts go by: it runs on through a standby and is not set by a time sync.
function CrossPlay.touchClock()
    local time = require("ui/time")
    return math.floor(time.to_s(time.boottime_or_realtime()))
end

local function touchSize()
    local screen = require("device").screen
    return screen:getWidth(), screen:getHeight()
end

-- What a TOUCH line ends with: how KOReader was started (direct, or as an app on PocketBook's desktop) and what
-- is open (a book, or the library).
local function touchContext()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    return (os.getenv("CROSSPLAY_BOOT") == "1" and "direct" or "app") .. " " .. ((ok and ReaderUI.instance) and "book" or "library")
end

--- Starts counting how the screen is touched in this awake stretch (crossplay_touchlog.lua): one CrossPlay TOUCH
--- line when it ends, for setting a lock against a wake in a pocket. Only while the device log is sent. A stretch
--- that is being counted goes on as it is (each open view gets the Resume event, and a sleep ends it). The
--- counters are put in once a start: the frames on the gesture detector, gestures and keys as an observer of
--- CrossPlay's input router, which never consumes. `kind`: "start", "wake", or "on" (the log switched on).
function CrossPlay:touchLogBegin(kind)
    local ok, err = pcall(function()
        -- Tried again at the next wake while there is no gesture detector to count on.
        if not TouchLog.installed then TouchLog.install(require("device"), CrossPlay.touchClock) end
        if not CrossPlay.touch_log_wired then
            require("crossplay_input").observe("touchlog", function(event, handler)
                if not TouchLog.state or (handler ~= "onGesture" and handler ~= "onKeyPress") then return end
                local line = TouchLog.event(event, handler, CrossPlay.touchClock(), touchSize, touchContext)
                if line then logger.info(line) end
            end)
            CrossPlay.touch_log_wired = true
        end
        if not self.settings.send_log then
            TouchLog.stop()
        elseif not TouchLog.state then
            TouchLog.begin(CrossPlay.touchClock(), kind)
        end
    end)
    if not ok then logger.warn("CrossPlay TOUCH counting could not start:", err) end
end

--- The stretch is over: its line, when there was any input in it.
function CrossPlay:touchLogEnd(why)
    local ok, line = pcall(function() return TouchLog.finish(CrossPlay.touchClock(), why, touchContext()) end)
    if ok and line then logger.info(line) end
end

function CrossPlay:onFrontlightStateChanged()
    checkpoint(self, false)
end

-- A book's own saved "partial rendering: on" is turned off once when the reader's default is off (item 179,
-- crossplay_reader_ux.lua). ReadSettings reaches this plugin after the reader's own modules and before ReaderReady,
-- which is where KOReader would turn partial rendering on.
function CrossPlay:onReadSettings(config)
    pcall(ReaderUX.bookPartial, self.ui, config)
end

-- On PocketBook these also come when KOReader goes to the background (Home), so "sleep" covers both.
-- Automatic Progress sync without "Connecting to Wi-Fi…" (crossplay_quietsync.lua). Installed when the book is
-- ready: Progress sync loads after CrossPlay, and its own ReaderReady pull waits for the next tick.
function CrossPlay:onReaderReady()
    ReaderUX.screen_seen = true
    -- A book KOReader has never read into its library (an AMBOSS article fetched on a tap, a file put on the card by
    -- hand) is read in the background now, so the home screen's book card has its title and author the first time
    -- it is drawn. Without this the card drew the file's name and no author, and the real ones came in a second
    -- redraw once Bookshelf's own read was through (item 149).
    pcall(self.reindexOpened, self)
    if self.ui.kosync and (NativeWifi.applies(require("device")) or self.settings.quiet_sync ~= false) then
        pcall(QuietSync.install, self.ui.kosync, require("device"))
    end
    -- Bottom-right corner and the right part of the status bar (crossplay_corner.lua).
    if self.settings.corner_shortcuts ~= false then pcall(Corner.install, self.ui) end
    -- Front-light messages: the level on toggle, and the toast strip cleared on close (crossplay_light.lua).
    pcall(Light.installNotices, self.ui)
    -- AMBOSS Medical Terms answers only in AMBOSS and medically tagged books (crossplay_dict.lua).
    pcall(Dictionary.install, self.ui)
    -- A hold on part of a hyphenated term ("HLA-A3") looks up the whole term, a drag inside one word too
    -- (crossplay_wordhold.lua).
    pcall(WordHold.install, self.ui)
    -- Search that keeps the reader's place: a list of results first, and "Back to page N" on screen until the
    -- search is left (crossplay_search.lua).
    pcall(BookSearch.install, self.ui)
    -- Bookmarks that are easy to find: the toolbar's star opens them, each says what it is, and the reader's
    -- place is a row among them (crossplay_bookmarks.lua).
    pcall(BookMarks.install, self.ui)
    -- A short flick, a slanted swipe and a slow one across the page are swipes, and a swipe that goes back to an
    -- earlier place says so (crossplay_swipes.lua).
    pcall(Swipes.install, self.ui)
    -- A replaced file whose title changed: its new statistics entry takes the old one's reading time at once, after
    -- the statistics plugin has found or made its row this ReaderReady (crossplay_statsmerge.lua).
    local ui = self.ui
    UIManager:nextTick(function()
        local okm, errm = pcall(StatsMerge.afterOpen, ui)
        if not okm then logger.warn("CrossPlay STATS merge on open failed:", errm) end
    end)
end

function CrossPlay:onSuspend()
    -- The firmware's Wi-Fi menu coming up over KOReader arrives as a Suspend: not a sleep, so Wi-Fi stays on.
    if NativeWifi.suspend() then
        logger.info("CrossPlay WIFI native menu: Suspend ignored (the firmware's Wi-Fi menu, no power key)")
        return
    end
    self:touchLogEnd("sleep")
    -- Whether Wi-Fi was on going into the sleep, so the next wake line's drain can be read against it.
    local okw, on = pcall(function() return require("ui/network/manager"):isWifiOn() end)
    self:noteBattery((okw and on or WifiSaver.on_since ~= nil) and "sleep, Wi-Fi was on" or "sleep")
    pcall(Corner.cancel)
    pcall(Bg.stop, "news")
    pcall(Bg.stop, "stats")
    pcall(QuietSync.onSuspend)
    if self.settings.wifi_saver ~= false and WifiSaver.applies(require("device")) then pcall(WifiSaver.onSuspend) end
end

function CrossPlay:onNetworkDisconnecting()
    pcall(WifiSaver.onDisconnecting)
end

function CrossPlay:onNetworkDisconnected()
    checkpoint(self, false)
    pcall(WifiSaver.onDisconnected)
    pcall(Names.onNetwork, "down")
end
function CrossPlay:onResume()
    if NativeWifi.active() then return end -- the firmware's Wi-Fi menu closing, not a wake
    self:noteBattery("wake")
    self:touchLogBegin("wake")
end

--- The X4 import leaves a book waiting until KOReader's statistics know it, which they do once it has been
--- opened here. Wi-Fi usually connects while that book is open (Progress sync), where the automatic import does
--- not run, so closing a book brings the X4's time in now (Wi-Fi up) or at the next connection, when some books
--- wait and the statistics know more books than at the last import, i.e. one was opened here for the first time
--- since (Asir, Dec 12: The No-Stats All-Star still had no X4 time after he opened it).
function CrossPlay:onBookMetadataChanged()
    local ok, repo = pcall(require, "lib/bookshelf_book_repository")
    if ok and type(repo) == "table" and type(repo.invalidateLightMeta) == "function" then
        pcall(repo.invalidateLightMeta)
    end
end

function CrossPlay:onCloseDocument()
    pcall(Corner.cancel)
    -- A HOOPS / RSS post just read does not stay in the reading history (crossplay_books.lua).
    local closed = self.ui and self.ui.document and self.ui.document.file
    if closed then
        local okb, errb = pcall(Books.articleClosed, closed, self.ui)
        if not okb then logger.warn("CrossPlay BOOKS post close failed:", errb) end
    end
    if self.settings.x4_stats == false or (tonumber(self.settings.x4_stats_waiting) or 0) < 1 then return end
    local known = tonumber(self.settings.x4_stats_books)
    local ok, now_books = pcall(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
        local n = tonumber(conn:rowexec("SELECT count(*) FROM book WHERE md5 IS NOT NULL;"))
        conn:close()
        return n
    end)
    if not ok or not now_books or (known and now_books <= known) then return end
    CrossPlay.x4_due = true
    UIManager:scheduleIn(3, function()
        local FileManager = require("apps/filemanager/filemanager")
        local cp = FileManager.instance and FileManager.instance.crossplay
        if not (cp and CrossPlay.x4_due and NetworkMgr:isOnline()) or SyncAll.busy() then return end
        CrossPlay.x4_due = nil
        CrossPlay.last_x4_auto = os.time()
        logger.info(string.format("CrossPlay STATS X4 %s book(s) wait and a book was opened here for the first time: importing",
            tostring(cp.settings.x4_stats_waiting)))
        cp:importX4Stats(true)
    end)
end

-- Device log ---------------------------------------------------------------

--- What the upload needs, or nil and why not.
function CrossPlay:logArgs()
    if not self.settings.send_log then return nil, _("Sending the device log is turned off.") end
    local creds, err = self:getCredentials()
    if not creds then return nil, err end
    local path = self.settings.log_path or DevLog.findLog(DataStorage:getDataDir())
    if not path then return nil, _("KOReader's log file (crash.log) was not found.") end
    local Device = require("device")
    return {
        path = path,
        cursor = self.settings.log_cursor,
        creds = creds,
        dev = DevLog.deviceName(Device.model),
        fw = ("KOReader " .. (require("version"):getShortVersion() or "?") .. " CrossPlay " .. VERSION):sub(1, 40),
        boot = CrossPlay.started_at or os.time(),
        up_ms = 1000 * (os.time() - (CrossPlay.started_at or os.time())),
    }
end

--- Sends the log; call inside Trapper:wrap. Interactive shows a message and a cancel box; automatic is
-- invisible (a tap anywhere cancels it, and nothing is lost: the cursor only moves on an ok answer).
-- report (Sync everything): behind the download meter, and why it could not go goes into this list.
function CrossPlay:uploadLogWrapped(interactive, report)
    -- A current reading goes up with every log.
    if self.settings.send_log then self:noteBattery("log") end
    pcall(ShelfLog.log, "upload") -- (and what the shelves are set to, when that changed)
    local args, why = self:logArgs()
    if not args then
        if report then report[#report + 1] = why
        elseif interactive then UIManager:show(InfoMessage:new{ text = why }) end
        return
    end
    local done, res
    if report then
        local _choice
        done, _choice, res = MeterUI.run(function() return DevLog.upload(args) end, {
            title = _("Device log"), detail = _("Sending the new part of the log"),
        })
    else
        done, res = Trapper:dismissableRunInSubprocess(function()
            return DevLog.upload(args)
        end, interactive and _("Sending the device log…\n\nTap to cancel.") or true)
    end
    Trapper:reset()
    if not done or type(res) ~= "table" then return false end
    if res.cursor then self.settings.log_cursor = res.cursor end
    self.settings.log_last = os.time()
    self.settings.log_result = res.ok
        and string.format("sent %d KB in %d part(s)%s", math.ceil((res.sent_bytes or 0) / 1024), res.chunks or 0,
            (res.remaining or 0) > 0 and string.format(", %d KB left for next time", math.ceil(res.remaining / 1024)) or "")
        or ("failed: " .. tostring(res.err))
    self:save()
    CrossPlay.last_log_upload = os.time()
    logger.info("CrossPlay: device log", self.settings.log_result)
    if interactive then
        UIManager:show(InfoMessage:new{
            text = res.ok and T(_("Device log sent to your server: %1."), self.settings.log_result)
                or T(_("Could not send the device log:\n%1"), tostring(res.err)),
            timeout = res.ok and 3 or nil,
        })
    end
    return true
end

--- From the Wi-Fi trigger: a little after it connects (progress sync goes first), at most every 30 minutes.
function CrossPlay:scheduleLogUpload()
    if not self.settings.send_log then return end
    if CrossPlay.last_log_upload and os.time() - CrossPlay.last_log_upload < LOG_EVERY_S then return end
    if CrossPlay.log_scheduled then return end
    CrossPlay.log_scheduled = true
    local at = os.time()
    UIManager:scheduleIn(20, function()
        CrossPlay.log_scheduled = false
        -- In the background, so a book may be open: nothing on screen takes a tap. (Sent meanwhile: the start
        -- after an update's restart sends it sooner, SyncAll.logAfterRestart.)
        if CrossPlay.last_log_upload and CrossPlay.last_log_upload >= at then return end
        if Bg.running("log") or not NetworkMgr:isOnline() or SyncAll.ranSince(at) then return end
        self:uploadLogBackground()
    end)
end

function CrossPlay:sendLogNow()
    NativeWifi.runManual(function()
        if CrossPlay.syncing then
            UIManager:show(InfoMessage:new{ text = _("A sync is running; the log goes up when it ends."), timeout = 3 })
            return
        end
        Trapper:wrap(function()
            CrossPlay.syncing = true
            WifiSaver.hold("sync")
            pcall(self.uploadLogWrapped, self, true)
            WifiSaver.release("sync")
            CrossPlay.syncing = false
        end)
    end, "send device log")
end

-- Updates ------------------------------------------------------------------

function CrossPlay:pluginsDir()
    return self.path:match("^(.*)/[^/]+$")
end

function CrossPlay:finishPluginInstall(plugins_dir, res, target_version)
    local ok, err, installed, notes = Updater.install(plugins_dir, res.plugins)
    if not ok then
        UIManager:show(InfoMessage:new{ text = T(_("The update failed:\n%1"), err) })
        return false
    end
    installed = installed or res.plugins
    local kept = {}
    for name, why in pairs(notes or {}) do
        logger.info("CrossPlay UPDATE " .. name .. ": " .. why)
        if why:find("^kept") or why:find("^version unknown") then kept[#kept + 1] = name end
    end
    pcall(Home.applyDefaults, plugins_dir, true)
    -- Restart on its own once the update is in place (Asir, Dec 15: "The updates should like always auto restart
    -- koreader too. I always click restart and if I don't it was an accident because if the delay there is
    -- before the screen shows up"). No Restart prompt to miss or cancel: say what was installed and restart.
    local done_text = T(_("CrossPlay %1 installed (%2)."), target_version or res.version or "?", table.concat(installed, ", "))
        .. (#kept > 0 and ("\n" .. T(_("Kept your newer copy of %1."), table.concat(kept, ", "))) or "")
        .. "\n\n" .. _("Restarting KOReader…")
    UIManager:show(InfoMessage:new{ text = done_text })
    UIManager:restartKOReader()
    return true
end

function CrossPlay:checkForUpdates()
    local plugins_dir = self:pluginsDir()
    local usb_zip = Updater.findLocalZip(plugins_dir)
    if usb_zip then
        local res = Updater.unpackZip(usb_zip, plugins_dir, false)
        if not (res and res.ok) then
            UIManager:show(InfoMessage:new{
                text = T(_("Found %1 on USB storage, but could not unpack it:\n%2"), usb_zip, res and res.err or "?"),
            })
            return
        end
        local zver = res.version or _("unknown")
        UIManager:show(ConfirmBox:new{
            text = T(_("CrossPlay %1 found on USB storage (%2; you have %3).\n\nInstall it offline?"),
                zver, usb_zip, VERSION),
            ok_text = _("Install"),
            cancel_text = _("Not now"),
            ok_callback = function()
                if self:finishPluginInstall(plugins_dir, res, zver) then
                    os.remove(usb_zip)
                end
            end,
            cancel_callback = function()
                require("ffi/util").purgeDir(plugins_dir .. "/.crossplay-staging")
            end,
        })
        return
    end
    NativeWifi.runManual(function()
        Trapper:wrap(function()
            WifiSaver.hold("update")
            local ok, e = pcall(function()
                local completed, _c, rel = MeterUI.run(function()
                    return Updater.latest()
                end, { title = _("CrossPlay updates"), detail = _("Checking GitHub for a newer release") })
                Trapper:reset()
                if not completed then return end
                if not (rel and rel.ok) then
                    UIManager:show(InfoMessage:new{ text = T(_("Could not check for updates:\n%1"), rel and rel.err or "?") })
                    return
                end
                self.settings.last_update_check = os.time()
                self:save()
                if not Updater.newer(rel.version, VERSION) then
                    UIManager:show(InfoMessage:new{
                        text = T(_("CrossPlay %1 is the newest release."), VERSION), timeout = 3,
                    })
                    return
                end
                local ota_meta
                if rel.ota_url then
                    local ok_o, meta = pcall(require("crossplay_net").getJSON, rel.ota_url, nil, "UPDATE")
                    if ok_o and type(meta) == "table" and meta.version and meta.sha256 and meta.url then
                        local cur_rev = ""
                        local rfh = io.open(DataStorage:getFullDataDir() .. "/git-rev", "r")
                        if rfh then cur_rev = (rfh:read("*l") or ""):gsub("%s+$", ""); rfh:close() end
                        if meta.version ~= cur_rev and Updater.otaFits(meta, cur_rev ~= "" and cur_rev or nil) then ota_meta = meta end
                    end
                end
                local ota_note = ota_meta and ("\n" .. T(_("Also includes KOReader core %1."), ota_meta.version)) or ""
                local go = Trapper:confirm(T(_("CrossPlay %1 is available (you have %2).\n\n%3%4\n\nInstall it?"),
                    rel.version, VERSION, rel.notes or "", ota_note), _("Not now"), _("Install"))
                if not go then
                    Trapper:reset()
                    return
                end
                local done, _c2, res = MeterUI.run(function()
                    local r = Updater.fetch(rel, plugins_dir)
                    if r and r.ok and ota_meta then
                        local ok_s, s_err = Updater.stageKoreaderOta(ota_meta, DataStorage:getDataDir() .. "/ota")
                        if not ok_s then logger.warn("CrossPlay OTA stage skipped:", s_err) end
                    end
                    return r
                end, { title = _("CrossPlay updates"), detail = T(_("Downloading CrossPlay %1"), rel.version),
                    total = tonumber(rel.bytes) })
                Trapper:reset()
                if not done then return end
                if not (res and res.ok) then
                    UIManager:show(InfoMessage:new{ text = T(_("The update failed:\n%1"), res and res.err or "?") })
                    return
                end
                self:finishPluginInstall(plugins_dir, res, rel.version)
            end)
            WifiSaver.release("update")
            if not ok then
                logger.err("CrossPlay: update check failed:", e)
                Trapper:reset()
                UIManager:show(InfoMessage:new{ text = T(_("The update failed:\n%1"), tostring(e)) })
            end
        end)
    end, "check for updates")
end

-- Menu ---------------------------------------------------------------------

local function when(ts)
    if not ts then return _("never") end
    return os.date("%Y-%m-%d %H:%M", ts)
end

function CrossPlay:showAbout()
    local creds = self:getCredentials()
    local okv, versions = pcall(Hooks.versions, self:pluginsDir())
    UIManager:show(InfoMessage:new{
        text = T(_("CrossPlay %1\n\nServer: %2\nBooks folder: %3\nBooks to sync: %4\nLast check: %5\nLast sync: %6\n%7\n\nLast news refresh: %9\n%10\n\nPlugins folder: %8\n\nThird-party plugins: %11\nHooks into them: %12"),
            VERSION,
            creds and (creds.server .. " (" .. creds.username .. ")") or _("not signed in"),
            self.settings.books_dir,
            self.settings.scope == "all" and _("whole library") or _("shelf picks"),
            when(self.settings.last_check),
            when(self.settings.last_sync),
            self.settings.last_result or "",
            self:pluginsDir(),
            when(self.settings.news_last),
            self.settings.news_result or "",
            okv and versions or _("unknown"),
            Hooks.describe()),
    })
end

--- Where PocketBook's automatic light is switched off, from here: its light settings or control panel (InkView),
--- else its desktop (direct startup, no restart), else the steps by hand. Returns the button text and action.
function CrossPlay.lightSettingsAction()
    local NativeApp = require("crossplay_nativeapp")
    if NativeApp.available("light") then
        return _("Open light settings"), function() NativeApp.open("light", "front light settings (held level)") end
    elseif NativeApp.available("panel") then
        return _("Open control panel"), function() NativeApp.open("panel", "control panel (held level)") end
    end
    local okh, Home = pcall(require, "crossplay_devhome")
    if okh and Home.session() == "hook" then
        return _("PocketBook desktop"), function() Home.openDesktop() end
    end
    return nil
end

--- The firmware kept the brightness (or warmth) through several changes in a row (crossplay_light.lua): say why,
--- once per start, with the way to the switch.
function CrossPlay.lightHeld(kind, info)
    info = info or {}
    local what = kind == "warmth" and _("warmth") or _("brightness")
    local cause
    if info.auto == 1 then
        cause = _("PocketBook's automatic light is on, and it sets the light itself.")
    elseif kind == "warmth" then
        cause = _("PocketBook's SMARTlight (automatic warmth) is probably on, and it sets the warmth itself.")
    else
        cause = _("PocketBook's automatic light is probably on, and it sets the light itself.")
    end
    local text = T(_("The %1 stayed at %2 through your last changes.\n\n%3 Turn it off in PocketBook's light settings, and the %1 here works again."),
        what, tostring(info.at or "?"), cause)
    local ok_text, action = CrossPlay.lightSettingsAction()
    if not action then
        UIManager:show(InfoMessage:new{ text = text .. "\n\n" .. _("Leave KOReader, swipe down from the top of the screen, and in the light panel turn the automatic switch off.") })
        return
    end
    UIManager:show(ConfirmBox:new{ text = text, ok_text = ok_text, cancel_text = _("Not now"), ok_callback = action })
end

--- Tools > CrossPlay > Direct startup, USB, Bluetooth: the startup switch, PocketBook's desktop without a restart,
--- and PocketBook's own windows over KOReader.
function CrossPlay:pocketbookMenu()
    local NativeApp = require("crossplay_nativeapp")
    local labels = {
        panel = _("Control panel (light, Bluetooth, Wi-Fi)"),
        light = _("Front light settings (automatic light)"),
        bt = _("Bluetooth"),
        a2dp = _("Bluetooth headphones"),
    }
    local rows = {
        {
            text = _("Start straight into KOReader"),
            help_text = _("Try direct startup for one boot. It stays enabled only if you confirm inside KOReader. For USB file transfer or Bluetooth, the next row opens PocketBook's desktop without a restart."),
            checked_func = function() return self:devhomeAvailable() and self:devhome().wanted() end,
            enabled_func = function() return self:devhomeAvailable() end,
            callback = function()
                if self:devhomeAvailable() then self:devhome().prompt() end
            end,
        },
        {
            text = _("PocketBook desktop (USB, Bluetooth; no restart)"),
            help_text = _("Closes KOReader and opens PocketBook's own home screen: USB file transfer to a computer, Bluetooth pairing, PocketBook's settings. With direct startup kept, the next start is KOReader again; to come back sooner, open KOReader from PocketBook's applications."),
            enabled_func = function() return self:devhomeAvailable() end,
            callback = function() self:devhome().openDesktop() end,
            separator = true,
        },
    }
    for _i, key in ipairs(NativeApp.ORDER) do
        rows[#rows + 1] = {
            text_func = function()
                return NativeApp.available(key) and labels[key] or T(_("%1 (not in this firmware)"), labels[key])
            end,
            help_text = T(_("Opens PocketBook's own window over KOReader (InkView %1). New in CrossPlay 0.4: if it does not close, use its own back or close button."), NativeApp.CALLS[key].fn),
            enabled_func = function() return NativeApp.available(key) end,
            callback = function()
                -- After the menu has closed and repainted, so the firmware's window opens over the book or library.
                UIManager:scheduleIn(0.3, function()
                    local ok, why = NativeApp.open(key, labels[key])
                    if not ok and why ~= "open" then
                        UIManager:show(InfoMessage:new{ text = _("PocketBook did not open it. The log has the details."), timeout = 4 })
                    end
                end)
            end,
        }
    end
    return rows
end

function CrossPlay:testLight()
    UIManager:show(InfoMessage:new{ text = _("Testing the front light: it will dim, brighten and change warmth for about 10 seconds."), timeout = 3 })
    Light.test(require("device"), function(seconds, fn) UIManager:scheduleIn(seconds, fn) end, function(verdict, shown)
        -- No timeout when the level never moved: the fix is in the text, so it stays until tapped.
        local stuck = verdict:find("same level", 1, true) ~= nil
        local ok_text, action
        if stuck then ok_text, action = CrossPlay.lightSettingsAction() end
        if action then
            UIManager:show(ConfirmBox:new{ text = T(_("Light test done: %1\n\nSending the log to your server."), shown or verdict),
                ok_text = ok_text, cancel_text = _("Close"), ok_callback = action })
        else
            UIManager:show(InfoMessage:new{ text = T(_("Light test done: %1\n\nSending the log to your server."), shown or verdict), timeout = (not stuck) and 4 or nil })
        end
        UIManager:scheduleIn(1, function() self:sendLogNow() end)
    end)
end

function CrossPlay:homeScreenMenu()
    local dir = self:pluginsDir()
    local names = {
        kinda = _("Kindle-style (Kinda)"),
        bookshelf_kinda = _("Bookshelf + Kinda's reading menus"),
        bookshelf = _("Bookshelf"),
        filebrowser = _("KOReader's file browser"),
    }
    local function item(choice, help)
        return {
            text = names[choice],
            help_text = help,
            radio = true,
            enabled_func = function()
                if choice == "bookshelf_kinda" then return Home.installed(dir, "bookshelf") and Home.installed(dir, "kinda") end
                return choice == "filebrowser" or Home.installed(dir, choice)
            end,
            checked_func = function() return Home.current(dir) == choice end,
            callback = function()
                if Home.current(dir) == choice then return end
                Home.set(choice, dir)
                UIManager:askForRestart(T(_("The home screen will be %1 after a restart."), names[choice]))
            end,
        }
    end
    return {
        text_func = function() return T(_("Home screen: %1"), names[Home.current(dir)]) end,
        sub_item_table = {
            item("kinda", _("A Kindle-like Home: search, your library with the current book large, Up next, New in your library, and a Home | book | Library bar. Tapping the middle of a page shows a Kindle-style reading toolbar. Settings are under Tools > Kinda.\n\nButtons on Home: forward opens your book, back opens the Library.")),
            item("bookshelf_kinda", _("Bookshelf's shelves as the home screen, with Kinda's menus inside a book: tap the middle of a page for the toolbar (Home, Aa, Go To, Pages, Search, Bookmark, Settings and a page slider), swipe down from the top for the control centre, and a Kindle-style Settings list, at Kinda's Standard size so the bars stay slim (Tools > Kinda > Interface size changes it). Kinda's own Home screen and Library bar are off.")),
            item("bookshelf", _("Covers on shelves: the current book on top, then tabs such as Home, Recent, Series and Genres. The page buttons turn its pages. Its settings are in the library's menu under Bookshelf. Inside a book you get KOReader's own menus.")),
            item("filebrowser", _("KOReader's own folder list, as before.")),
        },
    }
end

--- The PocketBook desktop swap is only meaningful on a PocketBook.
function CrossPlay:devhomeAvailable()
    local Device = require("device")
    return Caps.has("supports_guarded_boot", Device) and Caps.has("pocketbook", Device)
end

function CrossPlay:devhome()
    self._devhome = self._devhome or require("crossplay_devhome")
    return self._devhome
end

function CrossPlay:manualWifiRow()
    -- Bookshelf and Kinda need not pass a TouchMenu. The stock toggle dereferences it on completion.
    return {
        text = _("Wi-Fi connection (manual only)"),
        help_text = _("Tap to switch Wi-Fi on or off. Opening a book, waking and background jobs never start Wi-Fi. Progress sync uses an existing connection."),
        checked_func = function() return NetworkMgr:isWifiOn() end,
        callback = function(menu)
            local refresh = type(menu) == "table" and menu.updateItems and function() menu:updateItems() end or nil
            if NetworkMgr:isWifiOn() then
                NetworkMgr:toggleWifiOff(refresh, true)
            else
                NetworkMgr:toggleWifiOn(refresh, false, true)
            end
        end,
    }
end

--- Settings > CrossPlay > Sync & update includes: which stages a run does (crossplay_syncall.lua).
function CrossPlay:syncAllProfileMenu()
    local names = {
        progress = _("Reading progress (positions up, newer one down)"),
        books = _("Books"),
        amboss = _("AMBOSS (highlights, answers, plan)"),
        school = _("School (answers both ways, exams)"),
        stats = _("Reading time (X4 in, this reader up)"),
        news = _("News (feeds due; the slow one)"),
        dictionary = _("English dictionary (once, when there is none)"),
        log = _("Device log"),
        update = _("CrossPlay updates (checked first; asks before installing)"),
    }
    local rows = {}
    for _i, st in ipairs(SyncAll.STAGES) do
        local id = st.id
        rows[#rows + 1] = {
            text = names[id] or st.label,
            checked_func = function() return SyncAll.profile(self.settings)[id] end,
            callback = function()
                local own = type(self.settings.sync_all) == "table" and self.settings.sync_all or {}
                own[id] = not SyncAll.profile(self.settings)[id]
                self.settings.sync_all = own
                self:save()
            end,
            keep_menu_open = true,
        }
    end
    return { text = _("Sync & update includes"), sub_item_table = rows }
end

function CrossPlay:addToMainMenu(menu_items)
    -- The home-screen switch also stands on its own as a Tools row ("Home screen: Kindle-style (Kinda) >"), so it is
    -- readable and one tap from Settings > Tools, not only inside CrossPlay (Asir, Dec 12: "I don't see the
    -- bookshelf setting" while it sat three taps deep under a row named after the current choice).
    local verta = NativeWifi.applies(require("device"))
    if verta then
        -- Unified updater in CrossPlay handles both plugins and KOReader OTA on Verta.
        menu_items.ota_update = nil
    end
    local home_menu = self:homeScreenMenu()
    home_menu.sorting_hint = "tools"
    menu_items.crossplay_home = home_menu
    -- In a book: the switch for crossplay_swipes.lua, last in Settings > Taps and gestures.
    if self.ui and self.ui.document then menu_items.crossplay_swipes = Swipes.menuRow() end
    menu_items.crossplay = {
        text = _("CrossPlay"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text_func = function()
                    local last = self.settings.sync_all_last
                    return last and T(_("Sync & update now (last %1)"), os.date("%b %d %H:%M", last))
                        or _("Sync & update now")
                end,
                help_text = _("One tap, one Wi-Fi question. First a check for a newer CrossPlay release: when there is one it asks at once, and Install puts it in when the sync is done (KOReader then restarts by itself and shows what the sync did). Then reading positions up and the open book's newer one down, new and changed books, AMBOSS highlights, answers and plan, reading time both ways with the sync server (the X4's in, this reader's up), news when included and the device log. One summary at the end; if this turned Wi-Fi on, it offers to turn it off. Also in Bookshelf's start menu, and as the action \"CrossPlay: sync & update now\" for Hold Home in Button shortcuts."),
                -- The menu stays open, as for the log and the update check: the run shows its own box and summary over
                -- it (Asir, Dec 14: Sync books "kicked me out" of the menu back to the book page).
                callback = function(touchmenu_instance)
                    self:syncEverything(function() refreshMenuIfShown(touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            self:syncAllProfileMenu(),
            {
                text_func = function()
                    return T(_("Send device log now (last: %1)"), when(self.settings.log_last))
                end,
                callback = function(touchmenu_instance)
                    self:sendLogNow()
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
                keep_menu_open = true,
            },
            -- The single syncs Sync & update now does in one go, one level down, so the list still fits on one
            -- Verta page: 11 rows, a full page (reach_test; Asir, Dec 12: no second page to reach the log).
            {
                text = _("Sync just one"),
                sub_item_table = {
                    {
                        text = _("Sync books now"),
                        callback = function() self:syncBooks(false) end,
                        keep_menu_open = true,
                    },
                    {
                        text = _("Get the English dictionary"),
                        help_text = _("A general English dictionary (English-English Wiktionary, 22 MB, free) for every book; AMBOSS Medical Terms then answers only in AMBOSS and medically tagged books. Sync & update and Sync books fetch it once on their own when the reader has none."),
                        callback = function() self:getDictionary() end,
                        keep_menu_open = true,
                    },
                    {
                        text = _("Refresh news (feeds due)"),
                        help_text = _("Reads the news feeds (HOOPS and the rest of News downloader's list) not read in the last 30 minutes, the one read longest ago first, 45 seconds each, with a download meter, Skip and Stop. A stopped refresh carries on where it stopped next time."),
                        callback = function() self:refreshNews("due", false) end,
                        keep_menu_open = true,
                    },
                    {
                        text_func = function()
                            local last = self.settings.x4_stats_last
                            return last and T(_("Bring in reading time from the X4 (last %1)"), os.date("%b %d %H:%M", last))
                                or _("Bring in reading time from the X4")
                        end,
                        help_text = _("Adds the reading sessions your X4 Pro sent to the sync server to KOReader's statistics, so Statistics and Reading Stats count both readers. Time is exact; pages are estimated from the positions the X4 synced. A book gets its X4 time once it has been opened on this reader. Runs on its own when Wi-Fi connects, at most every 30 minutes. Sync & update now also sends this reader's reading time up."),
                        callback = function() self:importX4Stats(false) end,
                        keep_menu_open = true,
                    },
                },
            },
            self:homeScreenMenu(),
            {
                text = _("Corner shortcuts in a book"),
                help_text = _("In a book, the bottom-right corner and the right part of the status bar: two taps turn night mode on or off. One tap does what a tap on the rest of the status bar does (it shows its next content), after waiting 0.4 s for a second tap; it never turns the page. To turn the screen, hold a page button. In the library: the front light in the top-left corner, and in the top-right corner the rotation menu (two taps: night mode)."),
                checked_func = function() return self.settings.corner_shortcuts ~= false end,
                callback = function(touchmenu_instance)
                    self.settings.corner_shortcuts = self.settings.corner_shortcuts == false
                    self:save()
                    if self.settings.corner_shortcuts == false then
                        pcall(Corner.remove, self.ui)
                    else
                        pcall(Corner.install, self.ui)
                    end
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
                keep_menu_open = true,
            },
            {
                -- One row for both, so CrossPlay's list stays one page (11 rows; tools/crossplay/headless/reach_test.lua).
                pocketbook_row = true,
                text = _("Direct startup, USB, Bluetooth"),
                help_text = _("Start straight into KOReader; PocketBook's desktop for USB file transfer and Bluetooth, without a restart; PocketBook's control panel, light settings and Bluetooth over KOReader."),
                enabled_func = function() return Caps.has("pocketbook_menu") end,
                sub_item_table_func = function() return self:pocketbookMenu() end,
                separator = true,
            },
            {
                text = _("Books and news"),
                help_text = _("Which books to sync, the folder, what happens when Wi-Fi connects, and refreshing every news feed."),
                sub_item_table = {
                    {
                        text = _("Refresh all news"),
                        help_text = _("Reads every news feed again, however recently it was read, the one read longest ago first."),
                        callback = function() self:refreshNews("all", false) end,
                        keep_menu_open = true,
                    },
                    {
                        text_func = function()
                            return T(_("Books to sync: %1"), self.settings.scope == "all" and _("whole library") or _("shelf picks"))
                        end,
                        sub_item_table = {
                            {
                                text = _("Whole library"),
                                help_text = _("Every book the server has, whatever was picked for the X4."),
                                checked_func = function() return self.settings.scope == "all" end,
                                callback = function() self.settings.scope = "all"; self:save() end,
                                radio = true,
                            },
                            {
                                text = _("Shelf picks (same as the X4)"),
                                help_text = _("Only the books ticked in the CrossPoint Relay app's Books tab."),
                                checked_func = function() return self.settings.scope == "shelf" end,
                                callback = function() self.settings.scope = "shelf"; self:save() end,
                                radio = true,
                            },
                        },
                    },
                    {
                        text = _("Full-size originals"),
                        help_text = _("Download the original EPUB instead of the X4's small e-ink edition for books over 1 MB. The text is identical; pictures are sharper. Changed files update on the next Sync Books."),
                        checked_func = function() return self.settings.originals end,
                        callback = function() self.settings.originals = not self.settings.originals; self:save() end,
                    },
                    {
                        text_func = function()
                            local label = ({ ask = _("ask"), download = _("download"), off = _("off") })[self.settings.on_wifi] or _("ask")
                            return T(_("When Wi-Fi connects: %1"), label)
                        end,
                        help_text = _("Checks for new or updated books when Wi-Fi connects while you are in the library (never while a book is open), at most every few hours."),
                        sub_item_table = {
                            {
                                text = _("Ask before downloading"),
                                checked_func = function() return self.settings.on_wifi == "ask" end,
                                callback = function() self.settings.on_wifi = "ask"; self:save() end,
                                radio = true,
                            },
                            {
                                text = _("Download without asking"),
                                checked_func = function() return self.settings.on_wifi == "download" end,
                                callback = function() self.settings.on_wifi = "download"; self:save() end,
                                radio = true,
                            },
                            {
                                text = _("Off"),
                                checked_func = function() return self.settings.on_wifi == "off" end,
                                callback = function() self.settings.on_wifi = "off"; self:save() end,
                                radio = true,
                            },
                            {
                                text = _("Also refresh News (HOOPS and feeds)"),
                                checked_func = function() return self.settings.on_wifi_news end,
                                callback = function() self.settings.on_wifi_news = not self.settings.on_wifi_news; self:save() end,
                                separator = true,
                            },
                        },
                    },
                    {
                        text_func = function() return T(_("Books folder: %1"), self.settings.books_dir) end,
                        callback = function(touchmenu_instance)
                            require("ui/downloadmgr"):new{
                                onConfirm = function(path)
                                    self.settings.books_dir = path
                                    self:save()
                                    if touchmenu_instance then touchmenu_instance:updateItems() end
                                end,
                            }:chooseDir(self.settings.books_dir)
                        end,
                        keep_menu_open = true,
                    },
                },
            },
            {
                text = _("Wi-Fi and battery"),
                help_text = verta and _("Only you can turn Wi-Fi on. Offline progress is saved until you reconnect. For other online apps, turn on Wi-Fi first.")
                    or _("Switching Wi-Fi off when it is not in use, and connecting quietly for Progress sync."),
                sub_item_table = {
                    {
                        text = _("Wi-Fi off when not in use"),
                        help_text = _("KOReader on PocketBook keeps Wi-Fi on once it connects, through sleep too, which drains the battery. With this on, Wi-Fi switches off when the reader sleeps (or KOReader goes to the background) and after about one minute without real use while you read. Active syncs and downloads keep the connection open while you use them."),
                        checked_func = function() return self.settings.wifi_saver ~= false end,
                        callback = function()
                            self.settings.wifi_saver = self.settings.wifi_saver == false
                            if self.settings.wifi_saver == false then pcall(WifiSaver.stopChecks) end
                            self:save()
                        end,
                    },
                    verta and self:manualWifiRow() or {
                        text = _("Progress sync connects quietly"),
                        help_text = _("When a book opens or the reader wakes with Wi-Fi off, Progress sync turns Wi-Fi on in the background instead of showing \"Connecting to Wi-Fi…\" and waiting. Going to sleep offline keeps the position for the next connection. Turn this off to get KOReader's own behaviour back."),
                        checked_func = function() return self.settings.quiet_sync ~= false end,
                        callback = function()
                            self.settings.quiet_sync = self.settings.quiet_sync == false
                            self:save()
                            UIManager:show(InfoMessage:new{ text = _("Takes effect the next time a book is opened."), timeout = 3 })
                        end,
                    },
                    {
                        text = _("Progress sync (auto)"),
                        help_text = _("Automatically push and pull reading progress on page turns and book open/close, even when toggled from outside a book."),
                        checked_func = function()
                            local ks = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
                            return ks:isTrue("auto_sync")
                        end,
                        callback = function(touchmenu_instance)
                            local ks = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
                            local nxt = not ks:isTrue("auto_sync")
                            ks:saveSetting("auto_sync", nxt)
                            ks:flush()
                            local ok_pl, PL = pcall(require, "pluginloader")
                            local kosync = ok_pl and PL and type(PL.getPluginInstance) == "function" and PL:getPluginInstance("kosync")
                            if kosync and kosync.settings then
                                kosync.settings.auto_sync = nxt
                                if kosync.onFlushSettings then pcall(kosync.onFlushSettings, kosync) end
                            end
                            if touchmenu_instance then touchmenu_instance:updateItems() end
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = _("Faster connections"),
                        help_text = _("While Wi-Fi is on, a server's address is looked up once and remembered for ten minutes, an address that answers is tried before one that does not, and a lookup that gets no answer is repeated after one second instead of five. Turn this off to get KOReader's own behaviour back."),
                        checked_func = function() return self.settings.fast_connect ~= false end,
                        callback = function()
                            self.settings.fast_connect = self.settings.fast_connect == false
                            Names.enabled = self.settings.fast_connect ~= false
                            if Names.enabled then pcall(Names.install) else pcall(Names.forgetAll) end
                            self:save()
                        end,
                    },
                    {
                        text = _("Deep sleep while locked (2 h)"),
                        help_text = _("Uses InkView deep sleep (2-hour wakeup quantum instead of 30-minute shallow standby) when locked under Direct Startup. Run 'Test deep sleep (60 s)' first to verify hardware wake on your Verta."),
                        enabled_func = function() return Caps.has("direct_boot_lock") end,
                        checked_func = function() return G_reader_settings:isTrue("crossplay_deep_sleep") end,
                        callback = function(touchmenu_instance)
                            G_reader_settings:flipNilOrFalse("crossplay_deep_sleep")
                            G_reader_settings:flush()
                            if touchmenu_instance then touchmenu_instance:updateItems() end
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = _("Test deep sleep (60 s)"),
                        help_text = _("Safe 60-second deep sleep probe: puts the Verta into deep sleep with a 60-second RTC alarm. Press Power after 5 s to test waking; if Power does not wake it, the RTC alarm wakes it automatically in 60 s."),
                        enabled_func = function() return Caps.has("direct_boot_lock") end,
                        callback = function()
                            UIManager:show(ConfirmBox:new{
                                text = _("The Verta will enter deep sleep for up to 60 seconds.\n\nWait 5 seconds, then press Power to wake. If Power does not wake it, it will wake automatically after 60 seconds."),
                                ok_text = _("Sleep 60 s"),
                                ok_callback = function()
                                    UIManager:nextTick(function()
                                        local ok_l, Lock = pcall(require, "verta_lock")
                                        if ok_l and type(Lock.probeDeepSleep) == "function" then
                                            Lock:probeDeepSleep(function(_ok, msg)
                                                UIManager:show(InfoMessage:new{ text = _("Deep sleep probe: ") .. tostring(msg), timeout = 5 })
                                            end)
                                        else
                                            UIManager:show(InfoMessage:new{ text = _("Deep sleep probe is only available in Direct Startup."), timeout = 4 })
                                        end
                                    end)
                                end,
                            })
                        end,
                        keep_menu_open = true,
                    },
                    {
                        text = _("Audiobook plugin (requires restart)"),
                        help_text = _("Off by default on the Verta when unused, saving ~25 background shell checks per book open/close and 60-second timers. Turn on when using Audiobookshelf / Bluetooth read-along."),
                        checked_func = function()
                            local d = G_reader_settings:readSetting("plugins_disabled")
                            return not (type(d) == "table" and d.audiobook)
                        end,
                        callback = function()
                            local d = G_reader_settings:readSetting("plugins_disabled")
                            if type(d) ~= "table" then d = {} end
                            d.audiobook = not d.audiobook
                            G_reader_settings:saveSetting("plugins_disabled", d)
                            G_reader_settings:flush()
                            UIManager:askForRestart(_("Restart KOReader to apply the Audiobook plugin change."))
                        end,
                        keep_menu_open = true,
                    },
                },
            },
            {
                text = _("Log and diagnostics"),
                help_text = _("Sending the log automatically, the front light test and the version."),
                sub_item_table = {
                    {
                        text = _("Send device log to server"),
                        help_text = _("Sends KOReader's log to your server after Sync Books and on Wi-Fi connection (at most once every 30 minutes for that trigger, even with a book open). It can include book titles and network names. Battery diagnostics record page update counts, CPU time and occasional battery and light readings, and how the screen was touched each time the reader was awake (how many fingers, which kinds of gesture, button presses; counts only). They do not wake the reader or start Wi-Fi."),
                        checked_func = function() return self.settings.send_log end,
                        callback = function()
                            self.settings.send_log = not self.settings.send_log
                            CrossPlay.battery_trace = nil
                            self:touchLogBegin("on") -- off: the touch counts stop at once; on: they start from here
                            self:save()
                        end,
                    },
                    {
                        text = _("Test front light (writes to the log)"),
                        help_text = _("Sets the light low, high, warm and cool, a few seconds apart, notes what the reader reports after each step, puts your setting back, and sends the log to your server."),
                        enabled_func = function() return Caps.has("light_probe") end,
                        callback = function() self:testLight() end,
                    },
                    {
                        text = _("About CrossPlay"),
                        callback = function() self:showAbout() end,
                        keep_menu_open = true,
                    },
                },
            },
},
    }
    -- Kobo Libra Colour: PocketBook's row would be greyed out there; the two Kobo switches take its place.
    if Caps.has("kobo_autostart", require("device")) then
        local rows = menu_items.crossplay.sub_item_table
        rows.max_per_page = 11 -- one row more than KOReader's ten; its screen has the room
        for i, row in ipairs(rows) do
            if row.pocketbook_row then
                table.remove(rows, i)
                for k, r in ipairs(require("crossplay_autostart").menuRows()) do table.insert(rows, i + k - 1, r) end
                break
            end
        end
    end
end

return CrossPlay