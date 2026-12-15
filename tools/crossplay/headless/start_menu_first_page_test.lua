-- The Bookshelf start menu opens on its FIRST page (the top of the list), not its last, held either way.
-- CrossPlay wraps Bookshelf's StartMenu class on the Verta (crossplay_shelf_tweaks.lua, installed from
-- CrossPlay:init); the headless reader is the emulator, so the wrapper is installed here through the same
-- function with the Verta's capability table. Bookshelf's own pager and page key paging are left as they are.
-- Run: tools/crossplay/startmenupage/run_e2e.sh SHOTS      (STARTPAGE PASS)
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local Screen = Device.screen
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-66s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "STARTPAGE PASS\n" or ("STARTPAGE FAIL " .. failed .. "\n"))
    UIManager:quit()
end
local function shot(name)
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function shelfWidget()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if w._openStartMenu then return w end
    end
end
local function closeMenu(SM)
    local live = SM and SM._live
    if not live then return end
    if live._close then pcall(live._close, live) else UIManager:close(live) end
end
local function visibleIds(sm)
    local ids = {}
    for _i, r in ipairs(sm and sm._root_rows or {}) do
        if r.entry and r.entry.id then ids[#ids + 1] = tostring(r.entry.id) end
    end
    return table.concat(ids, ",")
end
local function shows(ids, id)
    return ("," .. ids .. ","):find("," .. id .. ",", 1, true) ~= nil
end
-- The pager arrows are InputContainers holding a TextWidget ↑ or ↓.
local UP, DOWN = "\xE2\x86\x91", "\xE2\x86\x93"
local function hasText(w, txt, depth)
    if type(w) ~= "table" or (depth or 0) > 10 then return false end
    if w.text == txt then return true end
    for k = 1, #w do if hasText(w[k], txt, (depth or 0) + 1) then return true end end
    return false
end
local function findTap(w, txt, depth)
    if type(w) ~= "table" or (depth or 0) > 10 then return nil end
    if type(w.onTap) == "function" and hasText(w, txt, 0) then return w end
    for k = 1, #w do
        local r = findTap(w[k], txt, (depth or 0) + 1)
        if r then return r end
    end
end

local steps = {}
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local i = 0
local function run()
    i = i + 1
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end

local SM
step(4, function()
    check("Bookshelf loaded", FM.instance and FM.instance.bookshelf ~= nil)
    -- Before any test rows: the menu as the reader has it, as CrossPlay left it (rev 5: Night mode, Reading
    -- calendar and Sync books gone), fits on one page in portrait.
    SM = require("lib/bookshelf_start_menu")
    local w = shelfWidget()
    check("Bookshelf on top", w ~= nil)
    if w then w:_openStartMenu(true) end
end)
step(2, function()
    local live = SM and SM._live
    local ids = visibleIds(live)
    check("the menu as CrossPlay left it: one page in portrait, no pager", live ~= nil and live._root_pager == nil, ids)
    check("... Night mode, Reading calendar and Sync books are gone", live ~= nil
        and not shows(ids, "sm_night") and not shows(ids, "sm_cal") and not shows(ids, "cp_syncbooks"), ids)
    check("... Sync everything stays, with the rest of the shortcuts",
        shows(ids, "cp_syncall") and shows(ids, "sm_streak") and shows(ids, "cp_games") and shows(ids, "cp_apps")
        and shows(ids, "cp_crossplay") and shows(ids, "cp_sendlog") and shows(ids, "sm_bookmarks")
        and shows(ids, "sm_tools") and shows(ids, "sm_wifi") and shows(ids, "sm_sleep"), ids)
    closeMenu(SM)
end)
step(1, function()
    -- More rows than fit one page at the Verta's size, so the menu has pages for the paging checks below.
    local Model = require("lib/bookshelf_start_menu_model")
    local items = Model.load()
    for k = 1, 16 do
        items[#items + 1] = { id = "cp_pagetest_" .. k, type = "action", label = "Page test " .. k,
            icon = "\xEF\x80\xA1", action = { crossplay_send_log = true } }
    end
    Model.save(items)
    local ShelfTweaks = require("crossplay_shelf_tweaks")
    check("wrapper installs for the Verta", ShelfTweaks.installStartMenuFirstPage({ model = "PB635" }) == true)
    check("... once: a second call keeps the one wrapper", ShelfTweaks.installStartMenuFirstPage({ model = "PB635" }) == false)
    local w = shelfWidget()
    if w then w:_openStartMenu(true) end
end)
step(2, function()
    local live = SM and SM._live
    check("menu opened", live ~= nil)
    if not live then return end
    local ids = visibleIds(live)
    check("portrait: opens on page 1, the top of the list", live._page == 1, "page " .. tostring(live._page))
    check("... page 1 shows the first shortcut, not the last rows",
        shows(ids, "sm_streak") and not shows(ids, "cp_pagetest_16"), ids)
    check("... its pager state has a next page and no previous one (the arrows themselves wrap)",
        live._root_pager and live._root_pager.has_next == true and live._root_pager.has_prev ~= true)
    shot("portrait-page1")
    -- Page forward with the menu's own pager closure, as the pager arrow does.
    live._root_pager.on_next()
end)
step(1.5, function()
    local live = SM and SM._live
    local ids = visibleIds(live)
    check("page forward: page 2 with the next rows", live ~= nil and live._page == 2
        and not shows(ids, "sm_streak") and #ids > 0,
        "page " .. tostring(live and live._page) .. " " .. ids)
    -- Forward to the last page: the menu still pages all the way as it did.
    local guard = 0
    while live and live._root_pager and live._root_pager.has_next and guard < 10 do
        live._root_pager.on_next()
        live = SM._live
        guard = guard + 1
    end
    ids = visibleIds(live)
    check("... paged forward to the last page: the last test row is there", live ~= nil
        and live._root_pager and live._root_pager.has_next ~= true and shows(ids, "cp_pagetest_16"), ids)
    -- Wrap with the pager arrows: the arrow past an end jumps to the other end (Asir, Dec 15).
    local down = findTap(live, DOWN)
    check("... the last-page arrow is there and live (both arrows wrap)", down ~= nil)
    if down then down:onTap(nil, nil) end
    local wrapped = SM._live
    ids = visibleIds(wrapped)
    check("... down arrow on the last page wraps back to page 1", wrapped ~= nil
        and wrapped._page == 1 and shows(ids, "sm_streak") and not shows(ids, "cp_pagetest_16"),
        "page " .. tostring(wrapped and wrapped._page))
    local up = findTap(wrapped, UP)
    check("... the first-page arrow is there too", up ~= nil)
    if up then up:onTap(nil, nil) end
    local back = SM._live
    ids = visibleIds(back)
    check("... up arrow on page 1 wraps to the last page", back ~= nil
        and back._root_pager and back._root_pager.has_next ~= true and shows(ids, "cp_pagetest_16"), ids)
    -- Wrap with the Verta's page buttons (buttonshortcuts Core.shelfMenuPage, what the buttons call).
    local Core = FM.instance.buttonshortcuts and FM.instance.buttonshortcuts.Core
    check("Bookshelf page button paging is there", Core ~= nil and type(Core.shelfMenuPage) == "function")
    if Core then
        local okf = Core.shelfMenuPage(back, "fwd")
        local p1 = SM._live
        check("page button forward on the last page wraps to page 1", okf == true and p1 ~= nil
            and p1._page == 1 and shows(visibleIds(p1), "sm_streak"), "page " .. tostring(p1 and p1._page))
        local okb = Core.shelfMenuPage(p1, "back")
        local last = SM._live
        check("page button back on page 1 wraps to the last page", okb == true and last ~= nil
            and last._root_pager and last._root_pager.has_next ~= true and shows(visibleIds(last), "cp_pagetest_16"),
            "page " .. tostring(last and last._page))
    end
    closeMenu(SM)
end)
step(1.5, function()
    local w = shelfWidget()
    if w then w:_openStartMenu(true) end
end)
step(2, function()
    local live = SM and SM._live
    check("reopened: back on page 1", live ~= nil and live._page == 1, "page " .. tostring(live and live._page))
    closeMenu(SM)
end)
step(1.5, function()
    Screen:setRotationMode(1) -- landscape, 1448x1072
    UIManager:broadcastEvent(Event:new("ScreenResize", Screen:getSize()))
end)
step(2, function()
    local w = shelfWidget()
    check("landscape: Bookshelf on top at 1448x1072", w ~= nil and Screen:getWidth() == 1448 and Screen:getHeight() == 1072,
        tostring(Screen:getWidth()) .. "x" .. tostring(Screen:getHeight()))
    if w then w:_openStartMenu(true) end
end)
step(2, function()
    local live = SM and SM._live
    local ids = visibleIds(live)
    check("landscape: opens on page 1, the top of the list", live ~= nil and live._page == 1,
        "page " .. tostring(live and live._page))
    check("... first row there, last test row not", live ~= nil and live._root_pager ~= nil
        and live._root_pager.has_next == true and shows(ids, "sm_streak") and not shows(ids, "cp_pagetest_16"), ids)
    shot("landscape-page1")
    -- Pages fill from the top: page 1 is a full page, not Bookshelf's short remainder (Asir, Dec 15: "The
    -- first page of the hamburger menu should show a lot more when in landscape. Rn most if it is in the
    -- second page which makes no sense").
    local function rowsOf(s)
        local n = 0
        for _ in tostring(s or ""):gmatch("[^,]+") do n = n + 1 end
        return n
    end
    local n1 = rowsOf(ids)
    if live and live._root_pager and live._root_pager.on_next then live._root_pager.on_next() end
    local p2 = SM._live
    local ids2 = visibleIds(p2)
    check("... page 1 is a full page in landscape (as many rows as page 2, not the remainder)",
        p2 ~= nil and p2._page == 2 and n1 > 0 and n1 == rowsOf(ids2) and not shows(ids2, "sm_streak"),
        "page1=" .. n1 .. " page2=" .. rowsOf(ids2))
    -- The Verta's own 13-row menu in landscape fits 9 to a page: 9 on page 1, 4 on page 2 (was 4 and 9).
    local list = {}
    for k = 1, 13 do list[k] = { id = "r" .. k } end
    local slice1 = live and live:_pageSlice(list, 1, 10)
    local slice2 = live and live:_pageSlice(list, 2, 10)
    check("... 13 rows at 9 a page: 9 on page 1, 4 on page 2", slice1 ~= nil and slice2 ~= nil
        and #slice1 == 9 and #slice2 == 4 and slice1[1].id == "r1" and slice2[1].id == "r10")
    check("... and 13 rows at 13 a page (portrait) stay one page with no pager",
        (function() local sl, prev, nextp = live:_pageSlice(list, 1, 15); return #sl == 13 and prev == false and nextp == false end)())
    closeMenu(SM)
end)
step(1.5, function()
    Screen:setRotationMode(0)
    UIManager:broadcastEvent(Event:new("ScreenResize", Screen:getSize()))
end)
run()
