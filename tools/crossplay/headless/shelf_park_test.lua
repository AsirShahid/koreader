-- Leaving a book on the Verta's "Bookshelf + Kinda's reading menus" home (crossplay_shelf_tweaks.lua):
--   * a book turned to landscape inside it parks (the shelf takes landscape): no "Closing book..." box,
--     no close, the shelf laid out for 1448x1072, the same book back at once, and the idle finish
--     (Bookshelf closes the parked book once input is quiet) keeps landscape and the shelf on top;
--   * without CrossPlay's wrapper the same exit is a full close with the box (the case it fixes);
--   * the wrapper is installed once and only on the PB635.
-- Driven by tools/crossplay/shelfpark/run_e2e.sh after phase a of the hybrid test (same KO_HOME).
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local Screen = require("device").screen
local book = os.getenv("HYBRID_BOOK")
local shots = os.getenv("KO_SHOTS")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-66s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local msgs = {}
local show = UIManager.show
UIManager.show = function(self, w, ...)
    if getmetatable(w) == InfoMessage then msgs[#msgs + 1] = tostring(w.text) end
    return show(self, w, ...)
end
local closes = 0
local onClose = ReaderUI.onClose
ReaderUI.onClose = function(self, ...)
    closes = closes + 1
    return onClose(self, ...)
end
local function send(kind, name) UIManager:sendEvent(Event:new(kind, Key:new(name, {}))) end
local function tapKey(name) send("KeyPress", name); send("KeyRelease", name) end
local function stack()
    local t = {}
    for _, e in ipairs(UIManager._window_stack) do
        local w = e.widget
        t[#t + 1] = (w == ReaderUI.instance and "reader") or (w == FM.instance and "library") or tostring(w.name or "?")
    end
    return table.concat(t, " > ")
end
local function shelf()
    for _, e in ipairs(UIManager._window_stack) do
        if e.widget.name == "bookshelf" then return e.widget end
    end
end
local function topName()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then
            return (w == ReaderUI.instance and "reader") or tostring(w.name or "?")
        end
    end
end
local function shot(name)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function landscapeExit()
    msgs, closes = {}, 0
    tapKey("Home")
end
local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function finish()
    io.stderr:write(failed == 0 and "SHELF PARK PASS\n" or ("SHELF PARK FAIL " .. failed .. "\n"))
    G_reader_settings:flush()
    UIManager:quit()
end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end

local ShelfTweaks = require("crossplay_shelf_tweaks")
local Park
step(6, function()
    Park = ShelfTweaks.parkModule()
    check("Bookshelf's park module is reachable", Park ~= nil)
    check("parking is on (Bookshelf's default)", Park and Park.enabled())
    check("not wrapped on this desktop build", Park and not Park._crossplay_follows_orientation)
    check("other readers get no wrapper", ShelfTweaks.installPark({ model = "KindlePW5", screen = Screen }) == false)
    check("home is the shelf", topName() == "bookshelf", stack())
    -- Before: the stock behaviour, for contrast.
    shelf():_launchReader(book)
end)
step(5, function() ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 1)) end)
step(2, landscapeExit)
step(3, function()
    check("stock: a landscape exit from a portrait shelf is a full close", closes == 1 and ReaderUI.instance == nil, stack())
    check("stock: ... with the Closing book box", msgs[1] == "Closing book…", table.concat(msgs, " | "))
    check("stock: the shelf is put back upright", Screen:getRotationMode() == 0, tostring(Screen:getRotationMode()))
    check("the Verta gets the wrapper", ShelfTweaks.installPark({ model = "PB635", screen = Screen }) == true)
    check("only once", ShelfTweaks.installPark({ model = "PB635", screen = Screen }) == false)
    shelf():_launchReader(book)
end)
step(5, function()
    local sw = shelf()
    check("the book reopens in landscape by itself (KOReader keeps it per book) over the upright shelf",
        topName() == "reader" and Screen:getRotationMode() == 1 and sw and sw._pre_read_rotation == 0,
        stack() .. " rotation " .. Screen:getRotationMode() .. " shelf " .. tostring(sw and sw._pre_read_rotation))
    ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 1))
end)
step(2, landscapeExit)
step(3, function()
    check("fixed: the landscape exit parks", Park.isParked() and ReaderUI.instance ~= nil, stack())
    check("fixed: no close and no box", closes == 0 and #msgs == 0, table.concat(msgs, " | "))
    check("fixed: shelf on top, in landscape", topName() == "bookshelf" and Screen:getRotationMode() == 1, stack())
    local sw = shelf()
    check("fixed: the shelf is laid out for 1448x1072", sw and sw.dimen and sw.dimen.w == 1448 and sw.dimen.h == 1072,
        tostring(sw and sw.dimen))
    check("fixed: the library's own saved rotation follows (next start is landscape too, not the old one)",
        G_reader_settings:readSetting("fm_rotation_mode") == 1, tostring(G_reader_settings:readSetting("fm_rotation_mode")))
    shot("shelf-landscape-after-exit")
    shelf():_launchReader(book)
end)
step(3, function()
    check("the same book is back at once (no reload)", closes == 0 and topName() == "reader" and not Park.isParked(), stack())
    check("still landscape in the book", Screen:getRotationMode() == 1)
    landscapeExit()
end)
step(2, function()
    check("parked again", Park.isParked())
end)
-- Bookshelf closes a parked book for real once input has been quiet 30-40 s.
step(45, function()
    check("idle finish: the book is closed now", not Park.isParked() and ReaderUI.instance == nil and closes == 1, stack())
    check("idle finish: no box", #msgs == 0, table.concat(msgs, " | "))
    check("idle finish: shelf on top, still landscape", topName() == "bookshelf" and Screen:getRotationMode() == 1, stack())
    shot("shelf-landscape-after-idle-finish")
    -- Back to portrait inside a book read from the landscape shelf: parks too, shelf turns upright.
    shelf():_launchReader(book)
end)
step(5, function() ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 0)) end)
step(2, landscapeExit)
step(3, function()
    check("portrait exit from a landscape shelf parks", Park.isParked() and closes == 0 and #msgs == 0, stack())
    local sw = shelf()
    check("... and the shelf is upright, 1072x1448", Screen:getRotationMode() == 0 and sw and sw.dimen.w == 1072, tostring(sw and sw.dimen))
    check("... and the library's saved rotation is upright again", G_reader_settings:readSetting("fm_rotation_mode") == 0,
        tostring(G_reader_settings:readSetting("fm_rotation_mode")))
    shot("shelf-portrait-after-exit")
end)
run()
