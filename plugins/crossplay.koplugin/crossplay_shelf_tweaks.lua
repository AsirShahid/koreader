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
]]

local logger = require("logger")
local Caps = require("crossplay_device")
local Hooks = require("crossplay_hooks")

local ShelfTweaks = {}

ShelfTweaks.REV = 4

-- Bookshelf settings CrossPlay picks on the Verta, each only while it has never been set.
ShelfTweaks.DEFAULTS = {
    { key = "start_menu_animation", value = "off", why = "it opened in 2-3 laggy steps" },
    { key = "show_close_msg", value = false, why = "the Closing book box over each full close" },
    { key = "home_expanded", value = false, why = "avoid accidental full-screen shelf lock-in" },
    { key = "full_screen_up", value = false, why = "avoid accidental swipe-up shelf lock-in" },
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

return ShelfTweaks