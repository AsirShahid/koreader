-- How many taps away the things used often are (Asir, Dec 12: sending the log took "settings, tools, second page,
-- cross play, second page, send logs"), headless at Verta size, Bookshelf + Kinda's reading menus.
-- Driven by tools/crossplay/reach/run_e2e.sh. Every press is a real tap gesture on the real widget.
--   * Settings > Tools: CrossPlay within the first rows in the Library AND inside a book (the reader's menu order)
--   * Kinda's Settings list: CrossPlay is its first row; its list has Sync & update now first (0.4, Asir Dec 14),
--     Send device log now second, all on one page
--   * Dispatcher actions (gestures, ☰ shortcuts) send the log / sync books / check for updates, from the shelf and from a book
--   * Bookshelf's ☰: Sync & update is the first row, Send log after CrossPlay (the old Sync books row is gone)
-- Prints CHECK lines and "REACH PASS" / "REACH FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")
local book = os.getenv("REACH_BOOK")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-78s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == ReaderUI.instance then return "reader" end
    if w == FM.instance then return "library" end
    return tostring(w.name or w.item_id or "?")
end
local function shot(name)
    clear()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Device.screen:shot(shots .. "/" .. name .. ".png")
end
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }))
end
local function text(it)
    local ok, t = pcall(function() return it.text_func and it.text_func() or it.text end)
    return ok and tostring(t) or "?"
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and "REACH PASS\n" or ("REACH FAIL " .. failed .. "\n"))
        G_reader_settings:flush()
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

-- What CrossPlay's actions would do, counted instead of done (no network here).
local calls = { log = 0, sync = 0, update = 0, all = 0 }
local CP
local function stub()
    CP = getmetatable(FM.instance.crossplay)
    CP.sendLogNow = function() calls.log = calls.log + 1 end
    CP.syncBooks = function() calls.sync = calls.sync + 1 end
    CP.syncEverything = function() calls.all = calls.all + 1 end
end

local SP
--- Tools tab row of CrossPlay (1-based among the visible rows) and how many rows the tab has.
local function toolsRow(ui)
    local menu = ui.menu
    if menu.tab_item_table == nil and menu.setUpdateItemTable then menu:setUpdateItemTable() end
    for _, tab in ipairs(menu.tab_item_table) do
        if tab.id == "tools" then
            local n, at = 0, nil
            for _, it in ipairs(tab) do
                if type(it) == "table" and (it.text or it.text_func) then
                    n = n + 1
                    if it.id == "crossplay" then at = n end
                end
            end
            return at, n
        end
    end
end

--- Kinda's Settings, the CrossPlay row, then Send device log now: pressed as a finger would.
local function viaSettings(where, tag)
    SP = require("kinda/settings_page")
    check(where .. ": Kinda Settings opens", SP.show() == true and topName() == "kinda_settings", topName())
    local page = top()
    check(where .. ": CrossPlay is the first row of Settings", page.rows and page.rows[1] and page.rows[1].title == "CrossPlay",
        page.rows and page.rows[1] and tostring(page.rows[1].title))
    local rows = {}
    for _, r in ipairs(page.rows or {}) do rows[#rows + 1] = r.title end
    shot("reach-" .. tag .. "-settings")
    check(where .. ": all Settings rows still on screen", page.header_h + #page.rows * page.row_h <= Device.screen:getHeight(),
        #page.rows .. " rows of " .. page.row_h .. " px: " .. table.concat(rows, ", "))
    tapAt(300, page.header_h + math.floor(page.row_h / 2))
end
local function listChecks(where, tag)
    local list = top()
    check(where .. ": a tap on the row opens CrossPlay's list", topName() == "kinda_settings_list" and list.title == "CrossPlay", topName() .. " / " .. tostring(list.title))
    if topName() ~= "kinda_settings_list" then return false end
    local names = {}
    for k, it in ipairs(list.items) do names[k] = text(it) end
    check(where .. ": Sync & update now is the first row", (names[1] or ""):find("^Sync & update now") ~= nil, tostring(names[1]))
    check(where .. ": the whole list fits on one page (no second page)", list.pages == 1, list.pages .. " pages, " .. #list.items .. " rows of " .. list.per_page .. ": " .. table.concat(names, " | "))
    local want = { "Sync & update includes", "Send device log now", "Sync just one", "Home screen" }
    local ok = true
    for k, w in ipairs(want) do if not (names[k + 1] or ""):find(w, 1, true) then ok = false end end
    check(where .. ": then what it includes, the log, Sync just one and Home screen", ok, table.concat(names, " | "))
    check(where .. ": Check for CrossPlay updates is gone from the menu (Sync & update checks instead)",
        not table.concat(names, " | "):find("Check for CrossPlay updates", 1, true), table.concat(names, " | "))
    -- 0.3.21 put "Start straight into KOReader" (item 47) after the corner switch; 0.4 (item 73) made it the group
    -- "Direct startup, USB, Bluetooth" with PocketBook's desktop and windows, so the list stays one page.
    local groups = (names[6] or "") .. "|" .. (names[7] or "") .. "|" .. (names[8] or "") .. "|" .. (names[9] or "")
        .. "|" .. (names[10] or "")
    check(where .. ": then the corner switch, direct startup and three named groups",
        groups == "Corner shortcuts in a book|Direct startup, USB, Bluetooth|Books and news|Wi-Fi and battery|Log and diagnostics", groups)
    shot("reach-" .. tag .. "-crossplay")
    return true
end

-- Send is not navigation. After dismissing its result, the same list should be on top and Back should go up a
-- level, not to the book. (Check for CrossPlay updates is now the last stage of Sync & update, not a row.)
local function checkStay(where, tag)
    if not listChecks(where, tag) then return end
    local list = top()
    local before = calls.log
    tapAt(300, list.header_h + math.floor(list.row_h * (3 - 0.5)))
    check(where .. ": Send log runs once", calls.log == before + 1)
    clear()
    check(where .. ": Send log keeps CrossPlay open", top() == list, topName())
    if top() == list then
        shot("reach-" .. tag .. "-after-log")
        list:onBack()
        check(where .. ": Back returns to Settings", topName() == "kinda_settings", topName())
        SP.close_all()
    end
end

step(6, function()
    clear()
    check("Bookshelf with Kinda loaded", topName() == "bookshelf" and package.loaded["kinda/settings_page"] ~= nil, topName())
    -- Kinda's Settings has a Bookshelf settings row: real icon, and tapping it opens Bookshelf's menu entries.
    SP = require("kinda/settings_page")
    check("Library: Kinda Settings opens", SP.show() == true and topName() == "kinda_settings", topName())
    local bpage = top()
    local bsrow, bsi
    for i, r in ipairs(bpage and bpage.rows or {}) do if r.crossplay_bookshelf_row then bsrow, bsi = r, i end end
    check("Library: Bookshelf settings row present", bsrow ~= nil and bsrow.title == "Bookshelf settings",
        bsrow and tostring(bsrow.title))
    local icon_ok = bsrow and require("libs/libkoreader-lfs").attributes(
        "resources/icons/mdlight/" .. tostring(bsrow.icon) .. ".svg", "mode") == "file"
    check("Library: Bookshelf settings row has a real icon", icon_ok, bsrow and tostring(bsrow.icon))
    if bsrow then tapAt(300, bpage.header_h + math.floor(bpage.row_h * (bsi - 0.5))) end
    local blist = top()
    check("Library: tapping Bookshelf settings opens its list", topName() == "kinda_settings_list"
        and blist.title == "Bookshelf settings", topName() .. " / " .. tostring(blist and blist.title))
    local bnames = {}
    for k, it in ipairs(blist and blist.items or {}) do bnames[k] = text(it) end
    check("Library: Bookshelf settings lists Bookshelf's menu entries", blist ~= nil and #blist.items >= 6
        and (bnames[1] or ""):find("Bookshelf") ~= nil, table.concat(bnames, " | "))
    if topName() == "kinda_settings_list" then top():onBack() end
    SP.close_all()
    stub()
    local at, n = toolsRow(FM.instance)
    check("Library: CrossPlay is within the first 5 rows of Settings > Tools", at and at <= 5, tostring(at) .. " of " .. tostring(n))
    -- Library: Settings > CrossPlay > Send device log now
    viaSettings("Library", "library")
end)
step(1.5, function()
    checkStay("Library", "library")
end)
step(1, function()
    check("Library: explicitly closing Settings returns to Bookshelf", topName() == "bookshelf", topName())
    -- Dispatcher actions (gestures, ☰)
    local Dispatcher = require("dispatcher")
    local b = { log = calls.log, sync = calls.sync, all = calls.all }
    Dispatcher:execute({ crossplay_send_log = true })
    Dispatcher:execute({ crossplay_sync_books = true })
    Dispatcher:execute({ crossplay_check_updates = true })
    check("Library: gesture/☰ actions reach CrossPlay (log, sync; check updates runs Sync & update)",
        calls.log == b.log + 1 and calls.sync == b.sync + 1 and calls.all == b.all + 1,
        string.format("log+%d sync+%d all+%d", calls.log - b.log, calls.sync - b.sync, calls.all - b.all))
end)
step(0.5, function()
    -- ☰ shortcuts
    local Model = require("lib/bookshelf_start_menu_model")
    local Exec = require("lib/bookshelf_action_exec")
    local ids = {}
    for _, it in ipairs(Model.load()) do ids[#ids + 1] = tostring(it.id) end
    local at = {}
    for k, id in ipairs(ids) do at[id] = k end
    -- (AMBOSS's own row can sit between CrossPlay's and these, depending on which was set up first.)
    check("☰: Sync & update is the first shortcut row (after the streak card); Send log comes after CrossPlay's row, before the divider",
        at.cp_syncall and at.cp_syncall <= 2 and at.cp_syncall < at.cp_games and at.cp_crossplay and at.cp_sendlog
        and at.cp_div and at.cp_sendlog > at.cp_crossplay and at.cp_sendlog < at.cp_div, table.concat(ids, ","))
    check("☰: the old Sync books row is gone (Sync & update is that row now)", at.cp_syncbooks == nil,
        tostring(at.cp_syncbooks))
    check("☰: first batch of shortcuts untouched (Games, Apps, CrossPlay)", at.cp_games and at.cp_apps and at.cp_games < at.cp_apps and at.cp_apps < at.cp_crossplay)
    check("☰: rev 4 recorded (Sync books folded into Sync & update)",
        (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 0) >= 4)
    local _l, _i, e = Model.findById(Model.load(), "cp_sendlog")
    local b = calls.log
    Exec.dispatch(e, nil)
    check("☰: Send log sends the log", calls.log == b + 1, tostring(calls.log - b))
    -- Sync & update row: a tap runs Sync & update (its action is crossplay_sync_all, not sync books)
    _l, _i, e = Model.findById(Model.load(), "cp_syncall")
    check("☰: the sync row says Sync & update and runs Sync & update", e ~= nil and e.label == "Sync & update"
        and e.action ~= nil and e.action.crossplay_sync_all == true, e and tostring(e.label))
    if e then
        local ba = calls.all
        CP.syncEverything = function() calls.all = calls.all + 1 end
        Exec.dispatch(e, nil)
        check("☰: Sync & update runs Sync & update", calls.all == ba + 1, tostring(calls.all - ba))
    end
    -- A menu from before this change: the first batch only (rev unset). The second batch comes once; removal stays.
    local items = Model.load()
    local kept = {}
    for _, it in ipairs(items) do if it.id ~= "cp_sendlog" and it.id ~= "cp_syncbooks" then kept[#kept + 1] = it end end
    Model.save(kept)
    G_reader_settings:delSetting("crossplay_bookshelf_shortcuts_rev")
    local Home = require("crossplay_home")
    check("☰ upgrade: adds Send log to an existing menu", Home.addBookshelfShortcuts2() == true)
    local function without(list, id) local o = {} for _, v in ipairs(list) do if v ~= id then o[#o + 1] = v end end return o end
    local ids2 = {}
    for _, it in ipairs(Model.load()) do ids2[#ids2 + 1] = tostring(it.id) end
    local a, b2 = table.concat(without(ids, "cp_amboss"), ","), table.concat(without(ids2, "cp_amboss"), ",")
    check("☰ upgrade: same order as a new menu (AMBOSS's row aside)", a == b2, b2)
    check("☰ upgrade: a second run adds nothing", Home.addBookshelfShortcuts2() == false)
    local k2 = {}
    for _, it in ipairs(Model.load()) do if it.id ~= "cp_sendlog" then k2[#k2 + 1] = it end end
    Model.save(k2)
    check("☰ upgrade: a shortcut he removed stays removed", Home.addBookshelfShortcuts2() == false and Model.findById(Model.load(), "cp_sendlog") == nil)
    -- Rev 4 on a device that still has the old Sync books row and no Sync & update row: that row becomes
    -- Sync & update in its own place.
    local r4 = {}
    for _, it in ipairs(Model.load()) do if it.id ~= "cp_syncall" and it.id ~= "cp_syncbooks" then r4[#r4 + 1] = it end end
    local placed
    for k, it in ipairs(r4) do if it.id == "cp_crossplay" then placed = k + 1 break end end
    if placed then table.insert(r4, placed, { id = "cp_syncbooks", type = "action", label = "Sync books",
        icon = "\xEF\x80\xA1", action = { crossplay_sync_books = true } }) end
    Model.save(r4)
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 3)
    check("☰ rev 4: the old Sync books row becomes Sync & update in its place", Home.addBookshelfShortcuts4() == true)
    local pos
    for k, it in ipairs(Model.load()) do if it.id == "cp_syncall" then pos = k break end end
    local _rl, _ri, row = Model.findById(Model.load(), "cp_syncall")
    check("... at the same spot, labelled Sync & update, running Sync & update",
        pos ~= nil and pos == placed and row ~= nil and row.label == "Sync & update" and row.action
            and row.action.crossplay_sync_all == true and Model.findById(Model.load(), "cp_syncbooks") == nil,
        tostring(pos) .. " vs " .. tostring(placed) .. " " .. tostring(row and row.label))
    check("... once: a second run does nothing", Home.addBookshelfShortcuts4() == false)
    -- And where Sync & update is already a row, the old Sync books row is just dropped.
    local r5 = Model.load()
    table.insert(r5, { id = "cp_syncbooks", type = "action", label = "Sync books", icon = "\xEF\x80\xA1",
        action = { crossplay_sync_books = true } })
    Model.save(r5)
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 3)
    check("☰ rev 4: with Sync & update already there the Sync books row is dropped", Home.addBookshelfShortcuts4() == true
        and Model.findById(Model.load(), "cp_syncbooks") == nil and Model.findById(Model.load(), "cp_syncall") ~= nil)
    -- Rev 5: Night mode, Reading calendar and the old Sync books row go (they made ☰ two pages in portrait);
    -- Sync & update stays. One-time: a row he puts back later stays.
    local r6 = Model.load()
    table.insert(r6, 1, { id = "sm_cal", type = "action", label = "Reading calendar", icon = "\xEF\x81\xB3", action = { stats_calendar_view = true } })
    table.insert(r6, 1, { id = "sm_night", type = "action", label = "Night mode", icon = "\xEE\xA9\x9E", menu_path = { { id = "setting" }, { id = "night_mode" } } })
    table.insert(r6, 1, { id = "cp_syncbooks", type = "action", label = "Sync books", icon = "\xEF\x80\xA1", action = { crossplay_sync_books = true } })
    Model.save(r6)
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 4)
    check("☰ rev 5: Night mode, Reading calendar and Sync books are gone, Sync & update stays",
        Home.addBookshelfShortcuts5() == true and Model.findById(Model.load(), "sm_night") == nil
        and Model.findById(Model.load(), "sm_cal") == nil and Model.findById(Model.load(), "cp_syncbooks") == nil
        and Model.findById(Model.load(), "cp_syncall") ~= nil)
    local missing5 = {}
    for _, id in ipairs({ "sm_streak", "cp_syncall", "cp_games", "cp_apps", "cp_crossplay",
        "sm_bookmarks", "sm_tools", "sm_wifi", "sm_sleep" }) do -- cp_sendlog was removed earlier in this test
        if Model.findById(Model.load(), id) == nil then missing5[#missing5 + 1] = id end
    end
    check("☰ rev 5: the rest stay (streak, Sync & update, Games, Apps, CrossPlay, Bookmark browser, Tools, Wi-Fi, Sleep)",
        #missing5 == 0, "missing: " .. table.concat(missing5, ","))
    check("☰ rev 5: recorded once", (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 0) >= 5
        and Home.addBookshelfShortcuts5() == false)
    local back = Model.load()
    table.insert(back, 1, { id = "sm_night", type = "action", label = "Night mode", icon = "\xEE\xA9\x9E", action = { night_mode = true } })
    Model.save(back)
    check("☰ rev 5: Night mode put back after the upgrade is left alone", Home.addBookshelfShortcuts5() == false
        and Model.findById(Model.load(), "sm_night") ~= nil)
    -- Rev 6: the row a reader has from before is stored with its old name, "Sync everything": it is renamed once;
    -- a name he gave it himself stays.
    local function syncRow(list) local _a, _b, r = Model.findById(list, "cp_syncall") return r end
    local r7 = Model.load()
    syncRow(r7).label = "Sync everything"
    Model.save(r7)
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 5)
    check("☰ rev 6: a row still called Sync everything is called Sync & update", Home.addBookshelfShortcuts6() == true
        and syncRow(Model.load()).label == "Sync & update" and syncRow(Model.load()).action.crossplay_sync_all == true,
        tostring(syncRow(Model.load()).label))
    check("☰ rev 6: recorded once", (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 0) >= 6
        and Home.addBookshelfShortcuts6() == false)
    local r8 = Model.load()
    syncRow(r8).label = "My sync"
    Model.save(r8)
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 5)
    check("☰ rev 6: a name he gave the row himself stays", Home.addBookshelfShortcuts6() == false
        and syncRow(Model.load()).label == "My sync", tostring(syncRow(Model.load()).label))
    local r9 = Model.load()
    syncRow(r9).label = "Sync & update"
    Model.save(r9)
    -- And a menu with no CrossPlay row (removed): left alone.
    local k3 = {}
    for _, it in ipairs(Model.load()) do if it.id ~= "cp_crossplay" and it.id ~= "cp_sendlog" then k3[#k3 + 1] = it end end
    Model.save(k3)
    G_reader_settings:delSetting("crossplay_bookshelf_shortcuts_rev")
    check("☰ upgrade: without CrossPlay's row nothing is added", Home.addBookshelfShortcuts2() == false and Model.findById(Model.load(), "cp_sendlog") == nil)
    -- Open the book from the shelf.
    local w; for i = #UIManager._window_stack, 1, -1 do local x = UIManager._window_stack[i].widget; if x._launchReader then w = x break end end
    check("book opened from the shelf", w ~= nil)
    if w then w:_launchReader(book) end
end)
step(6, function()
    clear()
    check("a book is open", topName() == "reader", topName())
    SP = require("kinda/settings_page")
    check("In a book: Kinda Settings opens", SP.show() == true and topName() == "kinda_settings", topName())
    check("In a book: Bookshelf settings row is absent (Bookshelf has no reader menu)", (function()
        local page = top()
        for _, r in ipairs(page and page.rows or {}) do if r.crossplay_bookshelf_row then return false end end
        return true
    end)())
    SP.close_all()
    local at, n = toolsRow(ReaderUI.instance)
    check("In a book: CrossPlay is within the first 5 rows of Settings > Tools", at and at <= 5, tostring(at) .. " of " .. tostring(n))
    viaSettings("In a book", "book")
end)
step(1.5, function()
    checkStay("In a book", "book")
end)
step(1, function()
    check("In a book: explicitly closing Settings returns to the page", topName() == "reader", topName())
    local Dispatcher = require("dispatcher")
    local b = { log = calls.log, sync = calls.sync, all = calls.all }
    Dispatcher:execute({ crossplay_send_log = true })
    Dispatcher:execute({ crossplay_sync_books = true })
    Dispatcher:execute({ crossplay_check_updates = true })
    check("In a book: gesture/☰ actions reach CrossPlay (log, sync; check updates runs Sync & update)",
        calls.log == b.log + 1 and calls.sync == b.sync + 1 and calls.all == b.all + 1,
        string.format("log+%d sync+%d all+%d", calls.log - b.log, calls.sync - b.sync, calls.all - b.all))
    -- The old route is still there: Tools > CrossPlay, with the same rows.
    local menu = ReaderUI.instance.menu
    local t
    for _, tab in ipairs(menu.tab_item_table) do
        if tab.id == "tools" then for _, it in ipairs(tab) do if it.id == "crossplay" then t = it end end end
    end
    local first = t and t.sub_item_table and text(t.sub_item_table[1]) or "?"
    check("Tools > CrossPlay (KOReader's own menu) has the same list", first:find("^Sync & update now") ~= nil and #t.sub_item_table == 10, first .. " / " .. tostring(t and #t.sub_item_table))
end)
run(1)