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
    -- More rows than fit one page at the Verta's size, so the menu has two pages as it does on the reader.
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
    SM = require("lib/bookshelf_start_menu")
    local w = shelfWidget()
    check("Bookshelf on top", w ~= nil)
    if w then w:_openStartMenu(true) end
end)
step(2, function()
    local live = SM and SM._live
    check("menu opened", live ~= nil)
    if not live then return end
    local ids = visibleIds(live)
    check("portrait: opens on page 1, the top of the list", live._page == 1, "page " .. tostring(live._page))
    check("... page 1 shows the first shortcuts, not the last rows",
        shows(ids, "cp_syncall") and not shows(ids, "cp_pagetest_16"), ids)
    check("... the pager offers a next page and no previous one",
        live._root_pager and live._root_pager.has_next == true and live._root_pager.has_prev ~= true)
    shot("portrait-page1")
    -- Page forward with the menu's own pager closure, as the pager arrow does.
    live._root_pager.on_next()
end)
step(1.5, function()
    local live = SM and SM._live
    local ids = visibleIds(live)
    check("page forward: page 2 with the next rows", live ~= nil and live._page == 2
        and shows(ids, "cp_pagetest_1") and not shows(ids, "cp_syncall"),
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
    check("... first rows there, last test row not", live ~= nil and live._root_pager ~= nil
        and live._root_pager.has_next == true and shows(ids, "cp_syncall") and not shows(ids, "cp_pagetest_16"), ids)
    shot("landscape-page1")
    closeMenu(SM)
end)
step(1.5, function()
    Screen:setRotationMode(0)
    UIManager:broadcastEvent(Event:new("ScreenResize", Screen:getSize()))
end)
run()
