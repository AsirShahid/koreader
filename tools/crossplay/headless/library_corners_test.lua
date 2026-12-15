-- Library (Bookshelf home) corner shortcuts: top-left front light, top-right rotation menu
-- (crossplay_corner.lua installLibrary), headless at the Verta's size. No book is opened.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/library_corners_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local o = {}
    for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end
    lines[#lines + 1] = table.concat(o, " ")
    return orig_info(...)
end
local function has(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
    return nil
end

local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function menu()
    local w = top()
    return w and w.buttontable and w
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime(),
    }))
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        logger.info = orig_info
        io.stderr:write(failed == 0 and "LIBRARY CORNERS PASS\n" or ("LIBRARY CORNERS FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

step(0.8, function()
    clear() -- a start-up InfoMessage would be the top window
    local FM = require("apps/filemanager/filemanager").instance
    check("the library is on top", top() ~= nil and top().name ~= "ReaderUI")
    check("the two library targets are installed", FM._crossplay_lib_installed == true)
    check("installed once", require("crossplay_corner").installLibrary(FM) == false)
    local w, h = Device.screen:getWidth(), Device.screen:getHeight()
    local zl = FM._zones and FM._zones["crossplay_lib_light"]
    local zr = FM._zones and FM._zones["crossplay_lib_rotate"]
    check("top left zone is registered", zl ~= nil and zl.gs_range ~= nil)
    check("top right zone is registered", zr ~= nil and zr.gs_range ~= nil)
    -- The zone covers the top-left corner and nothing else.
    local Corner = require("crossplay_corner")
    local g1 = { ges = "tap", pos = Geom:new{ x = 40, y = 30, w = 0, h = 0 }, time = require("ui/time").realtime() }
    local g2 = { ges = "tap", pos = Geom:new{ x = w - 40, y = 30, w = 0, h = 0 }, time = require("ui/time").realtime() }
    check("light range matches its corner", zl and zl.gs_range:match(g1) == true)
    check("rotate range matches its corner", zr and zr.gs_range:match(g2) == true)
    check("the hook holds the same zones", Corner.lib_zones and Corner.lib_zones.rotate == zr and Corner.lib_zones.light == zl)
    local r = zl and zl.gs_range.range
    check("top left sits in the corner", r ~= nil and r.x == 0 and r.y == 0 and r.w < w / 3 and r.h < h / 5,
        r and string.format("%d,%d %dx%d", r.x, r.y, r.w, r.h) or "no range")
end)

-- One tap top-left: the front light (the handler logs even where the device has none).
step(0.5, function() clear(); lines = {}; tapAt(40, 30) end)
step(0.4, function()
    check("top left tap toggles the front light", has("CORNER library top left: front light toggled") ~= nil,
        tostring(has("CORNER library top left") or "no line"))
end)

-- One tap top-right: the rotation menu for this screen opens, and a turn works.
-- Collects every row (an InputContainer with the icon and the label) of the menu on top.
local function menuRows(w, out)
    out = out or {}
    if type(w) ~= "table" then return out end
    if w.onTapRow then out[#out + 1] = w end
    for i = 1, #w do menuRows(w[i], out) end
    return out
end
local function rowText(row)
    local t = ""
    local function walk(w)
        if type(w) ~= "table" then return end
        if type(w.text) == "string" then t = t .. " " .. w.text end
        for i = 1, #w do walk(w[i]) end
    end
    walk(row)
    return t
end

step(0.5, function() clear(); tapAt(Device.screen:getWidth() - 40, 30) end)
step(0.9, function() -- the first tap waits 0.4 s for a second one
    local m = top()
    local rows = menuRows(m)
    check("top right tap opens a menu here", m ~= nil and #rows == 4, tostring(#rows) .. " row(s)")
    local icons = 0
    for _i, row in ipairs(rows) do
        local function countIcons(w)
            if type(w) ~= "table" then return end
            if w.file and w.is_icon then icons = icons + 1 end
            for i = 1, #w do countIcons(w[i]) end
        end
        countIcons(row)
    end
    check("each row carries its icon", icons == 3, icons .. "/3 drawn")
    local rot = Device.screen:getRotationMode()
    local target
    for _i, row in ipairs(rows) do
        if rowText(row):find("right", 1, true) then target = row end
    end
    check("the menu offers the three turns", target ~= nil)
    if target then
        local d = target.dimen
        tapAt(d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
        UIManager:_checkTasks()
        check("tapping a turn dismisses the entire overlay", top() == require("apps/filemanager/filemanager").instance)
        check("a turn changes the library's rotation", Device.screen:getRotationMode() ~= rot,
            rot .. " -> " .. Device.screen:getRotationMode())
        check("and it is kept for the next start",
            G_reader_settings:readSetting("fm_rotation_mode") == Device.screen:getRotationMode())
        Device.screen:setRotationMode(rot)
        UIManager:onRotation()
    end
    local w = top()
    if w and w ~= require("apps/filemanager/filemanager").instance then UIManager:close(w) end
end)

-- The footer corners are Bookshelf's own: a tap there must not reach the shortcuts.
step(0.5, function()
    lines = {}
    local w, h = Device.screen:getWidth(), Device.screen:getHeight()
    tapAt(40, h - 30)     -- bottom left: the start menu button
    tapAt(w - 40, h - 30) -- bottom right: the module grid
end)
step(0.6, function()
    check("bottom corners are left to Bookshelf", has("CORNER library top left") == nil and menu() == nil,
        tostring(has("CORNER library top left") or "no line"))
end)

-- Landscape: the zones follow the rotation (KOReader translates touches back to upright).
step(0.4, function()
    Device.screen:setRotationMode(1)
    UIManager:onRotation()
    lines = {}
    tapAt(40, 30)
end)
step(0.5, function()
    check("landscape: the top left tap still toggles the front light", has("CORNER library top left") ~= nil,
        tostring(has("CORNER library top left") or "no line"))
    Device.screen:setRotationMode(0)
    UIManager:onRotation()
end)

run(1)
