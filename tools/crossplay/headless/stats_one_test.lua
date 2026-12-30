-- One Reading Stats screen: every way to reading statistics opens it, on the tab that matches (crossplay_stats.lua,
-- shelf/items/readingstats). Headless KOReader with the pinned Kinda and Bookshelf.
--   tools/crossplay/statsone/run_e2e.sh [SHOTS]
-- STATSONE_MUTANT=nohook puts KOReader's own functions and Kinda's own show back first: the checks marked [hook]
-- must then fail (the run says how many).
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local FM = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local SQ3 = require("lua-ljsqlite3/init")
local UIManager = require("ui/uimanager")
local OneStats = require("crossplay_stats")
local Screen = require("shelf/items/readingstats/screen")

local MUTANT = os.getenv("STATSONE_MUTANT")
local BOOK = os.getenv("STATSONE_BOOK")
local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"

local function sql(text)
    local conn = SQ3.open(db_path)
    local ok, res = pcall(conn.exec, conn, text)
    conn:close()
    assert(ok, res)
    return res
end

local function stats() return (ReaderUI.instance or FM.instance).statistics end
local function class() return getmetatable(stats()) end
local function live() return Screen.live end

-- What the panel is asked to redraw (the framebuffer methods UIManager calls). A screenshot reads the framebuffer,
-- where a screen is whole as soon as it is painted; e-ink only shows the rectangles that are refreshed.
local PanelScreen = require("device").screen
local panel = {}
for _i, name in ipairs({ "refreshFullImp", "refreshPartialImp", "refreshFlashPartialImp", "refreshUIImp", "refreshFlashUIImp",
                         "refreshFastImp", "refreshA2Imp", "refreshNoMergeUIImp", "refreshNoMergePartialImp" }) do
    local orig = PanelScreen[name]
    if type(orig) == "function" then
        PanelScreen[name] = function(self, x, y, w, h, ...)
            panel[#panel + 1] = { x = x or 0, y = y or 0, w = w or PanelScreen:getWidth(), h = h or PanelScreen:getHeight() }
            return orig(self, x, y, w, h, ...)
        end
    end
end
local function panelReset() panel = {} end
--- True when one refresh since panelReset() covered the whole display; else false and the largest one asked for.
local function wholeScreenRedrawn()
    local W, Hh = PanelScreen:getWidth(), PanelScreen:getHeight()
    local best = "nothing was refreshed"
    local best_area = 0
    for _i, r in ipairs(panel) do
        if r.x <= 0 and r.y <= 0 and r.x + r.w >= W and r.y + r.h >= Hh then return true end
        if r.w * r.h > best_area then
            best_area = r.w * r.h
            best = string.format("largest refresh %dx%d at %d,%d of %dx%d", r.w, r.h, r.x, r.y, W, Hh)
        end
    end
    return false, best
end

--- The widget in front is Reading Stats, on `tab` (and inside a day when `in_day`).
local function onStats(tab, in_day)
    local s = live()
    return s ~= nil and H.top() == s and s.tab == tab and ((s.day ~= nil) == (in_day or false))
end

--- Reading Stats is in front on one book, inside Books.
local function onBook()
    local s = live()
    return s ~= nil and H.top() == s and s.tab == "books" and s.day == nil and s:book() ~= nil
end

local function closeTop()
    for _i = 1, 6 do
        local top = H.top()
        if not top or top == FM.instance or top == ReaderUI.instance then break end
        -- Bookshelf's home is the library here: leave it.
        if top.name == "bookshelf" or top.name == "kinda_home" then break end
        UIManager:close(top)
    end
    UIManager:forceRePaint()
end

local base_top -- what is in front in the library before anything is opened

local function action(name)
    Dispatcher:execute({ [name] = true })
    UIManager:forceRePaint()
end

--- The rows of Tools > Reading statistics, from the menu as KOReader sorts it (built afresh each time).
local function menuRows()
    local menu = (ReaderUI.instance or FM.instance).menu
    menu:setUpdateItemTable()
    local function find(list, depth)
        for _i, it in ipairs(list or {}) do
            if type(it) == "table" then
                if it.id == "statistics" then return it end
                if depth < 3 and type(it.sub_item_table) == "table" then
                    local got = find(it.sub_item_table, depth + 1)
                    if got then return got end
                end
            end
        end
    end
    for _i, tab in ipairs(menu.tab_item_table or {}) do
        local got = find(tab, 1)
        if got then return got.sub_item_table end
    end
end

local function rowByText(rows, text)
    for _i, r in ipairs(rows or {}) do
        if r.text == text then return r end
    end
end

local hook_checks = 0
local function hook(name, cond, extra)
    hook_checks = hook_checks + 1
    return H.check("[hook] " .. name, cond, extra)
end

local steps = {
    { 0.8, function()
        H.dismissInfo()
        base_top = H.top()
        H.check("the Statistics plugin is loaded in the library", stats() ~= nil)
        H.check("the shelf plugin can open Reading Stats", FM.instance.shelf ~= nil and type(FM.instance.shelf.openReadingStats) == "function")
        if MUTANT == "nohook" then
            local c = class()
            for name, fn in pairs(OneStats.orig) do c[name] = fn end
            local RS = require("kinda/reading_stats")
            if RS.crossplay_orig_show then RS.show = RS.crossplay_orig_show end
            H.say("MUTANT nohook: KOReader's and Kinda's own functions are back")
        end
        H.check("KOReader's class was reached at start", rawget(class(), "crossplay_one_stats") == true)
        local n = 0
        for _name in pairs(OneStats.orig) do n = n + 1 end
        H.check("all five of KOReader's screens were found", n == 5, n)
        -- Something to show: a book read for 20 minutes an hour ago (the totals are checked, never the day).
        sql("INSERT INTO book (title, authors, pages, md5, notes, highlights) VALUES ('Library Fixture', 'A. Writer', 200, 'statsone-lib', 0, 0)")
        local id = tonumber(sql("SELECT id FROM book WHERE md5 = 'statsone-lib'")[1][1])
        local t0 = os.time() - 3600
        for p = 1, 20 do
            sql(string.format("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (%d, %d, %d, 60, 200)", id, p, t0 + p * 61))
        end
    end },

    -- The app itself, and the action of its own.
    { 0.5, function()
        local s = H.open("readingstats")
        H.check("Apps > Reading Stats opens the screen on Overview", s == live() and onStats("overview"))
        H.check("it read the fixture: 20 minutes all time, one book", s.data ~= nil and s.periods.all.secs == 1200 and #s.data.books == 1,
            s.data and s.periods.all.secs)
        H.shot("so-01-overview")
        local again = FM.instance.shelf:openReadingStats({ tab = "totals" })
        H.check("asked for again while it is up: the same screen, moved to the tab", again == s and onStats("totals"))
        s:close()
    end },
    { 0.5, function()
        H.check("closing it leaves nothing behind", live() == nil and H.top() == base_top)
        UIManager:forceRePaint()
        panelReset()
        action("shelf_reading_stats")
        H.check("the action \"Reading Stats\" opens it", onStats("overview"))
        H.check("... and the whole display is redrawn for it (a gesture or a button has no menu under it to do that)", wholeScreenRedrawn())
        closeTop()
    end },

    -- KOReader's four library actions.
    { 0.5, function()
        action("reading_progress")
        hook("Reading statistics: show progress -> Overview", onStats("overview"), H.top() and H.top().name)
        closeTop()
        action("stats_calendar_view")
        hook("Reading statistics: show calendar view -> Calendar", onStats("calendar"), H.top() and H.top().name)
        H.shot("so-02-calendar-from-action")
        closeTop()
        action("stats_calendar_day_view")
        hook("Reading statistics: show today's timeline -> today, inside the Calendar", onStats("calendar", true)
            and live().day == live().data.today, H.top() and H.top().name)
        H.shot("so-03-today-from-action")
        closeTop()
        action("stats_time_range")
        hook("Reading statistics: show time range -> Totals", onStats("totals"), H.top() and H.top().name)
        closeTop()
    end },

    -- Bookshelf: its start menu's "Reading calendar" row and its streak run KOReader's actions by name.
    { 0.5, function()
        local okm, Model = pcall(require, "lib/bookshelf_start_menu_model")
        local cal
        if okm and Model.DEFAULTS then
            for _i, e in ipairs(Model.DEFAULTS()) do if e.id == "sm_cal" then cal = e end end
        end
        H.check("Bookshelf's Reading calendar row still names KOReader's action", cal ~= nil and cal.action and cal.action.stats_calendar_view == true)
        if cal then Dispatcher:execute(cal.action) UIManager:forceRePaint() end
        hook("Bookshelf's Reading calendar -> Calendar", onStats("calendar"))
        closeTop()
    end },

    -- Bookshelf's start menu, its Reading streak card tapped (Asir, Dec 17, a photo: Reading Stats drawn only in
    -- the rectangle the start menu had covered, the home screen still showing around it). The menu closes with a
    -- refresh of its own rectangle and runs the card's action on the next tick.
    { 0.5, function()
        local SM = require("lib/bookshelf_start_menu")
        local bw
        for k = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[k].widget
            if w._openStartMenu then bw = w break end
        end
        H.check("Bookshelf's home is under the start menu", bw ~= nil)
        if bw then bw:_openStartMenu(true) end
        UIManager:forceRePaint()
        local menu = SM._live
        local streak
        for _i, r in ipairs(menu and menu._root_rows or {}) do
            if r.entry and r.entry.id == "sm_streak" then streak = r.entry end
        end
        H.check("Bookshelf's start menu is open with its Reading streak card", streak ~= nil and streak.type == "module")
        panelReset()
        if streak then menu:_activate(streak) end
    end },
    { 0.8, function()
        UIManager:forceRePaint()
        hook("Bookshelf's Reading streak card -> Reading Stats", live() ~= nil and H.top() == live(), H.top() and H.top().name)
        local whole, largest = wholeScreenRedrawn()
        H.check("... and the whole display is redrawn, not only where the start menu was", whole or MUTANT == "nohook", largest)
        H.shot("so-10-from-bookshelf-streak")
        closeTop()
    end },

    -- Kinda's row (its Settings list and its library menu call this at the tap).
    { 0.5, function()
        require("kinda/reading_stats").show()
        UIManager:forceRePaint()
        hook("Kinda's Reading stats -> Overview", onStats("overview"), H.top() and H.top().name)
        H.check("no Kinda stats screen came up beside it", H.top() == nil or H.top().name ~= "kinda_reading_stats" or MUTANT == "nohook")
        closeTop()
    end },

    -- The menu: Reading Stats first, KOReader's five one level down and still KOReader's own.
    { 0.5, function()
        local rows = menuRows()
        H.check("Tools > Reading statistics: Reading Stats is the first row", rows and rows[1] and rows[1].text == "Reading Stats", rows and rows[1] and rows[1].text)
        local own = rowByText(rows, "KOReader's own screens")
        H.check("... and KOReader's own screens is the last", own ~= nil and rows[#rows] == own)
        local top_level = 0
        for _i, t in ipairs({ "Current book", "Reading progress", "Time range", "Calendar view", "Today's timeline" }) do
            if rowByText(rows, t) then top_level = top_level + 1 end
        end
        H.check("... none of the five is left at the top level", top_level == 0, top_level)
        H.check("... Enabled, Settings, Reset and Sync now are kept", rowByText(rows, "Enabled") and rowByText(rows, "Settings")
            and rowByText(rows, "Reset statistics") and rowByText(rows, "Sync now") and #rows == 6, rows and #rows)
        local sub = own and own.sub_item_table or {}
        H.check("... the five are inside, under the switch", #sub == 6 and sub[1].text == "Everything opens Reading Stats"
            and rowByText(sub, "Calendar view") ~= nil and rowByText(sub, "Today's timeline") ~= nil, #sub)
        rows[1].callback()
        UIManager:forceRePaint()
        H.check("the first row opens Reading Stats", onStats("overview"))
        closeTop()
        rowByText(sub, "Calendar view").callback()
        UIManager:forceRePaint()
        local top = H.top()
        H.check("the Calendar view row inside opens KOReader's own calendar", live() == nil and top ~= base_top and top ~= nil,
            top and (top.name or tostring(top.title)))
        H.shot("so-04-koreader-own-calendar")
        closeTop()
        H.check("... and after it the actions still lead to Reading Stats", OneStats.passthrough == 0)
    end },

    -- The same menu as Kinda's Settings draws it (Settings > Tools > Reading statistics on the reader), tapped.
    { 0.5, function()
        local SP = require("kinda/settings_page")
        H.check("Kinda's Settings opens", SP.show() == true and H.top() and H.top().name == "kinda_settings", H.top() and H.top().name)
        local page = H.top()
        local idx
        for i, r in ipairs(page.rows or {}) do if r.title == "Reading stats" then idx = i end end
        if not idx then
            -- Kinda 2.8.0: the entry is inside Settings > Reading.
            for i, r in ipairs(page.rows or {}) do if r.key == "reading" then idx = i end end
            if idx then H.tap(300, page.header_h + math.floor(page.row_h * (idx - 0.5))) end
            page, idx = H.top(), nil
            for i, item in ipairs(page and page.items or {}) do
                if item.text == "Reading stats" and i <= page.per_page then idx = i end
            end
        end
        H.check("Kinda's Settings still has its Reading stats row", idx ~= nil)
        if idx then H.tap(300, page.header_h + math.floor(page.row_h * (idx - 0.5))) end
        UIManager:forceRePaint()
        hook("Kinda's Settings > Reading stats, tapped -> Overview", onStats("overview"), H.top() and H.top().name)
        closeTop()
        SP.close_all()
        SP.open_list("Reading statistics", menuRows())
        UIManager:forceRePaint()
        local list = H.top()
        H.check("Kinda's list of Reading statistics: six rows on one page", list and list.name == "kinda_settings_list" and #list.items == 6
            and list.pages == 1, list and (tostring(list.name) .. " " .. tostring(list.items and #list.items)))
        H.shot("so-08-kinda-list")
        H.tap(300, list.header_h + math.floor(list.row_h * 0.5))
        UIManager:forceRePaint()
        H.check("a tap on its first row opens Reading Stats", onStats("overview"), H.top() and H.top().name)
        closeTop()
        H.check("... and Kinda's lists are closed under it", not SP.is_shown() and H.top() == base_top, H.top() and H.top().name)
        SP.close_all()
        SP.open_list("Reading statistics", menuRows())
        UIManager:forceRePaint()
        list = H.top()
        H.tap(300, list.header_h + math.floor(list.row_h * 5.5))
        UIManager:forceRePaint()
        local sub = H.top()
        H.check("its last row opens KOReader's own screens: the switch and the five", sub ~= list and sub.name == "kinda_settings_list" and #sub.items == 6,
            sub and sub.items and #sub.items)
        H.shot("so-09-kinda-own-screens")
        SP.close_all()
        closeTop()
    end },

    -- The sleep screen asks Reading progress for a widget: never ours.
    { 0.5, function()
        local before = OneStats.opened
        local ok, w = pcall(function() return stats():onShowReaderProgress(true) end)
        H.check("Reading progress as a widget (the sleep screen) stays KOReader's", ok and live() == nil and OneStats.opened == before
            and w ~= true, tostring(w))
        closeTop()
    end },

    -- The switch.
    { 0.5, function()
        local own = rowByText(menuRows(), "KOReader's own screens")
        local sw = own.sub_item_table[1]
        H.check("the switch is on at first", sw.checked_func() == true)
        sw.callback()
        H.check("... and off after a tap, kept in CrossPlay's settings", sw.checked_func() == false
            and FM.instance.crossplay.settings.one_stats == false)
        action("stats_calendar_view")
        H.check("switch off: the calendar action opens KOReader's own again", live() == nil and H.top() ~= base_top)
        closeTop()
        require("kinda/reading_stats").show()
        UIManager:forceRePaint()
        H.check("switch off: Kinda's row opens Kinda's own again", live() == nil and H.top() and H.top().name == "kinda_reading_stats",
            H.top() and H.top().name)
        closeTop()
        action("shelf_reading_stats")
        H.check("switch off: Reading Stats itself still opens", onStats("overview"))
        closeTop()
        sw.callback()
        H.check("... and on again", sw.checked_func() == true and OneStats.on())
        action("stats_time_range")
        hook("switch on again: time range -> Totals", onStats("totals"))
        closeTop()
    end },

    -- In a book.
    { 0.5, function()
        H.check("a fixture book to open", BOOK ~= nil and BOOK ~= "")
        ReaderUI:showReader(BOOK)
    end },
    { 2.5, function()
        if not (ReaderUI.instance and ReaderUI.instance.document) then return "wait" end
        H.dismissInfo()
        closeTop()
        H.check("the book is open and the Statistics plugin knows it", stats() ~= nil and stats().id_curr_book ~= nil)
        if MUTANT == "nohook" then
            local c = class()
            for name, fn in pairs(OneStats.orig) do c[name] = fn end
        end
        action("book_statistics")
        hook("Reading statistics: current book -> that book, inside Books", onBook(), H.top() and H.top().name)
        local s = live()
        local b = s and s:book()
        hook("... it shows the open book, though nothing is written for it yet", b ~= nil and b.open == true
            and b.title == "Stats One Fixture" and (b.total or 0) > 1, b and b.title)
        H.shot("so-05-book-open-nothing-yet")
        closeTop()
    end },
    { 0.5, function()
        -- Ten minutes on its first ten pages, then asked for again: the open book with its own numbers.
        local id = stats().id_curr_book
        local total = ReaderUI.instance.document:getPageCount()
        local t0 = os.time() - 1800
        for p = 1, 10 do
            sql(string.format("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (%d, %d, %d, 60, %d)", id, p, t0 + p * 61, total))
        end
        action("shelf_reading_stats")
        local s = live()
        H.check("in a book the screen opens on Overview all the same", onStats("overview"))
        local b = s and s:currentBook()
        H.check("the card is the open book: READING NOW, 10 minutes read", b ~= nil and b.open == true and b.secs == 600 and b.id == id,
            b and b.secs)
        H.check("its place is the reader's own page, not the last row's", b ~= nil and b.page == ReaderUI.instance:getCurrentPage() and b.total == total,
            b and (tostring(b.page) .. "/" .. tostring(b.total)))
        H.check("both books are counted: 30 minutes all time", s ~= nil and s.periods.all.secs == 1800, s and s.periods.all.secs)
        H.shot("so-06-overview-in-book")
        local r = s:hitRect("now")
        H.check("the card is a tap target", r ~= nil)
        if r then H.tapBody(r.x + r.w / 2, r.y + r.h / 2) end
        UIManager:forceRePaint()
        H.check("a tap on the card opens that book, inside Books", onBook() and s:book() == b)
        H.shot("so-07-book-open")
        H.key("Back")
        UIManager:forceRePaint()
        H.check("Back leaves the book for the list of Books first", onStats("books") and s:book() == nil)
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back closes the screen and the book is still open", live() == nil and ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil)
        action("reading_progress")
        hook("in a book: show progress -> Overview", onStats("overview"))
        closeTop()
        local rows = menuRows()
        H.check("the reader's menu has the same arrangement", rows and rows[1].text == "Reading Stats" and rowByText(rows, "KOReader's own screens") ~= nil)
        local sub = rowByText(rows, "KOReader's own screens").sub_item_table
        local cur = rowByText(sub, "Current book")
        H.check("Current book is in KOReader's own screens", cur ~= nil)
        if cur then cur.callback() end
        UIManager:forceRePaint()
        H.check("... and opens KOReader's own list", live() == nil and H.top() ~= ReaderUI.instance)
        closeTop()
        if MUTANT == "nohook" then io.stderr:write("STATS ONE MUTANT hook checks: " .. hook_checks .. "\n") end
    end },
}
H.run(steps)