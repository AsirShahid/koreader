-- Verta: auto-rotate after a wake (buttonshortcuts Core.syncOrientation / watchSensor / noteWakeKey), headless.
-- The G-sensor and InkView are stand-ins (the emulator has neither); KOReader's own gyro handling
-- (Input:handleMiscGyroEv) and rotation events are real.
-- Run: tools/crossplay/rotation/run_e2e.sh [SHOTS]
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local t = table.concat((function(...) local o = {} for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end return o end)(...), " ")
    if t:find("ButtonShortcuts", 1, true) then lines[#lines + 1] = t end
    return orig_info(...)
end
local function lastLine(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
end

-- The Verta, as KOReader sets it up: G-sensor present, gyro events honoured, InkView's orientation codes.
local saved = { model = Device.model, hasG = Device.hasGSensor, sync = Device.needs_orientation_sync_after_resume }
Device.model = "PB635"
Device.hasGSensor = function() return true end
Device.needs_orientation_sync_after_resume = false
G_reader_settings:makeFalse("input_ignore_gsensor")
G_reader_settings:makeFalse("input_lock_gsensor")
Device.input.handleGyroEv = Device.input.handleMiscGyroEv
Device.input.input = Device.input.input or {}
-- ffi/input_pocketbook.lua translateInkViewOrientation, verbatim.
Device.input.input.translateInkViewOrientation = function(o)
    if o == 0 then return C.DEVICE_ROTATED_UPRIGHT
    elseif o == 2 then return C.DEVICE_ROTATED_CLOCKWISE
    elseif o == 3 then return C.DEVICE_ROTATED_UPSIDE_DOWN
    elseif o == 1 then return C.DEVICE_ROTATED_COUNTER_CLOCKWISE end
end

local sensor, sensor_fails, updates, reads = 0, false, {}, 0
local inkview = {
    GetGSensorOrientation = function()
        reads = reads + 1
        if sensor_fails then error("undefined symbol: GetGSensorOrientation") end
        return sensor
    end,
    iv_update_orientation = function(v) updates[#updates + 1] = v end,
}
package.loaded["ffi/inkview"] = inkview

local Core = require("apps/filemanager/filemanager").instance.buttonshortcuts.Core
local conf = G_reader_settings:readSetting("buttonshortcuts")
check("switch on by default", conf.wake_rotation_sync == true)
Core.sensor_watched = nil
check("sensor watcher installed on the Verta", Core.watchSensor(Device) == true and Device.input.handleGyroEv == Device.input.handleMiscGyroEv)

-- KOReader holds input for a moment after each rotation (the G-sensor handler is a no-op meanwhile). On the
-- reader, turns are seconds apart; here they are back to back, so end the hold as that time would.
local function settle()
    if Device.input._gyro_ev_handler then Device.input:inhibitInput(false) end
end
local function at(rota)
    Device.screen:setRotationMode(rota)
    UIManager:onRotation()
    settle()
end

-- As on the Verta: a book is open, so the reader handles the rotation events.
local ReaderUI = require("apps/reader/readerui")
ReaderUI:showReader(os.getenv("WAKE_BOOK"))
UIManager:scheduleIn(4, function()
    -- The emulator puts an info box over the book (none on the Verta); KOReader sends rotation events only to
    -- the top widget, so close it first.
    local InfoMessage = require("ui/widget/infomessage")
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if getmetatable(w) == InfoMessage then
            io.stderr:write("CLOSED " .. tostring(w.text):sub(1, 80):gsub("\n", " ") .. "\n")
            UIManager:close(w)
        end
    end
    check("a book is open on top", UIManager._window_stack[#UIManager._window_stack].widget == ReaderUI.instance)
    -- 1. After a wake the screen is portrait but the reader is held landscape (InkView 2 = turned clockwise).
    at(0); sensor = 2; updates = {}
    local r = Core.syncOrientation(Device, inkview, "wake"); settle()
    check("screen follows the G-sensor", r == "rotated" and Device.screen:getRotationMode() == 1, r .. ", rotation " .. Device.screen:getRotationMode())
    check("InkView's stored orientation reset to the reading", updates[1] == 2, tostring(updates[1]))
    check("logged", lastLine("ROTATION wake: G-sensor 2, screen 0 -> 1") ~= nil, tostring(lastLine("ROTATION wake")))

    -- 1b. During KOReader's post-rotation hold: wait, and do not touch InkView either.
    at(0); updates = {}
    Device.input:inhibitInput(true)
    check("input held: waits, InkView untouched", Core.syncOrientation(Device, inkview, "wake") == "input held" and #updates == 0
        and Device.screen:getRotationMode() == 0)
    settle()
    check("hold over: synced", Core.syncOrientation(Device, inkview, "wake") == "rotated" and Device.screen:getRotationMode() == 1)
    settle()

    -- 2. Already matching: nothing moves.
    updates = {}
    check("matching: unchanged", Core.syncOrientation(Device, inkview, "wake") == "unchanged" and Device.screen:getRotationMode() == 1)

    -- 3. The firmware lacks the call: logged, nothing else.
    at(0); sensor_fails = true
    check("no reading: logged, screen kept", Core.syncOrientation(Device, inkview, "wake") == "no reading" and Device.screen:getRotationMode() == 0
        and lastLine("no G-sensor reading") ~= nil)
    sensor_fails = false

    -- 4. Auto-rotate off in KOReader: the sensor is not even read.
    local n = reads
    G_reader_settings:makeTrue("input_ignore_gsensor")
    check("auto-rotate off: left alone", Core.syncOrientation(Device, inkview, "wake") == "auto-rotate is off" and reads == n)
    G_reader_settings:makeFalse("input_ignore_gsensor")

    -- 5. Switched off: the old behaviour (screen stays wrong after the wake).
    conf.wake_rotation_sync = false
    at(0); sensor = 2
    check("switch off: old behaviour, screen stays portrait", Core.syncOrientation(Device, inkview, "wake") == "switched off" and Device.screen:getRotationMode() == 0)
    conf.wake_rotation_sync = true

    -- 6. Rotation locked to the current orientation: the lock is honoured (portrait <-> upside down only).
    Device:lockGSensor(true)
    at(0); sensor = 2
    Core.syncOrientation(Device, inkview, "wake"); settle()
    check("lock honoured: no switch to landscape", Device.screen:getRotationMode() == 0, "rotation " .. Device.screen:getRotationMode())
    sensor = 3
    Core.syncOrientation(Device, inkview, "wake"); settle()
    check("lock honoured: upside down allowed", Device.screen:getRotationMode() == 2, "rotation " .. Device.screen:getRotationMode())
    Device:lockGSensor(false)

    -- 7. Other readers: untouched.
    Device.model = "PB700"
    check("not on other readers", Core.syncOrientation(Device, inkview, "wake") == "not a Verta")
    Device.model = "PB635"

    -- 8. A turn of the reader goes to the log with its timing.
    at(0)
    lines = {}
    local ev = Device.input:handleGyroEv({ value = C.DEVICE_ROTATED_COUNTER_CLOCKWISE })
    if ev then UIManager:sendEvent(ev) end
    settle()
    check("sensor turn rotates the screen", Device.screen:getRotationMode() == 3)
    check("sensor turn logged", lastLine("ROTATION sensor: 0 -> 3") ~= nil, tostring(lines[#lines]))

    -- 9. The whole wake path: Resume event -> one sync half a second later.
    at(0); sensor = 2; reads = 0
    UIManager:broadcastEvent(Event:new("Resume"))
    UIManager:scheduleIn(1.5, function()
        check("wake: screen set from the G-sensor", Device.screen:getRotationMode() == 1, "rotation " .. Device.screen:getRotationMode())
        check("wake: one reading per wake", reads == 1, reads .. " reads")
        -- 10. Key names after the wake: first press of each name logged.
        lines = {}
        -- Real Key objects, as input delivers them: with a hold on the page buttons the press is replayed
        -- on release, and KOReader matches the replayed key with key:match.
        local Key = require("device/key")
        for _i, name in ipairs({ "LPgFwd", "LPgFwd", "Up", "Down", "Up" }) do
            Core.onKey("onKeyPress", Event:new("KeyPress", Key:new(name, {})))
            Core.onKey("onKeyRelease", Event:new("KeyRelease", Key:new(name, {})))
        end
        local n_first = 0
        for _i, l in ipairs(lines) do if l:find("KEY first", 1, true) then n_first = n_first + 1 end end
        check("first press of each key name logged once (3 names)", n_first == 3, table.concat(lines, " | "):sub(1, 160))
        check("with how long after the wake", (lastLine("KEY first Down") or ""):find("after a wake", 1, true) ~= nil, tostring(lastLine("KEY first Down")))
        at(0)
        Device.model, Device.hasGSensor, Device.needs_orientation_sync_after_resume = saved.model, saved.hasG, saved.sync
        logger.info = orig_info
        io.stderr:write(failed == 0 and "WAKE ROTATION PASS\n" or ("WAKE ROTATION FAIL " .. failed .. "\n"))
        UIManager:quit()
    end)
end)
