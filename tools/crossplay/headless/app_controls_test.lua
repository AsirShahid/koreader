-- The light controls over a full-screen page (Reading Stats, any shelf app, a contents list), and a page button
-- brushed while Home is pressed twice (item 194; Asir, Dec 29: "I can't use my screen controls like for backlight,
-- warmth while stats page or anything like that is open" and "I double pressed the home button from stats to go back
-- to my book and the screen rotated?").
-- Run by tools/crossplay/appcontrols/run_e2e.sh, twice: over Kinda's home screen, and over Bookshelf's with Kinda's
-- reading menus (APP_HOME=bookshelf), the setup on Asir's Verta, where a closed book stays parked under the shelf.
--
-- 1. KOReader gives a gesture to the top window only, and a shelf app takes every swipe in its body, so the edge
--    slides of KOReader's Gestures plugin never got there (crossplay_screenlight.lua sends them on).
-- 2. His log, Dec 29 21:24:16: LPgBack pressed, Home twice in the same second, the book opens (0.7 s, input
--    discarded), and only then the button's hold timer ran: 3 -> 2 in the book that had just opened.
local UIManager = require("ui/uimanager")
local Device = require("device")
local DataStorage = require("datastorage")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local ffi = require("ffi")
local Screen = Device.screen
local pd = Device:getPowerDevice()
pcall(ffi.cdef, "int usleep(unsigned int);")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and (getmetatable(e.widget) == InfoMessage or e.widget.toast) then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        if not st[i].widget.toast and getmetatable(st[i].widget) ~= InfoMessage then return st[i].widget end
    end
end
local function topName()
    local w = top()
    return w == ReaderUI.instance and "reader" or w == FM.instance and "library" or tostring(w and (w.name or w.title))
end
local function host() return ReaderUI.instance or FM.instance end
local function shot(name)
    UIManager:forceRePaint()
    Screen:shot((os.getenv("KO_SHOTS") or "/tmp") .. "/" .. name .. ".png")
end
local function level() return pd:frontlightIntensity() end
local function warmth() return pd:frontlightWarmth() end
local function light(l, w) pd:setIntensity(l); if Device:hasNaturalLight() then pd:setWarmth(w, true) end end
local function lightText() return string.format("on=%s level=%s warmth=%s", tostring(pd:isFrontlightOn()), tostring(level()), tostring(warmth())) end

--- A finger's swipe, from (rx, ry) as fractions of the screen.
local function swipe(rx, ry, direction, kind, dist)
    local x, y = math.floor(rx * Screen:getWidth()), math.floor(ry * Screen:getHeight())
    UIManager:sendEvent(Event:new("Gesture", { ges = kind or "swipe", direction = direction, distance = dist or math.floor(Screen:getHeight() * 0.5),
        pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, end_pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }))
end
local function tapAt(rx, ry)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", time = require("ui/time").realtime(),
        pos = Geom:new{ x = math.floor(rx * Screen:getWidth()), y = math.floor(ry * Screen:getHeight()), w = 0, h = 0 } }))
end
local function key(kind, name) UIManager:sendEvent(Event:new(kind, Key:new(name, {}))) end
local function rota() return Screen:getRotationMode() end

local on_shelf = os.getenv("APP_HOME") == "bookshelf"
local function atHome()
    local w = top()
    if on_shelf then return w ~= nil and w.name == "bookshelf" end
    return ReaderUI.instance == nil and FM.instance ~= nil
end

local steps = {}
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("%d checks\n", checks))
        io.stderr:write(failed == 0 and "APP CONTROLS PASS\n" or ("APP CONTROLS FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local Core, stats, dir, book, page

-- Statistics with a few weeks of one book, so Stats has pages to turn and a page full of rows.
local function makeStats(path)
    local conn = require("lua-ljsqlite3/init").open(path)
    conn:exec([[CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer, last_open integer,
        highlights integer, pages integer, series text, language text, md5 text, total_read_time integer, total_read_pages integer);]])
    conn:exec([[CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0, start_time integer NOT NULL DEFAULT 0,
        duration integer NOT NULL DEFAULT 0, total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time));]])
    for id = 1, 30 do
        conn:exec(string.format("INSERT INTO book (id, title, authors, pages, md5, highlights, notes) VALUES (%d, 'Fixture Book %d', 'Some Writer', 400, 'md5-%d', 0, 0)", id, id, id))
        for k = 1, 8 do
            conn:exec(string.format("INSERT INTO page_stat_data VALUES (%d, %d, %d, 300, 400)", id, k, os.time() - id * 86400 + k * 400))
        end
    end
    conn:close()
end
local function openStats(opts)
    clear()
    stats = host().shelf:openReadingStats(opts)
    stats = require("shelf/items/readingstats/screen").live
    return stats
end
local function where() return tostring(stats.tab) .. "/" .. tostring(stats.books_page) .. "/" .. tostring(stats.day) .. "/" .. tostring(stats.cal_month) end

--- The slides over whatever page is on top. `what` names it in the checks.
local function slides(what)
    local w = top()
    light(40, 50)
    swipe(0.05, 0.7, "north")
    check(what .. ": left edge up, brighter", level() > 40, lightText())
    check("... the page stays on top", top() == w, topName())
    light(40, 50); swipe(0.05, 0.3, "south")
    check(what .. ": left edge down, dimmer", level() < 40, lightText())
    light(40, 50); swipe(0.95, 0.7, "north")
    check(what .. ": right edge up, warmer", warmth() > 50 and level() == 40, lightText())
    light(40, 50); swipe(0.95, 0.3, "south")
    check(what .. ": right edge down, colder", warmth() < 50 and level() == 40, lightText())
    check("... and the page is still on top", top() == w, topName())
end

-- 0. A library with a book -----------------------------------------------------------------------------------------
step(1.0, function()
    clear()
    Core = host().buttonshortcuts.Core
    dir = DataStorage:getDataDir() .. "/app-controls"
    os.execute("rm -rf '" .. dir .. "' && mkdir -p '" .. dir .. "'")
    book = dir .. "/book.txt"
    local f = assert(io.open(book, "w"))
    for k = 1, 1500 do f:write(string.format("Line %d of a plain text book, long enough to page in either orientation.\n", k)) end
    f:close()
    makeStats(dir .. "/stats.sqlite3")
    require("shelf/items/readingstats/db").path_override = dir .. "/stats.sqlite3"
    Screen:setRotationMode(0)
    check("this reader has a front light with warmth, and the Gestures plugin", Device:hasFrontlight() and Device:hasNaturalLight()
        and host().gestures ~= nil and host().gestures.gestures.one_finger_swipe_left_edge_up ~= nil)
    check("the home screen is the one asked for", atHome(), topName())
    openStats()
end)

-- 1. Reading Stats over the library -----------------------------------------------------------------------------------
step(1.0, function()
    check("Reading Stats is on top", top() == stats, topName())
    local at = where()
    slides("Stats")
    check("... no slide turned the Stats page", where() == at, at .. " -> " .. where())
    light(40, 50); swipe(0.5, 0.7, "north", "two_finger_swipe")
    check("Stats: two fingers up, brighter", level() > 40, lightText())
    light(40, 50); swipe(0.5, 0.7, "north")
    check("Stats: a swipe up in the middle still turns its page", where() ~= at and level() == 40, at .. " -> " .. where())
    swipe(0.5, 0.4, "south")
    check("... and down turns it back", where() == at, where())
    swipe(0.95, 0.5, "west")
    check("Stats: a sideways swipe from the edge still turns its page", where() ~= at and level() == 40 and warmth() == 50, where())
    swipe(0.05, 0.5, "east")
    check("... and back", where() == at, where())
end)
-- The menu's row for the light.
local rows
local function lightRow()
    rows = nil
    local choose = stats.choose
    stats.choose = function(_self, _title, entries) rows = entries end
    stats:showMenu()
    stats.choose = choose
    for _i, e in ipairs(rows or {}) do if tostring(e.text):find("the light", 1, true) then return e end end
end
step(0.3, function()
    light(40, 50)
    local row = lightRow()
    check("Stats: its menu can turn the light off", row ~= nil and row.text == "Turn the light off", row and row.text)
    if row then row.callback() end
end)
step(0.6, function()
    check("... and does", pd:isFrontlightOn() == false and top() == stats, lightText())
    local row = lightRow()
    check("... and on again", row ~= nil and row.text == "Turn the light on", row and row.text)
    if row then row.callback() end
end)
step(0.6, function()
    check("... at the same level", pd:isFrontlightOn() == true and level() == 40, lightText())
    -- Kinda's control centre.
    clear()
    swipe(0.5, 0.04, "south")
end)
step(0.8, function()
    check("Stats: a swipe down from the top opens the control centre", topName() == "kinda_control_centre", topName())
    shot("ac-01-control-centre-over-stats")
    local p = top()
    if p.name == "kinda_control_centre" then
        for _i, b in ipairs(p.buttons) do if b.icon == "appbar.rotation" then check("... it has a Rotate button", true) end end
        p:onTap(nil, { pos = Geom:new{ x = p.pad + math.floor(2.5 * p.slot_w), y = p.row_y + 10, w = 0, h = 0 } })
    end
end)
step(1.0, function()
    check("... closing it gives Stats back", top() == stats, topName())
    check("... its Rotate button turned the screen, and Stats is laid out for it", rota() ~= 0 and stats.dimen.w == Screen:getWidth()
        and stats.dimen.h == Screen:getHeight(), rota() .. " " .. tostring(stats.dimen.w) .. "x" .. tostring(stats.dimen.h))
    slides("Stats turned")
    shot("ac-02-stats-turned")
    -- A slide the reader gave another action, or none, is not the light's: the page keeps it.
    local g = host().gestures.gestures
    local saved = g.one_finger_swipe_left_edge_up
    g.one_finger_swipe_left_edge_up = { history = true }
    stats:goTo({ tab = "overview" })
    light(40, 50)
    local at = where()
    swipe(0.05, 0.7, "north")
    check("a left edge given another action is left to the page", level() == 40 and top() == stats and where() ~= at, where())
    g.one_finger_swipe_left_edge_up = nil
    at = where()
    swipe(0.05, 0.7, "north")
    check("a left edge with no action is left to the page", level() == 40 and top() == stats, where())
    g.one_finger_swipe_left_edge_up = saved
    for _k = 1, 3 do if rota() ~= 0 then Core.rotate(-1) end end
    stats:close()
end)
step(0.6, function() check("(in portrait again)", rota() == 0, tostring(rota())) end)

-- 2. Other apps and pages ---------------------------------------------------------------------------------------------
step(0.6, function()
    for _i, id in ipairs({ "calculator", "hex", "notes" }) do
        for _j, desc in ipairs(host().shelf:discover()) do
            if desc.id == id then
                host().shelf:openItem(desc)
                check(id .. " is on top", top() ~= nil and top().name == "shelf_screen", topName())
                slides(id)
                UIManager:close(top())
            end
        end
    end
    host().shelf:showFolder("apps")
    page = top()
end)
step(0.6, function()
    check("the Apps folder is on top", top() ~= host() and top().covers_fullscreen == true, topName())
    slides("Apps folder")
    UIManager:close(page)
end)
step(0.4, function()
    local viewer = require("ui/widget/imageviewer"):new{ image = require("ffi/blitbuffer").new(400, 400), fullscreen = true, with_title_bar = false }
    UIManager:show(viewer)
    UIManager:forceRePaint()
    local zoomed = 0
    viewer.onZoomIn = function() zoomed = zoomed + 1 return true end
    light(40, 50)
    swipe(0.05, 0.7, "north")
    check("a picture keeps its own edge slide (zoom)", zoomed == 1 and level() == 40, zoomed .. " " .. lightText())
    UIManager:close(viewer)
end)

-- 3. Over a book ------------------------------------------------------------------------------------------------------
step(0.4, function()
    if on_shelf then top():_launchReader(book) else ReaderUI:showReader(book) end
end)
step(3.0, function()
    clear()
    check("the book is open", ReaderUI.instance ~= nil and top() == ReaderUI.instance, topName())
    openStats()
end)
step(0.8, function()
    check("Reading Stats is over the book", top() == stats, topName())
    slides("Stats over a book")
    stats:close()
end)
step(0.5, function()
    ReaderUI.instance.toc:onShowToc()
    page = top()
end)
step(0.8, function()
    check("the contents list is on top", top() ~= ReaderUI.instance and top().covers_fullscreen == true, topName())
    slides("contents list")
    UIManager:close(page)
end)
step(0.4, function()
    clear()
    local at = ReaderUI.instance.document:getCurrentPage()
    light(40, 50); swipe(0.05, 0.7, "north")
    check("in the book itself one slide is one change, as before", level() > 40 and ReaderUI.instance.document:getCurrentPage() == at, lightText())
    ReaderUI.instance:handleEvent(Event:new("GotoPage", 9))
end)

-- 4. A page button brushed while Home is pressed twice ----------------------------------------------------------------
local slow, orig_show = 0, ReaderUI.doShowReader
ReaderUI.doShowReader = function(...)
    local r = { orig_show(...) }
    if slow > 0 then ffi.C.usleep(slow * 1e6) end -- the Verta needs about 0.7 s, during which nothing else runs
    return unpack(r)
end
local opened, hold_time
local function leaveBook() key("KeyPress", "Home"); key("KeyRelease", "Home") end
step(0.5, leaveBook)
step(2.0, function()
    clear()
    check("back on the home screen, in portrait", atHome() and rota() == 0, tostring(rota()) .. " " .. topName())
    if on_shelf then check("... the book parked under it, no file browser", ReaderUI.instance ~= nil and FM.instance == nil) end
    local a = Core.getConf().actions
    check("a held page button turns the screen (the default)", a.hold_page_back.crossplay_rotate_left == true and a.hold_page_fwd.crossplay_rotate_right == true)
    openStats()
    slides("Stats after a book")
    -- The hold falls due while the book opens, as on the Verta. The book here opens at once and the home screen before
    -- it takes about a second, so both are given a longer time than there.
    hold_time = Core.getConf().hold_time
    Core.getConf().hold_time = 2
    slow = 2.5
end)
step(0.8, function()
    key("KeyPress", "LPgBack")
    key("KeyPress", "Home"); key("KeyRelease", "Home")
end)
step(0.15, function()
    key("KeyPress", "Home"); key("KeyRelease", "Home")
end)
step(9, function() -- a book opened again after the home screen was drawn takes a while here
    opened = ReaderUI.instance
    check("Home twice from Stats opens the last book", opened ~= nil and top() == opened, topName())
    check("... and the screen did not turn, though a page button was down", rota() == 0, tostring(rota()))
    opened = opened and opened.document:getCurrentPage()
    key("KeyRelease", "LPgBack")
end)
step(0.5, function()
    check("... nor did the book's page when it came up", ReaderUI.instance and ReaderUI.instance.document:getCurrentPage() == opened and opened == 9,
        tostring(opened) .. " " .. tostring(ReaderUI.instance and ReaderUI.instance.document:getCurrentPage()))
    check("... nothing is left held", next(Core.down) == nil, tostring(next(Core.down)))
    key("KeyPress", "LPgFwd"); key("KeyRelease", "LPgFwd")
end)
step(0.5, function()
    check("... and the next press turns one page", ReaderUI.instance.document:getCurrentPage() == 10, tostring(ReaderUI.instance.document:getCurrentPage()))
    slow = 0
    Core.getConf().hold_time = hold_time
    leaveBook()
end)
-- The button first, the page it was pressed on gone before the hold is due (closed with the X): no turn either.
step(2.0, function() clear(); openStats() end)
step(0.6, function() key("KeyPress", "LPgFwd") end)
step(0.2, function() stats:close() end)
step(1.0, function()
    check("a page closed under a held button: the home screen does not turn", atHome() and rota() == 0, tostring(rota()) .. " " .. topName())
    key("KeyRelease", "LPgFwd")
    check("... nothing is left held", next(Core.down) == nil)
end)
-- A short press whose release waits because KOReader was busy: its hold is due before the release is read.
step(0.4, function() openStats() end)
step(0.6, function()
    key("KeyPress", "LPgFwd")
    local hold = Core.getConf().hold_time
    UIManager:scheduleIn(hold + 0.02, function() key("KeyRelease", "LPgFwd") end)
    UIManager:scheduleIn(0.1, function() ffi.C.usleep((hold + 0.5) * 1e6) end)
end)
step(2.0, function()
    check("a short press while KOReader is busy is not a hold", rota() == 0, tostring(rota()))
    check("... nothing is left held", next(Core.down) == nil)
end)
-- And a button that is really kept down through a busy moment still turns the screen, once.
step(0.4, function()
    key("KeyPress", "LPgFwd")
    UIManager:scheduleIn(0.1, function() ffi.C.usleep(1.2 * 1e6) end)
end)
step(2.2, function()
    check("a button kept down through a busy moment turns the screen, once", rota() == 1, tostring(rota()))
    key("KeyRelease", "LPgFwd")
end)
-- Turned right, the left-hand button in portrait reads as forward here (KOReader's own table).
step(0.4, function() key("KeyPress", "LPgFwd") end)
step(1.2, function()
    key("KeyRelease", "LPgBack")
    check("an ordinary hold over Stats turns it, as before", rota() == 0 and top() == stats, tostring(rota()))
    stats:close()
    ReaderUI.doShowReader = orig_show
    os.execute("rm -rf '" .. dir .. "'")
end)

run(1)
