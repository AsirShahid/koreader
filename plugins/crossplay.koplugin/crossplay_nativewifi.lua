--[[--
PocketBook's own Wi-Fi menu must not look like a sleep and a turn of the reader (CrossPlay, Verta).

KOReader turns Wi-Fi on with InkView's NetConnect. When that cannot reach a known network, the firmware runs its
own app, /ebrmain/bin/net_configurator.app (the list of networks and the keyboard), on top of KOReader. KOReader
is blocked inside NetConnect while it runs. When it closes, KOReader's InkView event queue holds what happened
meanwhile, and KOReader maps it like this (pocketbook/device.lua handleMiscEv):

  * EVT_HIDE / EVT_BACKGROUND -> "Suspend", EVT_FOREGROUND / EVT_SHOW -> "Resume": a sleep and a wake, a second
    apart, with no power key (so CrossPlay's Wi-Fi saver switched Wi-Fi off the moment the menu closed);
  * the firmware's orientation event -> MSC_GYRO -> Input:handleMiscGyroEv -> SetRotationMode: the screen turned
    by itself and the page reflowed ("rotating by itself", "page shifting when the Wi-Fi menu opens").

The device log of Dec 12 shows it, in this order, at 16:32:54 -> 16:33:28 ET: NetConnect, net_configurator.app
(net list ... net add), "Wi-Fi successfully restored", "sleep, Wi-Fi was on", "wake", "CrossPlay WIFI off: sleep
(on 0 min)", "ROTATION sensor: 0 -> 1 (landscape, turned clockwise) (0.9 s after a wake)".

This module marks the time around every Wi-Fi turn-on on the Verta (the call, plus AFTER_S seconds, because the
queued events only arrive after it returns). In that time, unless the power key asked for a sleep:
  * a Suspend is the menu, not a sleep: Wi-Fi stays on, no sleep or wake bookkeeping (crossplay main.lua);
  * rotation events from the sensor are held back (buttonshortcuts, Core.watchSensor);
  * the wake sync of the orientation waits (buttonshortcuts, ButtonShortcuts:onResume).
When the time is over and something was held back or a Suspend was seen, KOReader reads the G-sensor again, the
same call the wake sync makes, so a real turn of the reader made meanwhile still happens, and a full refresh
clears the firmware app's screen when the menu was seen.
]]

local logger = require("logger")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local NativeWifi = {
    AFTER_S = 6,
    wrapped = false,
}

local function monoMs() return time.to_ms(time.monotonic()) end

local S = {}
local function fresh()
    S = { started = nil, returned = nil, inside = false, slept = false, over = false, dropped = 0, menu_seen = false, timer = nil }
end
fresh()
NativeWifi.fresh = fresh

--- Where the sync after the window comes from (buttonshortcuts sets it; nil = none).
NativeWifi.sync = nil

function NativeWifi.applies(Device)
    return Device ~= nil and Device.model == "PB635"
end

--- True from the start of a Wi-Fi turn-on until AFTER_S seconds after it returned, unless the power key asked
--- for a sleep in between.
function NativeWifi.active()
    if S.started == nil or S.slept or S.over then return false end
    if S.inside then return true end
    return S.returned ~= nil and (monoMs() - S.returned) < NativeWifi.AFTER_S * 1000
end

--- The power key put the reader to sleep: whatever Suspend follows is a real one.
function NativeWifi.sleepPressed()
    if S.started ~= nil then S.slept = true end
end

--- A Suspend event: true when it is the firmware's Wi-Fi menu, not a sleep.
function NativeWifi.suspend()
    if not NativeWifi.active() then return false end
    S.menu_seen = true
    return true
end

--- A rotation event from the sensor: true when it is to be held back.
function NativeWifi.gyro()
    if not NativeWifi.active() then return false end
    S.dropped = S.dropped + 1
    return true
end

function NativeWifi.windowEnd()
    S.timer = nil
    S.over = true -- closed for good, so the re-read below is not held back by the window it ends
    if S.slept or not (S.menu_seen or S.dropped > 0) then return end
    local call_s = (S.returned and S.started) and (S.returned - S.started) / 1000 or 0
    logger.info(string.format("CrossPlay WIFI native menu: %s; Wi-Fi turn-on took %.1f s, %d rotation event(s) held back; reading the G-sensor again%s",
        S.menu_seen and "the firmware's Wi-Fi menu came and went" or "no menu seen", call_s, S.dropped,
        S.menu_seen and ", full refresh" or ""))
    local menu_seen = S.menu_seen
    S.dropped, S.menu_seen = 0, false
    if NativeWifi.sync then
        local ok, err = pcall(NativeWifi.sync)
        if not ok then logger.warn("CrossPlay WIFI native menu: orientation sync failed:", err) end
    end
    if menu_seen then UIManager:setDirty("all", "full") end
end

function NativeWifi.begin()
    if S.timer then UIManager:unschedule(S.timer) end
    fresh()
    S.started = monoMs()
    S.inside = true
end

function NativeWifi.finish()
    if S.started == nil then return end
    S.inside = false
    S.returned = monoMs()
    if S.timer then UIManager:unschedule(S.timer) end
    S.timer = NativeWifi.windowEnd
    UIManager:scheduleIn(NativeWifi.AFTER_S, S.timer)
end

--- Wraps the PocketBook NetworkMgr:turnOnWifi once. False when this is not a Verta or KOReader has changed.
function NativeWifi.install(Device, NetworkMgr)
    if NativeWifi.wrapped then return true end
    if not NativeWifi.applies(Device) or type(NetworkMgr) ~= "table" or type(NetworkMgr.turnOnWifi) ~= "function" then
        return false
    end
    local orig = NetworkMgr.turnOnWifi
    NativeWifi.orig_turnOnWifi = orig -- the tests' way back to KOReader's own, for a run without this guard
    NetworkMgr.turnOnWifi = function(self, ...)
        NativeWifi.begin()
        local res = table.pack(pcall(orig, self, ...))
        NativeWifi.finish()
        if not res[1] then error(res[2], 0) end
        return table.unpack(res, 2, res.n)
    end
    NativeWifi.wrapped = true
    return true
end

return NativeWifi
