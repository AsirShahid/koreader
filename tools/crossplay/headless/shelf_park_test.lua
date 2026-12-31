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
    -- Each book keeps its own rotation on the Verta (Kinda 2.7.0+ would open it in the Library's): the Verta's default
    -- written the way it is there, and CrossPlay's hook on ReaderView (installed by CrossPlay's init at start).
    local KindaFix = require("crossplay_kinda")
    KindaFix.installLockScreenDefault({ model = "PB635" })
    local kt = G_reader_settings:readSetting("kinda")
    check("the Verta's default: carry_rotation_into_books false", type(kt) == "table" and kt.carry_rotation_into_books == false,
        tostring(type(kt) == "table" and kt.carry_rotation_into_books))
    local RV = require("apps/reader/modules/readerview")
    check("the rotation keep is on ReaderView (once)", RV.crossplay_rotation_inner ~= nil and KindaFix.installBookRotationKeep() == true)
    local inner_src = RV.crossplay_rotation_inner and debug.getinfo(RV.crossplay_rotation_inner, "S").source or "?"
    io.stderr:write("SHELF PARK Kinda carries the Library's rotation into books: " .. tostring(inner_src:find("kinda") ~= nil) .. " (" .. inner_src .. ")\n")
    local DS = {}
    DS.__index = DS
    function DS:readSetting(k) return self.data[k] end
    function DS:saveSetting(k, v) self.data[k] = v return self end
    local c = setmetatable({ data = { copt_rotation_mode = 1 } }, DS)
    local dropped, r = KindaFix.keepOwnRotation(c, "copt_rotation_mode", function(a, cfg)
        cfg:saveSetting("copt_rotation_mode", 0); cfg:saveSetting("copt_font_size", 30); return a end, "ret", c)
    check("keepOwnRotation: the rotation write is dropped, others written, results passed back",
        c.data.copt_rotation_mode == 1 and c.data.copt_font_size == 30 and dropped == 0 and r == "ret"
            and rawget(c, "saveSetting") == nil,
        string.format("rot %s font %s dropped %s r %s", tostring(c.data.copt_rotation_mode), tostring(c.data.copt_font_size),
            tostring(dropped), tostring(r)))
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
-- The Libra's way out: KOReader's own Home closes the book, Bookshelf's park is never asked.
local KOBO = { model = "Kobo_monza", screen = Screen }
local function closeAt(rota, from)
    step(1, function() if Park.isParked() then shelf():_launchReader(book) end end)
    step(3, function()
        if ReaderUI.instance == nil then shelf():_launchReader(book) end
    end)
    step(5, function()
        check("Libra: the book is open over the shelf at " .. from, topName() == "reader" and shelf()._pre_read_rotation ~= nil, stack())
        shelf()._pre_read_rotation = from
        G_reader_settings:saveSetting("fm_rotation_mode", from)
        ReaderUI.instance:handleEvent(Event:new("SetRotationMode", rota))
    end)
    step(2, function() closes = 0; ReaderUI.instance:onHome() end)
    step(4, function()
        local sw, want_w = shelf(), rota % 2 == 1 and 1448 or 1072
        local name = "Libra: read at " .. rota .. ", shelf was " .. from .. ": "
        check(name .. "the book really closed", ReaderUI.instance == nil and closes == 1, stack())
        check(name .. "the home screen stays at " .. rota, Screen:getRotationMode() == rota and topName() == "bookshelf",
            Screen:getRotationMode() .. " " .. stack())
        check(name .. "it is laid out for that shape", sw and sw.dimen.w == want_w, tostring(sw and sw.dimen))
        check(name .. "saved for the next start", G_reader_settings:readSetting("fm_rotation_mode") == rota)
    end)
end
step(1, function()
    if not os.getenv("SHELFPARK_NO_CLOSE_KEEP") then
        check("the Libra gets the close hook", ShelfTweaks.installCloseKeepsRotation(KOBO) == true)
        check("only once", ShelfTweaks.installCloseKeepsRotation(KOBO) == false)
    end
end)
closeAt(1, 2)
closeAt(2, 1)
closeAt(3, 0)
run()
