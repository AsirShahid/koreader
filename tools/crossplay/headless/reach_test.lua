-- How many taps away the things used often are (Asir, Dec 12: sending the log took "settings, tools, second page,
-- cross play, second page, send logs"), headless at Verta size, Bookshelf + Kinda's reading menus.
-- Driven by tools/crossplay/reach/run_e2e.sh. Every press is a real tap gesture on the real widget.
--   * Settings > Tools: CrossPlay within the first rows in the Library AND inside a book (the reader's menu order)
--   * Kinda's Settings list: CrossPlay is its first row; its list has Sync everything now first (0.4, Asir Dec 14),
--     Send device log now second, all on one page
--   * Dispatcher actions (gestures, ☰ shortcuts) send the log / sync books / check for updates, from the shelf and from a book
--   * Bookshelf's ☰: Send log and Sync books after CrossPlay, added once to a menu that already had the first batch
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
local calls = { log = 0, sync = 0, update = 0 }
local CP
local function stub()
    CP = getmetatable(FM.instance.crossplay)
    CP.sendLogNow = function() calls.log = calls.log + 1 end
    CP.syncBooks = function() calls.sync = calls.sync + 1 end
    CP.checkForUpdates = function() calls.update = calls.update + 1 end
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
    check(where .. ": Sync everything now is the first row", (names[1] or ""):find("^Sync everything now") ~= nil, tostring(names[1]))
    check(where .. ": the whole list fits on one page (no second page)", list.pages == 1, list.pages .. " pages, " .. #list.items .. " rows of " .. list.per_page .. ": " .. table.concat(names, " | "))
    local want = { "Sync everything includes", "Send device log now", "Sync just one", "Check for CrossPlay updates", "Home screen" }
    local ok = true
    for k, w in ipairs(want) do if not (names[k + 1] or ""):find(w, 1, true) then ok = false end end
    check(where .. ": then what it includes, the log, Sync just one, updates and Home screen", ok, table.concat(names, " | "))
    -- 0.3.21 put "Start straight into KOReader" (item 47) after the corner switch; 0.4 (item 73) made it the group
    -- "Direct startup, USB, Bluetooth" with PocketBook's desktop and windows, so the list stays one page.
    local groups = (names[7] or "") .. "|" .. (names[8] or "") .. "|" .. (names[9] or "") .. "|" .. (names[10] or "") .. "|" .. (names[11] or "")
    check(where .. ": then the corner switch, direct startup and three named groups",
        groups == "Corner shortcuts in a book|Direct startup, USB, Bluetooth|Books and news|Wi-Fi and battery|Log and diagnostics", groups)
    shot("reach-" .. tag .. "-crossplay")
    return true
end

-- Send and Check are not navigation. After dismissing their result, the same
-- list should be on top and Back should go up one level, not to the book.
local function checkStay(where, tag)
    if not listChecks(where, tag) then return end
    local list = top()
    local function action(row, key, label)
        local before = calls[key]
        tapAt(300, list.header_h + math.floor(list.row_h * (row - 0.5)))
        check(where .. ": " .. label .. " runs once", calls[key] == before + 1)
        clear()
        check(where .. ": " .. label .. " keeps CrossPlay open", top() == list, topName())
    end
    action(3, "log", "Send log")
    if top() ~= list then
        -- Also catch Check closing the menu if Send is broken independently.
        viaSettings(where, tag)
        list = top()
    end
    action(5, "update", "Check for updates")
    if top() == list then
        shot("reach-" .. tag .. "-after-check")
        list:onBack()
        check(where .. ": Back returns to Settings", topName() == "kinda_settings", topName())
        SP.close_all()
    end
end

step(6, function()
    clear()
    check("Bookshelf with Kinda loaded", topName() == "bookshelf" and package.loaded["kinda/settings_page"] ~= nil, topName())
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
    local b = { log = calls.log, sync = calls.sync, update = calls.update }
    Dispatcher:execute({ crossplay_send_log = true })
    Dispatcher:execute({ crossplay_sync_books = true })
    Dispatcher:execute({ crossplay_check_updates = true })
    check("Library: gesture/☰ actions reach CrossPlay (log, sync, updates)",
        calls.log == b.log + 1 and calls.sync == b.sync + 1 and calls.update == b.update + 1,
        string.format("log+%d sync+%d update+%d", calls.log - b.log, calls.sync - b.sync, calls.update - b.update))
end)
step(0.5, function()
    -- ☰ shortcuts
    local Model = require("lib/bookshelf_start_menu_model")
    local Exec = require("lib/bookshelf_action_exec")
    local ids = {}
    for _, it in ipairs(Model.load()) do ids[#ids + 1] = it.id end
    local at = {}
    for k, id in ipairs(ids) do at[id] = k end
    -- (AMBOSS's own row can sit between CrossPlay's and these, depending on which was set up first.)
    check("☰: Send log and Sync books come right after CrossPlay's row, before the divider",
        at.cp_crossplay and at.cp_sendlog and at.cp_syncbooks and at.cp_div and at.cp_sendlog > at.cp_crossplay
        and at.cp_syncbooks == at.cp_sendlog + 1 and at.cp_syncbooks < at.cp_div, table.concat(ids, ","))
    check("☰: first batch of shortcuts untouched (Games, Apps, CrossPlay)", at.cp_games and at.cp_apps and at.cp_games < at.cp_apps and at.cp_apps < at.cp_crossplay)
    check("☰: rev 2 or later recorded (rev 3 adds Sync everything first)",
        (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 0) >= 2)
    local _l, _i, e = Model.findById(Model.load(), "cp_sendlog")
    local b = calls.log
    Exec.dispatch(e, nil)
    check("☰: Send log sends the log", calls.log == b + 1, tostring(calls.log - b))
    _l, _i, e = Model.findById(Model.load(), "cp_syncbooks")
    b = calls.sync
    Exec.dispatch(e, nil)
    check("☰: Sync books syncs", calls.sync == b + 1, tostring(calls.sync - b))
    -- A menu from before this change: the first batch only (rev unset). The second batch comes once; removal stays.
    local items = Model.load()
    local kept = {}
    for _, it in ipairs(items) do if it.id ~= "cp_sendlog" and it.id ~= "cp_syncbooks" then kept[#kept + 1] = it end end
    Model.save(kept)
    G_reader_settings:delSetting("crossplay_bookshelf_shortcuts_rev")
    local Home = require("crossplay_home")
    check("☰ upgrade: adds both to an existing menu", Home.addBookshelfShortcuts2() == true)
    local function without(list, id) local o = {} for _, v in ipairs(list) do if v ~= id then o[#o + 1] = v end end return o end
    local ids2 = {}
    for _, it in ipairs(Model.load()) do ids2[#ids2 + 1] = it.id end
    local a, b2 = table.concat(without(ids, "cp_amboss"), ","), table.concat(without(ids2, "cp_amboss"), ",")
    check("☰ upgrade: same order as a new menu (AMBOSS's row aside)", a == b2, b2)
    check("☰ upgrade: a second run adds nothing", Home.addBookshelfShortcuts2() == false)
    local k2 = {}
    for _, it in ipairs(Model.load()) do if it.id ~= "cp_syncbooks" then k2[#k2 + 1] = it end end
    Model.save(k2)
    check("☰ upgrade: a shortcut he removed stays removed", Home.addBookshelfShortcuts2() == false and Model.findById(Model.load(), "cp_syncbooks") == nil)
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
    local b = { log = calls.log, sync = calls.sync, update = calls.update }
    Dispatcher:execute({ crossplay_send_log = true })
    Dispatcher:execute({ crossplay_sync_books = true })
    Dispatcher:execute({ crossplay_check_updates = true })
    check("In a book: gesture/☰ actions reach CrossPlay (log, sync, updates)",
        calls.log == b.log + 1 and calls.sync == b.sync + 1 and calls.update == b.update + 1,
        string.format("log+%d sync+%d update+%d", calls.log - b.log, calls.sync - b.sync, calls.update - b.update))
    -- The old route is still there: Tools > CrossPlay, with the same rows.
    local menu = ReaderUI.instance.menu
    local t
    for _, tab in ipairs(menu.tab_item_table) do
        if tab.id == "tools" then for _, it in ipairs(tab) do if it.id == "crossplay" then t = it end end end
    end
    local first = t and t.sub_item_table and text(t.sub_item_table[1]) or "?"
    check("Tools > CrossPlay (KOReader's own menu) has the same list", first:find("^Sync everything now") ~= nil and #t.sub_item_table == 11, first .. " / " .. tostring(t and #t.sub_item_table))
end)
run(1)