--[[--
Bookshelf's start menu opened and closed in two or three pieces on the Verta.

Bookshelf paints that menu with a "reveal" animation: `lib/bookshelf_page_wipe.lua` sends the panel in a
strip of refreshes at a time (`start_menu_animation`, "fast" by default), which on this panel reads as two
or three laggy steps taking a good part of a second (Asir, Dec 13: "the hamburger menu on the bookshelf home
screen opens and closes in like 2-3 weird laggy parts"). The same setting drives the close wipe, so both are
affected. Off, the menu appears and goes in one refresh.

Written through Bookshelf's own settings store (`lib/bookshelf_settings_store.lua`), and only when that key has
never been set: Bookshelf's own Settings > Start menu animation still lists it, and choosing a speed there
afterwards wins.

Revision 3 (Dec 14) adds `show_close_msg` = false, the same way: leaving a book that has to really close
showed a "Closing book..." box for the second or so the close takes (Asir, Dec 14: "Why does that even need
to show up there for a second"). Bookshelf's Settings > Behaviour > Closing book notification still turns it
back on. Each key is checked on its own, so a Verta that already has the animation set still gets this one.

Same day: the common reason a book had to really close was the orientation. Bookshelf parks the reader (the
shelf slides over the open book, nothing is closed, the same book reopens at once), but refuses when the
screen was turned while reading, so the shelf can come back in the orientation it had (its issue #266). He
reads in landscape from a portrait shelf, so every exit was a full close. `installPark` lets the shelf take
the orientation the reader is held in instead; the park then goes ahead. Bookshelf re-lays the shelf out
for the new size (it hears the turn while under the book), checked headless with screenshots.

Revision 1 (0.3.22) wrote the settings FILE behind Bookshelf's back. Bookshelf had already read that file into
memory when CrossPlay started, so the animation stayed on, and its own next save (a second later, at start)
wrote the file back without the key. The revision was recorded anyway, so the Verta kept the animation
(measured headless with the real start order, Dec 14). Revision 2 goes through the store, which changes the
running value and the file together, and runs again where revision 1 was recorded.

Revision 5 (Dec 20): the swipe up for full screen shelves was never switched off. Revision 4 (0.5.0, after Asir's
Dec 14 photo of the expanded shelf, "I somehow did this and idk how to get the old home screen back") wrote
`full_screen_up` = false, and the Verta's log has the line saying so (Dec 15, 15:59). Bookshelf reads that key
nowhere: its gestures are stored as `gesture_<id>` (`lib/bookshelf_gestures.lua`; only `expanded_swipe_back` keeps
an older name), and its swipe-up handler asks `Gestures.on("full_screen_up")`. Measured headless with the real
Bookshelf and a real swipe up on the shelf: with revision 4's key stored, the shelves still went full screen.
The key is now the one Bookshelf reads, still only while never set, and the revision runs once more. Bookshelf's
Settings > Behavior > Bookshelf gestures still lists it, and ticking it there wins. Revision 4's key stays in
Bookshelf's settings, where nothing reads it.
]]

local logger = require("logger")
local Caps = require("crossplay_device")
local Hooks = require("crossplay_hooks")

local ShelfTweaks = {}

ShelfTweaks.REV = 5

-- Bookshelf settings CrossPlay picks on the Verta, each only while it has never been set.
ShelfTweaks.DEFAULTS = {
    { key = "start_menu_animation", value = "off", why = "it opened in 2-3 laggy steps" },
    { key = "show_close_msg", value = false, why = "the Closing book box over each full close" },
    { key = "home_expanded", value = false, why = "avoid accidental full-screen shelf lock-in" },
    -- Bookshelf's gesture "full_screen_up": stored under gesture_<id> (see revision 5 above).
    { key = "gesture_full_screen_up", value = false, why = "avoid accidental swipe-up shelf lock-in" },
}

--- Bookshelf's settings store, or nil when Bookshelf is not installed.
function ShelfTweaks.store()
    return Hooks.target("bookshelf.settings_defaults")
end

function ShelfTweaks.applies(Device)
    return Device ~= nil and Caps.has("disable_wipe_anim", Device)
end

--- Writes each default in DEFAULTS that has never been set, once per revision. Returns true when it wrote one.
-- `store` is for tests: a stand-in store, or false for "Bookshelf is not installed".
function ShelfTweaks.install(Device, store)
    if not ShelfTweaks.applies(Device) then
        if store == nil then Hooks.note("bookshelf.settings_defaults", "n/a", "not the Verta") end
        return false
    end
    if (tonumber(G_reader_settings:readSetting("crossplay_shelf_tweaks_rev")) or 0) >= ShelfTweaks.REV then
        -- Done at an earlier start: only look at Bookshelf when it has loaded its settings store already.
        if store == nil then
            Hooks.probe("bookshelf.settings_defaults", { noload = true, idle = { "n/a", "defaults already applied" } })
        end
        return false
    end
    local Store = store
    if Store == nil then Store = ShelfTweaks.store() end
    if Store and store == nil then Hooks.confirm("bookshelf.settings_defaults") end
    if not Store then
        -- No Bookshelf: nothing to set, and the revision stays open for a start where it is there.
        return false
    end
    G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", ShelfTweaks.REV)
    local wrote = false
    for _, d in ipairs(ShelfTweaks.DEFAULTS) do
        local chosen = Store.read(d.key)
        if chosen ~= nil then
            logger.info("CrossPlay SHELF tweaks: " .. d.key .. " already " .. tostring(chosen) .. ", left alone")
        else
            local ok, err = pcall(Store.save, d.key, d.value)
            if not ok then
                logger.warn("CrossPlay SHELF tweaks: could not save " .. d.key .. " through Bookshelf:", err)
                if store == nil then
                    Hooks.failed["bookshelf.settings_defaults"] = true
                    Hooks.note("bookshelf.settings_defaults", "skipped", "settings_store.save failed for " .. d.key)
                end
                G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0)
                return wrote
            end
            logger.info("CrossPlay SHELF tweaks: " .. d.key .. " = " .. tostring(d.value) .. " through Bookshelf's settings (" .. d.why .. ")")
            wrote = true
        end
    end
    return wrote
end

--- Bookshelf's reader-park module, or nil.
function ShelfTweaks.parkModule()
    return Hooks.target("bookshelf.park")
end

--- Leaving a book the screen was turned in: the shelf takes the reader's orientation, so Bookshelf parks
-- the book instead of closing it. Wraps Park.park once; returns true when it installed the wrapper.
-- `Park` is for tests.
function ShelfTweaks.installPark(Device, Park)
    local reported = Park == nil -- a stand-in module from a test is not reported
    if not (Device ~= nil and Caps.has("shelf_follows_rotation", Device)) then
        if reported then Hooks.note("bookshelf.park", "n/a", "not the Verta") end
        return false
    end
    Park = Park or ShelfTweaks.parkModule()
    if not Park then return false end
    if Park._crossplay_follows_orientation then
        if reported then Hooks.confirm("bookshelf.park") end
        return false
    end
    local orig = Park.park
    Park.park = function(plugin, widget, ...)
        local shelf = widget or (plugin and plugin._widget)
        local screen = Device.screen
        local pre = shelf and shelf._pre_read_rotation
        local enabled = not Park.enabled or Park.enabled()
        if enabled and pre ~= nil and screen and screen.getRotationMode then
            local now = screen:getRotationMode()
            if now ~= pre then
                shelf._pre_read_rotation = now
                -- The library keeps its own rotation in fm_rotation_mode (FileManager:setRotationMode reads it
                -- at the next start). The shelf takes the book's orientation here; saving it keeps the next
                -- start in the orientation the shelf was left in, after a crash too (Asir, Dec 15: the reader
                -- restarted in the other landscape after a crash while the shelf had taken rotation 1).
                if not (G_reader_settings and G_reader_settings:isTrue("lock_rotation")) then
                    pcall(G_reader_settings.saveSetting, G_reader_settings, "fm_rotation_mode", now)
                end
                logger.info(string.format("CrossPlay SHELF park: book left at rotation %d, shelf was %d; the shelf takes %d so the book parks", now, pre, now))
            end
        end
        local parked = orig(plugin, widget, ...)
        if not parked then
            logger.info("CrossPlay SHELF park: Bookshelf closed the book instead (park off, or the shelf was not under it)")
        end
        return parked
    end
    Park._crossplay_follows_orientation = true
    if reported then Hooks.confirm("bookshelf.park") end
    logger.info("CrossPlay SHELF park: the shelf follows the reading orientation, so leaving a book parks it")
    return true
end

--- Every other way out of a book closes it (KOReader's own Home, which the Libra uses as it has no Home button, and
-- "Before you go" on a finished book) without asking Park.park. The library then came up in fm_rotation_mode and
-- Bookshelf in the rotation from before the book (Asir, Dec 30: "if I'm reading a book in one orientation and I go to my
-- home screen, it rotates to a different orientation"). A closing book hands both the rotation the screen has.
-- `ReaderUI` is for tests.
function ShelfTweaks.installCloseKeepsRotation(Device, ReaderUI)
    if not (Device ~= nil and Caps.has("shelf_follows_rotation", Device)) then return false end
    ReaderUI = ReaderUI or require("apps/reader/readerui")
    if ReaderUI._crossplay_close_keeps_rotation then return false end
    ReaderUI._crossplay_close_keeps_rotation = true
    local orig = ReaderUI.onClose
    ReaderUI.onClose = function(self, ...)
        local ok, err = pcall(function()
            if G_reader_settings:isTrue("lock_rotation") then return end
            local now = Device.screen:getRotationMode()
            local was = G_reader_settings:readSetting("fm_rotation_mode") or 0
            for _i, entry in ipairs(require("ui/uimanager")._window_stack) do
                local w = entry.widget
                if w.name == "bookshelf" and w._pre_read_rotation ~= nil then
                    was = w._pre_read_rotation
                    w._pre_read_rotation = now
                end
            end
            G_reader_settings:saveSetting("fm_rotation_mode", now)
            if was ~= now then
                logger.info(string.format("CrossPlay SHELF close: book closed at rotation %d, shelf was %d; the shelf takes %d", now, was, now))
            end
        end)
        if not ok then logger.warn("CrossPlay SHELF close: rotation not kept:", err) end
        return orig(self, ...)
    end
    return true
end

--- With Bookshelf as the home screen, Home from a book is the shelf, whatever opened the book. Bookshelf comes back only
-- over a book it opened itself (`_opened_book`); one opened by an AMBOSS list, Reading Stats' "Open book" or a download
-- closed to KOReader's file list. The shelf was gone from the window stack after that, so every later book, opened from
-- the file list, ended there too, and a reader without a Home button had no short way out (Asir, Dec 30: "The buttons I
-- use to mark at finished and then go back to the shelf after I finish an article aren't working on the libra").
-- A HOOPS or RSS post keeps its own way back, to its list (shelf.koplugin main.lua).
--
-- On the Libra the book is parked, as the Verta's Home button does it: the shelf slides over the open book, and Bookshelf
-- closes that later, when nothing is touched. "Before you go" on a finished book and Kinda's "< Home" closed it on the
-- spot, which takes the Libra 3 s (the Verta 1 s) with nothing on the screen to say so. He took the button for broken and
-- tapped the X as well; that tap was read when the shelf came up, and its corner turned night mode or the light on (his
-- log of Dec 30: after 5 of 7 finished articles). Where a book must be closed after all, taps made meanwhile are dropped.
-- `ReaderUI` is for tests.
function ShelfTweaks.installHomeIsShelf(ReaderUI)
    ReaderUI = ReaderUI or require("apps/reader/readerui")
    if ReaderUI._crossplay_home_is_shelf then return false end
    ReaderUI._crossplay_home_is_shelf = true
    local orig = ReaderUI.onHome
    ReaderUI.onHome = function(self, ...)
        local live
        local okw, want = pcall(function()
            if G_reader_settings:readSetting("start_with") ~= "bookshelf" or not self.bookshelf then return false end
            local news = package.loaded["shelf/lib/newsapp"]
            local ret = news and news.pending_return
            if ret and self.document and self.document.file == ret.path then return false end
            for _i, entry in ipairs(require("ui/uimanager")._window_stack) do
                if entry.widget.name == "bookshelf" then live = entry.widget end
            end
            if live and Caps.has("home_parks") then
                local okp, parked = pcall(function()
                    require("ui/uimanager"):setSuspendRepaints(false) -- as ReaderUI:onHome does
                    return require("lib/bookshelf_reader_park").park(self.bookshelf, live)
                end)
                if okp and parked then return "parked" end
                if not okp then logger.warn("CrossPlay SHELF home: the book could not be parked, it is closed:", parked) end
            end
            if live and not live._opened_book then
                logger.info("CrossPlay SHELF home: the book was not opened from the shelf; it closes to the shelf all the same")
                live._opened_book = true -- Bookshelf's own way back (its onCloseDocument)
            end
            return true
        end)
        if okw and want == "parked" then
            logger.info("CrossPlay SHELF home: the shelf is up, the book closes later")
            return true
        end
        local ret = orig(self, ...)
        if okw and want and Caps.has("home_parks") then
            local UIManager = require("ui/uimanager")
            UIManager:tickAfterNext(function()
                pcall(function() require("device").input:inhibitInputUntil(0.3) end)
            end)
        end
        if okw and want and not live then
            -- No shelf under the book: put one over the file list now, before that is painted.
            local ok, err = pcall(function()
                local FileManager = require("apps/filemanager/filemanager")
                local plugin = FileManager.instance and FileManager.instance.bookshelf
                local Repo = require("lib/bookshelf_book_repository")
                if not plugin or not (Repo.hasBookInfoManager and Repo.hasBookInfoManager()) then return end
                logger.info("CrossPlay SHELF home: no shelf under the book; it is opened")
                plugin:show()
            end)
            if not ok then logger.warn("CrossPlay SHELF home: the shelf could not be shown:", err) end
        end
        return ret
    end
    return true
end

--- Bookshelf's start menu: opens on its first page (the top of the list), not its last, and its pager arrows
-- wrap around at both ends.
-- StartMenu:init seeds `_page` past the end ("open on the LAST page ... so the final rows sit by the thumb"), so
-- a menu of two pages opened on its second page every time (Asir, Dec 15: "the menu that opens after I click
-- the hamburger has 2 pages and for some reason it opens in the bottom half by default. this happens for both
-- landscape and portrait"). Wraps StartMenu.init and _build once: the first build of an open seeds page 1.
-- Wraps _pagerRow too: the arrows are always live and the one past an end jumps to the other end (Asir, later
-- Dec 15: "If I'm on the last page of that hamburger menu, then the next page button or whatever should bring me
-- back to the start"). The folder flyout opens at page 1 and wraps the same way.
-- `SM` is for tests (a stand-in class); nil = the real module through the hook registry.
function ShelfTweaks.installStartMenuFirstPage(Device, SM)
    local reported = SM == nil
    if not (Device ~= nil and Caps.has("disable_wipe_anim", Device)) then
        if reported then Hooks.note("bookshelf.start_menu_first_page", "n/a", "not the Verta") end
        return false
    end
    SM = SM or Hooks.target("bookshelf.start_menu_first_page", { load = true })
    if not SM then return false end
    if SM._crossplay_first_page then
        if reported then Hooks.confirm("bookshelf.start_menu_first_page") end
        return false
    end
    if type(SM.init) ~= "function" or type(SM._build) ~= "function" then
        if reported then Hooks.note("bookshelf.start_menu_first_page", "skipped", "StartMenu.init or _build missing") end
        return false
    end
    local orig_init, orig_build = SM.init, SM._build
    function SM:init(...)
        self._cp_open_first_page = true
        return orig_init(self, ...)
    end
    function SM:_build(...)
        if self._cp_open_first_page then
            self._cp_open_first_page = false
            self._page = 1 -- every open starts at the top of the list
        end
        return orig_build(self, ...)
    end
    -- Bookshelf tiles pages from the bottom, so the short remainder sat on page 1 (top) and every lower page was
    -- full: right while the menu opened on its last page, wrong now that it opens at the top. On the Verta in
    -- landscape that put most of the menu on page 2 (13 rows at 9 a page: 4 on page 1, 9 on page 2; Asir,
    -- Dec 15: "The first page of the hamburger menu should show a lot more when in landscape. Rn most if it is
    -- in the second page which makes no sense"). Wrap _pageSlice to tile from the top instead: every page but the
    -- last is full and the short remainder is the last page. Same rows, same order, same pager flags.
    local orig_page_slice = SM._pageSlice
    if type(orig_page_slice) == "function" then
        function SM:_pageSlice(entries, page, max_rows)
            local total = #entries
            if total <= max_rows then return entries, false, false end
            local per = max_rows - 1 -- Bookshelf reserves one row slot for the pager
            local first = (math.max(1, page) - 1) * per + 1
            local last = math.min(first + per - 1, total)
            local out = {}
            for i = first, last do out[#out + 1] = entries[i] end
            return out, first > 1, last < total
        end
    end
    -- The pager arrows wrap around (Asir, Dec 15: "If I'm on the last page of that hamburger menu, then the next
    -- page button or whatever should bring me back to the start"). Both arrows are drawn live, and the arrow
    -- past either end jumps to the other end: forward on the last page goes to page 1; back on page 1 asks for
    -- the last page the way Bookshelf's own init does, with a page past the end that _build clamps (the root's
    -- to the real count, the flyout's in its own clamp in _build). The Verta page buttons wrap in
    -- buttonshortcuts Core.shelfMenuPage.
    local orig_pager_row = SM._pagerRow
    if type(orig_pager_row) == "function" then
        function SM:_pagerRow(wd, has_prev, has_next, on_prev, on_next, is_root)
            local sm = self
            local function go_next()
                if has_next then return on_next() end
                if sm._reload then
                    if is_root then sm._page = 1 else sm._fly_page = 1 end
                    sm:_reload()
                end
            end
            local function go_prev()
                if has_prev then return on_prev() end
                if sm._reload then
                    if is_root then sm._page = #(sm._items or {}) + 1 else sm._fly_page = 9999 end
                    sm:_reload()
                end
            end
            return orig_pager_row(self, wd, true, true, go_prev, go_next, is_root)
        end
    end
    SM._crossplay_first_page = true
    if reported then Hooks.confirm("bookshelf.start_menu_first_page") end
    logger.info("CrossPlay SHELF tweaks: the start menu opens on its first page, full pages below it, and its pager arrows wrap around")
    return true
end

--- Bookshelf's start menu: its modules are not switched off when nothing crashed.
-- Bookshelf marks an open of the start menu as in progress (a file, lib/bookshelf_module_breaker armOpen, from
-- StartMenu:init) and clears the mark at the menu's first paint. A mark that is there when a menu is made means,
-- to Bookshelf, that the paint before it took KOReader down, and that menu comes up with every module off:
-- "Reading stats (disabled - tap to retry)" (its issue #163). With the open animation the menu is painted as it
-- is made. Without it (off on the Verta, ShelfTweaks.DEFAULTS above) the menu is painted at KOReader's next
-- repaint, and KOReader handles every input event that is waiting, then every task that is due, before it
-- repaints (UIManager:handleInput). So two taps on the hamburger that were waiting together left a mark with no
-- crash (Asir, Dec 26: "Earlier it said reading stats were disabled but then it kinda fixed itself"; the Verta's
-- log has Home in a book at 18:08:45, the library made again at 18:08:50, the menu closed from its own button
-- at 18:08:51 and Sync tapped in it at 18:08:53, with KOReader running since the day before):
--   * a book parked under the shelf: each tap asks for the menu once the book is closed. The first makes the
--     menu, the second makes another one over it before any paint, sees the first one's mark and has its modules
--     off. Closing that one showed the first, whole: "it kinda fixed itself";
--   * no book: the first tap makes the menu, the second closes it from its own button before any paint; the
--     mark stays, and the next menu has its modules off.
-- Wraps StartMenu.open and StartMenu.onCloseWidget once:
--   * one start menu at a time: an open while one is on screen is left out;
--   * a menu that goes away before it was ever painted clears the mark. A paint that takes KOReader down never
--     reaches onCloseWidget, so what a real crash leaves still stands.
-- Not only on the Verta: any reader with the animation off has it. `SM` and `UI` are for tests (a stand-in
-- class and window manager); nil = the real ones.
function ShelfTweaks.installStartMenuMark(SM, UI)
    local reported = SM == nil
    SM = SM or Hooks.target("bookshelf.start_menu_mark", { load = true })
    if not SM then return false end
    if SM._crossplay_open_mark then
        if reported then Hooks.confirm("bookshelf.start_menu_mark") end
        return false
    end
    local orig_open, orig_close_widget = SM.open, SM.onCloseWidget
    if type(orig_open) ~= "function" or type(orig_close_widget) ~= "function" then
        if reported then Hooks.note("bookshelf.start_menu_mark", "skipped", "StartMenu.open or onCloseWidget missing") end
        return false
    end
    local function onScreen(menu)
        local ui = UI or require("ui/uimanager")
        for _i, entry in ipairs(ui._window_stack or {}) do
            if entry.widget == menu then return true end
        end
        return false
    end
    SM.open = function(...)
        local live = SM._live
        if live ~= nil and onScreen(live) then
            logger.info("CrossPlay SHELF tweaks: the start menu is already on screen; a second open is left out")
            return
        end
        return orig_open(...)
    end
    -- When it was first drawn, for crossplay_corner.lua (startMenuUnseen).
    local orig_paint = SM.paintTo
    if type(orig_paint) == "function" then
        SM.paintTo = function(self, ...)
            orig_paint(self, ...)
            if not self._crossplay_painted_at then
                local time = require("ui/time")
                self._crossplay_painted_at = time.monotonic()
            end
        end
    end
    function SM:onCloseWidget(...)
        if not self._open_painted then
            self._open_painted = true
            local okb, Breaker = pcall(require, "lib/bookshelf_module_breaker")
            local oks, Store = pcall(require, "lib/bookshelf_settings_store")
            if okb and type(Breaker) == "table" and type(Breaker.endOpen) == "function" then
                pcall(Breaker.endOpen, oks and Store or nil)
                logger.info("CrossPlay SHELF tweaks: the start menu was closed before it was drawn; its open mark is cleared (nothing crashed)")
            end
        end
        return orig_close_widget(self, ...)
    end
    SM._crossplay_open_mark = true
    if reported then Hooks.confirm("bookshelf.start_menu_mark") end
    return true
end

--- Bookshelf's list view: one tap on a book opens it.
-- In the normal (collapsed) shelf Bookshelf makes the first tap on a book a preview: the book goes into the top
-- panel, and a second tap on it opens it ("preview, then commit", on_book_tap in bookshelf_widget.lua). On covers
-- that is how a book's title and blurb get read. A list row shows them already, and the preview changes only the
-- top panel, so on the Verta the first tap on a row looked like nothing. The firmer second press it invited
-- passed the 900 ms hold line and opened the book's details on their Edit tab (Asir, Dec 16: "If I click the
-- description, then it opens that first screen page. Click not hold. ... a click there should open the book
-- instead. But if the book I'm clicking is also the one I'm seeing up top ... It opens the book as it should").
-- Wraps ListRow.new once: a book row gets a copy of its options whose on_book_tap opens the book through
-- Bookshelf's own direct open (BookshelfWidget:_openOnDoubleTap, what a double tap does). Left to Bookshelf:
-- the expanded shelf (its own tap setting), a bulk selection (a tap picks), catalogue and source records (a tap
-- there downloads or describes), groups, a long-press (the details) and a double tap. Covers keep the preview.
-- `LR` (a stand-in ListRow) and `BW` (a stand-in widget class) are for tests; nil = the real modules.
ShelfTweaks.LIST_TAP_ID = "bookshelf.list_tap_opens"

-- What ListRow's handlersFor sends to on_book_tap: a record with a path that is not a group of any kind.
local GROUP_KINDS = { folder = true, opds_nav = true, author = true, genre = true, tag = true, language = true }
function ShelfTweaks.isBookItem(item)
    return type(item) == "table" and type(item.filepath) == "string" and not GROUP_KINDS[item.kind]
        and item.books == nil
end

--- Opens `book` when a tap on its list row should; false leaves the tap to Bookshelf.
function ShelfTweaks.openFromList(book, BW)
    BW = BW or package.loaded["lib/bookshelf_widget"]
    local bw = type(BW) == "table" and BW.live or nil
    if type(bw) ~= "table" or bw._closed then return false end
    if type(book) ~= "table" or type(book.filepath) ~= "string" or book.skeleton then return false end
    if bw._expanded then return false end
    local sel = bw._selection
    if type(sel) == "table" and type(sel.isActive) == "function" and sel:isActive() then return false end
    if type(bw._isRemoteRecord) == "function" and bw:_isRemoteRecord(book) then return false end
    if type(bw._openOnDoubleTap) ~= "function" then return false end
    bw:_openOnDoubleTap(book)
    return true
end

function ShelfTweaks.installListTapOpens(Device, LR, BW)
    local id = ShelfTweaks.LIST_TAP_ID
    local reported = LR == nil
    if not (Device ~= nil and Caps.has("list_tap_opens", Device)) then
        if reported then Hooks.note(id, "n/a", "not the Verta") end
        return false
    end
    LR = LR or Hooks.target(id, { load = true })
    if not LR then return false end
    if LR._crossplay_tap_opens then
        if reported then Hooks.confirm(id) end
        return false
    end
    if type(LR.new) ~= "function" then return false end
    local orig_new = LR.new
    LR.new = function(opts, ...)
        local tap = type(opts) == "table" and opts.on_book_tap or nil
        if type(tap) ~= "function" or not ShelfTweaks.isBookItem(opts.item) then
            return orig_new(opts, ...)
        end
        -- A copy: Bookshelf builds every row of a page from one options table, changing only .item.
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.on_book_tap = function(book, ...)
            if ShelfTweaks.openFromList(book, BW) then return end
            return tap(book, ...)
        end
        return orig_new(o, ...)
    end
    LR._crossplay_tap_opens = true
    if reported then Hooks.confirm(id) end
    logger.info("CrossPlay SHELF tweaks: one tap on a book in a list opens it (covers still preview first)")
    return true
end

return ShelfTweaks