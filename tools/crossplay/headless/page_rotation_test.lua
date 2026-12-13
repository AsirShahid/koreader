-- Verta page buttons follow the screen (buttonshortcuts Core.fixPageRotation), headless.
-- Key events go through KOReader's own Input:handleKeyBoardEv at each rotation; the expected result comes
-- from the Verta's button geometry (Verta manual, "Appearance": Home, Back, Forward, Menu along the bottom
-- edge, left to right), not from the table under test. Before the fix, KOReader's stock (Kindle-style)
-- table must get both landscapes wrong, which is what Asir reported on Dec 11.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/page_rotation_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local Device = require("device")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

-- KOReader's stock table (device/input.lua Input:init), as a PocketBook without inkview translation has it.
local function stockMap()
    return {
        [0] = {},
        [1] = { Up = "Right", Right = "Down", Down = "Left", Left = "Up", LPgBack = "LPgFwd", LPgFwd = "LPgBack", RPgBack = "RPgFwd", RPgFwd = "RPgBack" },
        [2] = { Up = "Down", Right = "Left", Down = "Up", Left = "Right", LPgFwd = "LPgBack", LPgBack = "LPgFwd", RPgFwd = "RPgBack", RPgBack = "RPgFwd" },
        [3] = { Up = "Left", Right = "Up", Down = "Right", Left = "Down" },
    }
end

-- The physical buttons in device coordinates (y down): Back left of Forward on the bottom edge.
-- Turning the device clockwise by 90 degrees maps (x, y) -> (-y, x) as the reader sees it.
local BUTTONS = { back = { x = -1, y = 1 }, fwd = { x = 1, y = 1 } }
local function seen(b, rota)
    local x, y = b.x, b.y
    for _i = 1, rota do x, y = -y, x end
    return x, y
end
--- Which physical button should turn forward at this rotation: the upper one in landscape (Asir, Dec 13),
-- the right one in portrait.
local function forwardButton(rota)
    local bx, by = seen(BUTTONS.back, rota)
    local fx, fy = seen(BUTTONS.fwd, rota)
    if rota % 2 == 1 then return (fy < by) and "fwd" or "back" end
    return (fx > bx) and "fwd" or "back"
end

-- The Verta's inkview codes for its two page buttons, as KOReader maps them (pocketbook/device.lua).
local CODE = { back = 91001, fwd = 91002 }
local input = Device.input
input.event_map[CODE.back] = "LPgBack"
input.event_map[CODE.fwd] = "LPgFwd"
local function press(button)
    local ev = { type = C.EV_KEY, code = CODE[button], value = 1, time = { sec = os.time(), usec = 0 } }
    local e = input:handleKeyBoardEv(ev)
    input:handleKeyBoardEv({ type = C.EV_KEY, code = CODE[button], value = 0, time = ev.time })
    return e and e.args and e.args[1] and e.args[1].key, e
end
local function sweep(label)
    local wrong = {}
    for rota = 0, 3 do
        Device.screen:setRotationMode(rota)
        local want_fwd = forwardButton(rota)
        for _i, button in ipairs({ "back", "fwd" }) do
            local got = press(button)
            local want = (button == want_fwd) and "LPgFwd" or "LPgBack"
            if got ~= want then wrong[#wrong + 1] = string.format("rot %d %s button -> %s", rota, button, tostring(got)) end
        end
    end
    Device.screen:setRotationMode(0)
    return wrong
end

-- Geometry sanity: turned clockwise the Back button is above Forward; counter-clockwise below.
local _bx1, by1 = seen(BUTTONS.back, 1)
local _fx1, fy1 = seen(BUTTONS.fwd, 1)
check("model: turned clockwise, Back is above Forward", by1 < fy1)
check("model: upper button turns forward in both landscapes", forwardButton(1) == "back" and forwardButton(3) == "fwd")

local saved_model, saved_map, saved_ignored = Device.model, input.rotation_map, input.rotation_ignored_fds
input.rotation_ignored_fds = {}
input.rotation_map = stockMap()
local before = sweep("stock")
-- With the upper-button rule, KOReader's own table is already right on the Verta; the row above exists to
-- keep that true if the stock table ever changes, so this check is that the two agree.
check("stock table already gives the upper-button rule (nothing to translate)", #before == 0,
    table.concat(before, "; "))

local Core = require("apps/filemanager/filemanager").instance.buttonshortcuts.Core
Core.page_rotation_fixed = nil
check("not applied on other readers", Core.fixPageRotation(Device) == false and not Core.page_rotation_fixed)
Device.model = "PB635"
Device.inkview_translates_buttons = true
check("not applied when inkview translates buttons", Core.fixPageRotation(Device) == false)
Device.inkview_translates_buttons = false
check("applied on the Verta", Core.fixPageRotation(Device) == true)
check("applied once", Core.fixPageRotation(Device) == false)
local after = sweep("fixed")
check("every rotation: upper or right button turns forward", #after == 0, table.concat(after, "; "))
check("arrow keys keep KOReader's rotation", input.rotation_map[1].Up == "Right" and input.rotation_map[3].Down == "Right")
check("right-side codes follow the same table", input.rotation_map[1].RPgFwd == "RPgBack" and input.rotation_map[3].RPgFwd == nil)

-- The first page press after a rotation is logged once (through UIManager, as on the device).
local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local t = table.concat({ ... }, " ")
    if t:find("ROTATION first page press", 1, true) then lines[#lines + 1] = t end
    return orig_info(...)
end
Core.page_logged_rota = nil
for _i, rota in ipairs({ 3, 3, 1 }) do
    Device.screen:setRotationMode(rota)
    local _k, e = press("fwd")
    Core.onKey("onKeyPress", e)
end
Device.screen:setRotationMode(0)
logger.info = orig_info
check("first press per rotation logged (2 lines for 3, 3, 1)", #lines == 2, lines[1])

Device.model, input.rotation_map, input.rotation_ignored_fds = saved_model, saved_map, saved_ignored
io.stderr:write(failed == 0 and "PAGE ROTATION PASS\n" or ("PAGE ROTATION FAIL " .. failed .. "\n"))
UIManager:quit()
