-- Kinda's control centre must not touch the front light while the swipe that opened it is still going on.
-- Driven by tools/crossplay/controlcentre/run_e2e.sh (CC_MODE=fixed: CrossPlay's hook on; CC_MODE=orig: Kinda's own
-- show, which must reproduce the bug, so the test cannot pass by accident; from Kinda 2.8.0, which fixed it, that run
-- must pass too).
-- Prints CHECK lines and "CC <mode> PASS" / "CC <mode> FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")
local mode = os.getenv("CC_MODE") or "fixed"
local book = os.getenv("CC_BOOK")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function stack()
    local t = {}
    for _, e in ipairs(UIManager._window_stack) do
        local w = e.widget
        t[#t + 1] = (w == ReaderUI.instance and "reader") or (w == FM.instance and "library") or tostring(w.name or w.item_id or "?")
    end
    return table.concat(t, " > ")
end
local function panel()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.name == "kinda_control_centre" then return w end
    end
end
local function shot(name)
    clear()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Device.screen:shot(shots .. "/" .. name .. ".png")
end

local pd = Device:getPowerDevice()
local function lightOff() pd:setIntensity(40); pd:turnOffFrontlight() end
local function state() return string.format("on=%s level=%s", tostring(pd:isFrontlightOn()), tostring(pd:frontlightIntensity())) end

local function ges(kind, x, y, extra)
    local g = { ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }
    for k, v in pairs(extra or {}) do g[k] = v end
    UIManager:sendEvent(Event:new("Gesture", g))
end
--- A finger swipe down from the top edge: pans along the way (the panel opens on the first one), then the end
--- of the swipe. `ending` = "swipe" (a quick flick), "release" (a slow drag) or "none" (the end never arrives).
local function swipeDown(x0, y_end, ending)
    local ys = {}
    local n = 8
    for i = 1, n do ys[i] = 30 + math.floor((y_end - 30) * i / n) end
    for i, y in ipairs(ys) do
        UIManager:scheduleIn(0.05 * i, function()
            ges("pan", x0 + 8 * i, y, { direction = "south", relative = { x = 0, y = y - (ys[i - 1] or 30) }, distance = y - 30 })
        end)
    end
    if ending == "swipe" then
        UIManager:scheduleIn(0.05 * (n + 1), function()
            ges("swipe", x0, 30, { direction = "south", distance = y_end - 30, end_pos = Geom:new{ x = x0 + 8 * n, y = y_end, w = 0, h = 0 } })
        end)
    elseif ending == "release" then
        UIManager:scheduleIn(0.05 * (n + 1), function() ges("pan_release", x0 + 8 * n, y_end, { direction = "south" }) end)
    end
end
local function closePanel() local p = panel(); if p then p:close() end end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function finish()
    io.stderr:write(failed == 0 and ("CC " .. mode .. " PASS\n") or ("CC " .. mode .. " FAIL " .. failed .. "\n"))
    UIManager:quit()
end
local function run(i)
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local CC
step(1, function()
    clear()
    check("emulator has a front light", Device:hasFrontlight() and pd ~= nil)
    ReaderUI:showReader(book)
end)
step(5, function()
    clear()
    check("book open", ReaderUI.instance ~= nil, stack())
    CC = require("kinda/control_centre")
    check("CrossPlay's control-centre hook is installed", CC.crossplay_wrapped == true)
    if mode == "orig" then CC.show = CC.crossplay_orig_show end
    lightOff()
    check("light set off", pd:isFrontlightOn() == false, state())
    swipeDown(400, 480, "swipe")
end)
step(1.5, function()
    check("quick swipe down opens the control centre", panel() ~= nil, stack())
    check("quick swipe down leaves the light off", pd:isFrontlightOn() == false, state())
    shot("cc-" .. mode .. "-after-quick-swipe")
    local p = panel()
    if p then
        -- a drag that starts after the opening swipe is over: this is the slider doing its job
        local x = p.track_x + math.floor(p.track_w / 2)
        local y = p.bright_y + 10
        ges("touch", x - 40, y) -- a finger that comes down is a touch first, and Kinda 2.8.0 waits for it
        ges("pan", x - 30, y, { direction = "east", relative = { x = 10, y = 0 } })
        ges("pan", x, y, { direction = "east", relative = { x = 30, y = 0 } })
        ges("pan_release", x, y, { direction = "east" })
    end
end)
step(1, function()
    check("slider drag after opening sets the light (about 50%)", pd:isFrontlightOn() == true and math.abs(pd:frontlightIntensity() - 50) <= 6, state())
    closePanel()
end)
step(1, function()
    lightOff()
    swipeDown(300, 700, "release")
end)
step(1.5, function()
    check("slow swipe down (ends with a pan release) opens the control centre", panel() ~= nil, stack())
    check("slow swipe down leaves the light off", pd:isFrontlightOn() == false, state())
    closePanel()
end)
step(1, function()
    lightOff()
    swipeDown(300, 700, "none")
end)
step(1.5, function()
    check("swipe whose end never arrives: control centre open, light off", panel() ~= nil and pd:isFrontlightOn() == false, state())
end)
step(3.2, function()
    -- the 3 s limit has passed: the panel takes slider drags again
    local p = panel()
    if p then
        local x = p.track_x + math.floor(p.track_w * 0.8)
        local y = p.bright_y + 10
        ges("touch", x - 10, y)
        ges("pan", x, y, { direction = "east", relative = { x = 10, y = 0 } })
    end
    check("after the 3 s limit a drag sets the light (about 80%)", pd:isFrontlightOn() == true and math.abs(pd:frontlightIntensity() - 80) <= 6, state())
    closePanel()
end)
step(1, function()
    lightOff()
    swipeDown(400, 480, "swipe")
end)
step(1.5, function()
    local p = panel()
    check("reopened: light still off", p ~= nil and pd:isFrontlightOn() == false, state())
    if p then
        -- a tap on the + button is a deliberate act and works at once
        ges("tap", p.plus_rect.x + 10, p.plus_rect.y + 10)
    end
end)
step(1, function()
    check("tap on + turns the light on", pd:isFrontlightOn() == true, state())
    closePanel()
    lightOff()
end)
run(1)
