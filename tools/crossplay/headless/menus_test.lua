-- Where Games, Apps and CrossPlay are under each home screen, headless at Verta size (tools/crossplay/menus/run_e2e.sh).
--   MENUS_PHASE=k  Kinda home: first in KOReader's Tools tab and on page 1 of Kinda's Settings > Tools; Games opens
--                  from there; then switch to Bookshelf with CrossPlay's own Home screen code
--   MENUS_PHASE=b  Bookshelf home: its start menu has Games, Apps and CrossPlay first; each opens what it says
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local Screen = require("device").screen
local phase = os.getenv("MENUS_PHASE")
local shots = os.getenv("KO_SHOTS")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function top() return UIManager._window_stack[#UIManager._window_stack].widget end
local function topName()
    local w = top()
    return tostring(w.name or w.id or w.title or "?")
end
local function shot(n) UIManager:setDirty("all", "full"); UIManager:forceRePaint(); Screen:shot(shots .. "/" .. n .. ".png") end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if type(w.text) == "string" and w ~= FM.instance then UIManager:close(w) end
    end
end
local function label(it)
    if not it then return "nil" end
    if it.text then return it.text end
    if it.text_func then local ok, t = pcall(it.text_func); return ok and t or "?" end
    return tostring(it.title or it.label or it.id)
end
local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and ("MENUS " .. phase .. " PASS\n") or ("MENUS " .. phase .. " FAIL " .. failed .. "\n"))
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end
local want = { "Games", "Apps", "CrossPlay", "Home screen" }
local function firstFour(list)
    local got = {}
    for k = 1, 4 do got[k] = label(list[k]):sub(1, #want[k]) == want[k] and want[k] or label(list[k]) end
    return got
end
local function same(got) for k = 1, 4 do if got[k] ~= want[k] then return false end end return true end

if phase == "k" then
    step(4, function()
        clearNotices()
        check("Kinda loaded", package.loaded["kinda/settings_page"] ~= nil)
        local fm = FM.instance
        fm.menu:onShowMenu()
        local tm = fm.menu.menu_container[1]
        local tools
        for t = 1, #tm.tab_item_table do
            if tm.tab_item_table[t].id == "tools" then tools = tm.tab_item_table[t] end
        end
        local got = firstFour(tools or {})
        check("KOReader's Tools tab starts with Games, Apps, CrossPlay, Home screen", same(got), table.concat(got, " | "))
        fm.menu:onCloseFileManagerMenu()
        require("kinda/settings_page").show()
    end)
    step(1, function()
        local page = top()
        local ti
        for k, r in ipairs(page.rows or {}) do if r.title == "Tools" then ti = k end end
        page:onTap(nil, { pos = { x = 300, y = page.header_h + math.floor((ti - 0.5) * page.row_h) } })
    end)
    step(1, function()
        local lp = top()
        local got = firstFour(lp.item_table or {})
        check("Kinda Settings > Tools page 1 starts with the same four", same(got) and (lp.page or 1) == 1, table.concat(got, " | "))
        shot("kinda-tools-page1")
        -- Tap Games (row 1): KOReader runs the entry's callback, as a finger tap does.
        local cb = lp.item_table[1].callback
        check("Games row runs something", type(cb) == "function")
        if cb then cb() end
    end)
    step(1, function()
        local w = top()
        local title = tostring(w.title or "")
        check("Games opens the games folder", title:find("Games", 1, true) ~= nil, "on top: " .. topName() .. " title=" .. title)
        shot("kinda-games")
        local Home = require("crossplay_home")
        local dir = FM.instance.crossplay.pluginsDir and FM.instance.crossplay:pluginsDir()
        Home.set("bookshelf", dir)
        check("switched to Bookshelf for the next start", Home.current(dir) == "bookshelf")
    end)
else
    local bs
    step(5, function()
        clearNotices()
        bs = FM.instance.bookshelf
        check("Bookshelf loaded, Kinda not", bs ~= nil and package.loaded["kinda/settings_page"] == nil)
        local Model = require("lib/bookshelf_start_menu_model")
        local items = Model.load()
        local ids = {}
        for k = 1, math.min(#items, 6) do ids[#ids + 1] = tostring(items[k].id) end
        local first = {}
        -- (AMBOSS adds its own row ahead of Games; the three are checked in order, not by absolute position.)
        for _k, it in ipairs(items) do if it.type == "action" and it.id ~= "cp_amboss" then first[#first + 1] = it.id end if #first == 4 then break end end
        check("start menu: Sync everything first, then Games, Apps, CrossPlay",
            first[1] == "cp_syncall" and first[2] == "cp_games" and first[3] == "cp_apps" and first[4] == "cp_crossplay",
            table.concat(ids, ","))
        check("done once", G_reader_settings:readSetting("crossplay_bookshelf_shortcuts") == true)
        -- What a tap on ☰ shows.
        local live
        for k = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[k].widget
            if w._openStartMenu then live = w break end
        end
        check("Bookshelf on top", live ~= nil, "on top: " .. topName())
        if live then live:_openStartMenu(true) end
    end)
    step(2, function()
        shot("bookshelf-start-menu")
        -- Close whatever the start menu put up, then run the entries as its rows do.
        local SM = package.loaded["lib/bookshelf_start_menu"]
        if SM and SM._live and SM._live._close then pcall(SM._live._close, SM._live) end
        local Model = require("lib/bookshelf_start_menu_model")
        local Exec = require("lib/bookshelf_action_exec")
        local _l, _i, games = Model.findById(Model.load(), "cp_games")
        Exec.dispatch(games, nil)
    end)
    step(2, function()
        local title = tostring(top().title or "")
        check("☰ Games opens the games folder", title:find("Games", 1, true) ~= nil, "on top: " .. topName() .. " title=" .. title)
        shot("bookshelf-games")
        UIManager:close(top())
        local Model = require("lib/bookshelf_start_menu_model")
        local _l, _i, cpe = Model.findById(Model.load(), "cp_crossplay")
        require("lib/bookshelf_action_exec").dispatch(cpe, nil)
    end)
    step(2, function()
        local w = top()
        local names = {}
        local list = w.item_table or (w[1] and w[1].item_table) or {}
        for k = 1, math.min(#list, 4) do names[#names + 1] = label(list[k]) end
        check("☰ CrossPlay opens CrossPlay's menu (Sync everything now first, Send device log now third)",
            (names[1] or ""):find("Sync everything now", 1, true) ~= nil and (names[3] or ""):find("Send device log now", 1, true) ~= nil,
            table.concat(names, " | "))
        shot("bookshelf-crossplay")
    end)
end
run()
