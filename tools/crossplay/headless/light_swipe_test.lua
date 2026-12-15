-- Edge swipes for light with Kinda installed, headless (Verta size; the SDL emulator has warmth like the Verta).
-- Right edge up/down = warmth, left edge = brightness (KOReader's defaults on hasNaturalLight devices).
-- Run: KO_EXTRA_PLUGINS="<kinda.koplugin> <bookshelf.koplugin>" LIGHT_BOOK=<epub> run.sh light_swipe_test.lua SHOTS 120
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Screen = Device.screen
local powerd = Device:getPowerDevice()

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local W, H = Screen:getWidth(), Screen:getHeight()
local function clearTop()
    local seen = {}
    while #UIManager._window_stack > 1 and UIManager._window_stack[#UIManager._window_stack].widget ~= ReaderUI.instance do
        local w = UIManager._window_stack[#UIManager._window_stack].widget
        seen[#seen + 1] = tostring(w.name or w.id or (w.text and w.text:sub(1, 40)) or "?")
        UIManager:close(w)
    end
    if #seen > 0 then io.stderr:write("INFO closed above the book: " .. table.concat(seen, " | ") .. "\n") end
end
local function swipe(xr, yr, dir, dist_r)
    clearTop()
    -- Shaped like GestureDetector's Contact:handleSwipe: pos is the contact point, no multiswipe_directions
    -- for a single-direction swipe.
    local x, y, d = math.floor(W * xr), math.floor(H * yr), math.floor(H * dist_r)
    local ey = dir == "north" and y - d or dir == "south" and y + d or y
    local ges = { ges = "swipe", direction = dir, distance = d,
        pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, end_pos = Geom:new{ x = x, y = ey, w = 0, h = 0 },
        time = require("ui/time").now() }
    UIManager:sendEvent(Event:new("Gesture", ges))
end
local function topName()
    local w = UIManager._window_stack[#UIManager._window_stack].widget
    return w == ReaderUI.instance and "reader" or tostring(w.name or w.id or "?")
end
local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and "LIGHT SWIPE PASS\n" or ("LIGHT SWIPE FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end

local w0, l0
step(3, function()
    check("Kinda loaded", package.loaded["kinda/layout"] ~= nil)
    check("device has warmth", Device:hasNaturalLight())
    powerd:setIntensity(30); powerd:setWarmth(30)
    ReaderUI:showReader(os.getenv("LIGHT_BOOK"))
end)
step(5, function()
    w0, l0 = powerd:frontlightWarmth(), powerd:frontlightIntensity()
    swipe(0.96, 0.6, "north", 0.3) -- right edge, middle, up
end)
step(2, function()
    local w = powerd:frontlightWarmth()
    check("right edge up (middle): warmer", w > w0, w0 .. " -> " .. w)
    check("right edge up: brightness unchanged", powerd:frontlightIntensity() == l0)
    w0 = w
    swipe(0.96, 0.3, "south", 0.3) -- right edge, middle, down
end)
step(2, function()
    local w = powerd:frontlightWarmth()
    check("right edge down (middle): cooler", w < w0, w0 .. " -> " .. w)
    w0, l0 = w, powerd:frontlightIntensity()
    swipe(0.04, 0.6, "north", 0.3) -- left edge, middle, up
end)
step(2, function()
    local l = powerd:frontlightIntensity()
    check("left edge up (middle): brighter", l > l0, l0 .. " -> " .. l)
    check("left edge up: warmth unchanged", powerd:frontlightWarmth() == w0)
    w0 = powerd:frontlightWarmth()
    swipe(0.96, 0.9, "north", 0.3) -- right edge, starting in Kinda's bottom fifth
end)
step(2, function()
    local w = powerd:frontlightWarmth()
    check("right edge up from the bottom fifth: warmer (not stolen by Kinda's page browser)", w > w0 and topName() == "reader",
        string.format("warmth %s -> %s, on top: %s", w0, w, topName()))
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(os.getenv("KO_SHOTS") .. "/right-edge-from-bottom.png")
    w0 = powerd:frontlightWarmth()
    swipe(0.50, 0.9, "north", 0.3) -- center bottom fifth: still opens Kinda's page browser
end)
step(2, function()
    local w = powerd:frontlightWarmth()
    check("center bottom up: opens Kinda's page browser", w == w0 and topName() == "kinda_page_browser" or package.loaded["kinda/layout"] == nil,
        string.format("warmth %s -> %s, on top: %s", w0, w, topName()))
    w0 = powerd:frontlightWarmth()
    swipe(0.96, 0.1, "south", 0.3) -- right edge, starting in Kinda's top fifth
end)
step(2, function()
    local w = powerd:frontlightWarmth()
    check("right edge down from the top fifth: still warmth (edge beats Kinda's control centre)", w < w0 and topName() == "reader",
        string.format("warmth %s -> %s, on top: %s", w0, w, topName()))
end)
run()
