-- Page buttons page the Bookshelf start menu (buttonshortcuts Core.shelfMenuPage / onKey), headless.
-- The menu itself is the real Bookshelf class, driven with a stand-in pager, so the hooks are checked
-- against its actual _root_pager / _fly_page fields rather than a re-implementation.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/start_menu_keys_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local function finish()
    io.stderr:write(failed == 0 and "START MENU KEYS PASS\n" or ("START MENU KEYS FAIL " .. failed .. "\n"))
    UIManager:quit()
end

UIManager:scheduleIn(2.0, function()
    local FM = require("apps/filemanager/filemanager").instance
    local Core = FM and FM.buttonshortcuts and FM.buttonshortcuts.Core
    if not Core then
        check("buttonshortcuts loaded", false)
        return finish()
    end
    local ok_cls, StartMenu = pcall(require, "lib/bookshelf_start_menu")
    if not ok_cls then
        -- The harness may not have Bookshelf linked in (it is a third-party plugin). Put its folder on
        -- package.path for this run, so the same require the plugin does resolves to the real class.
        local cache = os.getenv("CROSSPLAY_CACHE") or ((os.getenv("HOME") or "") .. "/.cache/crossplay-headless")
        for _i, d in ipairs({ cache .. "/thirdparty/bookshelf.koplugin",
                              (os.getenv("CROSSPLAY_ROOT") or "") .. "/thirdparty/bookshelf.koplugin" }) do
            package.path = d .. "/?.lua;" .. package.path
            ok_cls, StartMenu = pcall(require, "lib/bookshelf_start_menu")
            if ok_cls then break end
        end
    end
    check("Bookshelf start menu class loads", ok_cls and type(StartMenu) == "table", tostring(StartMenu))
    if not ok_cls then return finish() end

    -- A menu instance without running init: the class is the metatable, exactly as KOReader builds it.
    local function fakeMenu()
        return setmetatable({ _page = 2, _fly_page = 1 }, StartMenu)
    end

    check("a start menu is recognised", Core.shelfStartMenu(fakeMenu()) ~= nil)
    check("another widget is not", Core.shelfStartMenu({ name = "kinda_home" }) == nil)
    check("nil is not", Core.shelfStartMenu(nil) == nil)

    -- Root paging: the menu's own pager closures are what get called.
    local m = fakeMenu()
    local calls = {}
    m._root_pager = {
        has_prev = true, has_next = true,
        on_next = function() calls[#calls + 1] = "next" end,
        on_prev = function() calls[#calls + 1] = "prev" end,
    }
    check("forward pages the root", Core.shelfMenuPage(m, "fwd") == true and calls[#calls] == "next", table.concat(calls, ","))
    check("back pages the root", Core.shelfMenuPage(m, "back") == true and calls[#calls] == "prev", table.concat(calls, ","))
    m._root_pager.has_next = false
    check("no next page: nothing happens", Core.shelfMenuPage(m, "fwd") == false and calls[#calls] == "prev")
    m._root_pager.has_prev = false
    check("no previous page: nothing happens", Core.shelfMenuPage(m, "back") == false and calls[#calls] == "prev")
    local single = fakeMenu()
    check("a one-page menu takes nothing", Core.shelfMenuPage(single, "fwd") == false)

    -- Wrapping: forward on the last page goes back to the top; back on page 1 asks for the last page the way
    -- Bookshelf's init does (a page past the end, which its _build clamps to the last page).
    local rw = fakeMenu()
    rw._items = { 1, 2, 3, 4, 5, 6 }
    rw._page = 3
    rw.reloads = 0
    rw._reload = function(self) self.reloads = self.reloads + 1 end
    rw._root_pager = { has_prev = true, has_next = false,
        on_prev = function() rw._page = rw._page - 1 end,
        on_next = function() rw._page = rw._page + 1 end }
    check("forward on the last page wraps to page 1", Core.shelfMenuPage(rw, "fwd") == true
        and rw._page == 1 and rw.reloads == 1, tostring(rw._page))
    rw._root_pager.has_prev, rw._root_pager.has_next = false, true
    rw._page = 1
    check("back on page 1 wraps to the last page (past the end, which the menu clamps)", Core.shelfMenuPage(rw, "back") == true
        and rw._page == #rw._items + 1 and rw.reloads == 2, tostring(rw._page))
    rw._root_pager.has_prev, rw._root_pager.has_next = true, true
    rw._page = 2
    check("with a next page it still uses the menu's own on_next", Core.shelfMenuPage(rw, "fwd") == true
        and rw._page == 3 and rw.reloads == 2, tostring(rw._page))

    -- An open folder pages its own flyout.
    local f = fakeMenu()
    f._flyout_for = "tools"
    local reloads = 0
    f._reload = function(self) reloads = reloads + 1; self.page = self._fly_page end
    check("forward pages the open folder", Core.shelfMenuPage(f, "fwd") == true and f._fly_page == 2 and reloads == 1)
    check("back returns", Core.shelfMenuPage(f, "back") == true and f._fly_page == 1 and reloads == 2)
    check("back on the first folder page wraps to the last (past the end; the menu clamps it)",
        Core.shelfMenuPage(f, "back") == true and f._fly_page == Core.START_MENU_LAST and reloads == 3, tostring(f._fly_page))
    f._fly_page = 1 -- the fake's back took it past the end; start the next check from page 1 again

    -- Routing: a page-button press with the menu on top is swallowed, and pages on release.
    local conf = Core.getConf()
    local was_nav = conf.nav_keys
    conf.nav_keys = true
    local menu = fakeMenu()
    local paged = {}
    menu._root_pager = {
        has_prev = true, has_next = true,
        on_next = function() paged[#paged + 1] = "next" end,
        on_prev = function() paged[#paged + 1] = "prev" end,
    }
    table.insert(UIManager._window_stack, { widget = menu })
    local ev = Event:new("KeyPress", { key = "LPgFwd" })
    local swallowed = Core.onKey("onKeyPress", ev)
    check("press is swallowed with the menu open", swallowed == true)
    Core.onKey("onKeyRelease", ev)
    UIManager:_checkTasks()
    check("release pages the menu forward", paged[#paged] == "next" and #paged == 1, table.concat(paged, ","))
    local evb = Event:new("KeyPress", { key = "LPgBack" })
    Core.onKey("onKeyPress", evb)
    Core.onKey("onKeyRelease", evb)
    UIManager:_checkTasks()
    check("back pages the menu back", paged[#paged] == "prev" and #paged == 2, table.concat(paged, ","))

    -- Without a menu on top the same press is not taken.
    table.remove(UIManager._window_stack)
    local ev2 = Event:new("KeyPress", { key = "LPgFwd" })
    check("no menu: the press is not swallowed", Core.onKey("onKeyPress", ev2) == false)
    Core.onKey("onKeyRelease", ev2)
    conf.nav_keys = was_nav
    finish()
end)
