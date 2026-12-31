-- Hold to turn on the Libra Colour goes by where the button lies (Core.placeTrigger; Asir, Dec 30: "the direction for
-- rotation makes no sense sometimes"): the upper or right-hand button turns right, the lower or left-hand one left, in
-- every orientation; going on, one button still goes round all four and the other one goes back.
-- Real key codes (193, 194) through KOReader's Input; what is expected comes from the buttons' places, not the table.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/hold_place_test.lua SHOTS 150
-- HOLD_PLACE_MUTANT=button (a direction tied to the button, as in 0.6.5) must fail.
local UIManager = require("ui/uimanager")
local Device = require("device")
local FileManager = require("apps/filemanager/filemanager")
local C = require("ffi").C
require("ffi/linux_input_h")
local Core = FileManager.instance.buttonshortcuts.Core
local input = Device.input
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
if os.getenv("HOLD_PLACE_MUTANT") == "button" then Core.turnsByPlace = function() return false end end
-- Upright, both on the right edge: 193 above 194 (y down). Seen after a clockwise quarter turn: (x, y) -> (-y, x).
local PLACE = { [193] = { 1, -1 }, [194] = { 1, 1 } }
local function lead(rota) -- the upper one, or the right-hand one where they lie side by side
    local function seen(code)
        local x, y = PLACE[code][1], PLACE[code][2]
        for _k = 1, rota do x, y = -y, x end
        return x, y
    end
    local ax, ay = seen(193)
    local bx, by = seen(194)
    if ay ~= by then return ay < by and 193 or 194 end
    return ax > bx and 193 or 194
end
local function other(code) return code == 193 and 194 or 193 end
local function rota() return Device.screen:getRotationMode() end
local function phys(code, value)
    local e = input:handleKeyBoardEv({ type = C.EV_KEY, code = code, value = value, time = { sec = os.time(), usec = 0 } })
    if type(e) == "table" then UIManager:sendEvent(e) end
end
local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and "HOLD PLACE PASS\n" or ("HOLD PLACE FAIL " .. failed .. "\n"))
        Device.screen:setRotationMode(0)
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end
--- `pick` gives the button when the hold starts.
local function hold(pick, after)
    local code, from
    step(0.3, function() code, from = pick(), rota(); phys(code, 1) end)
    for _k = 1, 4 do step(0.25, function() phys(code, 2) end) end
    step(0.1, function() phys(code, 0) end)
    step(0.4, function() after(from, code) end)
end
local function turned(name, by)
    return function(from) check(string.format("%s (from %d)", name, from), rota() == (from + by) % 4, tostring(rota())) end
end
step(1, function()
    G_reader_settings:delSetting("buttonshortcuts")
    Core.getConf()
    Device.model, Device.inkview_translates_buttons = "Kobo_monza", false
    input.event_map[193], input.event_map[194] = "RPgBack", "RPgFwd"
    input.rotation_ignored_fds = {}
    input.rotation_map = { [0] = {}, [1] = {}, [2] = {}, [3] = {} }
    Core.page_rotation_fixed = nil
    check("the Libra's page-button table applied", Core.fixPageRotation(Device) == true)
    local stack = UIManager._window_stack
    for k = #stack, 1, -1 do
        if stack[k].widget == FileManager.instance then break end
        UIManager:close(stack[k].widget)
    end
end)
for r = 0, 3 do
    for _k, first in ipairs({ true, false }) do
        step(0.2, function() FileManager.instance:onSetRotationMode(r); Core.turn_run = nil end)
        hold(function() return first and lead(rota()) or other(lead(rota())) end,
            turned(first and "upper or right-hand button turns right" or "lower or left-hand button turns left", first and 1 or -1))
    end
end
-- Round and round with one button, from the way he holds it (2), then one step back with the other.
local button
step(0.2, function() FileManager.instance:onSetRotationMode(2); Core.turn_run = nil; button = lead(2) end)
for _k = 1, 4 do hold(function() return button end, turned("the same button goes on turning right", 1)) end
step(0.1, function() check("four holds of one button: back where it began", rota() == 2, tostring(rota())) end)
for _k = 1, 2 do hold(function() return button end, turned("on to the other way up", 1)) end
hold(function() return other(button) end, turned("the other button undoes a turn, also the other way up", -1))
-- A page turned in between: by the place again.
step(0.2, function() FileManager.instance:onSetRotationMode(2); Core.turn_run = nil end)
for _k = 1, 2 do hold(function() return button end, turned("turned the other way up", 1)) end
step(0.3, function() phys(button, 1) end)
step(0.1, function() phys(button, 0) end)
hold(function() return lead(rota()) end, turned("after a page turn the upper button turns right again", 1))
-- So does a pause.
step(0.2, function() FileManager.instance:onSetRotationMode(2); Core.turn_run = nil end)
for _k = 1, 2 do hold(function() return button end, turned("turned the other way up", 1)) end
step(Core.TURN_RUN_S and Core.TURN_RUN_S + 0.5 or 1, function() end)
hold(function() return lead(rota()) end, turned("after a pause the upper button turns right again", 1))
-- The Verta keeps its rule.
step(0.1, function()
    Device.model = "PB635"
    check("the Verta's holds stay with the button", Core.turnsByPlace() == false)
end)
run()
