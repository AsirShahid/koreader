-- Verta: PocketBook's own Wi-Fi menu must not look like a sleep and a turn of the reader (crossplay_nativewifi.lua,
-- crossplay main.lua onSuspend/onResume, buttonshortcuts watchSensor/onResume), headless.
-- The firmware's menu is simulated by what it leaves behind when it closes (device log, Dec 12 16:33 ET): a Suspend, a
-- rotation event from the sensor and a Resume, all after NetConnect has returned. KOReader's own gyro handling
-- (Input:handleMiscGyroEv), rotation events and CrossPlay's Wi-Fi saver are real; the G-sensor, InkView and the
-- radio are stand-ins.
-- Run: tools/crossplay/nativewifi/run_e2e.sh [SHOTS]
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local o = {}
    for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end
    local t = table.concat(o, " ")
    if t:find("ButtonShortcuts", 1, true) or t:find("CrossPlay", 1, true) then lines[#lines + 1] = t end
    return orig_info(...)
end
local function has(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
    return nil
end

-- The Verta, as KOReader sets it up (as in wake_rotation_test.lua).
local saved = { model = Device.model, hasG = Device.hasGSensor, sync = Device.needs_orientation_sync_after_resume }
Device.model = "PB635"
Device.hasGSensor = function() return true end
Device.needs_orientation_sync_after_resume = false
G_reader_settings:makeFalse("input_ignore_gsensor")
G_reader_settings:makeFalse("input_lock_gsensor")
Device.input.handleGyroEv = Device.input.handleMiscGyroEv
Device.input.input = Device.input.input or {}
Device.input.input.translateInkViewOrientation = function(o)
    if o == 0 then return C.DEVICE_ROTATED_UPRIGHT
    elseif o == 2 then return C.DEVICE_ROTATED_CLOCKWISE
    elseif o == 3 then return C.DEVICE_ROTATED_UPSIDE_DOWN
    elseif o == 1 then return C.DEVICE_ROTATED_COUNTER_CLOCKWISE end
end
local sensor, updates = 0, {}
local inkview = {
    GetGSensorOrientation = function() return sensor end,
    iv_update_orientation = function(v) updates[#updates + 1] = v end,
}
package.loaded["ffi/inkview"] = inkview

local Core = require("apps/filemanager/filemanager").instance.buttonshortcuts.Core
local NativeWifi = require("crossplay_nativewifi")
local WifiSaver = require("crossplay_wifisaver")
WifiSaver.force = true -- the emulator is not a PocketBook
NativeWifi.AFTER_S = 1.5 -- the window is 6 s on the reader; shorter here

-- Wi-Fi and the firmware's menu, simulated.
local wifi_on, disabled = false, 0
NetworkMgr.isWifiOn = function() return wifi_on end
NetworkMgr.disableWifi = function(self, cb) disabled = disabled + 1; wifi_on = false; if cb then cb() end end
local simulate_menu = true
local function turnOn(self, cb)
    wifi_on = true
    if simulate_menu then
        -- What the firmware's app leaves in KOReader's event queue; KOReader handles it once NetConnect has returned.
        UIManager:nextTick(function()
            UIManager:broadcastEvent(Event:new("Suspend"))
            local ev = Device.input:handleGyroEv({ value = C.DEVICE_ROTATED_CLOCKWISE })
            if ev then UIManager:sendEvent(ev) end
            UIManager:broadcastEvent(Event:new("Resume"))
        end)
    end
    if cb then cb() end
end
NetworkMgr.turnOnWifi = turnOn

local function settle()
    if Device.input._gyro_ev_handler then Device.input:inhibitInput(false) end
end
local function at(rota)
    Device.screen:setRotationMode(rota)
    UIManager:onRotation()
    settle()
end
local function rotation() return Device.screen:getRotationMode() end
local function reset()
    NativeWifi.fresh()
    disabled, updates, lines, wifi_on = 0, {}, {}, false
    simulate_menu = true
    sensor = 0
    at(0)
end

local savedQuietDeps, savedPoll, auto_ran, auto_cb
local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        at(0)
        Device.model, Device.hasGSensor, Device.needs_orientation_sync_after_resume = saved.model, saved.hasG, saved.sync
        logger.info = orig_info
        io.stderr:write(failed == 0 and "NATIVE WIFI PASS\n" or ("NATIVE WIFI FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local ReaderUI = require("apps/reader/readerui")
step(1, function() ReaderUI:showReader(os.getenv("NW_BOOK")) end)
step(4, function()
    local InfoMessage = require("ui/widget/infomessage")
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
    check("a book is open on top", UIManager._window_stack[#UIManager._window_stack].widget == ReaderUI.instance)
    -- CrossPlay and buttonshortcuts set themselves up when the reader opened (the model is the Verta's by now).
    check("sensor watcher installed by buttonshortcuts", Core.sensor_watched == true)
    check("CrossPlay installed the guard on its own", NativeWifi.wrapped == true)
    check("buttonshortcuts registered its sync", type(NativeWifi.sync) == "function")
    local was = NativeWifi.wrapped
    NativeWifi.wrapped = false
    check("the guard needs a Verta", NativeWifi.install({ model = "PB700" }, NetworkMgr) == false)
    check("the gate: reading only with a document", NativeWifi.reading({}) == false and NativeWifi.reading({ document = {} }) == true)
    NativeWifi.wrapped = was
    -- As KOReader's own toggle does it (Device:toggleGSensor): the gyro path is the current handleMiscGyroEv.
    Device.input.handleGyroEv = Device.input.handleMiscGyroEv
    local src = debug.getinfo(Device.input.handleGyroEv, "S").short_src
    check("rotation events go through the sensor watcher", src:find("buttonshortcuts", 1, true) ~= nil, src)
    reset()
end)

-- 1. The firmware's Wi-Fi menu opens and closes, the reader stays as it was held (portrait).
step(0.2, function() NetworkMgr:turnOnWifi(nil, true) end)  -- the user asked: the firmware's app opens
step(0.6, function()
    check("menu: Wi-Fi stays on (no sleep)", disabled == 0 and wifi_on == true, "disabled " .. disabled)
    check("menu: screen did not turn by itself", rotation() == 0, "rotation " .. rotation())
    check("menu: Suspend logged as the menu, not a sleep", has("native menu: Suspend ignored") ~= nil)
    check("menu: sensor turn held back and logged", has("ROTATION sensor: held back") ~= nil)
    check("menu: no 'sleep' or 'wake' battery line", has("BATTERY 6") == nil and has("(sleep") == nil and has("(wake") == nil, tostring(has("BATTERY") or "none"))
end)
step(1.6, function()
    check("menu over: G-sensor read again, InkView told portrait", updates[1] == 0 and has("ROTATION Wi-Fi menu: G-sensor 0, screen 0 -> unchanged") ~= nil, tostring(updates[1]) .. " | " .. tostring(has("ROTATION Wi-Fi menu")))
    check("menu over: summary logged", has("native menu: the firmware's Wi-Fi menu came and went") ~= nil)
    check("menu over: screen refreshed in full", (has("native menu: the firmware's Wi-Fi menu came and went") or ""):find("full refresh", 1, true) ~= nil)
    check("menu over: reader still portrait", rotation() == 0, "rotation " .. rotation())
end)

-- 2. The same without the guard: the bug, as in the device log.
step(0.5, function()
    reset()
    NetworkMgr.turnOnWifi = turnOn -- KOReader's own, as before this change
    NativeWifi.wrapped = false
    NetworkMgr:turnOnWifi()
end)
step(0.3, function()
    -- (the wake sync, half a second after a wake, would turn it back here: the sensor says portrait)
    check("WITHOUT the guard: Wi-Fi switched off by the 'sleep'", disabled >= 1, "disabled " .. disabled)
    check("WITHOUT the guard: screen turned by itself", rotation() == 1, "rotation " .. rotation())
    settle()
end)
step(0.8, function() settle() end)

-- 3. A real sleep right after Wi-Fi came on: still a sleep.
step(0.5, function()
    reset()
    NetworkMgr.turnOnWifi = turnOn
    NativeWifi.wrapped = false
    NativeWifi.install(Device, NetworkMgr)
    simulate_menu = false
    NetworkMgr:turnOnWifi(nil, true)
    NativeWifi.sleepPressed() -- the power key, as Core.powerSleep reports it
    UIManager:broadcastEvent(Event:new("Suspend"))
end)
step(0.8, function()
    check("real sleep in the window: Wi-Fi saver still switches Wi-Fi off", disabled == 1, "disabled " .. disabled)
    check("real sleep in the window: not logged as the menu", has("native menu: Suspend ignored") == nil)
end)

-- 4. A quick connect (no menu) while the reader really is turned: held back, then made to match the reader.
step(0.5, function()
    reset()
    simulate_menu = false
    NetworkMgr:turnOnWifi(nil, true)
    sensor = 2 -- turned clockwise (InkView 2)
    local ev = Device.input:handleGyroEv({ value = C.DEVICE_ROTATED_CLOCKWISE })
    if ev then UIManager:sendEvent(ev) end
    check("quick connect: a turn inside the window waits", rotation() == 0, "rotation " .. rotation())
end)
step(2.2, function()
    check("quick connect: after the window the screen matches the reader", rotation() == 1, "rotation " .. rotation())
    check("quick connect: no refresh flash (no menu was seen)", (has("native menu:") or ""):find("full refresh", 1, true) == nil, tostring(has("native menu:") or "none"))
    check("quick connect: Wi-Fi left on", disabled == 0)
end)

-- 5. A turn-on nobody asked for (the wake pull, a job, a retry): the firmware's app never opens, the radio
-- comes up through the firmware's own netagent commands, and the caller's callback runs once connected.
step(0.5, function()
    reset()
    simulate_menu = true -- if the firmware's app were opened, the checks below would see it
    local Quiet = require("crossplay_quietsync")
    savedQuietDeps, savedPoll = Quiet.deps, Quiet.POLL_S
    Quiet.POLL_S = 300 -- the poll is not what this checks; keep it out of the run
    auto_ran, auto_cb = {}, 0
    Quiet.deps = function()
        return {
            NetworkMgr = NetworkMgr, UIManager = UIManager,
            lfs = { attributes = function() return "file" end },
            run = function(cmd) auto_ran[#auto_ran + 1] = cmd end,
            now = os.time,
            announce = function() end,
        }
    end
    NetworkMgr:turnOnWifi(function() auto_cb = auto_cb + 1 end) -- no interactive flag: automatic
end)
step(0.6, function()
    local cmd = table.concat(auto_ran, " ")
    check("automatic: the radio comes up in the background", cmd:find("netagent wifi on", 1, true) ~= nil, cmd)
    check("automatic: the firmware's app never opened", rotation() == 0 and has("native menu") == nil, tostring(has("native menu")))
    check("automatic: no NetConnect, no window", wifi_on == false and NativeWifi.active() == false)
    check("automatic: the caller's callback waits for the connection", auto_cb == 0)
    NativeWifi.connected() -- what main.lua's onNetworkConnected does
    check("automatic: the callback runs once connected", auto_cb == 1)
    NativeWifi.connected()
    check("automatic: the callback does not run twice", auto_cb == 1)
    local Quiet = require("crossplay_quietsync")
    Quiet.deps, Quiet.POLL_S = savedQuietDeps, savedPoll
    reset()
end)

-- 6. Not reading (library or home): the firmware's network list is still how a network is picked, and a
-- manual flow there needs it.
step(0.5, function()
    reset()
    simulate_menu = true
    local inst = ReaderUI.instance
    local doc = inst.document
    inst.document = nil
    NetworkMgr:turnOnWifi() -- automatic, but no book open
    inst.document = doc
end)
step(0.4, function()
    check("not reading: the firmware's app still opens", wifi_on == true and NativeWifi.active() == true)
    reset()
end)

-- 7. Outside the window turns work as always.
step(0.5, function()
    at(0); sensor = 0
    local ev = Device.input:handleGyroEv({ value = C.DEVICE_ROTATED_COUNTER_CLOCKWISE })
    if ev then UIManager:sendEvent(ev) end
    settle()
    check("outside the window: a turn rotates the screen", rotation() == 3, "rotation " .. rotation())
    check("outside the window: guard not active", NativeWifi.active() == false)
end)
run(1)
